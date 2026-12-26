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
private final class CallAudioActivity:@unchecked Sendable{
    private let lock=NSLock()
    private var lastAudible:ContinuousClock.Instant?
    private var firstAudible:ContinuousClock.Instant?
    var quietFor:Duration? {lock.lock();defer{lock.unlock()};return lastAudible.map{$0.duration(to:ContinuousClock.now)}}
    var speechElapsed:Duration?{lock.lock();defer{lock.unlock()};return firstAudible.map{$0.duration(to:ContinuousClock.now)}}
    func observe(_ buffer:AVAudioPCMBuffer){
        guard let channel=buffer.floatChannelData?[0],buffer.frameLength>0 else{return}
        var energy:Float=0;var n:Float=0
        for i in stride(from:0,to:Int(buffer.frameLength),by:8){let x=channel[i];energy+=x*x;n+=1}
        if n>0,sqrt(energy/n)>0.018{
            lock.lock();let now=ContinuousClock.now;if firstAudible==nil{firstAudible=now};lastAudible=now;lock.unlock()
        }
    }
    func audibleRecently()->Bool{
        lock.lock();defer{lock.unlock()}
        return lastAudible.map{$0.duration(to:ContinuousClock.now) < .milliseconds(850)} ?? false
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
            return .blocked("系统听写或 Siri 已关闭（201）。打开系统设置的键盘 → 听写，开启并选择中文后再继续。",help:.dictation)
        case ("kLSRErrorDomain",102):
            return .blocked("中文本地语音识别资源尚未安装（102）。请在系统键盘的听写设置准备中文语言。",help:.dictation)
        case ("kAFAssistantErrorDomain",1700):
            return .blocked("未获得系统语音识别权限（1700）。请授权后继续。",help:.speechRecognition)
        case ("kAFAssistantErrorDomain",1110):
            return interruptedSpeech ? .transient("未能完成本轮语音识别。",interruptedSpeech:true) : .silent()
        default:return .transient("本机识别暂时中断（"+domain+" "+String(code)+"）。",interruptedSpeech:interruptedSpeech)
        }
    }
}
@MainActor protocol CallListening: AnyObject {
    func start(ready:@escaping ()->Void, result:@escaping (String)->Void, failed:@escaping(CallListenFailure)->Void)
    func stop()
    func finish()
}
extension CallListening{func finish(){}}
@MainActor final class CallSpeechListener: CallListening {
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
    private func beginFinalization(id:UUID,result:@escaping(String)->Void){
        guard token==id,!finishing else{return}
        finishing=true;silence?.cancel();maximum?.cancel()
        stopInput();request?.endAudio()
        finishWait=Task{[weak self] in
            do{try await Task.sleep(for:.milliseconds(1800))}catch{return}
            guard let self,self.token==id,!Task.isCancelled else{return}
            let heard=self.latest;self.stop();result(heard)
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
        stop()
        let id=UUID();token=id;activity=CallAudioActivity()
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
            guard let rec=SFSpeechRecognizer(locale:Locale(identifier:"zh-CN")),rec.supportsOnDeviceRecognition else{
                self.stop();failed(.blocked("本机中文语音识别不可用。请先在系统设置启用中文听写；本应用不会上传录音。",help:.dictation));return
            }
            guard rec.isAvailable else{self.stop();failed(.transient("本地识别服务暂不可用。"));return}
            let eng=AVAudioEngine(),req=SFSpeechAudioBufferRecognitionRequest()
            req.requiresOnDeviceRecognition=true;req.shouldReportPartialResults=true;req.taskHint = .dictation
            let input=eng.inputNode,format=input.outputFormat(forBus:0)
            guard format.sampleRate>0,format.channelCount>0 else{self.stop();failed(.transient("当前未检测到麦克风。"));return}
            self.engine=eng;self.recognizer=rec;self.request=req
            input.installTap(onBus:0,bufferSize:1024,format:nil,block:callAudioTap(req,self.activity))
            self.tapInstalled=true
            self.finishAction={[weak self] in self?.beginFinalization(id:id,result:result)}
            self.recognition=rec.recognitionTask(with:req) { [weak self] value,error in
                let text=value?.bestTranscription.formattedString.trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
                let final=value?.isFinal==true
                let errorCode=(error as NSError?)?.code
                let errorDomain=(error as NSError?)?.domain ?? "Speech"
                Task { @MainActor in
                    guard let self,self.token==id else{return}
                    if !text.isEmpty && text != self.latest {
                        self.latest=text;self.lastChange=Date()
                        if !self.finishing{
                            self.silence?.cancel()
                            self.silence=Task { [weak self] in
                                while !Task.isCancelled{
                                    do {try await Task.sleep(for:.milliseconds(100))}catch{return}
                                    guard let self,self.token==id,!Task.isCancelled else{return}
                                    let stable=self.lastChange.map{Duration.seconds(max(0,Date().timeIntervalSince($0)))}
                                    if CallTurnEndpoint.shouldFinish(text:self.latest,quiet:self.activity.quietFor,
                                        stable:stable,finalized:false,speechElapsed:self.activity.speechElapsed){
                                        self.beginFinalization(id:id,result:result);return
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
                        let heard=text.isEmpty ? self.latest:text;self.stop();result(heard)
                    } else if let errorCode {
                        // Only complete a fragment if the user deliberately finished or a
                        // previously stable utterance reached the true silence window.
                        if !self.latest.isEmpty && (self.finishing || (self.lastChange.map{Date().timeIntervalSince($0)>=1.8}==true && !self.activity.audibleRecently())){
                            let heard=self.latest;self.stop();result(heard)
                        }else{
                            let unfinished = !self.latest.isEmpty
                            self.stop()
                            failed(.systemError(domain:errorDomain,code:errorCode,interruptedSpeech:unfinished))
                        }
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
            // Rotate a recognizer after 35 s. Never send an empty turn.
            self.maximum=Task { [weak self] in
                do {try await Task.sleep(for:.seconds(35))}catch{return}
                guard let self,self.token==id,!Task.isCancelled else{return}
                self.beginFinalization(id:id,result:result)
            }
        }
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

@MainActor protocol CallPlaying: AnyObject {
    func play(_ file:URL,volume:Float) async throws
    func stop()
}
@MainActor final class CallAudioPlayer: CallPlaying {
    private var player:AVAudioPlayer?
    func stop(){player?.stop();player=nil}
    func play(_ file:URL,volume:Float) async throws {
        stop()
        let audio=try AVAudioPlayer(contentsOf:file);audio.volume=min(1,max(0,volume));player=audio
        guard audio.duration.isFinite,audio.duration>0.05,audio.prepareToPlay() else{stop();throw CallError("本机语音文件不可播放。")}
        let began=ContinuousClock.now
        guard audio.play() else {stop();throw CallError("本机音频播放失败。")}
        defer {if player === audio {stop()}}
        while audio.isPlaying {
            try Task.checkCancellation()
            if began.duration(to:ContinuousClock.now) > .seconds(audio.duration+5){throw CallError("音频播放超时，请检查输出设备。")}
            try await Task.sleep(for:.milliseconds(80))
        }
        try Task.checkCancellation()
        if began.duration(to:ContinuousClock.now) < .seconds(max(0,audio.duration-0.35)){throw CallError("音频播放提前中断，请检查输出设备。")}
    }
}

struct VoiceCallConfiguration {
    let settings:APISettings
    let key:String
    let persona:String
    let voice:String
    let profile:CustomVoiceProfile?
    let volume:Float
}
@MainActor final class VoiceCallModel: ObservableObject {
    enum Phase:String {case idle,connecting,listening,recovering,thinking,synthesizing,speaking,muted,paused}
    @Published private(set) var phase:Phase = .idle
    @Published private(set) var muted=false
    @Published private(set) var started:Date?
    @Published private(set) var warning=""
    @Published private(set) var recognitionHelp:CallSpeechHelp?
    @Published private(set) var heardText=""
    @Published private(set) var replyText=""
    private enum FailureStage{case recognition,api,voice}
    private var failureStage:FailureStage = .recognition
    private var pendingTurn:ChatMessage?
    private var pendingAnswer:String?
    private var completedSpeechSegments=0
    var canSkip:Bool{active && phase == .paused && pendingTurn != nil}
    var retryTitle:String{phase == .paused ? (failureStage == .api ? "重试 API 回复" : (failureStage == .voice ? "重试朗读" : "继续通话")) : "打断回复"}
    var active:Bool {started != nil}
    private let listener:CallListening
    private let player:CallPlaying
    private let notifyReply:(UUID)->Void
    private let reply:(APISettings,String,[ChatMessage],String) async throws -> String
    private let synthesize:(String,String,CustomVoiceProfile?) async throws -> URL
    private var config:VoiceCallConfiguration?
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
    private var history:[ChatMessage]=[]
    init(listener:CallListening?=nil,player:CallPlaying?=nil,
         retryDelays:[Duration]=[.milliseconds(250),.milliseconds(600),.seconds(1),.seconds(2),.seconds(3),.seconds(5)],
         stableInterval:Duration = .seconds(15),
         notifyReply:((UUID)->Void)?=nil,
         reply:((APISettings,String,[ChatMessage],String) async throws -> String)?=nil,
         synthesize:((String,String,CustomVoiceProfile?) async throws -> URL)?=nil) {
        if let listener{self.listener=listener}
        else if #available(macOS 26.0, *) {self.listener=ModernCallSpeechListener()}
        else{self.listener=CallSpeechListener()}
        self.player=player ?? CallAudioPlayer();self.usesDefaultSynthesis=(synthesize==nil)
        if let notifyReply{self.notifyReply=notifyReply}
        else if listener==nil{self.notifyReply={StudioNotifications.shared.emit(.voiceReply,id:$0)}}
        else{self.notifyReply={_ in}}
        self.retry=CallRecognitionRetry(delays:retryDelays);self.stableInterval=stableInterval
        self.reply=reply ?? { settings,key,history,persona in
            try await ChatAPI.reply(settings:settings,apiKey:key,messages:history,persona:persona,requestTimeout:35,resourceTimeout:60)
        }
        self.synthesize=synthesize ?? { text,voice,profile in
            if voice=="custom"{
                guard let profile else{throw CallError("请先配置自定义声库。")}
                return try await CustomVoice.synthesize(text:text,profile:profile,timeout:90)
            }
            return try await VoiceEngine.synthesize(text:text,version:voice,timeout:90)
        }
    }
    var status:String {
        switch phase {
        case .idle:return "准备就绪"
        case .connecting:return "正在准备本机语音识别…"
        case .listening:return "正在聆听"
        case .recovering:return "正在自动恢复语音识别…"
        case .thinking:return "正在回复…"
        case .synthesizing:return "正在本机合成语音…"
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
            guard settings.volume.isFinite,settings.volume>0 else{throw CallError("App 输出音量为 0%，请先在声音设置调高。")}
            guard ["e4","e6","custom"].contains(settings.voice) else{throw CallError("请选择有效的声库版本。")}
        }catch{warning=error.localizedDescription;return}
        generation=UUID();history=[];pendingTurn=nil;pendingAnswer=nil;completedSpeechSegments=0;heardText="";replyText="";config=settings;muted=false;warning="";retry.reset();started=Date();listen()
    }
    private func listen() {
        guard active else{return}
        retryTask?.cancel();retryTask=nil
        if muted {phase = .muted;return}
        let id=UUID();generation=id;listenReadyAt=nil
        phase = .connecting;recognitionHelp=nil
        listener.start(ready:{[weak self] in
            guard let self,self.generation==id,self.active,!self.muted else{return}
            self.listenReadyAt=ContinuousClock.now;self.phase = .listening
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
            releaseWarmVoice();fastVoice=reused;warmVersion=version;warmProfile=selected;return
        }
        if fastVoice != nil,warmVersion==version,warmProfile==selected{return}
        releaseWarmVoice()
        let session=CallVoiceSession(version:version,profile:selected,fast:true)
        fastVoice=session;warmVersion=version;warmProfile=selected;session.prewarm()
    }
    func takeIdleWarmVoice(version:String,profile:CustomVoiceProfile?)->CallVoiceSession? {
        guard !active else{return nil}
        let selected=version=="custom" ? profile:nil
        guard warmVersion==version,warmProfile==selected else{releaseWarmVoice();return nil}
        let session=fastVoice;fastVoice=nil;warmVersion="";warmProfile=nil;return session
    }
    func discardIdleWarmVoice(){if !active{releaseWarmVoice()}}
    private func prepareVoiceIfNeeded(){
        guard active,let cfg=config else{return}
        primeVoice(version:cfg.voice,profile:cfg.profile)
    }
    private func releaseWarmVoice(){fastVoice?.close();fastVoice=nil;warmVersion="";warmProfile=nil}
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
        guard let delay=retry.next(stable:stable) else{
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
        generation=UUID();retryTask?.cancel();retryTask=nil;listenReadyAt=nil
        listener.stop();player.stop();phase = .paused;warning=error;failureStage=stage;recognitionHelp=help
        if stage == .recognition {releaseWarmVoice()}
    }
    func finishListening(){guard active,!muted,phase == .listening else{return};listener.finish()}
    static func speakable(_ answer:String)->String{
        var value=answer.replacingOccurrences(of:"```[\\s\\S]*?```",with:"（代码略）",options:.regularExpression)
        value=value.replacingOccurrences(of:"[\\x60*_#~]",with:" ",options:.regularExpression)
        value=value.replacingOccurrences(of:"https?://[^\\s]+",with:"链接",options:.regularExpression)
        value=value.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.unicodeScalars.contains(where:{CharacterSet.alphanumerics.contains($0)}) else{return ""}
        return String(value.prefix(360))
    }
    private func respond(_ text:String) {
        guard active else{return}
        heardText=text;replyText="";pendingTurn=ChatMessage(role:"user",content:text);pendingAnswer=nil;completedSpeechSegments=0
        runPending()
    }
    private func runPending(){
        guard let config,let turn=pendingTurn,active else{return}
        listener.stop();warning=""
        let id=UUID();generation=id
        phase=pendingAnswer==nil ? .thinking:.synthesizing
        let persona=config.persona+"\n当前是实时语音通话。自然口语，优先一两句、50字以内的中文文字，第一句尽量简短，不使用 Markdown、代码、长列表或动作旁白。"
        job=Task{[weak self] in
            guard let self else{return}
            var stage:FailureStage = .api
            do{
                if pendingAnswer==nil{
                    let messages=Array(history.suffix(24))+[turn]
                    let answer=try await reply(config.settings,config.key,messages,persona)
                    guard active,generation==id,!Task.isCancelled else{return}
                    pendingAnswer=answer;completedSpeechSegments=0;replyText=answer
                    let replyMessage=ChatMessage(role:"assistant",content:answer)
                    history=Array((messages+[replyMessage]).suffix(24))
                    notifyReply(replyMessage.id)
                }
                guard let answer=pendingAnswer else{throw CallError("API 没有返回文字。")}
                stage = .voice;phase = .synthesizing
                let spoken=Self.speakable(answer)
                guard !spoken.isEmpty else{throw CallError("回复没有可朗读文字，请跳过本轮。")}
                if usesDefaultSynthesis {
                    try await playLowLatency(spoken,config:config,id:id)
                }else{
                    let file=try await synthesize(spoken,config.voice,config.profile)
                    defer{try? FileManager.default.removeItem(at:file)}
                    guard active,generation==id,!Task.isCancelled else{return}
                    phase = .speaking;try await player.play(file,volume:config.volume)
                }
                guard active,generation==id,!Task.isCancelled else{return}
                job=nil;pendingTurn=nil;pendingAnswer=nil;completedSpeechSegments=0;listen()
            }catch{
                guard active,generation==id,!Task.isCancelled else{return}
                job=nil
                let prefix=stage == .api ? "API 回复失败：" : "本机朗读失败："
                pause(prefix+error.localizedDescription,stage:stage)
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
    private func playLowLatency(_ text:String,config:VoiceCallConfiguration,id:UUID) async throws{
        let segments=Self.lowLatencySegments(text)
        let start=min(completedSpeechSegments,segments.count)
        guard start<segments.count else{return}
        func render(_ fragment:String)->Task<URL,Error>{
            let worker=fastVoice,producer=synthesize
            return Task{
                try Task.checkCancellation()
                if let worker{return try await worker.synthesize(text:fragment,timeout:90,lowLatency:true)}
                return try await producer(fragment,config.voice,config.profile)
            }
        }
        var pending:Task<URL,Error>?=render(segments[start])
        defer{
            if let remaining=pending{
                remaining.cancel()
                Task{if let unused=try? await remaining.value{try? FileManager.default.removeItem(at:unused)}}
            }
        }
        for index in start..<segments.count {
            guard active,generation==id,!Task.isCancelled,let task=pending else{throw CancellationError()}
            phase = .synthesizing
            let file=try await withTaskCancellationHandler{try await task.value}onCancel:{task.cancel()};pending=nil
            defer{try? FileManager.default.removeItem(at:file)}
            guard active,generation==id,!Task.isCancelled else{throw CancellationError()}
            if index+1<segments.count{pending=render(segments[index+1])}
            phase = .speaking
            try await player.play(file,volume:config.volume)
            guard active,generation==id,!Task.isCancelled else{throw CancellationError()}
            completedSpeechSegments=index+1
        }
    }
    func toggleMute() {
        guard active else{return}
        muted.toggle()
        if muted && (phase == .listening || phase == .connecting || phase == .recovering) {
            generation=UUID();retryTask?.cancel();retryTask=nil;listener.stop();listenReadyAt=nil;phase = .muted
        } else if !muted && phase == .muted {retry.reset();warning="";listen()}
    }
    func interrupt() {
        guard active else{return}
        generation=UUID();job?.cancel();job=nil;retryTask?.cancel();retryTask=nil;listener.stop();player.stop();pendingTurn=nil;pendingAnswer=nil;completedSpeechSegments=0;retry.reset();warning="";listen()
    }
    func resume(){guard active,phase == .paused else{return};retry.reset();warning="";if pendingTurn != nil{runPending()}else{listen()}}
    func hangUp(){
        generation=UUID();job?.cancel();job=nil;retryTask?.cancel();retryTask=nil;listener.stop();player.stop();retry.reset();listenReadyAt=nil
        releaseWarmVoice()
        config=nil;history=[];pendingTurn=nil;pendingAnswer=nil;completedSpeechSegments=0;heardText="";replyText="";started=nil;muted=false;warning="";recognitionHelp=nil;phase = .idle
    }
}
