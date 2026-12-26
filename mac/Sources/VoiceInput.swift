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
    func cancel() {
        if Self.active === self { Self.active = nil }
        gate.cancel(); timer?.cancel(); timer = nil
        stopInput(); job?.cancel(); job = nil; request = nil; recognizer = nil; sink = nil; phase = 0
    }
    private func stopInput() {
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0); self.engine = nil; request?.endAudio() }
    }
    func finish() {
        guard let id = gate.id, phase == 2 else { cancel(); return }
        phase = 3; stopInput(); timer?.cancel()
        timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, self.gate.id == id else { return }
            self.cancel(); self.warning = "没有收到最终转写，草稿未修改。"
        }
    }
    func start(_ output: @escaping (String) -> Void) {
        cancel(); warning = nil
        guard let rec = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), rec.supportsOnDeviceRecognition else {
            warning = "这台 Mac 暂不支持本地中文听写，不会上传录音。"; return
        }
        Self.active?.cancel(); Self.active = self
        let id = gate.begin(); phase = 1; sink = output
        Task { [self] in
            let auth: SFSpeechRecognizerAuthorizationStatus = await withCheckedContinuation { c in
                SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) }
            }
            guard gate.id == id else { return }
            guard auth == .authorized else { cancel(); warning = "未获语音识别权限，可在系统设置中允许。"; return }
            let mic = await AVCaptureDevice.requestAccess(for: .audio)
            guard gate.id == id else { return }
            guard mic else { cancel(); warning = "未获麦克风权限，可在系统设置中允许。"; return }
            guard rec.isAvailable && rec.supportsOnDeviceRecognition else { cancel(); warning = "本地中文听写当前不可用。"; return }
            let eng = AVAudioEngine(), req = SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition = true; req.shouldReportPartialResults = false
            let input = eng.inputNode, format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0 && format.channelCount > 0 else { cancel(); warning = "没有可用的麦克风。"; return }
            request = req; engine = eng; recognizer = rec
            input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: localDictationTap(req))
            job = rec.recognitionTask(with: req) { [weak self] result, error in
                let final = result?.isFinal == true ? result?.bestTranscription.formattedString : nil
                let failed = error != nil
                Task { @MainActor in
                    guard let self, self.gate.id == id else { return }
                    if let final, self.gate.claim(id) {
                        let sink = self.sink; self.cancel()
                        let s = final.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !s.isEmpty { sink?(s) } else { self.warning = "没有识别到文字。" }
                    } else if failed { self.cancel(); self.warning = "本地听写未完成，草稿未修改。" }
                }
            }
            do { eng.prepare(); try eng.start() } catch { cancel(); warning = "麦克风启动失败。"; return }
            phase = 2
            timer = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled, let self, self.gate.id == id else { return }; self.finish()
            }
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
                .foregroundStyle(input.phase == 2 ? Color.red : Color.secondary)
        }
        .buttonStyle(.borderless).disabled(disabled).keyboardShortcut(StudioShortcutPreferences.load(shortcutData).keyboard(.dictation))
        .help(StudioShortcutPreferences.load(shortcutData).hint(input.phase == 0 ? "本地语音输入，不自动发送" : input.phase == 2 ? "停止听写" : "取消听写",.dictation))
        .accessibilityLabel(input.phase == 0 ? "语音输入" : input.phase == 2 ? "停止听写" : "取消听写")
        .onDisappear { input.cancel() }
        .onChange(of: disabled) { _, v in if v { input.cancel() } }
        .alert("语音输入", isPresented: Binding(get: { input.warning != nil }, set: { if !$0 { input.warning = nil } })) {
            Button("好") { input.warning = nil }
        } message: { Text(input.warning ?? "") }
    }
}
