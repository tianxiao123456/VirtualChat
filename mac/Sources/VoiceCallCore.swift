import Foundation
import AVFoundation
import Speech
import SwiftUI

struct CallProvider: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    var baseURL: String
    var model: String
    var lowReasoning = false
    var settings: APISettings { .init(baseURL: baseURL, model: model, reasoningEffort: lowReasoning ? "low" : nil) }
    var host: String { (try? ChatAPI.endpoint(baseURL).host) ?? "无效地址" }
    func validate() throws {
        guard !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, name.count<=40,
              ModelSelection.validModel(model) else { throw CallError("请填写服务名称和快速模型 ID。") }
        _ = try ChatAPI.endpoint(baseURL)
    }
}
struct CallError: LocalizedError {
    let text: String
    init(_ text:String) { self.text=text }
    var errorDescription:String? { text }
}
/// Independent voice-call credentials are scoped to both profile UUID and
/// exact canonical API destination, never shared with chat/work.
enum CallKeychain {
    private static let service="voice-call.v1"
    private static func account(_ id:UUID,baseURL:String)throws->String {
        try APICredentialFiles.endpointAccount(id.uuidString,baseURL:baseURL)
    }
    static func load(_ id:UUID,baseURL:String,files:APICredentialFiles = .local)throws->String {
        guard let value=try files.read(service:service,account:account(id,baseURL:baseURL)) else {
            throw CallError("此语音服务尚未保存本地密钥，请重新录入或手动迁移旧密钥。")
        }
        return value
    }
    static func save(_ key:String,for id:UUID,baseURL:String,files:APICredentialFiles = .local)throws {
        try files.save(key,service:service,account:account(id,baseURL:baseURL))
    }
    static func remove(_ id:UUID,baseURL:String,files:APICredentialFiles = .local)throws{
        try files.remove(service:service,account:account(id,baseURL:baseURL))
    }
    static func migrateLegacy(_ id:UUID,baseURL:String)throws->Bool {
        let oldService=(Bundle.main.bundleIdentifier ?? "virtualchat.unbundled")+".voice-call"
        return try APICredentialFiles.local.migrate(service:service,account:account(id,baseURL:baseURL)) {
            try LegacyAPICredentials.read(service:oldService,account:id.uuidString)
        }
    }
}

/// Speech runs on-device, with no audio storage or network recognition fallback.
/// The tap is created outside the main actor.
final class CallAudioActivity:@unchecked Sendable{
    private let lock=NSLock()
    private var lastHardware:ContinuousClock.Instant?
    private var lastAudible:ContinuousClock.Instant?
    private var firstAudible:ContinuousClock.Instant?
    private var burstVoicedSeconds:Double=0
    private var localRMSFloor:[Double]=[],rmsIndex=0
    private var localThreshold:Double?
    private var collectLocalFloor=false
    private var envelopeMean:Double?
    private var lastOnset:ContinuousClock.Instant?
    // Upward acoustic transient, independently of Silero labels. A new weak
    // syllable can already be audible before Silero raises speech again.
    var onsetQuietFor:Duration?{lock.lock();defer{lock.unlock()};return lastOnset.map{$0.duration(to:.now)}}

    func localVADWaiting(){
        lock.lock();collectLocalFloor=true;localRMSFloor.removeAll(keepingCapacity:true);rmsIndex=0;localThreshold=nil;lock.unlock()
    }
    private var bargeGate=CallBargeSpeechGate()
    var hardwareAge:Duration? {lock.lock();defer{lock.unlock()};return lastHardware.map{$0.duration(to:ContinuousClock.now)}}
    var bargeQualified:Bool {lock.lock();defer{lock.unlock()};return bargeGate.qualified && (lastAudible.map{$0.duration(to:ContinuousClock.now) < .milliseconds(1200)} ?? false)}
    var quietFor:Duration? {lock.lock();defer{lock.unlock()};return lastAudible.map{$0.duration(to:ContinuousClock.now)}}
    var speechElapsed:Duration?{lock.lock();defer{lock.unlock()};return firstAudible.map{$0.duration(to:ContinuousClock.now)}}
    var voicedBurst:Double{
        lock.lock();defer{lock.unlock()}
        guard let lastAudible,lastAudible.duration(to:ContinuousClock.now) < .milliseconds(400) else{return 0}
        return burstVoicedSeconds
    }
    func observe(_ buffer:AVAudioPCMBuffer){
        guard buffer.frameLength>0,buffer.format.sampleRate>0 else{return}
        var energy:Double=0;var n:Double=0
        let step=buffer.format.isInterleaved ? max(1,Int(buffer.format.channelCount)):1
        for i in stride(from:0,to:Int(buffer.frameLength),by:8){
            let j=i*step
            let x:Double
            if let d=buffer.floatChannelData?[0]{x=Double(d[j])}
            else if let d=buffer.int16ChannelData?[0]{x=Double(d[j])/32768}
            else if let d=buffer.int32ChannelData?[0]{x=Double(d[j])/2147483648}
            else{break}
            if x.isFinite{energy+=x*x;n+=1}
        }
        let rms=n>0 ? sqrt(energy/n):0
        let duration=Double(buffer.frameLength)/buffer.format.sampleRate,now=ContinuousClock.now
        lock.lock()
        lastHardware=now
        if collectLocalFloor || localThreshold != nil{
            if let previous=envelopeMean, rms>previous*1.4+0.0015 {lastOnset=now}
            let smoothing=1-exp(-min(duration,0.1)/0.080)
            envelopeMean=(envelopeMean ?? rms)*(1-smoothing)+rms*smoothing
        }
        if collectLocalFloor{
            if localRMSFloor.count<32{localRMSFloor.append(rms)}
            else{localRMSFloor[rmsIndex]=rms;rmsIndex=(rmsIndex+1)%32}
        }
        let audible=n>0 && rms>(localThreshold ?? 0.018)
        bargeGate.observe(audible:audible,duration:duration)
        if audible{
            if firstAudible==nil{firstAudible=now}
            // Distinct phrases separated by a natural pause must not be
            // accumulated into the stuck-recognizer threshold.
            if lastAudible.map({$0.duration(to:now) >= .milliseconds(400)}) ?? true{burstVoicedSeconds=0}
            burstVoicedSeconds=min(60,burstVoicedSeconds+min(0.5,duration));lastAudible=now
        }else if lastAudible.map({$0.duration(to:now) >= .milliseconds(400)}) ?? true{
            burstVoicedSeconds=0
        }
        lock.unlock()
    }
    func beginRecognizing(){
        lock.lock();defer{lock.unlock()}
        // Hardware health remains continuous across VAD → CTC handoff.
        let samples=localRMSFloor.sorted()
        // Only a Silero-qualified local utterance uses this threshold. Apple
        // dictation, hardware liveness and the external-request gate do not.
        localThreshold=samples.count>=4 ? max(0.003,min(0.06,samples[samples.count/5]*1.9)):0.008
        collectLocalFloor=false;firstAudible = .now
        // Even whisper-level qualified speech has an onset. Without this
        // anchor empty partials previously could wait for the 35 s watchdog.
        lastAudible = .now;lastOnset = .now;burstVoicedSeconds=0
    }
    func audibleRecently()->Bool{
        lock.lock();defer{lock.unlock()}
        return lastAudible.map{$0.duration(to:ContinuousClock.now) < .milliseconds(850)} ?? false
    }
}
/// Capture health uses observed PCM activity, not the presence of text or a
/// decoder heartbeat. A healthy but silent turn is a normal rotation. A
/// stalled microphone/converter or recognizer never submits the old partial.
enum CallCaptureHealth:Equatable {
    case healthy,hardwareStalled,conversionStalled,recognitionStalled,silentRotation
    static func evaluate(engineRunning:Bool,captureAge:Duration,hardwareAge:Duration?,convertedAge:Duration?,needsConversion:Bool,
        voicedBurst:Double,lastTextAge:Duration?,hasText:Bool,automaticEndpoint:Bool,allowRecognitionStall:Bool,
        rotateUnacceptedBarge:Bool=false)->Self{
        // Let the first callback arrive after AVAudioEngine startup.
        if captureAge >= .milliseconds(1700){
            if !engineRunning || (hardwareAge ?? captureAge) >= .milliseconds(1700){return .hardwareStalled}
            if needsConversion && (convertedAge ?? captureAge) >= .milliseconds(1700){return .conversionStalled}
        }
        // A long, genuinely voiced run without decoder progress is a failed
        // turn; short noise and ordinary pauses are not decoder failures.
        if allowRecognitionStall{
            let threshold:Double=hasText ? 4.5:3.5
            let progressAge=lastTextAge ?? captureAge
            if voicedBurst>=threshold && progressAge >= .seconds(hasText ? 5:4){return .recognitionStalled}
        }
        if automaticEndpoint && captureAge >= .seconds(35) && (!hasText || rotateUnacceptedBarge){return .silentRotation}
        return .healthy
    }
    func failure(interruptedSpeech:Bool)->CallListenFailure?{
        switch self {
        case .healthy:return nil
        case .hardwareStalled:return .transient("麦克风音频输入中断，正在恢复识别。",interruptedSpeech:interruptedSpeech)
        case .conversionStalled:return .transient("本地音频缓冲中断，正在恢复识别。",interruptedSpeech:interruptedSpeech)
        case .recognitionStalled:return .transient("持续检测到语音但识别停止响应，未提交不完整文字。",interruptedSpeech:interruptedSpeech)
        case .silentRotation:return .silent()
        }
    }
}
/// AVAudioEngine also emits configuration-change notifications for its own
/// voice-processing graph rebuild. A notification alone is not a lost mic.
/// Require unchanged input format and *new* hardware and converted PCM after
/// the event, not old heartbeats left over from a previous healthy graph.
enum LocalCallRouteDecision:Equatable{
    case keep,wait,reconnect
    static func evaluate(running:Bool,sameFormat:Bool,elapsed:Duration,hardwareAge:Duration?,convertedAge:Duration?)->Self{
        guard running,sameFormat else{return .reconnect}
        if let hardwareAge,let convertedAge,hardwareAge<elapsed,convertedAge<elapsed,
           hardwareAge < .milliseconds(180),convertedAge < .milliseconds(180){return .keep}
        return elapsed >= .milliseconds(360) ? .reconnect:.wait
    }
}
private func callAudioTap(_ request:SFSpeechAudioBufferRecognitionRequest,_ activity:CallAudioActivity) -> AVAudioNodeTapBlock {
    { buffer,_ in activity.observe(buffer);request.append(buffer) }
}

/// Only actual authorization/unsupported hardware failures require a manual
/// intervention. A recognizer finishing, losing its audio route, or returning
/// a transient error is a recoverable event while the call is active.
enum CallSpeechHelp: String, Sendable {case dictation,microphone,speechRecognition}
struct CallListenFailure: Equatable, Sendable {
    let message:String
    let recoverable:Bool
    var interruptedSpeech=false
    var noSpeech=false
    var help:CallSpeechHelp?=nil
    static func transient(_ message:String,interruptedSpeech:Bool=false)->Self{
        .init(message:message,recoverable:true,interruptedSpeech:interruptedSpeech)
    }
    static func silent()->Self{.init(message:"",recoverable:true,noSpeech:true)}
    static func blocked(_ message:String,help:CallSpeechHelp?=nil)->Self{.init(message:message,recoverable:false,help:help)}
    static func systemError(domain:String,code:Int,interruptedSpeech:Bool=false)->Self{
        switch (domain,code){
        case ("kLSRErrorDomain",201):
            return .blocked("系统听写或 Siri 已关闭（201）。打开系统设置的键盘 → 听写，开启并选择对应的听写语言后再继续。",help:.dictation)
        case ("kLSRErrorDomain",102):
            return .blocked("所选语言的本地语音识别资源尚未安装（102）。请在系统键盘的听写设置准备所选语言。",help:.dictation)
        case ("kAFAssistantErrorDomain",1700):
            return .blocked("未获得系统语音识别权限（1700）。请授权后继续。",help:.speechRecognition)
        case ("kAFAssistantErrorDomain",1110):
            return interruptedSpeech ? .transient("未能完成本轮语音识别。",interruptedSpeech:true) : .silent()
        default:return .transient("本机识别暂时中断（"+domain+" "+String(code)+"）。",interruptedSpeech:interruptedSpeech)
        }
    }
}
/// Local Mandarin CTC by default; Apple device recognition is an explicit
/// alternative for the selected supported locale and mixed technical text.
enum LocalASREnginePreference {
    static let key="studio.asr.engine.v1"
    static let appleLocaleKey="studio.asr.appleLocale.v1"
    static var usesLocal:Bool{UserDefaults.standard.string(forKey:key) != "apple"}
    static var appleLocale:Locale{
        let value=UserDefaults.standard.string(forKey:appleLocaleKey) ?? "zh-CN"
        let supported=["zh-CN","zh-TW","en-US","ja-JP","ko-KR","fr-FR","de-DE"]
        return Locale(identifier:supported.contains(value) ? value : "zh-CN")
    }
}

@MainActor protocol CallListening: AnyObject {
    func start(ready:@escaping ()->Void, result:@escaping (String)->Void, failed:@escaping(CallListenFailure)->Void)
    func stop()
    func finish()
    var usesDuplexBarge:Bool{get}
    var canContinueAfterPlayback:Bool{get}
    var freshPostPlaybackUtterance:Bool{get}
    func playbackEnded()
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool
    /// Actual monotonic gap from last audible PCM to final text delivery,
    /// retained until the next capture; nil for synthetic/unknown timing.
    var lastFinalizedSpeechTail:Duration?{get}
    /// Optional concurrent local recognition during a model response.
    /// Return false when unsupported; detected receives only a locally
    /// recognized, sustained candidate and never submits a request.
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool
}
extension CallListening{
    func finish(){}
    var usesDuplexBarge:Bool{false}
    var canContinueAfterPlayback:Bool{false}
    var freshPostPlaybackUtterance:Bool{false}
    func playbackEnded(){}
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        startBargeIn(ready:ready,detected:detected,result:result,failed:failed)
    }
    var lastFinalizedSpeechTail:Duration?{nil}
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{false}
}
@MainActor final class CallSpeechListener: CallListening {
    private(set)var lastFinalizedSpeechTail:Duration?
    private var token:UUID?
    private var engine:AVAudioEngine?
    private var recognizer:SFSpeechRecognizer?
    private var request:SFSpeechAudioBufferRecognitionRequest?
    private var recognition:SFSpeechRecognitionTask?
    private var silence:Task<Void,Never>?
    private var maximum:Task<Void,Never>?
    private var permission:Task<Void,Never>?
    private var routeObserver:NSObjectProtocol?
    private var tapInstalled=false
    private var latest=""
    private var lastChange:Date?
    private var finishWait:Task<Void,Never>?
    private var finishAction:(()->Void)?
    private var finishing=false
    private var activity=CallAudioActivity()
    func finish(){finishAction?()}
    private func stopInput(){
        if let engine{engine.stop();if tapInstalled{engine.inputNode.removeTap(onBus:0)}}
        tapInstalled=false
    }
    private func beginFinalization(id:UUID,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing else{return}
        finishing=true;silence?.cancel();maximum?.cancel()
        stopInput();request?.endAudio()
        finishWait=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(1800))}catch{return}
            guard let self,self.token==id,!Task.isCancelled else{return}
            let interrupted = !self.latest.isEmpty
            self.stop();failed(interrupted ? .transient("系统语音识别未返回最终文字，未提交本轮内容。",interruptedSpeech:true):.silent())
        }
    }
    func stop() {
        // Invalidate before ending audio, because stopping a speech service
        // normally generates a late cancellation/error callback.
        token=nil;silence?.cancel();maximum?.cancel();permission?.cancel()
        silence=nil;maximum=nil;permission=nil;finishWait?.cancel();finishWait=nil;finishAction=nil;finishing=false
        if let routeObserver{NotificationCenter.default.removeObserver(routeObserver);self.routeObserver=nil}
        stopInput();request?.endAudio();recognition?.cancel()
        engine=nil;request=nil;recognition=nil;recognizer=nil;latest="";lastChange=nil
    }
    func start(ready:@escaping ()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void) {
        capture(ready:ready,barge:nil,result:result,failed:failed)
    }
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        capture(ready:ready,barge:CallBargeCapture(detected:detected),result:result,failed:failed)
        return true
    }
    private func capture(ready:@escaping()->Void,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        stop()
        let id=UUID();token=id;activity=CallAudioActivity();lastFinalizedSpeechTail=nil
        let activity=self.activity
        let deliver:(String)->Void={[weak self] text in
            barge?.check(text,qualified:activity.bargeQualified)
            if barge?.accepted == false{failed(.silent())}
            else{
                self?.lastFinalizedSpeechTail=activity.quietFor
                result(ASRNumberFormatter.normalize(text))
            }
        }
        permission=Task { [weak self] in
            // Check existing grants first. Reopening recognition between turns
            // must not issue repeated authorization requests.
            let speechStatus=SFSpeechRecognizer.authorizationStatus()
            let auth:SFSpeechRecognizerAuthorizationStatus
            if speechStatus == .notDetermined {
                auth=await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization {c.resume(returning:$0)} }
            }else{auth=speechStatus}
            guard let self,self.token==id,!Task.isCancelled else{return}
            guard auth == .authorized else {self.stop();failed(.blocked("请在系统设置允许语音识别。",help:.speechRecognition));return}
            let micStatus=AVCaptureDevice.authorizationStatus(for:.audio)
            let mic:Bool
            if micStatus == .notDetermined {mic=await AVCaptureDevice.requestAccess(for:.audio)}
            else{mic=micStatus == .authorized}
            guard self.token==id,!Task.isCancelled else{return}
            guard mic else{self.stop();failed(.blocked("请在系统设置允许麦克风。",help:.microphone));return}
            guard let rec=SFSpeechRecognizer(locale:LocalASREnginePreference.appleLocale),rec.supportsOnDeviceRecognition else{
                self.stop();failed(.blocked("所选语言的本机语音识别不可用。请在系统设置启用对应听写语言；本应用不会上传录音。",help:.dictation));return
            }
            guard rec.isAvailable else{self.stop();failed(.transient("本地识别服务暂不可用。"));return}
            let eng=AVAudioEngine(),req=SFSpeechAudioBufferRecognitionRequest()
            if barge != nil{try? eng.inputNode.setVoiceProcessingEnabled(true)}
            req.requiresOnDeviceRecognition=true;req.shouldReportPartialResults=true;req.taskHint = .dictation
            let input=eng.inputNode,format=input.outputFormat(forBus:0)
            guard format.sampleRate>0,format.channelCount>0 else{self.stop();failed(.transient("当前未检测到麦克风。"));return}
            self.engine=eng;self.recognizer=rec;self.request=req
            input.installTap(onBus:0,bufferSize:1024,format:nil,block:callAudioTap(req,self.activity))
            self.tapInstalled=true
            self.finishAction={[weak self] in self?.beginFinalization(id:id,result:deliver,failed:failed)}
            self.recognition=rec.recognitionTask(with:req) { [weak self] value,error in
                let text=value?.bestTranscription.formattedString.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                let final=value?.isFinal==true
                let errorCode=(error as NSError?)?.code
                let errorDomain=(error as NSError?)?.domain ?? "Speech"
                Task { @MainActor in
                    guard let self,self.token==id else{return}
                    barge?.check(text,qualified:activity.bargeQualified)
                    guard self.token==id else{return}
                    if !text.isEmpty && text != self.latest {
                        self.latest=text;self.lastChange=Date()
                        if !self.finishing{
                            self.silence?.cancel()
                            self.silence=Task { [weak self] in
                                while !Task.isCancelled{
                                    do {try await Task.sleep(for:.milliseconds(barge == nil ? 100:50))}catch{return}
                                    guard let self,self.token==id,!Task.isCancelled else{return}
                                    barge?.check(self.latest,qualified:activity.bargeQualified)
                                    guard self.token==id else{return}
                                    let stable=self.lastChange.map{Duration.seconds(max(0,Date().timeIntervalSince($0)))}
                                    if CallTurnEndpoint.shouldFinish(text:self.latest,quiet:self.activity.quietFor,
                                        stable:stable,finalized:false,speechElapsed:self.activity.speechElapsed){
                                        self.beginFinalization(id:id,result:deliver,failed:failed);return
                                    }
                                }
                            }
                        }
                    }
                    if let errorCode {
                        let classified=CallListenFailure.systemError(domain:errorDomain,code:errorCode)
                        if !classified.recoverable{self.stop();failed(classified);return}
                    }
                    if final && (errorCode==nil || !text.isEmpty) {
                        let heard=text.isEmpty ? self.latest:text;self.stop();deliver(heard)
                    } else if let errorCode {
                        // Never promote an errored provisional result to a
                        // final sentence, even if silence had been detected.
                        let unfinished = !self.latest.isEmpty
                        self.stop()
                        failed(.systemError(domain:errorDomain,code:errorCode,interruptedSpeech:unfinished))
                    }
                }
            }
            do {eng.prepare();try eng.start()} catch {self.stop();failed(.transient("麦克风暂时启动失败。"));return}
            self.routeObserver=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:eng,queue:.main){[weak self] _ in
                Task { @MainActor in
                    guard let self,self.token==id,!self.finishing else{return}
                    let unfinished = !self.latest.isEmpty
                    self.stop();failed(.transient("麦克风设备配置已变化。",interruptedSpeech:unfinished))
                }
            }
            ready()
            // Check input independently of recognition callbacks. A muted,
            // stalled, or noisy mic must never leave a listening turn stuck.
            self.maximum=Task { [weak self] in
                let began=ContinuousClock.now
                while !Task.isCancelled{
                    do{try await Task.sleep(for:.milliseconds(100))}catch{return}
                    guard let self,self.token==id,!self.finishing else{return}
                    let hasText = !self.latest.isEmpty
                    let stable=self.lastChange.map{Duration.seconds(max(0,Date().timeIntervalSince($0)))}
                    let age=began.duration(to:ContinuousClock.now)
                    let health=CallCaptureHealth.evaluate(engineRunning:eng.isRunning,captureAge:age,
                        hardwareAge:activity.hardwareAge,convertedAge:nil,needsConversion:false,
                        voicedBurst:activity.voicedBurst,lastTextAge:stable,hasText:hasText,automaticEndpoint:true,
                        allowRecognitionStall:barge == nil || barge?.accepted==true,rotateUnacceptedBarge:barge?.accepted==false)
                    if let failure=health.failure(interruptedSpeech:hasText || activity.voicedBurst>=1){
                        self.stop();failed(failure);return
                    }
                    // Legacy recognizer rotation cap: only finalize a natural
                    // endpoint, never an in-progress phrase at 35 seconds.
                    if age >= .seconds(35){
                        if CallTurnEndpoint.shouldFinish(text:self.latest,quiet:activity.quietFor,stable:stable,
                           finalized:false,speechElapsed:activity.speechElapsed){
                            self.beginFinalization(id:id,result:deliver,failed:failed)
                        }else{
                            self.stop();failed(.transient("系统识别会话已轮换，未提交不完整文字。",interruptedSpeech:hasText))
                        }
                        return
                    }
                }
            }
        }
    }
}

/// The local CTC model is streaming but supplies no punctuation/endpoint
/// hint. Fast end-of-turn is limited to clearly complete short utterances
/// and terminal punctuation/question particles. Longer ambiguous or unfinished
/// phrases have more breathing room. Always request final CTC text before send.
enum LocalASRTurnEndpoint {
    private static let shortComplete:Set<String>=[
        "好","好的","行","可以","不行","对","对的","是的","不是","不对","不用","没事","没问题",
        "你好","您好","谢谢","谢谢你","多谢","再见","晚安","早安","明白了","知道了","了解了","收到","辛苦了","没关系","请继续",
        "ok","okay","yes","no","hello","thanks","bye"
    ]
    static func shouldFinish(text:String,quiet:Duration?,stable:Duration?,speechElapsed:Duration?,allowLengthCap:Bool=true,classifiedQuiet:Duration?=nil,onsetQuiet:Duration?=nil)->Bool{
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains) else{
            // Streaming CTC can have no partial at all for a short valid
            // utterance. A classified voice→silence transition is independent
            // evidence to flush padded *final* text (not a fabricated partial).
            if let classifiedQuiet,speechElapsed != nil{return classifiedQuiet >= .milliseconds(480) && (onsetQuiet ?? .seconds(1)) >= .milliseconds(150)}
            return speechElapsed != nil && (quiet.map{$0 >= .milliseconds(2350)} ?? false)
        }
        guard let stable else{return false}
        let terminal=clean.last.map{"。！？!?.".contains($0)} ?? false
        let bare=clean.trimmingCharacters(in:CharacterSet(charactersIn:"。！？!?.,，、；;：:…— "))
        let unfinished=(clean.last.map{"，、；：,;:…—".contains($0)} ?? false)
            || ["然后","因为","所以","但是","可是","而且","比如","或者","如果","就是","那个","我的意思是","我觉得","我想说","我想问","我想问一下","我想","我准备","其实","请你","帮我","嗯","呃"].contains(where:{bare.hasSuffix($0)})
        let compact=bare.lowercased().replacingOccurrences(of:" ",with:"")
        let clear = !unfinished && (terminal || shortComplete.contains(compact) || (bare.count>=4 && bare.hasSuffix("吗")))
        let silenceNeeded:Duration=unfinished ? .milliseconds(1650) : (clear ? .milliseconds(300) : .milliseconds(850))
        let stableNeeded:Duration=unfinished ? .milliseconds(650) : (clear ? .milliseconds(150) : .milliseconds(300))
        if let classifiedQuiet{
            // Classified frames are stronger timing evidence than a fixed
            // RMS gate: a fan can be louder than a softly spoken sentence.
            // Preserve the longer breathing window for incomplete clauses.
            // A short greeting/acknowledgement is often an introduction
            // ("你好，…"); CTC partials lag by a chunk. Do not end at
            // the comma before the next syllable is classified.
            let introductory=shortComplete.contains(compact) || bare.count<=2 ||
                ["hello","hi","well","so","please","hey"].contains(compact)
            let gap:Duration=unfinished ? .milliseconds(1650) :
                (introductory ? .milliseconds(480):(clear ? .milliseconds(192):.milliseconds(288)))
            let settle:Duration=unfinished ? .milliseconds(650):(clear ? .milliseconds(64):.milliseconds(96))
            return (classifiedQuiet>=gap && stable>=settle && (onsetQuiet ?? .seconds(1)) >= .milliseconds(150)) || (allowLengthCap && (speechElapsed.map{$0 >= .seconds(90)} ?? false))
        }
        if let quiet,quiet>=silenceNeeded,stable>=stableNeeded{return true}
        // Quiet voices can be below the PCM amplitude threshold. In that
        // situation require the original slower stable-text fallback.
        if quiet==nil && stable >= (unfinished ? .milliseconds(2800) : .milliseconds(2200)){return true}
        return allowLengthCap && (speechElapsed.map{$0 >= .seconds(90)} ?? false)
    }
}

/// Silero decisions are sample indexed, never measured from delayed UI
/// callbacks or wall-clock time. 512 samples/window at 16 kHz. Only positive
/// voiced frames count; a >60 ms gap or a discontinuity resets accumulation.
struct LocalVADWindowGate{
    private(set)var lastEnd:UInt64=0
    private var voiced=0,quiet=0
    private var suppressed=false
    private(set)var minimum:Int
    var pendingSpeech:Bool{voiced>0 && quiet<=960 && !suppressed}
    init(barge:Bool){minimum=barge ? 4800:0}
    mutating func allowShortSpeech(){minimum=0}
    mutating func reset(suppressUntilSilence:Bool=false){lastEnd=0;voiced=0;quiet=0;suppressed=suppressUntilSilence}
    mutating func observe(speech:Bool,end:UInt64)->Bool{
        guard end>=512,end>lastEnd,end.isMultiple(of:512) else{return false}
        if end-lastEnd != 512{voiced=0;quiet=0}
        lastEnd=end
        if speech{
            if quiet>960{voiced=0}
            quiet=0
            if !suppressed{voiced=min(16000,voiced+512)}
        }else{
            quiet=min(16000,quiet+512)
            if quiet>960{voiced=0}
            if quiet>=2048{suppressed=false}
        }
        return !suppressed && speech && voiced>minimum
    }
}
/// Fixed-limit COW chunk archive for full-model verification. No audio files,
/// no flattened 90-second allocation. If a long utterance exceeds 90 seconds,
/// the finalized probe prefix records earlier speech and the exact tail
/// remains for full recognition with textual alignment; never trim the end.
struct DuplexPCMArchive{
    static let capacity=1_440_000
    private(set)var chunks=[[Float]]()
    private(set)var count=0
    private(set)var discarded=0
    mutating func append(_ samples:[Float]){
        guard !samples.isEmpty else{return}
        chunks.append(samples);count+=samples.count
        while count>Self.capacity,let first=chunks.first{
            let remove=min(count-Self.capacity,first.count)
            if remove==first.count{chunks.removeFirst()}
            else{chunks[0]=Array(first.dropFirst(remove))}
            count-=remove;discarded+=remove
        }
    }
    func tail(_ limit:Int)->[Float]{
        var remaining=min(limit,count),blocks=[[Float]]()
        for block in chunks.reversed() where remaining>0{
            let n=min(remaining,block.count);blocks.append(n==block.count ? block:Array(block.suffix(n)));remaining-=n
        }
        return blocks.reversed().flatMap{$0}
    }
    mutating func take()->Self{let value=self;self=Self();return value}
}

/// One capture, one stream. The 500 ms pre-roll is indexed to the *native*
/// qualification frame, not the time its notification reaches Swift. A short
/// additional FIFO retains already-captured and transition PCM, bounded to 3s.
/// During VAD no PCM reaches ASR; after promotion the prior 500 ms and all new
/// samples are submitted exactly once in order. All methods are lock-serialized.
final class LocalVADPCMRouter:@unchecked Sendable{
    enum Phase:Equatable{case vad,promoting,asr,rearming,closed}
    private let lock=NSLock()
    private let forward:@Sendable([Float])->Void
    private let onPromotion:@Sendable()->Void
    private var stage:Phase
    private var gate:LocalVADWindowGate
    private var barge:Bool
    private let preserveUtterance:Bool
    private var archive=DuplexPCMArchive()
    private var rotationOverlap=0
    private var pcm=[Float]()
    // Optional gate-only ring; dry PCM is always retained for CTC/replay.
    private var gatePCM:[Float]?
    private var start:UInt64=0
    private var end:UInt64=0
    private var broken=false
    private var playbackFence:UInt64?
    private var silentRun=0
    private var silenceFence:UInt64?
    private var fresh=false
    var isFreshPostPlayback:Bool{lock.lock();defer{lock.unlock()};return fresh}
    private static let capacity=48_000
    init(barge:Bool,useVAD:Bool=true,preserveUtterance:Bool=false,forward:@escaping @Sendable([Float])->Void,onPromotion:@escaping @Sendable()->Void){
        self.barge=barge;self.preserveUtterance=preserveUtterance;self.forward=forward;self.onPromotion=onPromotion
        stage=useVAD ? .vad:.asr;gate=LocalVADWindowGate(barge:barge)
        pcm.reserveCapacity(Self.capacity)
    }
    var phase:Phase{lock.lock();defer{lock.unlock()};return stage}
    var failed:Bool{lock.lock();defer{lock.unlock()};return broken}
    var hasPendingVoice:Bool{lock.lock();defer{lock.unlock()};return stage == .promoting || (stage == .vad && gate.pendingSpeech && end-gate.lastEnd<3200)}
    var utteranceSamples:Int{lock.lock();defer{lock.unlock()};return archive.count+archive.discarded}
    func playbackEnded(){
        lock.lock();defer{lock.unlock()}
        guard barge else{return}
        barge=false;gate.allowShortSpeech();fresh=false;silentRun=0;silenceFence=nil
        // Exclude queued classifications whose PCM was captured before TTS
        // stopped. If mid-utterance, the next VAD epoch begins at zero.
        playbackFence=(stage == .vad || stage == .rearming) ? end:0
    }
    func feed(_ samples:[Float],enhanced:[Float]?=nil){
        guard !samples.isEmpty,samples.count<=8192 else{return}
        let gateBlock=enhanced.flatMap{$0.count==samples.count ? $0:nil}
        lock.lock();defer{lock.unlock()}
        guard !broken,stage != .closed else{return}
        if stage == .asr{if preserveUtterance{archive.append(samples)};forward(samples);return}
        // Store only gate frames for VAD/rearming, never duplicate a long raw
        // ASR archive. Both streams have exactly the same sample positions.
        if stage == .vad || stage == .rearming{
            if gatePCM==nil,gateBlock != nil{gatePCM=pcm}
            gatePCM?.append(contentsOf:gateBlock ?? samples)
        }
        if stage == .vad{
            pcm.append(contentsOf:samples);end+=UInt64(samples.count)
            let excess=max(0,pcm.count-Self.capacity)
            if excess>0{pcm.removeFirst(excess);gatePCM?.removeFirst(excess);start+=UInt64(excess)}
            forward(gateBlock ?? samples);return
        }
        // Do not truncate live words during model handoff.
        let limit=preserveUtterance && stage == .promoting ? DuplexPCMArchive.capacity:Self.capacity
        guard pcm.count+samples.count<=limit else{broken=true;gatePCM=nil;return}
        pcm.append(contentsOf:samples);end+=UInt64(samples.count)
    }
    func receive(speech:Bool,position:UInt64){
        lock.lock()
        guard stage == .vad,!broken,position>=512,position<=end,position-512>=start else{lock.unlock();return}
        // Silero hangover alone isn't enough for a playback interruption.
        // RMS is read from the exact classified 512-sample frame.
        let i=Int(position-512-start),j=i+512
        let frame=(gatePCM ?? pcm)[i..<j]
        let rms=sqrt(frame.reduce(0.0){$0+Double($1)*Double($1)}/512.0)
        let voiced=speech && (!barge || rms>0.010)
        if let fence=playbackFence,position>=fence+512{
            if !speech{
                silentRun=min(4,silentRun+1)
                if silentRun>=4{silenceFence=position}
            }else{silentRun=0}
        }
        guard gate.observe(speech:voiced,end:position) else{lock.unlock();return}
        fresh=playbackFence != nil && silenceFence != nil
        // Silero reports onset after the acoustic start. Its last "silent"
        // frame can still contain a weak initial consonant. Keep the entire
        // original 500 ms pre-roll, bounded only by actual playback end.
        // Fresh provenance still requires four new negative VAD frames.
        let cleanStart=fresh ? (playbackFence ?? 0):0
        let requested=max(cleanStart,position>8000 ? position-8000:0)
        // If the native consumer fell behind beyond the ring, discard the
        // turn rather than pretending its missing beginning was captured.
        guard requested>=start else{broken=true;lock.unlock();return}
        let drop=Int(requested-start)
        if drop>0{pcm.removeFirst(drop)}
        gatePCM=nil;start=requested;stage = .promoting
        lock.unlock()
        onPromotion()
    }
    func activateASR(){
        lock.lock();defer{lock.unlock()}
        guard stage == .promoting,!broken else{return}
        flush();stage = .asr
    }
    /// Drain while the probe reader is ready. The caller awaits native ACK
    /// pacing before asking for another batch. Only an empty batch atomically
    /// opens direct live feed, so no live data can overtake earlier PCM.
    func nextPromotionBatch()->[[Float]]?{
        lock.lock();defer{lock.unlock()}
        guard stage == .promoting,!broken else{return nil}
        if pcm.isEmpty{
            start=0;end=0;rotationOverlap=0;stage = .asr;return []
        }
        let n=min(32768,pcm.count)
        var result=[[Float]]()
        for i in stride(from:0,to:n,by:4096){
            let chunk=Array(pcm[i..<min(n,i+4096)])
            archiveNew(chunk);result.append(chunk)
        }
        pcm.removeFirst(n);start+=UInt64(n)
        return result
    }
    private func archiveNew(_ samples:[Float]){
        guard preserveUtterance else{return}
        let overlap=min(rotationOverlap,samples.count);rotationOverlap-=overlap
        if overlap<samples.count{archive.append(overlap==0 ? samples:Array(samples.dropFirst(overlap)))}
    }
    /// Rotate only the local lightweight decoder before native's 100-second
    /// limit, without changing the user's utterance or losing its live tail.
    func beginProbeRotation()->Bool{
        lock.lock();defer{lock.unlock()}
        guard stage == .asr,!broken,preserveUtterance else{return false}
        gatePCM=nil;pcm=archive.tail(8000);rotationOverlap=pcm.count;start=0;end=UInt64(pcm.count)
        stage = .promoting
        return true
    }
    func takeUtteranceForFullReplay()->DuplexPCMArchive?{
        lock.lock();defer{lock.unlock()}
        guard stage == .asr,!broken,preserveUtterance,archive.count>0 else{return nil}
        let result=archive.take()
        rotationOverlap=0;pcm.removeAll(keepingCapacity:true);gatePCM=nil;start=0;end=0;gate.reset();resetEpochFence()
        stage = .rearming
        return result
    }
    func beginVADRearm(suppressUntilSilence:Bool){
        lock.lock();defer{lock.unlock()}
        guard stage == .asr,!broken else{return}
        pcm.removeAll(keepingCapacity:true);gatePCM=nil;start=0;end=0;archive=DuplexPCMArchive();rotationOverlap=0
        gate.reset(suppressUntilSilence:suppressUntilSilence);resetEpochFence()
        stage = .rearming
    }
    private func resetEpochFence(){if playbackFence != nil{playbackFence=0;silentRun=0;silenceFence=nil}}
    func activateVAD(){
        lock.lock();defer{lock.unlock()}
        guard stage == .rearming,!broken else{return}
        // Keep the transition PCM in our rolling ring while forwarding it
        // through Silero. Subsequent classifications retain matching indices.
        let detector=gatePCM ?? pcm
        for offset in stride(from:0,to:detector.count,by:4096){
            forward(Array(detector[offset..<min(detector.count,offset+4096)]))
        }
        stage = .vad
    }
    private func flush(){
        for offset in stride(from:0,to:pcm.count,by:4096){
            let block=Array(pcm[offset..<min(pcm.count,offset+4096)])
            archiveNew(block);forward(block)
        }
        pcm.removeAll(keepingCapacity:true);start=0;end=0;rotationOverlap=0
    }
    func close(){
        lock.lock();defer{lock.unlock()}
        stage = .closed;pcm.removeAll(keepingCapacity:false);gatePCM=nil;archive=DuplexPCMArchive();rotationOverlap=0;start=0;end=0
    }
}

/// A converter can keep delivering correctly sized buffers of digital silence.
/// Require sustained input and check before denoising, so ordinary pauses,
/// resampler priming and deliberate noise suppression don't cause reconnects.
struct CallConversionHealth {
    private var missingSeconds = 0.0
    mutating func lostSignal(inputActive:Bool,outputActive:Bool,seconds:Double)->Bool {
        missingSeconds = inputActive && !outputActive ? missingSeconds + seconds : 0
        return missingSeconds >= 0.16
    }
}

/// Copy borrowed tap buffers before dispatch. Channel selection, resampling
/// and signal checks all run on the serial conversion queue.
final class LocalASRMicrophonePipe:@unchecked Sendable {
    private let converter:AVAudioConverter
    private let target:AVAudioFormat
    private let extractChannel:Bool
    private var selectedChannel=0
    private var health=CallConversionHealth()
    private let emit:([Float])->Void
    private let enhancedEmit:(([Float],[Float])->Void)?
    private let observe:(AVAudioPCMBuffer)->Void
    private let enhanceInput:Bool
    private var dsp:CallInputDSP?
    private var attemptedDSP=false
    private let lock=NSLock()
    private let conversionQueue=DispatchQueue(label:"local.virtualchat.asr-pcm",qos:.userInitiated)
    private var pending=0
    private var closed=false
    private var didFail=false
    private var lastConverted:ContinuousClock.Instant?
    var convertedAge:Duration?{lock.lock();defer{lock.unlock()};return lastConverted.map{$0.duration(to:ContinuousClock.now)}}
    init?(source:AVAudioFormat,emit:@escaping([Float])->Void,observe:@escaping(AVAudioPCMBuffer)->Void={_ in},enhancedEmit:(([Float],[Float])->Void)?=nil){
        // VoiceProcessingIO can expose its mono uplink as nine identical
        // Float32 channels. Automatic 9 -> 1 mixing can produce all zeros.
        // Feed the rate converter an explicit mono stream at the device rate.
        extractChannel=source.channelCount>1 && source.commonFormat == .pcmFormatFloat32
        guard source.sampleRate>0,source.channelCount>0,
            let mono=AVAudioFormat(standardFormatWithSampleRate:source.sampleRate,channels:1),
            let target=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:16000,channels:1,interleaved:false),
            let converter=AVAudioConverter(from:extractChannel ? mono:source,to:target) else{return nil}
        self.target=target;self.converter=converter;self.emit=emit;self.observe=observe;self.enhancedEmit=enhancedEmit
        enhanceInput=enhancedEmit != nil && (UserDefaults.standard.object(forKey:"studio.asr.inputEnhancement.v1")==nil || UserDefaults.standard.bool(forKey:"studio.asr.inputEnhancement.v1"))
    }
    var failed:Bool{lock.lock();defer{lock.unlock()};return didFail}
    func close(){lock.lock();closed=true;lock.unlock()}
    private func markFailed(){lock.lock();didFail=true;lock.unlock()}
    // Synchronous entry is useful for synthetic buffer validation. Real mic
    // taps use enqueue(), which copies before returning borrowed memory.
    func feed(_ input:AVAudioPCMBuffer){conversionQueue.sync{convert(input)}}
    func enqueue(_ input:AVAudioPCMBuffer){
        lock.lock()
        guard !closed,!didFail else{lock.unlock();return}
        guard pending<24,input.frameLength>0,input.frameLength<=8192 else{
            didFail=true;lock.unlock();return
        }
        pending+=1;lock.unlock()
        guard let owned=AVAudioPCMBuffer(pcmFormat:input.format,frameCapacity:input.frameLength) else{
            lock.lock();pending-=1;didFail=true;lock.unlock();return
        }
        owned.frameLength=input.frameLength
        let src=UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
        let dst=UnsafeMutableAudioBufferListPointer(owned.mutableAudioBufferList)
        guard src.count==dst.count else{lock.lock();pending-=1;didFail=true;lock.unlock();return}
        for i in src.indices{
            let n=Int(src[i].mDataByteSize)
            guard n<=Int(dst[i].mDataByteSize),let source=src[i].mData,let target=dst[i].mData else{
                lock.lock();pending-=1;didFail=true;lock.unlock();return
            }
            memcpy(target,source,n)
        }
        conversionQueue.async{[self] in
            defer{lock.lock();pending-=1;lock.unlock()}
            convert(owned)
        }
    }
    private func microphoneChannel(_ block:AVAudioPCMBuffer)->AVAudioPCMBuffer? {
        guard extractChannel else{return block}
        guard let channels=block.floatChannelData,
              let mono=AVAudioPCMBuffer(pcmFormat:converter.inputFormat,frameCapacity:block.frameLength),
              let dst=mono.floatChannelData?[0] else{return nil}
        let count=Int(block.frameLength),width=Int(block.format.channelCount)
        let step=block.format.isInterleaved ? width:1
        func samples(_ c:Int)->UnsafeMutablePointer<Float>{
            step == 1 ? channels[c]:channels[0].advanced(by:c)
        }
        func hasSignal(_ c:Int)->Bool {
            let p=samples(c)
            return (0..<count).contains{abs(p[$0*step])>0.000001}
        }
        // Keep one channel across blocks. Never sum duplicate or opposite
        // phase microphones, or switch based on which one is louder.
        guard selectedChannel<width else{return nil}
        if !hasSignal(selectedChannel),let live=(0..<width).first(where:hasSignal){selectedChannel=live}
        let src=samples(selectedChannel)
        mono.frameLength=block.frameLength
        if step==1{dst.update(from:src,count:count)}
        else{for i in 0..<count{dst[i]=src[i*step]}}
        return mono
    }
    private func convert(_ block:AVAudioPCMBuffer){
        lock.lock();let live = !closed && !didFail;lock.unlock()
        guard live,block.format.sampleRate>0,block.frameLength>0 else{return}
        guard let input=microphoneChannel(block) else{markFailed();return}
        if !attemptedDSP{attemptedDSP=true;if enhanceInput{dsp=CallInputDSP()}}
        let activeDSP=dsp?.isEnhanced == true
        if !activeDSP{observe(input)}
        let estimate=ceil(Double(input.frameLength)*target.sampleRate/input.format.sampleRate)+128
        guard estimate.isFinite,estimate>0,estimate<=262144,
              let output=AVAudioPCMBuffer(pcmFormat:target,frameCapacity:AVAudioFrameCount(estimate)) else{markFailed();return}
        var supplied=false,conversionError:NSError?
        let status=converter.convert(to:output,error:&conversionError){_,state in
            if supplied{state.pointee = .noDataNow;return nil}
            supplied=true;state.pointee = .haveData;return input
        }
        guard status != .error,conversionError==nil else{markFailed();return}
        guard output.frameLength>0,let data=output.floatChannelData?[0] else{return}
        if let src=input.floatChannelData?[0] {
            let silent = !UnsafeBufferPointer(start:data,count:Int(output.frameLength)).contains{abs($0)>0.000001}
            let active = silent && UnsafeBufferPointer(start:src,count:Int(input.frameLength)).contains{abs($0)>0.003}
            if health.lostSignal(inputActive:active,outputActive:!silent,seconds:Double(input.frameLength)/input.format.sampleRate){
                // Existing capture monitor reconnects and invalidates this
                // generation, so no partial text from a broken turn is sent.
                markFailed();return
            }
        }
        lock.lock();lastConverted=ContinuousClock.now;lock.unlock()
        let count=Int(output.frameLength)
        if activeDSP,let dsp,let enhancedEmit{
            let pair=dsp.processPair(Array(UnsafeBufferPointer(start:data,count:count)))
            if pair.dry.count==count,pair.enhanced.count==count{
                pair.enhanced.withUnsafeBufferPointer{if let base=$0.baseAddress{data.update(from:base,count:count)}}
                observe(output)
                for offset in stride(from:0,to:count,by:4096){let end=min(count,offset+4096);enhancedEmit(Array(pair.dry[offset..<end]),Array(pair.enhanced[offset..<end]))}
                return
            }
            // A broken enhancement can never suppress a microphone frame.
            observe(input)
        }
        for offset in stride(from:0,to:count,by:4096){
            emit(Array(UnsafeBufferPointer(start:data+offset,count:min(4096,count-offset))))
        }
    }
}
private func localASRMicTap(_ pipe:LocalASRMicrophonePipe)->AVAudioNodeTapBlock{
    {buffer,_ in pipe.enqueue(buffer)}
}

/// Shared microphone adapter for local streaming recognition. Calls finish at
/// a stable natural pause, while composer dictation requires a user stop (or
/// its own safety timeout). Local recognition results never imply an API send.
@MainActor final class LocalASRMicrophoneListener:CallListening {
    private(set)var lastFinalizedSpeechTail:Duration?
    private let automaticEndpoint:Bool
    private var token:UUID?
    private var session:LocalASRSession?
    private var engine:AVAudioEngine?
    private var pipe:LocalASRMicrophonePipe?
    private var router:LocalVADPCMRouter?
    private var tapInstalled=false
    private var permission:Task<Void,Never>?
    private var monitor:Task<Void,Never>?
    private var finishWatchdog:Task<Void,Never>?
    private var routeObserver:NSObjectProtocol?
    private var routeValidation:Task<Void,Never>?
    private var finishing=false
    private var latest=""
    private var lastChange:ContinuousClock.Instant?
    private var recognitionBegan:ContinuousClock.Instant?
    private var captureBegan:ContinuousClock.Instant?
    private var activity=CallAudioActivity()
    private var finishAction:(()->Void)?
    private var duplex=false
    private var fullSession:LocalASRSession?
    private var probeReplayTask:Task<Void,Never>?
    private var fullReplayTask:Task<Void,Never>?
    private var shouldConfirmProbe:((String)->Bool)?
    private var activityChanged:((String?)->Void)?
    private var reportedCandidate:String?
    private var probePrefix=""
    private var completedFullText=""
    private var probeSegmentStart=0
    private var probePromotionInFlight=false
    private var playbackHasEnded=false
    private var speechTailAtEndpoint:Duration?
    private var endpointInstant:ContinuousClock.Instant?
    private var measuredTail:Duration?{
        let energy=activity.quietFor
        guard let acoustic=session?.acousticTail.quiet else{return energy}
        // A continuously noisy room or a whisper makes a fixed-RMS "last
        // audible" timestamp unreliable. Unknown is better than zero latency.
        guard let energy,energy >= .milliseconds(80),
              max(energy,acoustic)-min(energy,acoustic) <= .milliseconds(220) else{return nil}
        return energy
    }
    private var prefersDuplex:Bool{automaticEndpoint && LocalASRSession.isProbeAvailable && UserDefaults.standard.object(forKey:"studio.call.duplexBarge.v1") as? Bool != false}
    var usesDuplexBarge:Bool{duplex}
    var canContinueAfterPlayback:Bool{duplex && token != nil}
    private(set)var freshPostPlaybackUtterance=false
    func playbackEnded(){playbackHasEnded=true;router?.playbackEnded()}
    init(automaticEndpoint:Bool=true){self.automaticEndpoint=automaticEndpoint}
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        capture(ready:ready,barge:nil,useDuplex:prefersDuplex,result:result,failed:failed)
    }
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        guard automaticEndpoint else{return false}
        guard prefersDuplex else{return startBargeIn(ready:ready,detected:detected,result:result,failed:failed)}
        capture(ready:ready,barge:CallBargeCapture(detected:detected),useDuplex:true,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed)
        return true
    }
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        guard automaticEndpoint else{return false}
        capture(ready:ready,barge:CallBargeCapture(detected:detected),useDuplex:false,result:result,failed:failed)
        return true
    }
    func finish(){finishAction?()}
    private func stopInput(){
        routeValidation?.cancel();routeValidation=nil
        if let engine{
            engine.stop()
            if tapInstalled{engine.inputNode.removeTap(onBus:0)}
        }
        tapInstalled=false;pipe?.close();pipe=nil;engine=nil;router?.close();router=nil
        if let routeObserver{NotificationCenter.default.removeObserver(routeObserver);self.routeObserver=nil}
    }
    func stop(){
        // Invalidate first: stopping the decoder may produce queued callbacks.
        token=nil;finishing=false;finishAction=nil;permission?.cancel();monitor?.cancel();finishWatchdog?.cancel()
        probeReplayTask?.cancel();fullReplayTask?.cancel();probeReplayTask=nil;fullReplayTask=nil
        permission=nil;monitor=nil;finishWatchdog=nil;stopInput();session?.stop();session=nil;fullSession?.stop();fullSession=nil;latest="";lastChange=nil
        reportCandidate(nil);activityChanged=nil;shouldConfirmProbe=nil;duplex=false
        probePrefix="";completedFullText="";probeSegmentStart=0;probePromotionInFlight=false;playbackHasEnded=false;speechTailAtEndpoint=nil;endpointInstant=nil
        recognitionBegan=nil;captureBegan=nil
    }
    private func reportCandidate(_ candidate:String?){
        let value=candidate.flatMap{$0.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains) ? $0:nil}
        guard value != reportedCandidate else{return}
        reportedCandidate=value;activityChanged?(value)
    }
    private func capture(ready:@escaping()->Void,barge:CallBargeCapture?,useDuplex:Bool,shouldConfirm:((String)->Bool)?=nil,activityChanged:((String?)->Void)?=nil,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        stop();let id=UUID();token=id;activity=CallAudioActivity();lastFinalizedSpeechTail=nil;freshPostPlaybackUtterance=false
        duplex=useDuplex;self.shouldConfirmProbe=shouldConfirm;self.activityChanged=activityChanged
        guard LocalASRSession.isAvailable else{stop();failed(.transient("本地语音模型尚未就绪。"));return}
        if automaticEndpoint{LocalASRSession.configureCallRoute(local:true,duplex:useDuplex)}
        permission=Task{[weak self] in
            guard let self else{return}
            let status=AVCaptureDevice.authorizationStatus(for:.audio)
            let allowed = status == .notDetermined ? await AVCaptureDevice.requestAccess(for:.audio) : status == .authorized
            guard self.token==id,!Task.isCancelled else{return}
            guard allowed else{self.stop();failed(.blocked("请在系统设置允许麦克风。",help:.microphone));return}
            let decoder=LocalASRSession(role:self.duplex ? .probe:.full,trackAcoustics:self.automaticEndpoint,callLatencyPriority:self.automaticEndpoint)
            self.session=decoder
            let router=LocalVADPCMRouter(barge:barge != nil,useVAD:self.automaticEndpoint,preserveUtterance:self.duplex,forward:{decoder.feed($0)},onPromotion:{[weak self,weak decoder] in
                Task{@MainActor in
                    guard let self,let decoder,self.token==id,self.session===decoder else{return}
                    // VAD can overlap the full decoder; CTC probe cannot.
                    // The router buffers qualified follow-on speech until
                    // full final/cancel releases the exclusive decode lease.
                    guard self.fullSession==nil else{return}
                    self.promote(id:id,barge:barge,failed:failed)
                }
            })
            self.router=router
            if self.automaticEndpoint{self.activity.localVADWaiting()}
            if self.playbackHasEnded{router.playbackEnded()}
            self.finishAction={[weak self] in
                guard let self else{return}
                if self.duplex{self.finishDuplex(id:id,barge:barge,result:result,failed:failed)}
                else{self.beginFinish(id:id,barge:barge,result:result,failed:failed)}
            }
            let microphoneReady:()->Void={[weak self,weak decoder] in
                guard let self,let decoder,self.token==id,self.session===decoder,!self.finishing else{return}
                let eng=AVAudioEngine()
                // Hardware-dependent AEC; text matching remains the second
                // stage once the local Silero gate has sustained speech.
                if barge != nil{try? eng.inputNode.setVoiceProcessingEnabled(true)}
                let input=eng.inputNode,format=input.outputFormat(forBus:0),activity=self.activity
                guard format.sampleRate>0,format.channelCount>0,
                    let pipe=LocalASRMicrophonePipe(source:format,emit:{router.feed($0)},observe:{activity.observe($0)},enhancedEmit:self.automaticEndpoint ? {dry,gate in router.feed(dry,enhanced:gate)}:nil) else{
                    self.stop();failed(.transient("无法配置本机麦克风音频格式。"));return
                }
                self.engine=eng;self.pipe=pipe
                input.installTap(onBus:0,bufferSize:1024,format:format,block:localASRMicTap(pipe));self.tapInstalled=true
                do{eng.prepare();try eng.start()}
                catch{self.stop();failed(.transient("麦克风暂时无法启动。"));return}
                self.routeObserver=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:eng,queue:.main){[weak self] _ in
                    Task{@MainActor in
                        guard let self,self.token==id,!self.finishing else{return}
                        // The first event starts one bounded validation. A
                        // burst of duplicate notifications cannot postpone
                        // recovery forever. The active graph is inspected
                        // after the debounce, never rebuilt speculatively.
                        guard self.routeValidation==nil else{return}
                        let change=ContinuousClock.now
                        self.routeValidation=Task{[weak self] in
                            do{try await Task.sleep(for:.milliseconds(120))}catch{return}
                            guard let self,self.token==id,let eng=self.engine,let pipe=self.pipe else{return}
                            while self.token==id,self.engine===eng,self.pipe===pipe,!self.finishing,!Task.isCancelled{
                                let now=ContinuousClock.now
                                let current=eng.inputNode.outputFormat(forBus:0)
                                let same=current.sampleRate==format.sampleRate && current.channelCount==format.channelCount &&
                                    current.commonFormat==format.commonFormat && current.isInterleaved==format.isInterleaved
                                let decision=LocalCallRouteDecision.evaluate(running:eng.isRunning,sameFormat:same,
                                    elapsed:change.duration(to:now),hardwareAge:self.activity.hardwareAge,convertedAge:pipe.convertedAge)
                                switch decision{
                                case .keep:self.routeValidation=nil;return
                                case .reconnect:
                                    self.routeValidation=nil
                                    let interrupted = !self.latest.isEmpty
                                    self.stop();failed(.transient("麦克风设备配置已变化。",interruptedSpeech:interrupted));return
                                case .wait:
                                    do{try await Task.sleep(for:.milliseconds(60))}catch{return}
                                }
                            }
                            if self.token==id,self.engine===eng{self.routeValidation=nil}
                        }
                    }
                }
                self.captureBegan=ContinuousClock.now
                if !self.automaticEndpoint{self.recognitionBegan=self.captureBegan}
                ready()
                guard self.token==id,!self.finishing else{return}
                self.scheduleMonitor(id:id,barge:barge,result:result,failed:failed)
            }
            let onFailure=self.decoderFailure(id:id,failed:failed)
            if self.automaticEndpoint{
                decoder.startVAD(ready:microphoneReady,vad:{speech,end in router.receive(speech:speech,position:end)},failed:onFailure)
            }else{
                // Manual composer dictation keeps all user-triggered audio,
                // including brief words; the same one resident ASR is used.
                decoder.start(ready:microphoneReady,partial:self.partialHandler(id:id,barge:barge),failed:onFailure)
            }
        }
    }
    private func decoderFailure(id:UUID,failed:@escaping(CallListenFailure)->Void)->(String)->Void{
        {[weak self] message in
            guard let self,self.token==id else{return}
            let interrupted = !self.latest.isEmpty
            self.stop();failed(.transient("本地语音模型暂时不可用。"+message,interruptedSpeech:interrupted))
        }
    }
    private func partialHandler(id:UUID,barge:CallBargeCapture?)->(String)->Void{
        {[weak self] value in
            guard let self,self.token==id else{return}
            let clean=value.trimmingCharacters(in:.whitespacesAndNewlines)
            if clean != self.latest{self.latest=clean;self.lastChange=ContinuousClock.now}
            // Duplex partials are UI/compute scheduling hints only. The
            // playback interruption callback is deferred to a full final.
            if self.duplex{
                if !self.finishing{self.reportCandidate(clean)}
            }else if !self.finishing,self.router?.phase == .asr{barge?.check(clean,qualified:true)}
        }
    }
    private func promote(id:UUID,barge:CallBargeCapture?,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing,fullSession==nil,!probePromotionInFlight,let decoder=session,let router,router.phase == .promoting else{return}
        latest="";lastChange=nil;recognitionBegan=nil;activity.beginRecognizing()
        freshPostPlaybackUtterance=router.isFreshPostPlayback && (completedFullText.isEmpty || freshPostPlaybackUtterance);barge?.beginIndependentUtterance()
        if duplex{probePromotionInFlight=true;probeSegmentStart=0;probePrefix=""}
        decoder.promoteToASR(ready:{[weak self,weak decoder] in
            guard let self,let decoder,self.token==id,self.session===decoder,self.router===router else{return}
            if self.duplex{self.drainProbe(id:id,decoder:decoder,router:router,failed:failed)}
            else{router.activateASR();self.recognitionBegan=ContinuousClock.now
                if router.failed{self.stop();failed(.transient("语音切换缓冲不足，未发送不完整文字。",interruptedSpeech:true))}
            }
        },partial:partialHandler(id:id,barge:barge))
    }
    private func drainProbe(id:UUID,decoder:LocalASRSession,router:LocalVADPCMRouter,failed:@escaping(CallListenFailure)->Void){
        probeReplayTask?.cancel()
        probeReplayTask=Task{[weak self,weak decoder] in
            guard let self,let decoder else{return}
            while !Task.isCancelled,self.token==id,self.session===decoder,self.router===router{
                guard let batches=router.nextPromotionBatch() else{
                    self.stop();failed(.transient("双工音频缓冲不足，请重新说一次。",interruptedSpeech:true));return
                }
                if batches.isEmpty{self.recognitionBegan=ContinuousClock.now;self.probeReplayTask=nil;self.probePromotionInFlight=false;return}
                if !(await decoder.replayPCMChunks(batches)){
                    guard self.token==id,!Task.isCancelled else{return}
                    self.stop();failed(.transient("轻量识别音频递交失败，未提交片段。",interruptedSpeech:true));return
                }
            }
        }
    }
    private func mergeProbe(_ text:String){
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else{return}
        probePrefix=probePrefix.isEmpty ? clean:DuplexASRTextMerge.merge(stableProbePrefix:"",fullText:probePrefix,continuationText:clean)
    }
    private func rotateProbe(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing,let decoder=session,let router,router.beginProbeRotation() else{return}
        // No API send. This is only a native probe stream fence before its
        // 100-second hard limit. The archive rolls the full 90-second tail.
        finishing=true;monitor?.cancel();monitor=nil
        probeSegmentStart=max(0,router.utteranceSamples-8000)
        watchFinish(id:id,failed:failed)
        decoder.finish{[weak self,weak decoder] text in
            guard let self,let decoder,self.token==id,self.session===decoder else{return}
            self.finishWatchdog?.cancel();self.finishWatchdog=nil
            self.mergeProbe(text);self.latest="";self.lastChange=nil;self.recognitionBegan=nil
            self.finishing=false
            decoder.start(ready:{[weak self,weak decoder] in
                guard let self,let decoder,self.token==id,self.session===decoder else{return}
                self.drainProbe(id:id,decoder:decoder,router:router,failed:failed)
                self.scheduleMonitor(id:id,barge:barge,result:result,failed:failed)
            },partial:self.partialHandler(id:id,barge:barge),failed:self.decoderFailure(id:id,failed:failed))
        }
    }
    private func rearm(id:UUID,suppress:Bool,afterFinal:Bool,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,let decoder=session,let router else{return}
        if router.phase == .asr{router.beginVADRearm(suppressUntilSilence:suppress)}
        guard router.phase == .rearming else{return}
        activity.localVADWaiting()
        latest="";lastChange=nil;recognitionBegan=nil;finishing=false
        let ready:()->Void={[weak self,weak decoder] in
            guard let self,let decoder,self.token==id,self.session===decoder,self.router===router else{return}
            router.activateVAD()
            if router.failed{self.stop();failed(.transient("语音切换缓冲不足，正在恢复识别。"));return}
            self.scheduleMonitor(id:id,barge:barge,result:result,failed:failed)
        }
        let onVAD:@Sendable(Bool,UInt64)->Void={speech,end in router.receive(speech:speech,position:end)}
        if afterFinal{decoder.startVAD(ready:ready,vad:onVAD,failed:decoderFailure(id:id,failed:failed))}
        else{decoder.rearmVAD(ready:ready,vad:onVAD)}
    }
    private func scheduleMonitor(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        monitor?.cancel()
        monitor=Task{[weak self] in
            while !Task.isCancelled{
                guard let self,self.token==id,!self.finishing,let pipe=self.pipe,let router=self.router,let eng=self.engine else{return}
                let decoding=router.phase == .asr
                do{try await Task.sleep(for:.milliseconds(decoding ? 25:100))}catch{return}
                guard self.token==id,!self.finishing,self.router===router else{return}
                if pipe.failed || router.failed{
                    let interrupted = !self.latest.isEmpty
                    self.stop();failed(.transient("本地音频缓冲未完成，请再说一次。",interruptedSpeech:interrupted));return
                }
                let now=ContinuousClock.now,decodingNow=router.phase == .asr
                let classifiedQuiet=self.session?.acousticTail.quiet
                let stable=self.lastChange.map{$0.duration(to:now)},hasText = !self.latest.isEmpty
                // Pure VAD waits indefinitely without keeping CTC in a busy
                // decode loop. Native ack watchdog and PCM health still apply.
                let age=(decodingNow ? self.recognitionBegan:self.captureBegan)?.duration(to:now) ?? .zero
                let health=CallCaptureHealth.evaluate(engineRunning:eng.isRunning,captureAge:age,
                    hardwareAge:self.activity.hardwareAge,convertedAge:pipe.convertedAge,needsConversion:true,
                    voicedBurst:(classifiedQuiet ?? .zero) >= .milliseconds(80) ? 0:self.activity.voicedBurst,lastTextAge:stable,hasText:hasText,automaticEndpoint:self.automaticEndpoint && decodingNow,
                    allowRecognitionStall:decodingNow && (self.duplex || barge == nil || barge?.accepted==true),rotateUnacceptedBarge:!self.duplex && decodingNow && barge?.accepted==false)
                if let failure=health.failure(interruptedSpeech:hasText || self.activity.voicedBurst>=1){
                    self.stop();failed(failure);return
                }
                guard self.automaticEndpoint,decodingNow else{continue}
                if !self.duplex{barge?.check(self.latest,qualified:true)}
                guard self.token==id,!self.finishing else{return}
                if LocalASRTurnEndpoint.shouldFinish(text:self.latest,quiet:self.activity.quietFor,
                    stable:stable,speechElapsed:self.activity.speechElapsed,allowLengthCap:!self.duplex,classifiedQuiet:classifiedQuiet,onsetQuiet:self.activity.onsetQuietFor){
                    if self.duplex{
                        // A full replay can still own this capture. If no
                        // transition was accepted keep the monitor alive.
                        guard self.finishDuplex(id:id,barge:barge,result:result,failed:failed) else{continue}
                    }else if barge?.accepted==false || !hasText{
                        // Let a natural endpoint finalize a CTC hypothesis
                        // once. If it is echo/noise, continue VAD on this same
                        // microphone, without the old gap from reopening it.
                        self.finishProbe(id:id,barge:barge,result:result,failed:failed)
                    }else{self.beginFinish(id:id,barge:barge,result:result,failed:failed)}
                    return
                }
                if self.duplex{
                    // Rotate before native's 100s cap without cutting a
                    // user's sentence or discarding its latter half.
                    if router.utteranceSamples-self.probeSegmentStart >= 1_280_000{
                        self.rotateProbe(id:id,barge:barge,result:result,failed:failed);return
                    }
                    continue
                }
                // Legacy single-level bounded rejection handling.
                if barge?.accepted==false,age >= .seconds(3){
                    self.rearm(id:id,suppress:true,afterFinal:false,barge:barge,result:result,failed:failed);return
                }
            }
        }
    }
    private func watchFinish(id:UUID,failed:@escaping(CallListenFailure)->Void){
        finishWatchdog?.cancel();finishWatchdog=Task{[weak self] in
            do{try await Task.sleep(for:.seconds(8))}catch{return}
            guard let self,self.token==id else{return}
            let interrupted = !self.latest.isEmpty
            self.stop();failed(.transient("本地语音模型转写超时，未发送本轮文字。",interruptedSpeech:interrupted))
        }
    }
    @discardableResult private func finishDuplex(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        guard token==id,!finishing,duplex,fullSession==nil,let decoder=session,let router,
              let recording=router.takeUtteranceForFullReplay() else{return false}
        finishing=true;monitor?.cancel();monitor=nil
        speechTailAtEndpoint=measuredTail;endpointInstant=ContinuousClock.now
        watchFinish(id:id,failed:failed)
        decoder.finish{[weak self] text in
            guard let self,self.token==id else{return}
            self.finishWatchdog?.cancel();self.finishWatchdog=nil
            self.mergeProbe(text)
            let probeFinal=self.probePrefix
            self.probePrefix=""
            // Side-effect-free lexical echo prefilter. No partial may call
            // detected or trigger external requests. Empty hypotheses still
            // deserve full local verification of qualified PCM.
            if !probeFinal.isEmpty,self.shouldConfirmProbe?(probeFinal)==false{
                self.reportCandidate(nil)
                self.rearm(id:id,suppress:false,afterFinal:true,barge:barge,result:result,failed:failed)
                if !self.completedFullText.isEmpty{self.completeVerified(id:id,barge:barge,result:result,failed:failed)}
                return
            }
            let full=LocalASRSession(role:.full,refinementHint:probeFinal,callLatencyPriority:true);self.fullSession=full
            // Native probe final is a decode-release fence. Resume probe
            // VAD now so genuine follow-on speech is buffered even while
            // the full model is replaying the previous complete utterance.
            self.rearm(id:id,suppress:false,afterFinal:true,barge:barge,result:result,failed:failed)
            guard self.token==id,self.fullSession===full else{return}
            full.start(ready:{[weak self,weak full] in
                guard let self,let full,self.token==id,self.fullSession===full else{return}
                self.fullReplayTask=Task{[weak self,weak full] in
                    guard let self,let full else{return}
                    let replayed=await full.replayPCMChunks(recording.chunks)
                    guard self.token==id,self.fullSession===full,!Task.isCancelled else{return}
                    guard replayed else{self.stop();failed(.transient("完整识别音频递交失败，未提交文字。",interruptedSpeech:true));return}
                    full.finish{[weak self,weak full] fullText in
                        guard let self,let full,self.token==id,self.fullSession===full else{return}
                        self.fullSession=nil;self.fullReplayTask=nil
                        let clean=fullText.trimmingCharacters(in:.whitespacesAndNewlines)
                        guard !clean.isEmpty else{self.stop();failed(.transient("完整识别没有返回有效文字，请再说一次。",interruptedSpeech:true));return}
                        let verified:String
                        if recording.discarded>0{
                            // Never send an unaligned speculative probe prefix
                            // or a clipped 90-second tail as the complete turn.
                            guard let aligned=DuplexASRTextMerge.mergeTruncated(fullProbeText:probeFinal,fullTail:clean),
                                  Self.lexical(aligned).hasSuffix(Self.lexical(clean)) else{
                                self.stop();failed(.transient("长句重叠未能可靠对齐，请分句再说一次，未提交不完整文字。",interruptedSpeech:true));return
                            }
                            verified=aligned
                        }else{verified=DuplexASRTextMerge.merge(stableProbePrefix:probeFinal,fullText:clean)}
                        guard !verified.isEmpty else{self.stop();failed(.silent());return}
                        // These are distinct, non-overlapping audio ranges. Preserve
                        // intentional repetition; dedup only at known PCM overlap.
                        self.completedFullText=self.completedFullText.isEmpty ? verified:self.completedFullText+"\n"+verified
                        self.completeVerified(id:id,barge:barge,result:result,failed:failed)
                    }
                }
            },partial:{_ in},failed:{[weak self,weak full] message in
                guard let self,let full,self.token==id,self.fullSession===full else{return}
                self.stop();failed(.transient("完整识别暂时不可用。"+message,interruptedSpeech:true))
            })
        }
        return true
    }
    private static func lexical(_ text:String)->String{
        String(text.lowercased().unicodeScalars.filter{CharacterSet.alphanumerics.contains($0)})
    }
    private func completeVerified(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,duplex,!completedFullText.isEmpty,let router else{return}
        fullReplayTask?.cancel()
        fullReplayTask=Task{[weak self] in
            guard let self else{return}
            // If the user has resumed while the full model decoded, retain
            // microphone/VAD, wait for qualification and combine only the
            // subsequent complete full verified utterance.
            let began=ContinuousClock.now
            while self.token==id,!Task.isCancelled,
                  router.phase == .rearming || (router.phase == .vad && router.hasPendingVoice){
                if began.duration(to:ContinuousClock.now) >= .milliseconds(450){break}
                do{try await Task.sleep(for:.milliseconds(25))}catch{return}
            }
            guard self.token==id,!Task.isCancelled else{return}
            self.fullReplayTask=nil
            if router.phase == .promoting || router.phase == .asr || self.probePromotionInFlight{
                self.reportCandidate(nil)
                if router.phase == .promoting{self.promote(id:id,barge:barge,failed:failed)}
                return
            }
            let verified=self.completedFullText
            barge?.check(verified,qualified:true)
            guard self.token==id else{return}
            self.reportCandidate(nil)
            if barge?.accepted==false{
                self.completedFullText=""
                // Echo rejected after full confirmation; leave VAD running.
                if router.phase == .promoting{self.promote(id:id,barge:barge,failed:failed)}
                return
            }
            self.lastFinalizedSpeechTail=self.speechTailAtEndpoint.map{$0+(self.endpointInstant?.duration(to:.now) ?? .zero)}
            self.stop();result(verified)
        }
    }
    private func finishProbe(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing,let session,let router,router.phase == .asr else{return}
        finishing=true;monitor?.cancel();monitor=nil
        router.beginVADRearm(suppressUntilSilence:false)
        let speechTail=measuredTail,boundary=ContinuousClock.now
        watchFinish(id:id,failed:failed)
        session.finish{[weak self] text in
            guard let self,self.token==id else{return}
            self.finishWatchdog?.cancel();self.finishWatchdog=nil
            let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
            barge?.check(clean,qualified:true)
            guard self.token==id else{return}
            if !clean.isEmpty,barge?.accepted != false{
                self.lastFinalizedSpeechTail=speechTail.map{$0+boundary.duration(to:.now)}
                self.stop();result(clean)
            }else{
                self.rearm(id:id,suppress:false,afterFinal:true,barge:barge,result:result,failed:failed)
            }
        }
    }
    private func beginFinish(id:UUID,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing,let session else{return}
        guard router?.phase == .asr else{stop();failed(.silent());return}
        finishing=true;monitor?.cancel();monitor=nil
        let speechTail=measuredTail,boundary=ContinuousClock.now
        stopInput();watchFinish(id:id,failed:failed)
        session.finish{[weak self] text in
            guard let self,self.token==id else{return}
            let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
            barge?.check(clean,qualified:true)
            guard self.token==id else{return}
            self.lastFinalizedSpeechTail=clean.isEmpty ? nil : speechTail.map{$0+boundary.duration(to:.now)}
            self.stop()
            if clean.isEmpty || barge?.accepted == false{failed(.silent())}else{result(clean)}
        }
    }
}

/// Select the downloaded offline recognizer preferentially on every call
/// turn, with bounded suppression after a runtime failure. Before a microphone
/// starts the fallback can take over immediately; once audio is being captured,
/// the failed fragment is discarded and recovery uses the next listening turn.
@MainActor final class PreferredCallSpeechListener:CallListening {
    private(set)var lastFinalizedSpeechTail:Duration?
    private var active:CallListening?
    private var token:UUID?
    private var fallbackUntil:ContinuousClock.Instant?
    private var consecutiveLocalFailures=0
    private var lastPreference:LocalASRPreferenceChange.Snapshot?
    private var preferenceObserver:NSObjectProtocol?
    private let managesActualRoute:Bool
    private let localAvailable:()->Bool
    private let localFactory:()->CallListening
    private let appleFactory:()->CallListening
    init(localAvailable:(()->Bool)?=nil,localFactory:(()->CallListening)?=nil,appleFactory:(()->CallListening)?=nil){
        self.managesActualRoute=localFactory==nil && appleFactory==nil
        self.localAvailable=localAvailable ?? {LocalASREnginePreference.usesLocal && LocalASRSession.isAvailable}
        self.localFactory=localFactory ?? {LocalASRMicrophoneListener()}
        self.appleFactory=appleFactory ?? {
            if #available(macOS 26.0, *){return ModernCallSpeechListener()}
            return CallSpeechListener()
        }
    }
    var usesDuplexBarge:Bool{active?.usesDuplexBarge ?? false}
    var canContinueAfterPlayback:Bool{active?.canContinueAfterPlayback ?? false}
    private var lastFresh=false
    var freshPostPlaybackUtterance:Bool{active?.freshPostPlaybackUtterance ?? lastFresh}
    func playbackEnded(){active?.playbackEnded()}
    func stop(){
        token=nil
        if let preferenceObserver{NotificationCenter.default.removeObserver(preferenceObserver);self.preferenceObserver=nil}
        let old=active;active=nil;old?.stop()
    }
    func finish(){active?.finish()}
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        capture(ready:ready,detected:nil,result:result,failed:failed)
    }
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        capture(ready:ready,detected:detected,result:result,failed:failed)
        return true
    }
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        capture(ready:ready,detected:detected,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed);return true
    }
    private func capture(ready:@escaping()->Void,detected:((String)->Bool)?,shouldConfirm:((String)->Bool)?=nil,activityChanged:((String?)->Void)?=nil,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        stop();let id=UUID();token=id;lastFinalizedSpeechTail=nil;lastFresh=false
        let preference=LocalASRPreferenceChange.snapshot()
        if preference != lastPreference{lastPreference=preference;consecutiveLocalFailures=0;fallbackUntil=nil}
        // Explicit changes during a quiet/stalled listening turn take effect
        // immediately, invalidating old callbacks; no unfinished fragment is sent.
        preferenceObserver=NotificationCenter.default.addObserver(forName:LocalASRPreferenceChange.notification,object:nil,queue:.main){[weak self] _ in
            Task{@MainActor in
                guard let self,self.token==id,LocalASRPreferenceChange.snapshot() != self.lastPreference else{return}
                activityChanged?(nil)
                self.capture(ready:ready,detected:detected,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed)
            }
        }
        let localAllowed=localAvailable()
        let preferLocal=localAllowed && (fallbackUntil.map{ContinuousClock.now >= $0} ?? true)
        launch(preferLocal ? localFactory() : appleFactory(),local:preferLocal,temporaryApple:localAllowed && !preferLocal,
               allowEngineSwitch:true,id:id,ready:ready,detected:detected,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed)
    }
    private func launch(_ listener:CallListening,local:Bool,temporaryApple:Bool,allowEngineSwitch:Bool,id:UUID,
                        ready:@escaping()->Void,detected:((String)->Bool)?,shouldConfirm:((String)->Bool)?,activityChanged:((String?)->Void)?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id else{return}
        // The local microphone listener configures its actual route itself.
        // On explicit Apple or temporary safety fallback release the probe
        // so a later local route re-establishes its lifetime cleanly.
        if managesActualRoute && !local{LocalASRSession.configureCallRoute(local:false,duplex:false)}
        active=listener
        var didStart=false
        let onReady:()->Void={[weak self,weak listener] in
            guard let self,let listener,self.token==id,self.active === listener else{return}
            didStart=true;ready()
        }
        let onResult:(String)->Void={[weak self,weak listener] value in
            guard let self,let listener,self.token==id,self.active === listener else{return}
            if local{self.consecutiveLocalFailures=0;self.fallbackUntil=nil}
            self.lastFinalizedSpeechTail=listener.lastFinalizedSpeechTail;self.lastFresh=listener.freshPostPlaybackUtterance
            self.stop();result(value)
        }
        let onFail:(CallListenFailure)->Void={[weak self,weak listener] failure in
            guard let self,let listener,self.token==id,self.active === listener else{return}
            // Silence and permission failures never count as engine crashes.
            if local,failure.noSpeech{self.consecutiveLocalFailures=0}
            if local,failure.recoverable,!failure.noSpeech{
                self.consecutiveLocalFailures+=1
                // A live microphone may be briefly interrupted by sleep,
                // route changes or worker restarts. Retry the local model on
                // the next turn first; Apple is only a short safety net.
                if !didStart || self.consecutiveLocalFailures>=2{
                    self.fallbackUntil=ContinuousClock.now.advanced(by:.seconds(15))
                    if !didStart && allowEngineSwitch && self.localAvailable(){
                        self.active=nil;listener.stop()
                        self.launch(self.appleFactory(),local:false,temporaryApple:true,allowEngineSwitch:true,id:id,
                                    ready:ready,detected:detected,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed)
                        return
                    }
                }
            }else if temporaryApple,!failure.noSpeech,self.localAvailable(),failure.help != .microphone{
                // Apple fallback needs installed assets / system permission.
                // If temporarily unavailable, return to the local model,
                // but never bounce recursively between failing engines.
                self.fallbackUntil=nil;self.consecutiveLocalFailures=0
                if !didStart && allowEngineSwitch{
                    self.active=nil;listener.stop()
                    self.launch(self.localFactory(),local:true,temporaryApple:false,allowEngineSwitch:false,id:id,
                                ready:ready,detected:detected,shouldConfirm:shouldConfirm,activityChanged:activityChanged,result:result,failed:failed)
                    return
                }
                self.stop()
                failed(.transient("临时系统识别不可用，正在恢复本地模型。",interruptedSpeech:failure.interruptedSpeech))
                return
            }
            self.stop();failed(failure)
        }
        if let detected{
            let onDetect:(String)->Bool={[weak self,weak listener] text in
                guard let self,let listener,self.token==id,self.active === listener else{return false}
                return detected(text)
            }
            let ok:Bool
            if let shouldConfirm,let activityChanged{
                ok=listener.startDuplexBargeIn(ready:onReady,shouldConfirm:{[weak self,weak listener] text in
                    guard let self,let listener,self.token==id,self.active===listener else{return false}
                    return shouldConfirm(text)
                },activityChanged:{[weak self,weak listener] text in
                    guard let self,let listener,self.token==id,self.active===listener else{return}
                    activityChanged(text)
                },detected:onDetect,result:onResult,failed:onFail)
            }else{ok=listener.startBargeIn(ready:onReady,detected:onDetect,result:onResult,failed:onFail)}
            if !ok{onFail(.transient("当前本地识别引擎不支持打断检测。"))}
        }else{listener.start(ready:onReady,result:onResult,failed:onFail)}
    }
}

/// Backoff persists across immediate starts; successful stable listening or
/// a completed utterance resets it. This avoids a rapid reconnect loop when
/// the device is unavailable.
struct CallRecognitionRetry {
    let delays:[Duration]
    private(set) var nextIndex=0
    mutating func reset(){nextIndex=0}
    mutating func next(stable:Bool)->Duration?{
        if stable{reset()}
        guard nextIndex<delays.count else{return nil}
        let delay=delays[nextIndex];nextIndex+=1;return delay
    }
}

/// Separate persisted call output level. Existing installs inherit their old
/// playback setting once, then never follow changes to ordinary playback.
enum CallVolumePreference {
    static let key = "studio.call.outputVolume.v1"
    static let maximum:Float = 1.8
    static func normalized(_ value:Float)->Float{value.isFinite ? min(maximum,max(0,value)) : 1}
    static func valid(_ value:Float)->Bool{value.isFinite && value>=0 && value<=maximum}
    static func load(_ defaults:UserDefaults = .standard)->Float{
        if defaults.object(forKey:key) != nil{return normalized(defaults.float(forKey:key))}
        let old:Float=defaults.object(forKey:"studio.outputVolume")==nil ? 1 : defaults.float(forKey:"studio.outputVolume")
        let value:Float=old.isFinite ? min(1,max(0,old)) : 1
        defaults.set(value,forKey:key);return value
    }
    static func save(_ value:Float,_ defaults:UserDefaults = .standard){guard value.isFinite else{return};defaults.set(normalized(value),forKey:key)}
}
/// AVAudioPlayer's own volume is limited to 0...1. Only when explicitly
/// requested above unity, construct a bounded amplified PCM WAV in memory on
/// the dedicated playback lane. No original file, TTS cache or other mode is
/// changed. A smooth peak limiter avoids hard clipping; quiet samples remain
/// linear at the chosen gain. 100% and below use the original player path.
enum CallPCMBoost {
    static let maxSamples=16_000_000
    static func sample(_ x:Float,gain:Float)->Int16 {
        limitedSample(x,gain:CallVolumePreference.normalized(gain))
    }
    private static func limitedSample(_ x:Float,gain:Float)->Int16 {
        guard x.isFinite else{return 0}
        let y=min(1,max(-1,x))*gain, magnitude=abs(y), knee:Float=0.92, headroom:Float=0.075
        let limited:Float
        if magnitude<=knee{limited=magnitude}
        else{let excess=magnitude-knee;limited=knee+headroom*(excess/(excess+headroom))}
        return Int16((min(0.995,limited)*32767*(y<0 ? -1:1)).rounded())
    }
    static func wav(_ url:URL,gain:Float,shouldCancel:()->Bool={false})throws->Data{
        if shouldCancel(){throw CancellationError()}
        let input=try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        let format=input.processingFormat, channels=Int(format.channelCount), rate=format.sampleRate
        guard (1...2).contains(channels),rate.isFinite,rate>=8000,rate<=192000,
              input.length>0,input.length<=AVAudioFramePosition(maxSamples/channels),
              let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:8192) else{throw CallError("本机语音文件不可播放。")}
        let byteCount=Int(input.length)*channels*2, sampleRate=UInt32(rate.rounded())
        var output=Data();output.reserveCapacity(44+byteCount)
        func tag(_ text:String){output.append(contentsOf:text.utf8)}
        func u16(_ n:UInt16){var v=n.littleEndian;withUnsafeBytes(of:&v){output.append(contentsOf:$0)}}
        func u32(_ n:UInt32){var v=n.littleEndian;withUnsafeBytes(of:&v){output.append(contentsOf:$0)}}
        tag("RIFF");u32(UInt32(36+byteCount));tag("WAVE");tag("fmt ");u32(16);u16(1);u16(UInt16(channels));u32(sampleRate)
        u32(sampleRate*UInt32(channels*2));u16(UInt16(channels*2));u16(16);tag("data");u32(UInt32(byteCount))
        var remaining=input.length
        var chunk=[Int16](repeating:0,count:8192*channels)
        let level=CallVolumePreference.normalized(gain)
        while remaining>0{
            if shouldCancel(){throw CancellationError()}
            let frames=AVAudioFrameCount(min(remaining,8192));buffer.frameLength=0
            try input.read(into:buffer,frameCount:frames)
            guard buffer.frameLength>0,let samples=buffer.floatChannelData else{throw CallError("本机语音文件不可播放。")}
            let n=Int(buffer.frameLength)
            for frame in 0..<n{for channel in 0..<channels{chunk[frame*channels+channel]=limitedSample(samples[channel][frame],gain:level).littleEndian}}
            chunk.withUnsafeBytes{output.append(contentsOf:$0.prefix(n*channels*2))}
            remaining-=AVAudioFramePosition(n)
        }
        guard output.count==44+byteCount else{throw CallError("本机语音文件不可播放。")}
        return output
    }
}
@MainActor protocol CallPlaying: AnyObject {
    func play(_ file:URL,volume:Float) async throws
    func play(_ file:URL,volume:Float,onStart:@escaping @MainActor (ContinuousClock.Instant)->Void) async throws
    func stop()
}
extension CallPlaying {
    // Injected fixture players have no hardware start signal.
    func play(_ file:URL,volume:Float,onStart:@escaping @MainActor (ContinuousClock.Instant)->Void) async throws{
        onStart(.now);try await play(file,volume:volume)
    }
}
/// The AV driver is owned exclusively by the dedicated playback lane. Its
/// delegate only hands an immutable event back to that lane; it must never
/// touch the player from the callback thread.
enum CallAudioDriverEvent:Sendable{case finished(Bool),decodeError}
protocol CallAudioDriver:AnyObject{
    var duration:TimeInterval{get}
    var volume:Float{get set}
    func prepare()->Bool
    func play()->Bool
    func detach()
    func stop()
}
private final class AVCallAudioDelegate:NSObject,AVAudioPlayerDelegate,@unchecked Sendable{
    nonisolated let completion:@Sendable(CallAudioDriverEvent)->Void
    nonisolated init(completion:@escaping @Sendable(CallAudioDriverEvent)->Void){
        self.completion=completion;super.init()
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player:AVAudioPlayer,successfully flag:Bool){completion(.finished(flag))}
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player:AVAudioPlayer,error:Error?){completion(.decodeError)}
}
private final class AVCallAudioDriver:CallAudioDriver{
    private let audio:AVAudioPlayer
    // AVAudioPlayer.delegate is weak. The delegate itself has no player
    // reference and its immutable closure simply marshals a result to the I/O lane.
    private let proxy:AVCallAudioDelegate
    init(file:URL,gain:Float,shouldCancel:()->Bool,completion:@escaping @Sendable(CallAudioDriverEvent)->Void)throws{
        if gain>1{audio=try AVAudioPlayer(data:CallPCMBoost.wav(file,gain:gain,shouldCancel:shouldCancel))}
        else{audio=try AVAudioPlayer(contentsOf:file)}
        proxy=AVCallAudioDelegate(completion:completion)
        audio.delegate=proxy
    }
    var duration:TimeInterval{audio.duration}
    var volume:Float{get{audio.volume}set{audio.volume=newValue}}
    func prepare()->Bool{audio.prepareToPlay()}
    func play()->Bool{audio.play()}
    func detach(){audio.delegate=nil}
    func stop(){audio.stop()}
}
/// Optional in-memory test evidence; no production log, user text or files.
struct CallAudioLaneTiming:Sendable{
    enum Kind:String,Sendable{case queued,logicalCancelled,prepareStart,playStarted,audible,muting,muted,stopStart,stopped,finished,timedOut}
    let kind:Kind
    let id:UUID
    let uptime:TimeInterval
    let mainThread:Bool
}
private final class CallAudioTicket:@unchecked Sendable{
    let id=UUID()
    private let started:(@Sendable(ContinuousClock.Instant)->Void)?
    init(started:(@Sendable(ContinuousClock.Instant)->Void)?=nil){self.started=started}
    func notifyStarted(){started?(.now)}
    private let lock=NSLock()
    private enum Phase{case waiting,playing,complete}
    private var phase:Phase = .waiting
    private var result:Result<Void,Error>?
    private var continuation:CheckedContinuation<Void,Error>?
    var isFinished:Bool{lock.lock();defer{lock.unlock()};return phase == .complete}
    func install(_ pending:CheckedContinuation<Void,Error>){
        lock.lock()
        if let result{lock.unlock();pending.resume(with:result);return}
        continuation=pending;lock.unlock()
    }
    func didStart()->Bool{
        lock.lock();defer{lock.unlock()}
        guard phase == .waiting else{return false}
        phase = .playing;return true
    }
    /// Only the winning result resumes the continuation, including a cancel
    /// before registration or while an uninterruptible device call is running.
    @discardableResult func complete(_ value:Result<Void,Error>,waitingOnly:Bool=false,playingOnly:Bool=false)->Bool{
        lock.lock()
        guard phase != .complete,(!waitingOnly || phase == .waiting),(!playingOnly || phase == .playing) else{lock.unlock();return false}
        phase = .complete;result=value
        let pending=continuation;continuation=nil
        lock.unlock()
        pending?.resume(with:value);return true
    }
}
/// Core Audio may block stop/prepare/play for hundreds of milliseconds.
/// Never run a device call on the MainActor. A short independent ticket lock
/// handles logical cancellation, and a single serial I/O lane owns each
/// physical player for its entire life. Stop jobs are fenced by exact ticket;
/// newly queued audio cannot overlap a predecessor even when stop is slow.
private final class CallAudioPlaybackLane:@unchecked Sendable{
    typealias DriverFactory=@Sendable(URL,Float,@Sendable()->Bool,@escaping @Sendable(CallAudioDriverEvent)->Void)throws->CallAudioDriver
    private struct Run{
        let ticket:CallAudioTicket
        let driver:CallAudioDriver
        let duration:TimeInterval
        var began:ContinuousClock.Instant?
    }
    private let io=DispatchQueue(label:"local.virtualchat.call-playback",qos:.userInitiated)
    private let logicalLock=NSLock()
    private var logical:CallAudioTicket?
    // The following property and all AV driver accesses belong only to io.
    private var run:Run?
    private let factory:DriverFactory
    private let startupTimeout:TimeInterval
    private let watchdogExtra:TimeInterval
    private let observe:(@Sendable(CallAudioLaneTiming)->Void)?
    init(factory:@escaping DriverFactory,startupTimeout:TimeInterval=10,watchdogExtra:TimeInterval=5,observe:(@Sendable(CallAudioLaneTiming)->Void)?=nil){
        self.factory=factory;self.startupTimeout=max(0.05,startupTimeout);self.watchdogExtra=max(0.05,watchdogExtra);self.observe=observe
    }
    private func emit(_ kind:CallAudioLaneTiming.Kind,_ ticket:CallAudioTicket){
        guard let observe else{return}
        observe(.init(kind:kind,id:ticket.id,uptime:ProcessInfo.processInfo.systemUptime,mainThread:Thread.isMainThread))
    }
    func submit(_ ticket:CallAudioTicket,file:URL,volume:Float){
        emit(.queued,ticket)
        logicalLock.lock()
        if ticket.isFinished{logicalLock.unlock();return}
        let old=logical
        logical=ticket
        // Enqueue under the ownership lock: stop/start order cannot be reversed
        // by cancellation handlers on other threads.
        io.async{[self] in start(ticket,file:file,volume:volume)}
        logicalLock.unlock()
        if let old,old !== ticket,old.complete(.failure(CancellationError())){emit(.logicalCancelled,old)}
        // This watchdog is independent of the audio queue; a blocked device
        // call must not keep the awaiting caller alive indefinitely.
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+startupTimeout){[weak self,weak ticket] in
            guard let self,let ticket else{return}
            let error=CallError("音频设备启动超时，请检查输出设备。")
            if ticket.complete(.failure(error),waitingOnly:true){self.emit(.timedOut,ticket);self.retireLogical(ticket)}
        }
    }
    func cancel(_ ticket:CallAudioTicket){
        if ticket.complete(.failure(CancellationError())){emit(.logicalCancelled,ticket)}
        retireLogical(ticket)
    }
    func stop(){
        logicalLock.lock();let old=logical;logical=nil
        if let old{io.async{[self] in stopPhysical(only:old)}}
        logicalLock.unlock()
        if let old,old.complete(.failure(CancellationError())){emit(.logicalCancelled,old)}
    }
    /// Does not wait for the serial I/O queue or any device call.
    private func retireLogical(_ ticket:CallAudioTicket){
        logicalLock.lock()
        if logical === ticket{logical=nil}
        io.async{[self] in stopPhysical(only:ticket)}
        logicalLock.unlock()
    }
    private func finishLogical(_ ticket:CallAudioTicket,_ outcome:Result<Void,Error>){
        logicalLock.lock();if logical === ticket{logical=nil};logicalLock.unlock()
        _=ticket.complete(outcome)
    }
    /// Physically retire just the captured run; old callbacks and timers
    /// cannot touch a later run. Mute before stopping. No new audio is prepared
    /// or started until this serial device operation has returned.
    private func stopPhysical(only ticket:CallAudioTicket){
        dispatchPrecondition(condition:.onQueue(io))
        guard let old=run,old.ticket===ticket else{return}
        run=nil
        emit(.muting,ticket);old.driver.volume=0;emit(.muted,ticket)
        old.driver.detach();emit(.stopStart,ticket);old.driver.stop();emit(.stopped,ticket)
    }
    private func start(_ ticket:CallAudioTicket,file:URL,volume:Float){
        dispatchPrecondition(condition:.onQueue(io))
        guard !ticket.isFinished else{return}
        if let old=run{
            finishLogical(old.ticket,.failure(CancellationError()))
            stopPhysical(only:old.ticket)
        }
        // A file may already have been removed by model generation cleanup.
        // Never open a cancelled queued file; an init race is also isolated.
        guard !ticket.isFinished else{return}
        do{
            let level=CallVolumePreference.normalized(volume)
            let driver=try factory(file,level,{ticket.isFinished},{[weak self,weak ticket] event in
                guard let self,let ticket else{return}
                self.io.async{[self,ticket] in self.handle(event,ticket:ticket)}
            })
            let duration=driver.duration
            run=Run(ticket:ticket,driver:driver,duration:duration,began:nil)
            guard !ticket.isFinished else{stopPhysical(only:ticket);return}
            guard duration.isFinite,duration>0.05 else{throw CallError("本机语音文件不可播放。")}
            // Start muted: cancel can win during a slow hardware play call.
            // Do not make a stale starting player audible in that window.
            driver.volume=0;emit(.prepareStart,ticket)
            guard driver.prepare() else{throw CallError("本机语音文件不可播放。")}
            guard !ticket.isFinished else{stopPhysical(only:ticket);return}
            guard driver.play() else{throw CallError("本机音频播放失败。")}
            run?.began=ContinuousClock.now
            guard ticket.didStart() else{stopPhysical(only:ticket);return}
            emit(.playStarted,ticket)
            // Start the independent playback watchdog before touching the
            // target volume; even a stuck device-volume call cannot stall
            // a logical playback indefinitely.
            let deadline=min(600,duration+watchdogExtra)
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+deadline){[weak self,weak ticket] in
                guard let self,let ticket else{return}
                let error=CallError("音频播放超时，请检查输出设备。")
                if ticket.complete(.failure(error),playingOnly:true){self.emit(.timedOut,ticket);self.retireLogical(ticket)}
            }
            guard !ticket.isFinished else{stopPhysical(only:ticket);return}
            driver.volume=min(1,level)
            guard !ticket.isFinished else{stopPhysical(only:ticket);return}
            emit(.audible,ticket)
            ticket.notifyStarted()
        }catch{
            // If cancellation won while opening a now-deleted WAV, never
            // replace its outcome with this stale error.
            finishLogical(ticket,.failure(error))
            stopPhysical(only:ticket)
        }
    }
    private func handle(_ event:CallAudioDriverEvent,ticket:CallAudioTicket){
        dispatchPrecondition(condition:.onQueue(io))
        guard let current=run,current.ticket===ticket else{return}
        if ticket.isFinished{stopPhysical(only:ticket);return}
        let elapsed=current.began?.duration(to:.now) ?? .zero
        let outcome:Result<Void,Error>
        switch event{
        case .finished(let ok):
            if ok,elapsed >= .seconds(max(0,current.duration-0.35)){outcome = .success(())}
            else{outcome = .failure(CallError("音频播放提前中断，请检查输出设备。"))}
        case .decodeError:outcome = .failure(CallError("本机音频解码失败。"))
        }
        // A successful natural delegate completion already stopped hardware.
        // Do not call stop a second time or hold up the upcoming prepared WAV.
        switch outcome{
        case .success:
            run=nil;current.driver.detach();emit(.finished,ticket)
            finishLogical(ticket,outcome)
        case .failure:
            finishLogical(ticket,outcome);stopPhysical(only:ticket)
        }
    }
}
@MainActor final class CallAudioPlayer:CallPlaying{
    typealias DriverFactory=@Sendable(URL,@escaping @Sendable(CallAudioDriverEvent)->Void)throws->CallAudioDriver
    private let lane:CallAudioPlaybackLane
    init(factory:DriverFactory?=nil,startupTimeout:TimeInterval=10,watchdogExtra:TimeInterval=5,observe:(@Sendable(CallAudioLaneTiming)->Void)?=nil){
        let make:CallAudioPlaybackLane.DriverFactory
        if let factory{make={file,_,_,completion in try factory(file,completion)}}
        else{make={file,gain,shouldCancel,completion in try AVCallAudioDriver(file:file,gain:gain,shouldCancel:shouldCancel,completion:completion)}}
        lane=CallAudioPlaybackLane(factory:make,startupTimeout:startupTimeout,watchdogExtra:watchdogExtra,observe:observe)
    }
    func stop(){lane.stop()}
    func play(_ file:URL,volume:Float)async throws{
        try await playImpl(file,volume:volume,started:nil)
    }
    func play(_ file:URL,volume:Float,onStart:@escaping @MainActor (ContinuousClock.Instant)->Void)async throws{
        try await playImpl(file,volume:volume,started:{instant in Task{@MainActor in onStart(instant)}})
    }
    private func playImpl(_ file:URL,volume:Float,started:(@Sendable(ContinuousClock.Instant)->Void)?)async throws{
        try Task.checkCancellation()
        let ticket=CallAudioTicket(started:started),owner=lane
        try await withTaskCancellationHandler{
            try await withCheckedThrowingContinuation{(pending:CheckedContinuation<Void,Error>) in
                ticket.install(pending)
                owner.submit(ticket,file:file,volume:volume)
            }
        } onCancel:{owner.cancel(ticket)}
        try Task.checkCancellation()
    }
    deinit{lane.stop()}
}

struct VoiceCallConfiguration {
    let settings:APISettings
    let key:String
    let persona:String
    let voice:String
    let profile:CustomVoiceProfile?
    let volume:Float
    var computerUseEnabled:Bool = false
    var ttsPreferences:GoogleTTSPreferences = .init()
    var ttsRoute:StudioTTSRoute {StudioTTSRoute(.call,ttsPreferences)}
}
/// Optional in-memory, content-free diagnostics for local integration
/// fixtures. Production never writes or uploads these timing events.
struct CallDuplexTimingEvent {
    enum Kind:String {case requestStart,firstDelta,probeActive,probeInactive,probeConfirmed,fullFinal,commit,renderQueued,renderStart,renderReady,playStart,playEnd,playCancelled,retainCapture}
    let kind:Kind
    let turn:UUID
    let uptime:TimeInterval
    let prepared:Int
}
@MainActor final class VoiceCallModel: ObservableObject {
    enum Phase:String {case idle,connecting,listening,recovering,thinking,synthesizing,speaking,muted,paused}
    @Published private(set) var phase:Phase = .idle
    @Published private(set) var muted=false
    @Published private(set) var started:Date?
    @Published private(set) var warning=""
    @Published private(set) var recognitionHelp:CallSpeechHelp?
    @Published private(set) var heardText=""
    @Published private(set) var queuedSpeech=""
    private(set) var lastInputWasTyped=false
    @Published private(set) var replyText=""
    @Published private(set) var currentSentence=""
    @Published private(set) var captionRunID:UUID?
    @Published private(set) var currentSentenceDuration:TimeInterval?
    @Published private(set) var latestLatency:CallLatencySample?
    // Last call only. No audio, content or persistent diagnostics.
    private(set) var recentTimings:[CallLatencySample]=[]
    // Totals include turns which fail, are cancelled, or never reach first playback.
    // Last-call only, bounded by the four origins. No user content.
    private(set) var timingAttemptCounts:[CallTimingOrigin:Int]=[:]
    private var timingPlaybackCounts=CallTimingPlaybackCounts()
    var callTimingTooltip:String{timingPlaybackCounts.tooltip(attempts:timingAttemptCounts,recent:recentTimings)}
    private var firstSupplementAt:ContinuousClock.Instant?
    private var didMeasureFirstPlayback=false
    @Published private(set) var computerUseEnabled=false
    @Published private(set) var computerApproval:CallComputerApproval?
    @Published private(set) var computerApplications:[WorkAppTarget]=[]
    @Published private(set) var computerSelected:WorkAppTarget?
    @Published private(set) var computerTrusted=false
    private let injectedCallComputer:WorkComputer?
    private let computerApprovalTimeout:Duration
    private var computerCoordinator:CallComputerCoordinator?
    private var computerTurnGeneration:UUID?
    private var latency:CallLatencyTrace?
    // Cache only exact audio utterances in RAM during the active call. It
    // preserves the chosen voice waveform and never persists conversation data.
    private var shortSpeechCache:[String:Data]=[:]
    private var shortSpeechOrder:[String]=[]
    private enum FailureStage{case recognition,api,voice}
    private var failureStage:FailureStage = .recognition
    private var pendingTurn:ChatMessage?
    private var pendingAnswer:String?
    private var completedSpeechSegments=0
    private var pendingSegments:[String]=[]
    private var bargeAccepted=false
    private var bargeRunning=false
    private var bargeRetry:Task<Void,Never>?
    private var bargeCaptureID:UUID?
    private var duplexBargeRoute=false
    private var verifiedDuplexText:String?
    private var duplexProbeActive=false
    private var duplexPlaybackEnded=false
    private var retainedBargeWatchdog:Task<Void,Never>?
    private var currentlyPlayingEcho=""
    private var recentSpokenEcho:[String]=[]
    private var recentEchoExpires:ContinuousClock.Instant?
    private var captureEcho:[String]=[]
    private let prefetchGate=CallDuplexPrefetchGate()
    var duplexSchedulingStats:CallDuplexPrefetchGate.Stats{prefetchGate.stats}
    var duplexDrainStats:CallVoiceSession.DuplexDrainStats?{fastVoice?.duplexDrainStats}
    private var speechFiles=Set<URL>()
    private var renderingTask:Task<Void,Never>?
    private var streamingTask:Task<Void,Never>?
    private var activityToken:NSObjectProtocol?
    private let callAudio=CallAudioCues()
    private let useCallCues:Bool
    private let warmupOverride:(() async throws -> Void)?
    private let duplexTiming:((CallDuplexTimingEvent)->Void)?
    private func timing(_ kind:CallDuplexTimingEvent.Kind,id:UUID){
        guard let duplexTiming else{return}
        duplexTiming(.init(kind:kind,turn:id,uptime:ProcessInfo.processInfo.systemUptime,prepared:speechFiles.count))
    }
    private let streamReply:(APISettings,String,[ChatMessage],String,@escaping @Sendable (String) async throws -> Void) async throws -> String
    private let usesReusableAPI:Bool
    private var apiClient:CallStreamingAPI.Client?

    var canSkip:Bool{active && phase == .paused && pendingTurn != nil}
    var retryTitle:String{phase == .paused ? (failureStage == .api ? "重试 API 回复" : (failureStage == .voice ? "重试朗读" : "继续通话")) : "打断回复"}
    var active:Bool {config != nil}
    private let listener:CallListening
    private let player:CallPlaying
    private let notifyReply:(UUID)->Void
    private let synthesize:(String,String,CustomVoiceProfile?) async throws -> URL
    private var config:VoiceCallConfiguration?
    private let cloudTTS:CallCloudTTS
    private let usesDefaultSynthesis:Bool
    private var fastVoice:CallVoiceSession?
    private var warmVersion=""
    private var warmProfile:CustomVoiceProfile?
    private var generation=UUID()
    private var job:Task<Void,Never>?
    private var retryTask:Task<Void,Never>?
    private var retry:CallRecognitionRetry
    private var listenReadyAt:ContinuousClock.Instant?
    private let stableInterval:Duration
    private let continuousRecovery:Bool
    private let recoveryCooldown:Duration
    private var history:[ChatMessage]=[]
    init(listener:CallListening?=nil,player:CallPlaying?=nil,
         retryDelays:[Duration]=[.milliseconds(250),.milliseconds(600),.seconds(1),.seconds(2),.seconds(3),.seconds(5)],
         stableInterval:Duration = .seconds(15),
         continuousRecovery:Bool?=nil,recoveryCooldown:Duration = .seconds(5),
         notifyReply:((UUID)->Void)?=nil,
         reply:((APISettings,String,[ChatMessage],String) async throws -> String)?=nil,
         synthesize:((String,String,CustomVoiceProfile?) async throws -> URL)?=nil,
         streamReply:((APISettings,String,[ChatMessage],String,@escaping @Sendable (String) async throws -> Void) async throws -> String)?=nil,
         warmup:(() async throws -> Void)?=nil,
         callComputer:WorkComputer?=nil,computerApprovalTimeout:Duration = .seconds(90),
         duplexTiming:((CallDuplexTimingEvent)->Void)?=nil,cloudTTS:CallCloudTTS = .init()) {
        self.cloudTTS=cloudTTS
        injectedCallComputer=callComputer;self.computerApprovalTimeout=computerApprovalTimeout;self.duplexTiming=duplexTiming
        self.listener=listener ?? PreferredCallSpeechListener()
        self.player=player ?? CallAudioPlayer();self.usesDefaultSynthesis=(synthesize==nil)
        if let notifyReply{self.notifyReply=notifyReply}
        else if listener==nil{self.notifyReply={StudioNotifications.shared.emit(.voiceReply,id:$0)}}
        else{self.notifyReply={_ in}}
        self.retry=CallRecognitionRetry(delays:retryDelays);self.stableInterval=stableInterval
        self.continuousRecovery=continuousRecovery ?? (listener==nil);self.recoveryCooldown=recoveryCooldown
        useCallCues=listener==nil;warmupOverride=warmup
        usesReusableAPI=(streamReply==nil && reply==nil)
        if let streamReply{self.streamReply=streamReply}
        else if let reply{self.streamReply={settings,key,history,persona,delta in
            let value=try await reply(settings,key,history,persona);try await delta(value);return value
        }}
        else{self.streamReply={settings,key,history,persona,delta in
            try await CallStreamingAPI.reply(settings:settings,apiKey:key,messages:history,persona:persona,onDelta:delta)
        }}
        self.synthesize=synthesize ?? { text,voice,profile in
            if voice=="custom"{
                guard let profile else{throw CallError("请先配置自定义声库。")}
                return try await CustomVoice.synthesize(text:text,profile:profile,timeout:90)
            }
            return try await VoiceEngine.synthesize(text:text,version:voice,timeout:90)
        }
    }
    private func makeComputerCoordinator() -> CallComputerCoordinator {
        if let computerCoordinator{return computerCoordinator}
        let value=CallComputerCoordinator(computer:injectedCallComputer,approvalTimeout:computerApprovalTimeout)
        value.onChange={[weak self] state in
            guard let self else{return}
            self.computerUseEnabled=state.enabled;self.computerApproval=state.approval
            self.computerApplications=state.apps;self.computerSelected=state.selected;self.computerTrusted=state.trusted
        }
        computerCoordinator=value
        return value
    }
    /// This is a person-facing setting, never a model tool. Turning it off
    /// immediately revokes pending read/action/send approvals and ends any
    /// in-progress tool round without sending another request.
    func setComputerUseEnabled(_ enabled:Bool){
        guard enabled != computerUseEnabled else{return}
        if enabled{makeComputerCoordinator().setEnabled(true)}
        else{
            computerCoordinator?.setEnabled(false)
            if active,computerTurnGeneration != nil{interrupt();warning="电脑操作已关闭，待审批已撤销。"}
        }
    }
    func refreshComputerApplications(){guard computerUseEnabled else{return};computerCoordinator?.refresh()}
    func requestComputerPermission(){
        guard computerUseEnabled else{return}
        if active,computerTurnGeneration != nil{interrupt()}
        makeComputerCoordinator().requestPermission()
    }
    func selectComputerTarget(_ target:WorkAppTarget?){
        guard computerUseEnabled,target != computerSelected else{return}
        if active,computerTurnGeneration != nil{interrupt()}
        do{try makeComputerCoordinator().select(target)}
        catch{warning=error.localizedDescription}
    }
    func approveComputer(_ id:UUID){
        guard active,computerUseEnabled,computerApproval?.id==id else{return}
        computerCoordinator?.approve(id)
    }
    func denyComputer(_ id:UUID){
        guard active,computerApproval?.id==id else{return}
        computerCoordinator?.deny(id)
    }
    private func cancelComputerTurn(clearSelection:Bool=false){
        computerTurnGeneration=nil
        computerCoordinator?.cancelTurn(clearSelection:clearSelection)
    }
    var status:String {
        if computerApproval != nil{return "等待确认电脑操作…"}
        switch phase {
        case .idle:return "准备就绪"
        case .connecting:return started==nil ? (config?.ttsRoute.local == false ? "正在拨打 · 准备语音通话…" : "正在拨打 · 预热声库…") : "正在准备本机语音识别…"
        case .listening:return "正在聆听"
        case .recovering:return "正在自动恢复语音识别…"
        case .thinking:return "正在回复…"
        case .synthesizing:return config?.ttsRoute.local == false ? "正在合成语音…" : "正在本机合成语音…"
        case .speaking:return "VirtualChat 伙伴正在说话"
        case .muted:return "麦克风已静音"
        case .paused:return "通话已暂停"
        }
    }
    func start(_ settings:VoiceCallConfiguration) {
        guard !active else{return}
        do {
            _=try ChatAPI.endpoint(settings.settings.baseURL)
            guard ModelSelection.validModel(settings.settings.model) else{throw CallError("请先选择有效的快速模型。")}
            _=try ModelSelection.checkedEffort(settings.settings.reasoningEffort)
            guard !settings.key.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else{throw CallError("API Key 含有无效字符。")}
            guard CallVolumePreference.valid(settings.volume) else{throw CallError("通话音量超出有效范围。")}
            let route=settings.ttsRoute
            if !route.local && !cloudTTS.configured(route) {
                throw CallError("请先在设置 → 语音配置所选 Google TTS。")
            }
            guard !route.local || ["e4","e6","custom"].contains(settings.voice) else{throw CallError("请选择有效的声库版本。")}
            if usesReusableAPI{
                apiClient?.close()
                apiClient=try CallStreamingAPI.Client(settings:settings.settings,apiKey:settings.key)
            }
        }catch{apiClient?.close();apiClient=nil;warning=error.localizedDescription;return}
        if !settings.ttsRoute.local {releaseWarmVoice()}
        prefetchGate.resetPrediction()
        recentTimings.removeAll();timingAttemptCounts.removeAll();timingPlaybackCounts=CallTimingPlaybackCounts()
        generation=UUID();history=[];pendingTurn=nil;pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0;heardText="";replyText="";currentSentence="";captionRunID=nil;currentSentenceDuration=nil;latestLatency=nil;latency=nil;shortSpeechCache.removeAll();shortSpeechOrder.removeAll();config=settings;muted=false;warning="";retry.reset()
        setComputerUseEnabled(settings.computerUseEnabled)
        if computerUseEnabled{computerCoordinator?.refresh()}
        if useCallCues{
            if LocalASREnginePreference.usesLocal,LocalASRSession.isProbeAvailable,
               UserDefaults.standard.object(forKey:"studio.call.duplexBarge.v1") as? Bool != false{
                LocalASRSession.setDuplexCallActive(true)
            }else{LocalASRSession.setCallActive(true)}
            activityToken=ProcessInfo.processInfo.beginActivity(options:[.userInitiated,.idleSystemSleepDisabled],reason:"VirtualChat active voice call")
        }
        connect()
    }
    private func connect(){
        guard active,let cfg=config else{return}
        phase = .connecting;started=nil
        // ASR and voicebank load concurrently, without starting microphone input.
        if useCallCues{LocalASRSession.prewarm();callAudio.beginDialing(volume:RingVolume.load(inheriting:cfg.volume))}
        guard usesDefaultSynthesis || warmupOverride != nil else{started=Date();listen();return}
        let id=UUID();generation=id
        prepareVoiceIfNeeded()
        job=Task{[weak self] in
            guard let self else{return}
            do{
                if let warmupOverride{try await warmupOverride()}
                else if cfg.ttsRoute.local{
                    guard let session=fastVoice else{throw CallError("声库尚未就绪。")}
                    do{try await session.waitUntilReady(timeout:90)}
                    catch is CancellationError{throw CancellationError()}
                    catch{
                        // The older offline renderer may be usable even if the
                        // persistent worker is unsupported. Confirm with one
                        // local synthetic probe before connecting.
                        let warm=try await session.synthesize(text:"你好。",timeout:90,lowLatency:true)
                        try? FileManager.default.removeItem(at:warm)
                        warning="已使用备用本地声库推理。"
                    }
                }
                guard self.active,self.generation==id,!Task.isCancelled else{return}
                started=Date()
                if useCallCues{
                    callAudio.connected(volume:min(1,cfg.volume))
                    // Keep the short local pickup click outside microphone capture.
                    try await Task.sleep(for:.milliseconds(300))
                }
                guard active,generation==id,!Task.isCancelled else{return}
                job=nil;listen()
            }catch{
                guard self.active,self.generation==id,!Task.isCancelled else{return}
                job=nil;callAudio.stop();pause("声库预热失败："+error.localizedDescription,stage:.voice)
            }
        }
    }
    private func trackSpeechFile(_ file:URL){
        speechFiles.insert(file);prefetchGate.preparedChanged(speechFiles.count)
    }
    private func removeSpeechFile(_ file:URL){
        if speechFiles.remove(file) != nil{try? FileManager.default.removeItem(at:file)}
        prefetchGate.preparedChanged(speechFiles.count)
    }
    private func clearSpeechFiles(){
        for file in speechFiles{try? FileManager.default.removeItem(at:file)}
        speechFiles.removeAll();prefetchGate.preparedChanged(0)
    }
    private func finishBargeCapture(){
        retainedBargeWatchdog?.cancel();retainedBargeWatchdog=nil
        bargeCaptureID=nil;bargeRunning=false;duplexBargeRoute=false
        verifiedDuplexText=nil;duplexProbeActive=false;duplexPlaybackEnded=false
        captureEcho=[];prefetchGate.speechChanged(false)
    }
    private func stopBarge(){
        bargeRetry?.cancel();bargeRetry=nil
        let wasRunning=bargeRunning
        // Invalidate callback identity before stopping the local input. A late
        // pending partial/final from this capture can never reach a new turn.
        finishBargeCapture()
        if wasRunning{listener.stop()}
        bargeAccepted=false
    }
    private func resetEcho(){
        currentlyPlayingEcho="";recentSpokenEcho=[];recentEchoExpires=nil;captureEcho=[]
    }
    private func playbackFinished(_ sentence:String){
        let normalized=Self.echoText(sentence)
        if !normalized.isEmpty{
            recentSpokenEcho.append(normalized);recentSpokenEcho=Array(recentSpokenEcho.suffix(2))
            recentEchoExpires=ContinuousClock.now.advanced(by:.milliseconds(1400))
        }
        currentlyPlayingEcho=""
    }
    private func liveEchoTexts()->[String]{
        let recent=recentEchoExpires.map{ContinuousClock.now<$0} == true ? recentSpokenEcho:[]
        let current=currentlyPlayingEcho
        let all=recent+(current.isEmpty ? []:[current])
        return all + (all.count>1 ? [all.joined()]:[])
    }
    private func rememberEcho(){
        if duplexPlaybackEnded && listener.freshPostPlaybackUtterance{captureEcho=[];return}
        for text in liveEchoTexts() where !captureEcho.contains(text){captureEcho.append(String(text.prefix(360)))}
        captureEcho=Array(captureEcho.suffix(6))
    }
    private func isPlaybackEcho(_ candidate:String,includeCaptured:Bool)->Bool{
        let input=Self.echoText(candidate)
        guard !input.isEmpty else{return true}
        // Acoustic proof of a NEW utterance after playback and a silence
        // boundary overrides text-only similarity. The user can repeat the
        // last words of an answer without being mistaken for the loudspeaker.
        // A phrase spanning playback (including stale callbacks) still
        // goes through the original strict echo filter.
        if duplexPlaybackEnded && listener.freshPostPlaybackUtterance{return false}
        let output=liveEchoTexts()+(includeCaptured ? captureEcho:[])
        // Compare only text actually audible recently, not the model's
        // unspoken streamed reply. A user may quote part of playback and add a
        // new instruction; don't reject that genuine longer utterance.
        return output.contains{heard in
            guard !heard.isEmpty else{return false}
            if heard.contains(input){return true}
            return input.count>=4 && input.contains(heard) && (input.count-heard.count)<=2
        }
    }
    private func recordInterrupted(){
        if let turn=pendingTurn{
            history.append(turn)
            let spoken=pendingSegments.prefix(completedSpeechSegments).joined(separator:" ")
            if !spoken.isEmpty{history.append(.init(role:"assistant",content:spoken))}
            history=Array(history.suffix(24))
        }
    }
    private static func echoText(_ value:String)->String{
        String(ASRNumberFormatter.normalize(value).lowercased().unicodeScalars.filter{CharacterSet.alphanumerics.contains($0)})
    }
    // Only a complete, verified utterance may enter the next request. Keep
    // computer approvals interruptible even while waiting for a response.
    private var waitingForFirstAudio:Bool {
        pendingTurn != nil && computerTurnGeneration == nil && computerApproval == nil &&
            completedSpeechSegments==0 && (phase == .thinking || phase == .synthesizing)
    }
    private func takeSpeech(appending text:String = "")->String {
        let combined=[queuedSpeech,text].filter{!$0.isEmpty}.joined(separator:"\n")
        queuedSpeech=""
        return combined
    }
    private func enqueueSupplement(_ text:String,id:UUID){
        if queuedSpeech.isEmpty{firstSupplementAt = .now}
        queuedSpeech=[queuedSpeech,text].filter{!$0.isEmpty}.joined(separator:"\n")
        // The previous capture has delivered its final. Rearm only the
        // microphone, without changing the in-flight request or generation.
        monitorBarge(id)
    }
    private func monitorBarge(_ id:UUID){
        guard active,!muted,generation==id,!bargeRunning,!bargeAccepted else{return}
        let captureID=UUID()
        var beganWhileWaiting=false
        var legacySupplement=false
        bargeCaptureID=captureID;bargeRunning=true
        duplexBargeRoute=false;verifiedDuplexText=nil;duplexProbeActive=false;captureEcho=[]
        let started=listener.startDuplexBargeIn(ready:{[weak self] in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID else{return}
            self.duplexBargeRoute=self.listener.usesDuplexBarge
        },shouldConfirm:{[weak self] candidate in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID,!self.muted,!self.bargeAccepted else{return false}
            // Probe verification is local only. No generation mutation,
            // playback stop, or API request occurs here.
            self.rememberEcho()
            let confirmed = !self.isPlaybackEcho(candidate,includeCaptured:true)
            if confirmed{self.timing(.probeConfirmed,id:id)}
            return confirmed
        },activityChanged:{[weak self] candidate in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID,!self.muted,!self.bargeAccepted else{return}
            guard let candidate,!Self.echoText(candidate).isEmpty else{
                if self.verifiedDuplexText==nil{beganWhileWaiting=false}
                if self.duplexProbeActive{self.timing(.probeInactive,id:id)}
                self.duplexProbeActive=false;self.prefetchGate.speechChanged(false);return
            }
            if !self.duplexProbeActive,self.duplexPlaybackEnded,self.liveEchoTexts().isEmpty{
                self.captureEcho=[]
            }
            self.rememberEcho()
            let human = !self.isPlaybackEcho(candidate,includeCaptured:true)
            if human && !self.duplexProbeActive{beganWhileWaiting=self.waitingForFirstAudio}
            if human != self.duplexProbeActive{self.timing(human ? .probeActive:.probeInactive,id:id)}
            self.duplexProbeActive=human
            // A candidate can only throttle *future* speculative synthesis;
            // already-playing audio and active local/remote tasks are untouched.
            self.prefetchGate.speechChanged(human)
        },detected:{[weak self] candidate in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID,!self.muted,!self.bargeAccepted else{return false}
            let input=Self.echoText(candidate)
            guard !input.isEmpty else{return false}
            if self.duplexBargeRoute || self.listener.usesDuplexBarge{
                // Full-model verified final, still wait for matching result
                // delivery. A detector callback alone must not stop audio.
                self.duplexBargeRoute=true
                guard !self.isPlaybackEcho(candidate,includeCaptured:true) else{return false}
                beganWhileWaiting = beganWhileWaiting || self.waitingForFirstAudio
                self.verifiedDuplexText=input;self.timing(.fullFinal,id:id)
                return true
            }
            // Explicit off setting, Apple, or unavailable local probe keeps
            // the previous single-stage behavior as a safe fallback.
            let output=Self.echoText(self.currentSentence)
            let nearby=Self.echoText(self.replyText)
            if !output.isEmpty && (output.contains(input) || (input.count>=4 && input.contains(output))){return false}
            if self.phase == .speaking && !nearby.isEmpty && nearby.contains(input){return false}
            if self.waitingForFirstAudio{legacySupplement=true;return true}
            self.bargeAccepted=true;self.recordInterrupted();self.cancelComputerTurn()
            self.prefetchGate.end()
            if self.renderingTask != nil{self.fastVoice?.armTurnDiscard()}
            self.job?.cancel();self.job=nil;self.streamingTask?.cancel();self.renderingTask?.cancel()
            self.player.stop();self.clearSpeechFiles();self.resetEcho()
            self.pendingTurn=nil;self.pendingAnswer=nil;self.pendingSegments=[];self.completedSpeechSegments=0
            self.currentSentence="";self.captionRunID=nil;self.currentSentenceDuration=nil;self.replyText="";self.phase = .listening;self.warning=""
            return true
        },result:{[weak self] text in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID,!self.muted else{return}
            let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
            let isDuplex=self.duplexBargeRoute || self.listener.usesDuplexBarge
            if isDuplex{
                // Require a matching full final, not an accepted provisional
                // probe, and recheck echo against actual recently played text.
                let verified=self.verifiedDuplexText != nil && self.verifiedDuplexText==Self.echoText(clean)
                let accepted=verified && !self.isPlaybackEcho(clean,includeCaptured:true)
                let origin:CallTimingOrigin = !self.queuedSpeech.isEmpty ? .supplement : (self.pendingTurn == nil ? .spoken : .interruption)
                self.finishBargeCapture()
                if accepted,beganWhileWaiting,self.pendingTurn != nil,self.computerTurnGeneration==nil{
                    self.enqueueSupplement(clean,id:id)
                }else if accepted{self.commitDuplexBarge(self.takeSpeech(appending:clean),id:id,origin:origin)}
                else{self.resumeAfterUnacceptedBarge(id)}
            }else{
                let accepted=self.bargeAccepted
                self.finishBargeCapture();self.bargeAccepted=false
                if legacySupplement,self.pendingTurn != nil,!self.isPlaybackEcho(clean,includeCaptured:true){
                    self.enqueueSupplement(clean,id:id)
                }else if accepted{
                    if clean.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains){let origin:CallTimingOrigin=self.queuedSpeech.isEmpty ? .interruption : .supplement;self.respond(self.takeSpeech(appending:clean),origin:origin)}
                    else{self.listen()}
                }else{self.resumeAfterUnacceptedBarge(id)}
            }
        },failed:{[weak self] _ in
            guard let self,self.active,self.generation==id,self.bargeCaptureID==captureID else{return}
            let accepted=self.bargeAccepted
            self.finishBargeCapture();self.bargeAccepted=false
            if accepted{
                self.warning="刚才的语音未完整识别，已准备重新连接。"
                self.listen()
            }else{self.resumeAfterUnacceptedBarge(id)}
        })
        if bargeCaptureID==captureID,generation==id{
            bargeRunning=started
            if started{duplexBargeRoute=listener.usesDuplexBarge}
            else{finishBargeCapture()}
        }
    }
    private func commitDuplexBarge(_ final:String,id:UUID,origin:CallTimingOrigin){
        guard active,!muted,generation==id,final.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains) else{return}
        // The sole commit path. If AI already finished, history is already
        // committed and pendingTurn is nil; never append that turn twice.
        bargeAccepted=true;timing(.commit,id:id)
        if pendingTurn != nil{recordInterrupted();cancelComputerTurn()}
        // Arm only a genuinely running speculative resident render. Old audio
        // remains private and is discarded. Remote generation is cancelled now,
        // not after the optional bounded TTS drain.
        if renderingTask != nil{fastVoice?.armTurnDiscard()}
        generation=UUID();prefetchGate.end()
        job?.cancel();job=nil;streamingTask?.cancel();streamingTask=nil;renderingTask?.cancel();renderingTask=nil
        player.stop();clearSpeechFiles();resetEcho()
        pendingTurn=nil;pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0
        currentSentence="";captionRunID=nil;currentSentenceDuration=nil;replyText="";phase = .listening;warning=""
        bargeAccepted=false
        respond(final,origin:origin)
    }
    private func resumeAfterUnacceptedBarge(_ id:UUID){
        guard active,generation==id,!muted else{return}
        if pendingTurn==nil{listen()}
        else{scheduleBarge(id)}
    }
    private func scheduleBarge(_ id:UUID){
        bargeRetry?.cancel()
        bargeRetry=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(350))}catch{return}
            guard let self,self.generation==id,self.active,!self.muted,!self.bargeAccepted,self.pendingTurn != nil else{return}
            self.monitorBarge(id)
        }
    }
    /// If the final user utterance spans the last AI WAV, keep the same probe
    /// and pre-roll instead of stopping/restarting the mic. The listener can
    /// now accept ordinary short words as playback is over; the fallback
    /// watchdog is longer than a normal full-recognition window.
    private func resumeListeningAfterPlayback(_ id:UUID){
        guard active,generation==id else{return}
        // History already includes the entire spoken answer. Send the queued
        // lines together exactly once, in the order the user spoke them.
        if !muted,!queuedSpeech.isEmpty{respond(takeSpeech(),origin:.supplement);return}
        if !muted,bargeRunning,duplexBargeRoute,listener.canContinueAfterPlayback{
            let capture=bargeCaptureID
            duplexPlaybackEnded=true;phase = .listening;timing(.retainCapture,id:id);listener.playbackEnded()
            guard active,generation==id,bargeCaptureID==capture else{return}
            retainedBargeWatchdog?.cancel()
            retainedBargeWatchdog=Task{[weak self] in
                do{try await Task.sleep(for:.seconds(45))}catch{return}
                guard let self,self.active,self.generation==id,self.bargeCaptureID==capture,self.pendingTurn==nil,!self.muted else{return}
                self.listen()
            }
        }else{listen()}
    }
    private func listen() {
        guard active else{return}
        retryTask?.cancel();retryTask=nil;stopBarge();prefetchGate.end();resetEcho()
        if muted {phase = .muted;return}
        let id=UUID();generation=id;listenReadyAt=nil
        phase = .connecting;recognitionHelp=nil
        listener.start(ready:{[weak self] in
            guard let self,self.generation==id,self.active,!self.muted else{return}
            self.listenReadyAt=ContinuousClock.now;self.phase = .listening
            if self.warning.hasPrefix("语音识别暂时中断"){self.warning=""}
            self.prepareVoiceIfNeeded()
        },result:{[weak self] value in
            guard let self,self.generation==id,self.active,!self.muted else{return}
            let text=value.trimmingCharacters(in:.whitespacesAndNewlines)
            if text.isEmpty || !text.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains){
                self.restartAfterSilence()
            }else{self.retry.reset();self.respond(text)}
        },failed:{[weak self] failure in
            guard let self,self.generation==id,self.active,!self.muted else{return}
            if failure.noSpeech {self.restartAfterSilence()}
            else if failure.recoverable{self.recover(failure)}
            else{self.pause(failure.message,help:failure.help)}
        })
    }
    /// Open the local model while the user enters the call page. Transfer a
    /// matching resident chat worker instead of paying the model load twice.
    func primeVoice(version:String,profile:CustomVoiceProfile?,reused:CallVoiceSession?=nil){
        let selected=version=="custom" ? profile:nil
        guard usesDefaultSynthesis,["e4","e6","custom"].contains(version),version != "custom" || selected != nil else{reused?.close();return}
        if let reused{
            releaseWarmVoice();fastVoice=reused;warmVersion=version;warmProfile=selected;reused.setCallActive(active);return
        }
        if let fastVoice,warmVersion==version,warmProfile==selected{fastVoice.setCallActive(active);return}
        releaseWarmVoice()
        let session=CallVoiceSession(version:version,profile:selected,fast:true)
        fastVoice=session;warmVersion=version;warmProfile=selected;session.setCallActive(active);session.prewarm()
    }
    func takeIdleWarmVoice(version:String,profile:CustomVoiceProfile?)->CallVoiceSession? {
        guard !active else{return nil}
        let selected=version=="custom" ? profile:nil
        guard warmVersion==version,warmProfile==selected else{releaseWarmVoice();return nil}
        let session=fastVoice;fastVoice=nil;warmVersion="";warmProfile=nil;session?.setCallActive(false);return session
    }
    func discardIdleWarmVoice(){if !active{releaseWarmVoice()}}
    private func prepareVoiceIfNeeded(){
        guard active,let cfg=config,cfg.ttsRoute.local else{return}
        primeVoice(version:cfg.voice,profile:cfg.profile)
    }
    private func releaseWarmVoice(){fastVoice?.setCallActive(false);fastVoice?.close();fastVoice=nil;warmVersion="";warmProfile=nil}
    private func restartAfterSilence(){
        guard active,!muted else{return}
        let id=UUID();generation=id;listener.stop();listenReadyAt=nil
        retry.reset();retryTask?.cancel();warning="";phase = .connecting
        retryTask=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(350))}catch{return}
            guard let self,self.generation==id,self.active,!self.muted else{return}
            self.retryTask=nil;self.listen()
        }
    }
    private func recover(_ failure:CallListenFailure){
        guard active,!muted else{return}
        let stable=listenReadyAt.map{$0.duration(to:ContinuousClock.now)>=stableInterval} ?? false
        let id=UUID();generation=id;listener.stop();listenReadyAt=nil
        retryTask?.cancel();retryTask=nil
        let delay:Duration
        if let next=retry.next(stable:stable){delay=next}
        else if continuousRecovery{
            // A live call never silently abandons the local recognizer after
            // transient errors. Retry with a bounded cooldown until hangup;
            // explicit permission denial still stops and asks the user.
            retry.reset();delay=recoveryCooldown
            warning="语音识别暂时中断，正在持续重新连接。"
        }else{
            pause("连续多次无法恢复语音识别。"+failure.message+" 请检查麦克风或轻点继续。");return
        }
        phase = .recovering
        if failure.interruptedSpeech{warning="刚才的语音未完整识别，恢复后请重复一下。"}
        else if warning.hasPrefix("连续多次"){warning=""}
        retryTask=Task{[weak self] in
            do{try await Task.sleep(for:delay)}catch{return}
            guard let self,self.generation==id,self.active,!self.muted,!Task.isCancelled else{return}
            self.retryTask=nil;self.listen()
        }
    }
    private func pause(_ error:String,stage:FailureStage = .recognition,help:CallSpeechHelp?=nil){
        cancelComputerTurn();generation=UUID();prefetchGate.end();retryTask?.cancel();retryTask=nil;listenReadyAt=nil
        stopBarge();listener.stop();player.stop();captionRunID=nil;currentSentenceDuration=nil;phase = .paused;warning=error;failureStage=stage;recognitionHelp=help
        if stage == .recognition {releaseWarmVoice()}
    }
    func finishListening(){guard active,!muted,phase == .listening else{return};listener.finish()}
    static func speakable(_ answer:String)->String{
        CallSpeechSegmenter.spokenText(answer)
    }
    /// Keyboard input is an explicit turn, including when the microphone is muted.
    /// Fence all old input/output callbacks before the new request, without
    /// creating a short-lived microphone session between turns.
    @discardableResult func submitTypedTurn(_ draft:String)->Bool {
        guard active,started != nil else{return false}
        let text=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=4000 else{return false}
        cancelCurrentTurn()
        recognitionHelp=nil
        respond(text,origin:.typed)
        return true
    }
    private func respond(_ text:String,origin:CallTimingOrigin = .spoken) {
        let typed=origin == .typed
        guard active else{return}
        // One call request per finalized turn; completed sentences are separated
        // in the input instead of sending unstable partial ASR revisions.
        let segmented=typed ? text : Self.sentencePieces(text,flush:true).pieces.joined(separator:"\n")
        let now=ContinuousClock.now
        let wait=origin == .supplement ? firstSupplementAt?.duration(to:now) : nil
        firstSupplementAt=nil;didMeasureFirstPlayback=false
        timingAttemptCounts[origin,default:0]+=1
        latency=CallLatencyTrace(endpoint:origin == .spoken ? listener.lastFinalizedSpeechTail : nil,now:now,origin:origin,queueWait:wait)
        latestLatency=nil
        lastInputWasTyped=typed;heardText=text;replyText="";currentSentence="";captionRunID=nil;currentSentenceDuration=nil;pendingTurn=ChatMessage(role:"user",content:segmented.isEmpty ? text:segmented);pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0
        runPending()
    }
    // Sentence punctuation is honored. Long unpunctuated text is bounded to
    // prevent stalled speech and pathological model output.
    static func sentencePieces(_ input:String,flush:Bool)->(pieces:[String],remainder:String){
        var parts=[String](),tail=""
        let terminal=Set("。！？!?；;\n")
        for ch in input {
            tail.append(ch)
            if terminal.contains(ch) || (ch=="." && tail.count>=4 && !tail.hasSuffix("...")) || (tail.count>=42 && (ch.isWhitespace || ch.unicodeScalars.contains(where:{$0.value>0x2E80}))) || tail.count>=80{
                let clean=tail.trimmingCharacters(in:.whitespacesAndNewlines)
                if !clean.isEmpty{parts.append(clean)}
                tail=""
            }
        }
        if flush,!tail.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty{parts.append(tail.trimmingCharacters(in:.whitespacesAndNewlines));tail=""}
        return(parts,tail)
    }
    static func streamingPieces(_ input:String,first:Bool,flush:Bool)->(pieces:[String],remainder:String){
        var segmenter=CallSpeechSegmenter(first:first)
        let raw=segmenter.consume(input,final:flush,settled:true)
        return(raw.map{$0.trimmingCharacters(in:.whitespacesAndNewlines)}.filter{!$0.isEmpty},segmenter.tail)
    }
    private func cacheAudio(_ file:URL,for sentence:String){
        guard usesDefaultSynthesis,sentence.count<=30,
              let size=(try? file.resourceValues(forKeys:[.fileSizeKey]))?.fileSize,size>0,size<=768*1024,
              let data=try? Data(contentsOf:file),data.count<=768*1024 else{return}
        shortSpeechOrder.removeAll{$0==sentence};shortSpeechOrder.append(sentence);shortSpeechCache[sentence]=data
        while shortSpeechOrder.count>8 || shortSpeechCache.values.reduce(0,{$0+$1.count})>4*1024*1024{
            if !shortSpeechOrder.isEmpty{shortSpeechCache.removeValue(forKey:shortSpeechOrder.removeFirst())}else{break}
        }
    }
    private func renderSentence(_ sentence:String,config:VoiceCallConfiguration,id:UUID,speculative:Bool) async throws -> URL{
        let route=config.ttsRoute
        if !route.local {
            // Entire sentence is rendered privately before handing ONE WAV to the player.
            // No playback, ASR or conversation-model request is retried by this branch.
            let rendered=try await StudioTTSRoute.renderUnplayed(
                current:{try self.ensureLiveTurn(id)},
                cloud:{try await self.cloudTTS.synthesize(sentence,route)},
                retryable:{GoogleTTSClient.isRetryable($0)},
                local:{
                    try self.ensureLiveTurn(id)
                    self.warning="Google TTS 不可用，本句改用本地声线。"
                    if !self.usesDefaultSynthesis {return try await self.synthesize(sentence,config.voice,config.profile)}
                    guard VoiceSetup.isReadyForVoice(config.voice,profile:config.profile) else {
                        throw CallError("Google TTS 未能生成本句，本地备用声库尚未安装或配置；请在语音设置中检查。")
                    }
                    self.primeVoice(version:config.voice,profile:config.profile)
                    guard let worker=self.fastVoice else {throw CallError("本地备用声库启动失败。")}
                    return try await worker.synthesize(text:sentence,timeout:90,lowLatency:true,speculative:speculative && self.duplexBargeRoute,privateCall:true)
                })
            trackSpeechFile(rendered.file);latency?.noteWave();return rendered.file
        }
        var last:Error=CallError("本机朗读失败。")
        if usesDefaultSynthesis,let data=shortSpeechCache[sentence]{
            try Task.checkCancellation()
            guard active,generation==id,!bargeAccepted else{throw CancellationError()}
            let temp=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-call-cache-"+UUID().uuidString+".wav")
            try data.write(to:temp,options:.withoutOverwriting)
            trackSpeechFile(temp);latency?.noteWave();return temp
        }
        for attempt in 0..<3{
            try Task.checkCancellation()
            guard active,generation==id,!bargeAccepted else{throw CancellationError()}
            do{
                let file:URL
                if usesDefaultSynthesis,let worker=fastVoice{file=try await worker.synthesize(text:sentence,timeout:90,lowLatency:true,speculative:speculative && duplexBargeRoute,privateCall:true)}
                else{file=try await synthesize(sentence,config.voice,config.profile)}
                if Task.isCancelled || generation != id || bargeAccepted{try? FileManager.default.removeItem(at:file);throw CancellationError()}
                trackSpeechFile(file);cacheAudio(file,for:sentence);latency?.noteWave();return file
            }catch is CancellationError{throw CancellationError()}
            catch{last=error;if attempt<2{try await Task.sleep(for:.milliseconds(160))}}
        }
        throw last
    }
    private func runPending(){
        guard let config,let turn=pendingTurn,active else{return}
        stopBarge();listener.stop();warning=""
        let id=UUID();generation=id;prefetchGate.begin(id)
        resetEcho()
        phase=pendingAnswer==nil ? .thinking:.synthesizing
        let persona=config.persona+"\n当前是实时语音通话。先直接回答，第一句尽量用四到六个字的完整短句，以句号或问号结尾。不要用空泛的应声或复述拖延。需要时再自然补充。使用自然中英文标点和停顿，不把一个词、数字或缩写拆开。自然口语，无 Markdown、代码、长列表或动作旁白。"
        let textStream=AsyncThrowingStream<String,Error>.makeStream()
        let audioStream=AsyncThrowingStream<(String,URL),Error>.makeStream()
        let fullMessages=Array(history.suffix(24))+[turn]
        let messages=CallPromptContext.forRequest(fullMessages)
        let savedSegments=Array(pendingSegments.dropFirst(completedSpeechSegments))
        let isRetry=pendingAnswer != nil
        let buffer=CallStreamingSentenceBuffer()
        if isRetry{latency=nil

            for part in savedSegments{textStream.continuation.yield(part)}
            textStream.continuation.finish()
        }else{
            streamingTask=Task{[weak self] in
                guard let self else{textStream.continuation.finish(throwing:CancellationError());return}
                defer{buffer.cancelSettle()}
                do{
                    let receive:@Sendable (String) async throws -> Void={[weak self] delta in
                        guard let self else{throw CancellationError()}
                        try await self.acceptDelta(delta,buffer:buffer,id:id,output:textStream.continuation)
                    }
                    self.timing(.requestStart,id:id)
                    let answer=try await self.requestTurnReply(config:config,messages:messages,persona:persona,id:id,receive:receive)
                    guard active,generation==id,!Task.isCancelled,!bargeAccepted else{throw CancellationError()}
                    // Finish any trailing fragment that lacks punctuation.
                    try acceptDelta("",buffer:buffer,id:id,output:textStream.continuation,flush:true)
                    guard !pendingSegments.isEmpty else{throw CallError("API 没有可朗读文字。")}
                    pendingAnswer=answer;replyText=answer;notifyReply(UUID())
                    textStream.continuation.finish()
                }catch{
                    // An interrupted API response may have an unsynthesized
                    // tail. Preserve already generated text for local replay;
                    // never repeat the network request after visible text.
                    if active,generation==id,!Task.isCancelled,!bargeAccepted,!replyText.isEmpty{
                        try? acceptDelta("",buffer:buffer,id:id,output:textStream.continuation,flush:true)
                    }
                    textStream.continuation.finish(throwing:error)
                }
            }
        }
        renderingTask=Task{[weak self] in
            guard let self else{audioStream.continuation.finish(throwing:CancellationError());return}
            do{
                for try await sentence in textStream.stream{
                    guard self.active,self.generation==id,!Task.isCancelled,!self.bargeAccepted else{throw CancellationError()}
                    // Event-driven demand/prefetch permits, no busy waiting.
                    // One current WAV plus at most one speculative WAV. A
                    // human probe can defer new ahead-of-play work briefly but
                    // cannot stall demand synthesis or stop current playback.
                    self.timing(.renderQueued,id:id)
                    let units=CallSpeechSegmenter.workloadUnits(sentence)
                    let cached=config.ttsRoute.local && self.usesDefaultSynthesis && self.shortSpeechCache[sentence] != nil
                    try await self.prefetchGate.wait(id,units:units,cached:cached)
                    guard self.active,self.generation==id,!Task.isCancelled,!self.bargeAccepted else{throw CancellationError()}
                    let speculative = !self.speechFiles.isEmpty
                    let pressure=self.duplexProbeActive
                    if self.phase != .speaking{self.phase = .synthesizing;self.currentSentence=sentence}
                    self.latency?.noteFirstRender(cached:cached)
                    self.timing(.renderStart,id:id)
                    let renderBegan=ProcessInfo.processInfo.systemUptime
                    let wav=try await self.renderSentence(sentence,config:config,id:id,speculative:speculative)
                    guard self.active,self.generation==id,!Task.isCancelled,!self.bargeAccepted else{
                        self.removeSpeechFile(wav);throw CancellationError()
                    }
                    self.prefetchGate.renderMeasured(units:units,pressure:pressure,seconds:ProcessInfo.processInfo.systemUptime-renderBegan,cached:cached)
                    self.timing(.renderReady,id:id)
                    audioStream.continuation.yield((sentence,wav))
                }
                audioStream.continuation.finish()
            }catch{audioStream.continuation.finish(throwing:error)}
        }
        monitorBarge(id)
        job=Task{[weak self] in
            guard let self else{return}
            do{
                for try await (sentence,file) in audioStream.stream{
                    guard active,generation==id,!Task.isCancelled,!bargeAccepted else{throw CancellationError()}
                    currentSentence=sentence
                    if let wav=try? AVAudioFile(forReading:file),wav.fileFormat.sampleRate>0{
                        currentSentenceDuration=Double(wav.length)/wav.fileFormat.sampleRate
                    }else{currentSentenceDuration=nil}
                    captionRunID=UUID();phase = .speaking;currentlyPlayingEcho=Self.echoText(sentence)
                    prefetchGate.playbackStarted(duration:currentSentenceDuration)
                    timing(.playStart,id:id)
                    do{try await player.play(file,volume:config.volume,onStart:{[weak self] instant in
                        guard let self,self.active,self.generation==id,!self.didMeasureFirstPlayback,let trace=self.latency else{return}
                        self.didMeasureFirstPlayback=true
                        let sample=trace.finish(instant)
                        self.recentTimings=Array(self.recentTimings.suffix(19))+[sample]
                        self.timingPlaybackCounts.record(sample)
                        if trace.origin == .spoken {self.latestLatency=sample}
                    })}
                    catch{timing(.playCancelled,id:id);removeSpeechFile(file);throw error}
                    timing(.playEnd,id:id)
                    // The old cancelled generation may finish its player await
                    // after the new one has already begun. Never mutate its
                    // captions or echo state.
                    guard active,generation==id,!Task.isCancelled,!bargeAccepted else{
                        try? FileManager.default.removeItem(at:file);throw CancellationError()
                    }
                    prefetchGate.playbackEnded()
                    removeSpeechFile(file);playbackFinished(sentence)
                    completedSpeechSegments+=1
                    phase = .synthesizing
                }
                guard active,generation==id,!Task.isCancelled,!bargeAccepted else{return}
                guard let answer=pendingAnswer else{throw CallError("API 没有返回完整回复。")}
                history=Array((fullMessages+[ChatMessage(role:"assistant",content:answer)]).suffix(24))
                job=nil;streamingTask=nil;renderingTask=nil;pendingTurn=nil;pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0;currentSentence="";captionRunID=nil;currentSentenceDuration=nil
                prefetchGate.end();clearSpeechFiles();resumeListeningAfterPlayback(id)
            }catch{
                guard active,generation==id,!Task.isCancelled,!bargeAccepted else{return}
                prefetchGate.end();streamingTask?.cancel();renderingTask?.cancel();streamingTask=nil;renderingTask=nil;job=nil
                clearSpeechFiles()
                // Do not resend a request that already produced visible tokens.
                if pendingAnswer==nil,!replyText.isEmpty{
                    buffer.cancelSettle()
                    // If synthesis failed before the provider finished, the
                    // remaining received text is still part of the exact
                    // local utterance; append it once for the user's retry.
                    let tail=buffer.segmenter.consume("",final:true,naturalBudget:prefetchGate.naturalClauseBudget).map(Self.speakable).filter{!$0.isEmpty}
                    pendingSegments.append(contentsOf:tail)
                    pendingAnswer=replyText
                }
                let stage:FailureStage=pendingAnswer==nil ? .api:.voice
                pause((stage == .api ? "API 回复失败：" : (config.ttsRoute.local ? "本机朗读失败：" : "语音朗读失败："))+error.localizedDescription,stage:stage)
            }
        }
    }
    private func callProvider(config:VoiceCallConfiguration,messages:[ChatMessage],persona:String,
                              receive:@escaping @Sendable (String) async throws -> Void) async throws -> String{
        if let client=apiClient{return try await client.reply(messages:messages,persona:persona,onDelta:receive)}
        return try await streamReply(config.settings,config.key,messages,persona,receive)
    }
    private func ensureLiveTurn(_ id:UUID)throws{
        try Task.checkCancellation()
        guard active,generation==id,!bargeAccepted else{throw CancellationError()}
    }
    private func emitComputerNotice(_ notice:String,id:UUID,
                                    receive:@escaping @Sendable (String) async throws -> Void)async throws->String{
        try ensureLiveTurn(id)
        try await receive(notice)
        try ensureLiveTurn(id)
        return notice
    }
    /// Person-selected app only. Ordinary conversations retain the exact old
    /// streaming path. Tool JSON is withheld and parsed only on complete output;
    /// each explicitly approved tool result stays within this temporary array
    /// and never enters stored conversational history or a different API.
    private func requestTurnReply(config:VoiceCallConfiguration,messages:[ChatMessage],persona:String,id:UUID,
                                  receive:@escaping @Sendable (String) async throws -> Void)async throws->String{
        guard computerUseEnabled else{
            return try await callProvider(config:config,messages:messages,persona:persona,receive:receive)
        }
        computerCoordinator?.refreshPermission()
        guard computerTrusted,let target=computerSelected,let computer=computerCoordinator else{
            // Opted in, but not yet explicitly scoped: no computer operation
            // may be implied. Reject tool envelopes without blocking normal
            // text streaming or inspecting any window.
            let gate=CallComputerReplyGate()
            let gated:@Sendable (String) async throws -> Void={delta in
                let text=await gate.consume(delta)
                if !text.isEmpty{try await receive(text)}
            }
            let suffix="\n当前尚未选择或授权任何本机应用，你不能调用电脑或声称已执行电脑操作。如用户提出此类请求，请自然引导其在通话页选择并授权应用；其他问题仍直接用口语回答，不输出工具 JSON。"
            let answer=try await callProvider(config:config,messages:messages,persona:persona+suffix,receive:gated)
            try ensureLiveTurn(id)
            switch gate.finish(answer){
            case .natural:return answer
            case .final(let text):return try await emitComputerNotice(text,id:id,receive:receive)
            default:return try await emitComputerNotice("还没有选择或授权本机应用，请先在通话页选择。",id:id,receive:receive)
            }
        }
        let endpoint=try ChatAPI.endpoint(config.settings.baseURL)
        computerTurnGeneration=id
        defer{
            if computerTurnGeneration==id{cancelComputerTurn()}
        }
        var temporary=messages
        var rounds=0
        while true{
            try ensureLiveTurn(id)
            guard computerUseEnabled,computerTrusted,computerSelected==target else{
                return try await emitComputerNotice("电脑操作已取消，未继续请求。",id:id,receive:receive)
            }
            let remaining=CallComputerProtocol.maxRounds-rounds
            let callPersona=persona+"\n"+CallComputerProtocol.instructions(for:target,remaining:remaining)
            let gate=CallComputerReplyGate()
            let answer:String
            do{
                let gated:@Sendable (String) async throws -> Void={ delta in
                    let visible=await gate.consume(delta)
                    if !visible.isEmpty{try await receive(visible)}
                }
                answer=try await callProvider(config:config,messages:temporary,persona:callPersona,receive:gated)
                try ensureLiveTurn(id)
            }catch{
                try ensureLiveTurn(id)
                // No repetition of an unclear or already initiated computer
                // operation, even if an API fails before delivering final text.
                if gate.sawCommand || (rounds>0 && replyText.isEmpty){
                    return try await emitComputerNotice("电脑操作流程未完成，已停下，没有重复发送请求。",id:id,receive:receive)
                }
                throw error
            }
            switch gate.finish(answer){
            case .natural:return answer
            case .final(let text):return try await emitComputerNotice(text,id:id,receive:receive)
            case .rejected:return try await emitComputerNotice("电脑操作请求格式无效或超出允许范围，没有执行。",id:id,receive:receive)
            case .tool(let instruction,let raw):
                guard rounds<CallComputerProtocol.maxRounds else{
                    return try await emitComputerNotice("这轮电脑操作次数已达上限，已停下，不再执行其他动作。",id:id,receive:receive)
                }
                do{
                    let outcome=try await computer.execute(instruction,expected:target,endpoint:endpoint)
                    try ensureLiveTurn(id)
                    switch outcome{
                    case .localNotice(let notice):return try await emitComputerNotice(notice,id:id,receive:receive)
                    case .feedback(let approved):
                        // Re-check the exact same selection before adding any
                        // approved screen data to the API request.
                        guard computerTurnGeneration==id,computerUseEnabled,computerSelected==target,computerTrusted else{
                            return try await emitComputerNotice("电脑操作已取消，未发送结果。",id:id,receive:receive)
                        }
                        rounds+=1
                        temporary.append(.init(role:"assistant",content:raw))
                        temporary.append(.init(role:"user",content:approved))
                    }
                }catch is CancellationError{
                    try ensureLiveTurn(id)
                    return try await emitComputerNotice("本次电脑操作已经取消。",id:id,receive:receive)
                }
            }
        }
    }
    private func acceptDelta(_ delta:String,buffer:CallStreamingSentenceBuffer,id:UUID,output:AsyncThrowingStream<String,Error>.Continuation,flush:Bool=false,settled:Bool=false)throws{
        guard active,generation==id,!Task.isCancelled,!bargeAccepted else{throw CancellationError()}
        buffer.cancelSettle()
        if !delta.isEmpty{
            // Visible answer only; ignore whitespace, markup and punctuation-only
            // chunks for the first useful text milestone. Never alter the fed text.
            if let trace=latency,trace.delta==nil,delta.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains){
                timing(.firstDelta,id:id);latency?.noteDelta()
            }
            replyText+=delta
        }
        // The API already has a bounded visible-text limit. Do not discard the
        // old 360-character tail; each natural phrase is bounded locally.
        let raw=buffer.segmenter.consume(delta,final:flush,settled:settled,naturalBudget:prefetchGate.naturalClauseBudget)
        for item in raw{
            let value=Self.speakable(item)
            if !value.isEmpty{latency?.noteClause();pendingSegments.append(value);output.yield(value)}
        }
        // Briefly coalesce trailing full-width punctuation/quotes/emoji across
        // network deltas. A server stall must not delay the first clear clause.
        if !flush,!settled,buffer.segmenter.hasSettlingBoundary{
            let delay=buffer.segmenter.settlingDelayMilliseconds
            buffer.settleTask=Task{[weak self,weak buffer] in
                do{try await Task.sleep(for:.milliseconds(delay))}catch{return}
                guard let self,let buffer,self.active,self.generation==id,!self.bargeAccepted else{return}
                buffer.settleTask=nil
                try? self.acceptDelta("",buffer:buffer,id:id,output:output,settled:true)
            }
        }
    }
    // Start the first natural clause promptly; synthesize the next clause
    // during playback rather than waiting for every word before the first sound.
    static func lowLatencySegments(_ text:String)->[String]{
        if text.count<=16{return [text]}
        let punctuation=Set("，。！？；、,.!?;")
        var result=[String](),part=""
        for ch in text{
            part.append(ch)
            let limit=result.isEmpty ? 16:28
            let minimum=result.isEmpty ? 5:9
            if (part.count>=minimum && punctuation.contains(ch)) || (part.count>=limit && (ch.isWhitespace || ch.unicodeScalars.contains(where:{$0.value>0x2E80}))) || part.count>=48{
                let ready=part.trimmingCharacters(in:.whitespacesAndNewlines);if !ready.isEmpty{result.append(ready)};part=""
            }
        }
        let tail=part.trimmingCharacters(in:.whitespacesAndNewlines);if !tail.isEmpty{result.append(tail)}
        // Tiny final punctuation/character tails should not cost an extra inference.
        if result.count>1,result.last!.count<=3{let tail=result.removeLast();result[result.count-1]+=tail}
        return result.isEmpty ? [text]:result
    }
    func toggleMute() {
        guard active else{return}
        muted.toggle()
        if started==nil{return}
        if muted{
            queuedSpeech="";firstSupplementAt=nil
            if bargeAccepted{interrupt();return}
            stopBarge()
            if [.listening,.connecting,.recovering].contains(phase){
                generation=UUID();retryTask?.cancel();retryTask=nil;listener.stop();listenReadyAt=nil;phase = .muted
            }
        }else if phase == .muted{retry.reset();warning="";listen()}
        else if pendingTurn != nil && [.thinking,.synthesizing,.speaking].contains(phase){monitorBarge(generation)}
    }
    func interrupt() {
        guard active,started != nil else{return}
        cancelCurrentTurn();listen()
    }
    private func cancelCurrentTurn(){
        queuedSpeech="";firstSupplementAt=nil
        if renderingTask != nil{fastVoice?.armTurnDiscard()}
        generation=UUID();recordInterrupted();cancelComputerTurn();prefetchGate.end();job?.cancel();job=nil;streamingTask?.cancel();streamingTask=nil;renderingTask?.cancel();renderingTask=nil
        retryTask?.cancel();retryTask=nil;stopBarge();listener.stop();player.stop();clearSpeechFiles()
        pendingTurn=nil;pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0;currentSentence="";captionRunID=nil;currentSentenceDuration=nil;retry.reset();warning=""
    }
    func resume(){
        guard active,phase == .paused else{return}
        retry.reset();warning=""
        if started==nil{connect()}
        else if pendingTurn != nil{runPending()}
        else{listen()}
    }
    func hangUp(){
        queuedSpeech="";firstSupplementAt=nil
        let cfg=config;cancelComputerTurn(clearSelection:true);generation=UUID();prefetchGate.end();prefetchGate.resetPrediction();job?.cancel();job=nil;streamingTask?.cancel();streamingTask=nil;renderingTask?.cancel();renderingTask=nil
        retryTask?.cancel();retryTask=nil;stopBarge();listener.stop();player.stop();retry.reset();listenReadyAt=nil;clearSpeechFiles()
        releaseWarmVoice();resetEcho()
        apiClient?.close();apiClient=nil
        if useCallCues{LocalASRSession.setCallActive(false)}
        if let token=activityToken{ProcessInfo.processInfo.endActivity(token);activityToken=nil}
        if useCallCues,let cfg{callAudio.hungUp(volume:min(1,cfg.volume))}else{callAudio.stop()}
        config=nil;history=[];pendingTurn=nil;pendingAnswer=nil;pendingSegments=[];completedSpeechSegments=0;heardText="";replyText="";currentSentence="";captionRunID=nil;currentSentenceDuration=nil;latestLatency=nil;latency=nil;shortSpeechCache.removeAll();shortSpeechOrder.removeAll();started=nil;muted=false;warning="";recognitionHelp=nil;phase = .idle
    }
}
@MainActor private final class CallStreamingSentenceBuffer{
    var segmenter=CallSpeechSegmenter()
    var settleTask:Task<Void,Never>?
    func cancelSettle(){settleTask?.cancel();settleTask=nil}
}

/// Content-free timing history, scoped to one active call/voice. Prefer
/// measurements from similar lexical load and overlap pressure; do not learn
/// from cache hits, aborted renders, provider latency or queued deferrals.
struct CallSynthesisPredictor{
    private struct Sample{let units:Int;let pressure:Bool;let seconds:Double}
    private var samples=[Sample]()
    var count:Int{samples.count}
    mutating func reset(){samples.removeAll(keepingCapacity:false)}
    mutating func record(units:Int,pressure:Bool,seconds:Double,cached:Bool){
        guard !cached,units>0,seconds.isFinite,seconds>=0.01,seconds<=45 else{return}
        samples.append(.init(units:units,pressure:pressure,seconds:seconds))
        if samples.count>32{samples.removeFirst(samples.count-32)}
    }
    func estimate(units:Int,pressure:Bool,cached:Bool=false)->Double{
        if cached{return 0.025}
        let n=max(1,min(1200,units))
        let prior=(0.46+0.042*Double(n))*(pressure ? 1.32:1)
        guard !samples.isEmpty else{return min(75,max(0.12,prior))}
        let same=samples.filter{$0.pressure==pressure}
        let source=same.isEmpty ? samples:same
        // Nearest lexical loads avoid using a long render to predict a tiny
        // greeting, or using a tiny greeting as a flat cost for a long clause.
        let nearest=source.sorted{abs($0.units-n)<abs($1.units-n)}.prefix(6)
        let predictions=nearest.map{sample -> Double in
            let baseline=min(0.32,sample.seconds*0.50)
            let variable=max(0.003,(sample.seconds-baseline)/Double(max(1,sample.units)))
            let scaled=baseline+variable*Double(n)
            let factor=sample.pressure == pressure ? 1.0:(pressure ? 1.28:0.85)
            return scaled*factor
        }.sorted()
        let upper=predictions[min(predictions.count-1,Int(Double(predictions.count-1)*0.75))]
        // A single unusual success is weak evidence; retain a fraction of the
        // conservative prior until a few representative renders are known.
        let blend=nearest.count>=3 ? upper*1.10:max(upper*1.12,prior*0.70)
        return min(75,max(0.06,blend))
    }
}

/// One current WAV and at most one next prepared WAV. Only speculative work
/// may be deferred during a lexical user probe. A run-time watermark compares
/// the actual playback runway with matching historical synthesis cost and
/// admits the next render immediately when continuity would otherwise suffer.
@MainActor final class CallDuplexPrefetchGate{
    struct Stats:Equatable{
        var blockedSpeculative=0
        var deadlinePromotions=0
        var demandPromotions=0
        var lowWaterPromotions=0
        var unknownRunwayPromotions=0
        var maximumWaitMS=0
        var peakPrepared=0
        var predictionSamples=0
        var lastPredictedMS=0
    }
    private struct Waiter{
        let id:UUID
        let generation:UUID
        let units:Int
        let cached:Bool
        let continuation:CheckedContinuation<Void,Error>
        var startedThrottle:ContinuousClock.Instant?
    }
    private struct PlaybackWindow{
        let started:ContinuousClock.Instant
        let duration:Double
    }
    private var generation:UUID?
    private var prepared=0
    private var speech=false
    private var playback:PlaybackWindow?
    private var waiter:Waiter?
    private var timer:Task<Void,Never>?
    private var timerDeadline:ContinuousClock.Instant?
    private var predictor=CallSynthesisPredictor()
    private let maximumDeferral:Duration
    private let safetyMargin:Double
    private(set) var stats=Stats()
    init(maximumDeferral:Duration = .milliseconds(220),safetyMargin:Double=0.10){
        self.maximumDeferral=maximumDeferral;self.safetyMargin=max(0,min(0.5,safetyMargin))
    }
    func resetPrediction(){predictor.reset()}
    func begin(_ id:UUID){
        end();generation=id;prepared=0;speech=false;stats=Stats();stats.predictionSamples=predictor.count
    }
    func end(){
        generation=nil;prepared=0;speech=false;playback=nil
        resolve(allowed:false)
    }
    func preparedChanged(_ count:Int){
        prepared=max(0,count);stats.peakPrepared=max(stats.peakPrepared,prepared);evaluate()
    }
    func speechChanged(_ active:Bool){
        speech=active;evaluate()
    }
    func playbackStarted(duration:TimeInterval?){
        if let duration,duration.isFinite,duration>0{playback=PlaybackWindow(started:.now,duration:duration)}
        else{playback=nil}
        evaluate()
    }
    func playbackEnded(){playback=nil;evaluate()}
    func renderMeasured(units:Int,pressure:Bool,seconds:Double,cached:Bool){
        predictor.record(units:units,pressure:pressure,seconds:seconds,cached:cached)
        stats.predictionSamples=predictor.count;evaluate()
    }
    private func seconds(_ duration:Duration)->Double{
        let c=duration.components
        return Double(c.seconds)+Double(c.attoseconds)/1e18
    }
    private var runway:Double?{
        guard let playback else{return nil}
        return max(0,playback.duration-seconds(playback.started.duration(to:.now)))
    }
    /// Lower the *natural punctuation* target only when current audio is
    /// short. The segmenter still preserves words and never invents breaks.
    var naturalClauseBudget:Int?{
        guard let runway,runway<2.8 else{return nil}
        for units in [24,20,16,12] where predictor.estimate(units:units,pressure:speech)+safetyMargin<runway{return units}
        return 10
    }
    private func estimated(_ units:Int,_ cached:Bool)->Double{
        let predicted=predictor.estimate(units:units,pressure:speech,cached:cached)
        stats.lastPredictedMS=Int((predicted*1000).rounded())
        return predicted
    }
    private func isLowWater(_ prediction:Double)->Bool{
        guard let runway else{return true}
        return runway<=prediction+safetyMargin
    }
    private func countLowWater(){
        stats.lowWaterPromotions+=1
        if runway==nil{stats.unknownRunwayPromotions+=1}
    }
    func wait(_ id:UUID,units:Int=12,cached:Bool=false)async throws{
        try Task.checkCancellation()
        guard generation==id else{throw CancellationError()}
        if prepared<2{
            if !speech || prepared==0 || cached{return}
            if isLowWater(estimated(units,cached)){countLowWater();return}
        }
        let token=UUID()
        try await withTaskCancellationHandler{
            try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<Void,Error>) in
                guard !Task.isCancelled,generation==id,waiter==nil else{continuation.resume(throwing:CancellationError());return}
                waiter=Waiter(id:token,generation:id,units:units,cached:cached,continuation:continuation)
                evaluate()
            }
        }onCancel:{
            Task{@MainActor [weak self] in
                guard self?.waiter?.id==token else{return};self?.resolve(allowed:false)
            }
        }
        try Task.checkCancellation()
        guard generation==id else{throw CancellationError()}
    }
    private func evaluate(){
        guard let wait=waiter else{return}
        guard generation==wait.generation else{resolve(allowed:false);return}
        guard prepared<2 else{cancelTimer();return}
        if !speech || wait.cached{resolve(allowed:true);return}
        if prepared==0{
            if wait.startedThrottle != nil{stats.demandPromotions+=1}
            resolve(allowed:true);return
        }
        let prediction=estimated(wait.units,wait.cached)
        if isLowWater(prediction){countLowWater();resolve(allowed:true);return}
        let now=ContinuousClock.now
        if wait.startedThrottle==nil{waiter?.startedThrottle=now;stats.blockedSpeculative+=1}
        let elapsed=seconds((waiter?.startedThrottle ?? now).duration(to:now))
        let allowed=max(0,seconds(maximumDeferral)-elapsed)
        if allowed<=0.001{stats.deadlinePromotions+=1;resolve(allowed:true);return}
        // Wake at the earlier of max deferral or the actual watermark
        // crossing. Other events also re-evaluate and can shorten this timer.
        let delay=max(0.001,min(allowed,(runway ?? 0)-prediction-safetyMargin))
        let when=now.advanced(by:.seconds(delay))
        if let old=timerDeadline,old<=when{return}
        cancelTimer();timerDeadline=when
        let token=wait.id
        timer=Task{[weak self] in
            do{try await Task.sleep(until:when,clock:.continuous)}catch{return}
            guard let self,self.waiter?.id==token else{return}
            self.timer=nil;self.timerDeadline=nil;self.evaluate()
        }
    }
    private func cancelTimer(){timer?.cancel();timer=nil;timerDeadline=nil}
    private func resolve(allowed:Bool){
        cancelTimer()
        guard let wait=waiter else{return}
        waiter=nil
        if let throttle=wait.startedThrottle{
            let ms=Int((seconds(throttle.duration(to:.now))*1000).rounded())
            stats.maximumWaitMS=max(stats.maximumWaitMS,ms)
        }
        if allowed{wait.continuation.resume()}else{wait.continuation.resume(throwing:CancellationError())}
    }
}
