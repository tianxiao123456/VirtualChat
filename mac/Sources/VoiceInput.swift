import SwiftUI
import Speech
import AVFoundation

struct VoiceInputGate {
    private(set) var id: UUID?
    mutating func begin() -> UUID { let n = UUID(); id = n; return n }
    mutating func claim(_ n: UUID) -> Bool {
        guard id == n else { return false }; id = nil; return true
    }
    mutating func cancel() { id = nil }
}

// Built outside any actor: the hardware tap runs on a real-time audio thread.
private func localDictationTap(_ request: SFSpeechAudioBufferRecognitionRequest) -> AVAudioNodeTapBlock {
    { buffer, _ in request.append(buffer) }
}

@MainActor
private final class LocalDictation: ObservableObject {
    private static weak var active: LocalDictation?
    @Published var phase = 0 // idle, permissions, listening, finishing
    @Published var warning: String?
    private var gate = VoiceInputGate()
    private var engine: AVAudioEngine?
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var job: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?
    private var sink: ((String) -> Void)?
    private var modelCapture:LocalASRMicrophoneListener?
    private var fallbackUntil:ContinuousClock.Instant?
    private var lastPreference:LocalASRPreferenceChange.Snapshot?
    private var preferenceObserver:NSObjectProtocol?
    private var appleTemporaryFallback=false
    func cancel() {
        if Self.active === self { Self.active = nil }
        gate.cancel(); timer?.cancel(); timer = nil
        if let preferenceObserver{NotificationCenter.default.removeObserver(preferenceObserver);self.preferenceObserver=nil}
        let local=modelCapture;modelCapture=nil;local?.stop()
        stopInput(); job?.cancel(); job = nil; request = nil; recognizer = nil; sink = nil; phase = 0;appleTemporaryFallback=false
    }
    private func stopInput() {
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0); self.engine = nil; request?.endAudio() }
    }
    func finish() {
        guard let id = gate.id, phase == 2 else { cancel(); return }
        phase = 3; timer?.cancel()
        if let modelCapture{
            modelCapture.finish()
            return // the adapter owns the finalization watchdog
        }
        stopInput()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.gate.id == id else { return }
            self.appleFailure("没有收到最终转写，草稿未修改。",temporary:self.appleTemporaryFallback)
        }
    }
    func start(_ output: @escaping (String) -> Void) {
        cancel(); warning = nil
        Self.active?.cancel(); Self.active = self
        let preference=LocalASRPreferenceChange.snapshot()
        if preference != lastPreference{lastPreference=preference;fallbackUntil=nil}
        let id = gate.begin(); phase = 1; sink = output
        preferenceObserver=NotificationCenter.default.addObserver(forName:LocalASRPreferenceChange.notification,object:nil,queue:.main){[weak self] _ in
            Task{@MainActor in
                guard let self,self.gate.id==id,LocalASRPreferenceChange.snapshot() != self.lastPreference else{return}
                self.fallbackUntil=nil;self.cancel()
                self.warning="识别设置已切换，请重新点击麦克风。此前草稿未修改。"
            }
        }
        if LocalASREnginePreference.usesLocal,LocalASRSession.isAvailable,(fallbackUntil.map{ContinuousClock.now >= $0} ?? true) {
            let listener=LocalASRMicrophoneListener(automaticEndpoint:false)
            modelCapture=listener
            var started=false
            listener.start(ready:{[weak self,weak listener] in
                guard let self,let listener,self.gate.id==id,self.modelCapture === listener else{return}
                started=true;self.phase = 2;self.scheduleLimit(id)
            },result:{[weak self,weak listener] text in
                guard let self,let listener,self.gate.id==id,self.modelCapture === listener else{return}
                self.fallbackUntil=nil;self.complete(id,text:text)
            },failed:{[weak self,weak listener] failure in
                guard let self,let listener,self.gate.id==id,self.modelCapture === listener else{return}
                self.modelCapture=nil;listener.stop()
                if failure.recoverable,!failure.noSpeech{self.fallbackUntil=ContinuousClock.now.advanced(by:.seconds(15))}
                if !started,failure.recoverable,!failure.noSpeech{
                    // The microphone has not started. No captured audio is
                    // lost and the Apple on-device recognizer can take over.
                    self.phase=1;self.startApple(id,temporary:true)
                }else{
                    self.cancel()
                    self.warning=failure.noSpeech ? "没有识别到文字。" : (started ? "本地听写未完成，草稿未修改。下次将暂用系统本地识别。" : failure.message)
                }
            })
        }else{startApple(id,temporary:LocalASREnginePreference.usesLocal)}
    }
    private func complete(_ id:UUID,text:String){
        guard gate.claim(id) else{return}
        let output=sink;cancel()
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        if !clean.isEmpty{output?(clean)}else{warning="没有识别到文字。"}
    }
    private func scheduleLimit(_ id:UUID){
        timer?.cancel()
        timer=Task{[weak self] in
            try? await Task.sleep(nanoseconds:60_000_000_000)
            guard !Task.isCancelled,let self,self.gate.id==id else{return}
            self.finish()
        }
    }
    private func appleFailure(_ message:String,temporary:Bool,microphoneDenied:Bool=false){
        // Apple Speech authorization/local assets are independent of the
        // downloaded model. A fallback failure must not leave local disabled.
        if temporary && !microphoneDenied{fallbackUntil=nil}
        cancel();warning=message
    }
    private func startApple(_ id:UUID,temporary:Bool=false){
        guard gate.id==id else{return}
        appleTemporaryFallback=temporary
        guard let rec = SFSpeechRecognizer(locale: LocalASREnginePreference.appleLocale), rec.supportsOnDeviceRecognition else {
            appleFailure("这台 Mac 暂不支持所选语言的本地听写，不会上传录音。",temporary:temporary); return
        }
        Task { [self] in
            let auth: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            guard gate.id == id else { return }
            guard auth == .authorized else { appleFailure("未获语音识别权限，可在系统设置中允许。",temporary:temporary); return }
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard gate.id == id else { return }
            guard mic else { appleFailure("未获麦克风权限，可在系统设置中允许。",temporary:temporary,microphoneDenied:true); return }
            guard rec.isAvailable && rec.supportsOnDeviceRecognition else { appleFailure("所选语言的本地听写当前不可用。",temporary:temporary); return }
            let eng = AVAudioEngine(), req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = false
            let input = eng.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else { appleFailure("没有可用的麦克风。",temporary:temporary); return }
            request = req; engine = eng; recognizer = rec
            input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: localDictationTap(req))
            job = rec.recognitionTask(with: req) { [weak self] result, error in
                let final = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.gate.id == id else { return }
                    if let final { self.complete(id,text:ASRNumberFormatter.normalize(final)) }
                    else if failed { self.appleFailure("本地听写未完成，草稿未修改。",temporary:temporary) }
                }
            }
            do { eng.prepare(); try eng.start() } catch { appleFailure("麦克风启动失败。",temporary:temporary); return }
            phase = 2
            scheduleLimit(id)
        }
    }
}

struct VoiceInputButton: View {
    let disabled: Bool
    let onText: (String) -> Void
    @StateObject private var input = LocalDictation()
    @AppStorage(StudioShortcutPreferences.key) private var shortcutData=Data()
    var body: some View {
        Button {
            if input.phase == 0 { input.start(onText) } else if input.phase == 2 { input.finish() } else { input.cancel() }
        } label: {
            Image(systemName: input.phase == 0 ? "mic" : "stop.circle.fill")
                .font(.system(size: 16))
                .frame(width: 30, height: 30).contentShape(Circle())
                .foregroundStyle(input.phase == 2 ? Color.red : Color.primary)
        }
        .buttonStyle(.plain).disabled(disabled).keyboardShortcut(StudioShortcutPreferences.load(shortcutData).keyboard(.dictation))
        .help(StudioShortcutPreferences.load(shortcutData).hint(input.phase == 0 ? "本地语音输入，不自动发送" : input.phase == 2 ? "停止听写" : "取消听写",.dictation))
        .accessibilityLabel(input.phase == 0 ? "语音输入" : input.phase == 2 ? "停止听写" : "取消听写")
        .onDisappear { input.cancel() }
        .onChange(of: disabled) { _, v in if v { input.cancel() } }
        .alert("语音输入", isPresented: Binding(get: { input.warning != nil }, set: { if !$0 { input.warning = nil } })) {
            Button("好") { input.warning = nil }
        } message: { Text(input.warning ?? "") }
    }
}
