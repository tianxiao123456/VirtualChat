import Foundation
import AVFoundation
import Darwin

/// Each call owns one offline CPU TTS subprocess. No sockets, HTTP or persistent
/// request logs. A completed/cancelled call terminates only its own worker.
final class CallVoiceSession: @unchecked Sendable {
    private struct Failure: LocalizedError {
        var reason="通话声库预热失败，请重试。"
        var errorDescription: String? { reason }
        static func worker(_ message:[String:Any], fallback:String) -> Failure {
            // Only an allowlisted status code may cross the private Python
            // boundary. Never expose a traceback, reference text or paths.
            switch message["code"] as? String {
            case "language_data":return Failure(reason:"本地英文发音词典未就绪（language_data）。")
            case "dependency":return Failure(reason:"本地声库运行依赖不完整（dependency）。")
            case "model":return Failure(reason:"声库权重或参考音频加载失败（model）。")
            case "warmup":return Failure(reason:"声库本地预热未完成（warmup）。")
            case "render":return Failure(reason:"当前短句的本地推理失败（render）。")
            case "output":return Failure(reason:"当前短句未生成有效音频（output）。")
            case "filesystem":return Failure(reason:"本地语音文件无法读写（filesystem）。")
            case "memory":return Failure(reason:"本地声库内存不足（memory）。")
            default:return Failure(reason:fallback)
            }
        }
    }
    private enum CancelProtocol:Equatable {
        case legacy,drain,cooperative
        init(ready:[String:Any]){
            let mode=ready["cancelMode"] as? String
            let caps=ready["capabilities"] as? [String] ?? []
            if mode=="cooperative" || (mode==nil && caps.contains("cancel_v1")){self = .cooperative}
            else if mode=="drain" || (mode==nil && caps.contains("cancel_drain_v1")){self = .drain}
            else{self = .legacy}
        }
        var supportsSignal:Bool{self != .legacy}
    }
    private final class Operation: @unchecked Sendable {
        enum CancellationMode:Equatable {case hard,graceful,already}
        let id = UUID()
        private let lock = NSLock()
        private let speculative:Bool
        private let privateCall:Bool
        private let textCount:Int
        private var cancelled = false
        private var timedOut = false
        private var graceArmed = false
        private var graceExpired = false
        private var graceDeadline:ContinuousClock.Instant?
        private var terminal=false
        private var terminalInTime=false
        private var readyWithoutRender=false
        private var cancellationAfterTerminal=false
        private var preventedSend=false
        private var startedAt:TimeInterval?
        private var protocolMode:CancelProtocol = .legacy
        private var waitSeconds:TimeInterval=3
        init(speculative:Bool=false,privateCall:Bool=false,textCount:Int=0){self.speculative=speculative;self.privateCall=privateCall;self.textCount=textCount}
        func markResidentReady(){lock.lock();readyWithoutRender=true;lock.unlock()}
        /// Published under the same serialized pipe write lock as render.
        /// Thus a cancel control cannot reach stdin before its render line.
        func beginRender(mode:CancelProtocol)throws{
            lock.lock();defer{lock.unlock()}
            guard !cancelled else{throw CancellationError()}
            guard !timedOut else{throw Failure(reason:"本机声库合成超时，请重试较短的回复。")}
            protocolMode=mode;startedAt=ProcessInfo.processInfo.systemUptime
        }
        /// Only explicit full-sentence takeover may arm already sent, private
        /// speculative work. No preload, next queued operation or partial may.
        func armGrace(allowDemand:Bool=false)->Bool{
            lock.lock();defer{lock.unlock()}
            // Demand renders are eligible only for a private call and a verified
            // cooperative worker. Unknown/legacy demand keeps hard cancellation.
            guard (speculative || (allowDemand && privateCall && protocolMode == .cooperative)),startedAt != nil,!terminal,!cancelled,!timedOut else{return false}
            graceArmed=true;return true
        }
        @discardableResult func cancel(forceHard:Bool=false)->CancellationMode{
            lock.lock();defer{lock.unlock()}
            if forceHard{cancelled=true;graceExpired=true;return .hard}
            if cancelled{return .already}
            cancelled=true
            // Once a matching terminal was validated, cancellation is local
            // bookkeeping only. Likewise a warm resident that has not even
            // received render must not be killed by an early cancellation.
            if terminal && terminalInTime && !timedOut{cancellationAfterTerminal=true;return .already}
            if textCount>0 && readyWithoutRender && startedAt==nil && !timedOut{
                preventedSend=true;terminal=true;terminalInTime=true;return .already
            }
            if graceArmed && !timedOut {
                let elapsed=startedAt.map{max(0,ProcessInfo.processInfo.systemUptime-$0)} ?? 0
                // Verified cooperative checkpoints should stop promptly; a
                // 3s watchdog covers a temporarily uninterruptible native op.
                // Legacy/RVC drain gets a conservative length/elapsed window:
                // at least 1.5s, at most 4s; avoid 10s cold reload for ordinary
                // sentences but never allow stale work to block indefinitely.
                waitSeconds=protocolMode == .cooperative ? 3 : min(4,max(1.5,Double(textCount)*0.12+0.6-elapsed))
                graceDeadline=ContinuousClock.now.advanced(by:.milliseconds(Int64((waitSeconds*1000).rounded(.up))))
                if terminal{terminalInTime=true}
                return .graceful
            }
            return .hard
        }
        var gracePolicy:(mode:CancelProtocol,seconds:TimeInterval){
            lock.lock();defer{lock.unlock()}
            return (protocolMode,waitSeconds)
        }
        var canSignal:Bool{
            lock.lock();defer{lock.unlock()}
            return cancelled && graceArmed && !terminal && !graceExpired && !timedOut && protocolMode.supportsSignal
        }
        func finishTerminal(){
            lock.lock();defer{lock.unlock()}
            terminal=true
            terminalInTime = !graceExpired && !timedOut && (graceDeadline.map{ContinuousClock.now<=$0} ?? true)
        }
        func expireGrace()->Bool{
            lock.lock();defer{lock.unlock()}
            guard graceArmed,cancelled,!terminal,!graceExpired else{return false}
            graceExpired=true;return true
        }
        var reusableGrace:Bool {
            lock.lock();defer{lock.unlock()}
            return (graceArmed || cancellationAfterTerminal || preventedSend) && cancelled && !graceExpired && !timedOut && terminal && terminalInTime
        }
        var acceptedCancellation:Bool{
            lock.lock();defer{lock.unlock()}
            return graceArmed && cancelled && !graceExpired && !timedOut && protocolMode.supportsSignal
        }
        var neverSent:Bool{lock.lock();defer{lock.unlock()};return preventedSend}
        @discardableResult func expire()->Bool{
            lock.lock();defer{lock.unlock()}
            guard !terminal else{return false}
            timedOut=true;return true
        }
        func check() throws {
            lock.lock();defer{lock.unlock()}
            if cancelled{throw CancellationError()}
            if timedOut{throw Failure(reason:"本机声库合成超时，请重试较短的回复。")}
        }
    }
    private final class Worker: @unchecked Sendable {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        let scratch: URL
        // Single inference-lane reader; cancellation controls may write from
        // another queue, but every JSON frame remains serialized end to end.
        private let writeLock=NSLock()
        private var mode:CancelProtocol = .legacy
        var pending=Data()
        init(process:Process,input:FileHandle,output:FileHandle,scratch:URL){self.process=process;self.input=input;self.output=output;self.scratch=scratch}
        func configure(ready:[String:Any]){
            writeLock.lock();defer{writeLock.unlock()}
            mode=CancelProtocol(ready:ready)
        }
        func read() throws -> [String:Any] {
            while true {
                if let nl=pending.firstIndex(of:10){
                    let line=Data(pending[..<nl])
                    if pending.index(after:nl)==pending.endIndex{pending.removeAll(keepingCapacity:true)}
                    else{pending.removeSubrange(...nl)}
                    guard let value=try JSONSerialization.jsonObject(with:line) as? [String:Any] else{throw Failure()}
                    return value
                }
                guard pending.count<=65536 else{throw Failure()}
                let more=output.availableData
                guard !more.isEmpty else{
                    if !process.isRunning {
                        throw Failure(reason:"常驻声库进程已退出（退出码 \(process.terminationStatus)）。")
                    }
                    throw Failure(reason:"常驻声库协议中断。")
                }
                pending.append(more)
            }
        }
        private func write(_ fields:[String:Any])throws{
            var body=try JSONSerialization.data(withJSONObject:fields)
            body.append(10);try input.write(contentsOf:body)
        }
        func sendRender(_ fields:[String:Any],operation:Operation) throws{
            writeLock.lock();defer{writeLock.unlock()}
            try operation.beginRender(mode:mode)
            try write(fields)
        }
        // If the previous result won the race, do not send unnecessary control.
        // A stale matched-ID control already in flight is harmless.
        func sendCancel(_ op:Operation)throws->Bool{
            writeLock.lock();defer{writeLock.unlock()}
            guard mode.supportsSignal,op.canSignal,process.isRunning else{return false}
            try write(["event":"cancel","id":op.id.uuidString]);return true
        }
        func closePipe(){
            // Process has exited before this runs; pipe writes cannot block.
            writeLock.lock();defer{writeLock.unlock()}
            try? input.close();try? output.close()
        }
    }
    private let version:String
    private let profile:CustomVoiceProfile?
    private let fast:Bool
    private let helper:URL?
    private let lane=DispatchQueue(label:"local.virtualchat.call-warm-inference",qos:.userInitiated)
    private let lock=NSLock()
    private var closed=false
    private var active:Operation?
    private var worker:Worker?
    private var disabled=false
    // Only a live call pins a resident model. Idle page previews and ordinary
    // chat keep it warm briefly, then reclaim the multi-GiB subprocess.
    private let idleTimeout:TimeInterval
    private var callActive=false
    private var idleWork:DispatchWorkItem?
    private var idleGeneration:UInt64=0
    private var memoryPressure:DispatchSourceMemoryPressure?
    private var fallback:Task<URL,Error>?
    struct DuplexDrainStats:Equatable {
        var started=0
        var preserved=0
        var expired=0
        var cancelSent=0
        var cancelTerminal=0
        var lateDone=0
    }
    private var drainStats=DuplexDrainStats()
    var duplexDrainStats:DuplexDrainStats{lock.lock();defer{lock.unlock()};return drainStats}
    /// Arm only the currently executing, resident speculative task, not a
    /// queued request or the one-shot fallback. The caller arms immediately
    /// before cancelling the old rendering task after confirmed barge-in.
    @discardableResult func armSpeculativeDiscard()->Bool{
        lock.lock();defer{lock.unlock()}
        guard !closed,fallback==nil,let active,worker?.process.isRunning==true else{return false}
        return active.armGrace()
    }
    @MainActor private var nativeWriter:LocalSystemSpeechWriter?
    // A confirmed new user turn can replace an in-flight first sentence too.
    // Retain a healthy resident process only after an exact cooperative ACK.
    @discardableResult func armTurnDiscard()->Bool{
        lock.lock();defer{lock.unlock()}
        guard !closed,fallback==nil,let active,worker?.process.isRunning==true else{return false}
        return active.armGrace(allowDemand:true)
    }
    private func isClosed()->Bool{lock.lock();defer{lock.unlock()};return closed}
    @MainActor private func nativeBase(_ text:String,lowLatency:Bool?=nil)async throws->URL{
        guard !isClosed() else{throw CancellationError()}
        if nativeWriter==nil{nativeWriter=LocalSystemSpeechWriter()}
        return try await nativeWriter!.render(text:text,language:profile?.language ?? "zh",fast:lowLatency ?? fast)
    }
    init(version:String,helper:URL?=nil,profile:CustomVoiceProfile?=nil,fast:Bool=true,idleTimeout:TimeInterval=120){
        self.version=version;self.profile=profile;self.fast=fast
        self.idleTimeout=idleTimeout.isFinite ? min(600,max(0.25,idleTimeout)):120
        let path=profile?.isRVC == true && version=="custom" ? "voice-discovery/rvc_worker.py":"voice-setup/call_voice_worker.py"
        self.helper=helper ?? Bundle.main.resourceURL?.appendingPathComponent(path)
        let pressure=DispatchSource.makeMemoryPressureSource(eventMask:[.warning,.critical],queue:lane)
        pressure.setEventHandler{[weak self] in self?.reapIdleWorker(expectedGeneration:nil)}
        memoryPressure=pressure;pressure.resume()
    }
    /// Keep the current model resident while the call is actually connected or
    /// connecting, including quiet/muted intervals. Ordinary idle page visits
    /// do not pin it. Pinning itself never starts a new subprocess.
    func setCallActive(_ value:Bool){
        lock.lock()
        callActive=value
        cancelIdleLocked()
        lock.unlock()
        if !value{lane.async{[weak self] in self?.scheduleIdle()}}
    }
    /// Central system-pressure hook, also safe with the per-worker fallback.
    /// Rechecks ownership on the inference lane, never closes a pinned call.
    func trimIdleResources(){lane.async{[weak self] in self?.reapIdleWorker(expectedGeneration:nil)}}
    // A single one-shot timer, invalidated by any new operation or ownership
    // change. Use the same serial lane as inference to avoid killing busy work.
    private func cancelIdleLocked(){
        idleGeneration &+= 1
        idleWork?.cancel();idleWork=nil
    }
    private func scheduleIdle(){
        lock.lock();defer{lock.unlock()}
        cancelIdleLocked()
        guard !closed,!callActive,active==nil,worker != nil else{return}
        let expected=idleGeneration
        let task=DispatchWorkItem{[weak self] in self?.reapIdleWorker(expectedGeneration:expected)}
        idleWork=task;lane.asyncAfter(deadline:.now()+idleTimeout,execute:task)
    }
    private func reapIdleWorker(expectedGeneration:UInt64?){
        lock.lock()
        guard !closed,!callActive,active==nil,worker != nil,
              expectedGeneration==nil || idleGeneration==expectedGeneration else{lock.unlock();return}
        cancelIdleLocked()
        // Detach under the same lock as pinning before terminating the process.
        let w=worker;worker=nil
        lock.unlock()
        if let w{reap(w)}
    }
    /// A call can continue listening while Python imports and warms its model.
    func prewarm(){
        if version=="custom",profile?.isRVC==true{
            Task{@MainActor [weak self] in if let self,let file=try? await self.nativeBase("你好。"){try? FileManager.default.removeItem(at:file)}}
        }
        let op=Operation()
        lane.async{[weak self] in
            guard let self else{return}
            do {
                try self.begin(op,timeout:60)
                _=try self.obtain(op)
            }catch{self.dropWorker()}
            self.end(op)
        }
    }
    /// Wait for the same resident model to report ready after its internal
    /// reference/cache warmup. No redundant test utterance or API request.
    func waitUntilReady(timeout:TimeInterval=90) async throws {
        let op=Operation()
        let budget=timeout.isFinite ? min(300,max(5,timeout)):90
        let deadline=ProcessInfo.processInfo.systemUptime+budget
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<Void,Error>) in
                lane.async{[self] in
                    do{
                        let remaining=deadline-ProcessInfo.processInfo.systemUptime
                        guard remaining>0 else{op.expire();try op.check();throw Failure()}
                        try begin(op,timeout:remaining)
                        defer{end(op)}
                        _=try obtain(op)
                        try check(op)
                        continuation.resume()
                    }catch{
                        dropWorker();end(op);continuation.resume(throwing:error)
                    }
                }
            }
        } onCancel:{self.cancel(op)}
    }
    /// Close even if the child is in native PyTorch inference. No global kill.
    func close(){
        lock.lock();closed=true;cancelIdleLocked();active?.cancel(forceHard:true);let w=worker;let runningFallback=fallback;lock.unlock()
        runningFallback?.cancel()
        Task{@MainActor [weak self] in self?.nativeWriter?.cancel()}
        if let w {terminate(w)}
        lane.async{[self] in self.dropWorker()}
    }
    private func terminate(_ w:Worker){
        guard w.process.isRunning else{return}
        w.process.terminate()
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+2){[w] in
            if w.process.isRunning{Darwin.kill(w.process.processIdentifier,SIGKILL)}
        }
    }
    private func begin(_ op:Operation,timeout:TimeInterval)throws{
        try op.check()
        lock.lock()
        if closed{lock.unlock();throw CancellationError()}
        cancelIdleLocked();active=op;lock.unlock()
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout){[weak self,weak op] in
            guard let self,let op else{return}
            self.lock.lock()
            let target=self.active === op && op.expire() ? self.worker:nil
            self.lock.unlock()
            if let target{self.terminate(target)}
        }
    }
    private func end(_ op:Operation){
        lock.lock();if active === op{active=nil};lock.unlock()
        scheduleIdle()
    }
    private func cancel(_ op:Operation){
        let mode=op.cancel()
        guard mode != .already else{return}
        lock.lock()
        let target=active === op ? worker:nil
        if mode == .graceful,target != nil{drainStats.started+=1}
        lock.unlock()
        guard let target else{return}
        if mode == .graceful{
            let policy=op.gracePolicy
            // No blocking pipe work or wait on the model/network actor.
            // The single TTS lane still owns terminal reads and cleanup.
            if policy.mode.supportsSignal{
                DispatchQueue.global(qos:.userInitiated).async{[weak self,weak op,weak target] in
                    guard let self,let op,let target else{return}
                    do{
                        if try target.sendCancel(op){
                            self.lock.lock();self.drainStats.cancelSent+=1;self.lock.unlock()
                        }
                    }catch{
                        // A failed control write is not successful cooperative
                        // cancellation. Leave the bounded drain/watchdog intact.
                    }
                }
            }
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+policy.seconds){[weak self,weak op,weak target] in
                guard let self,let op,let target else{return}
                self.lock.lock()
                let expire=self.active === op && self.worker === target && op.expireGrace()
                if expire{self.drainStats.expired+=1}
                self.lock.unlock()
                if expire,target.process.isRunning{
                    // Exact owned child, only after bounded terminal timeout.
                    Darwin.kill(target.process.processIdentifier,SIGKILL)
                }
            }
        }else{terminate(target)}
    }
    private func retainDrainedWorker(_ op:Operation)->Bool{
        lock.lock();defer{lock.unlock()}
        guard !closed,op.reusableGrace,worker?.process.isRunning==true else{return false}
        drainStats.preserved+=1
        return true
    }
    private func check(_ op:Operation)throws{
        try op.check()
        lock.lock();let stopped=closed;lock.unlock()
        if stopped{throw CancellationError()}
    }
    private func dropWorker(){
        lock.lock();let w=worker;worker=nil;lock.unlock()
        if let w{reap(w)}
    }
    private func reap(_ w:Worker){
        terminate(w)
        // Reap only the owned process and clean its isolated config.
        w.process.waitUntilExit()
        w.closePipe()
        try? FileManager.default.removeItem(at:w.scratch)
    }
    private func obtain(_ op:Operation)throws->Worker {
        try check(op)
        if let worker,worker.process.isRunning{op.markResidentReady();return worker}
        dropWorker()
        guard !disabled,let helper else {throw Failure()}
        let fm=FileManager.default
        let root=fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice",isDirectory:true)
        let gpt=root.appendingPathComponent("GPT-SoVITS",isDirectory:true)
        let isRVC=version=="custom" && profile?.isRVC==true
        let python=root.appendingPathComponent(isRVC ? "rvc-env/bin/python":"gpt-env/bin/python")
        guard fm.isExecutableFile(atPath:python.path),fm.isReadableFile(atPath:helper.path) else{disabled=true;throw Failure()}
        if version=="custom"{guard let profile else{throw Failure()};try CustomVoice.validate(profile)}
        let scratch=fm.temporaryDirectory.appendingPathComponent("virtualchat-call-"+UUID().uuidString,isDirectory:true)
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let process=Process(),stdin=Pipe(),stdout=Pipe()
        process.executableURL=python
        process.arguments=[helper.path,"--root",root.path,"--epoch",version=="custom" ? "4":String(version.dropFirst())]
        if version=="custom"{
            guard let profile else{throw Failure()};try CustomVoice.validate(profile)
            let file=scratch.appendingPathComponent("profile.json")
            try JSONEncoder().encode(profile).write(to:file,options:.withoutOverwriting)
            try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
            process.arguments? += ["--profile",file.path]
        }
        process.currentDirectoryURL=isRVC ? root.appendingPathComponent("RVC"):gpt
        var env=[
            "HOME":fm.homeDirectoryForCurrentUser.path,
            "PATH":fm.homeDirectoryForCurrentUser.path+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin",
            "LANG":"en_US.UTF-8","PYTHONUTF8":"1","PYTHONIOENCODING":"utf-8",
            "PYTHONPATH":isRVC ? root.appendingPathComponent("RVC").path:gpt.path+"/GPT_SoVITS:"+gpt.path,"version":"v2","HF_HUB_OFFLINE":"1","TRANSFORMERS_OFFLINE":"1",
            "NLTK_DATA":VoiceEngine.nltkDataPath(root:root),
            "TMPDIR":scratch.path,"OMP_NUM_THREADS":isRVC ? "1":"4","MKL_NUM_THREADS":isRVC ? "1":"4","OPENBLAS_NUM_THREADS":isRVC ? "1":"4","VIRTUALCHAT_LOW_LATENCY":fast ? "1":"0"
        ]
        for (key,relative) in [("HF_HOME","cache/huggingface"),("TORCH_HOME","cache/torch"),("NUMBA_CACHE_DIR","cache/numba"),("MPLCONFIGDIR","cache/matplotlib")] {
            env[key]=root.appendingPathComponent(isRVC && key=="NUMBA_CACHE_DIR" ? "cache/numba-rvc":relative).path
        }
        process.environment=env
        process.standardInput=stdin;process.standardOutput=stdout;process.standardError=FileHandle.nullDevice
        let fresh=Worker(process:process,input:stdin.fileHandleForWriting,output:stdout.fileHandleForReading,scratch:scratch)
        do{
            lock.lock()
            do {
                if closed{throw CancellationError()}
                try op.check()
                try process.run();worker=fresh;lock.unlock()
            } catch{lock.unlock();throw error}
            try? stdin.fileHandleForReading.close();try? stdout.fileHandleForWriting.close()
            // A worker that exits before reading the request must not cause
            // SIGPIPE in the GUI process.
            _=fcntl(fresh.input.fileDescriptor,F_SETNOSIGPIPE,1)
            let response=try fresh.read()
            try check(op)
            guard response["event"] as? String=="ready" else{
                throw Failure.worker(response,fallback:"声库预热协议失败。")
            }
            fresh.configure(ready:response)
            op.markResidentReady()
            return fresh
        } catch {
            if process.isRunning{terminate(fresh);process.waitUntilExit()}
            try? fm.removeItem(at:scratch)
            try check(op)
            throw error
        }
    }
    /// The resident workers normally emit libsndfile's canonical PCM16 WAV.
    /// Validate the complete fixed header and actual file size without
    /// constructing a second decoded audio object before playback. Other
    /// legitimate layouts retain the exact existing AVAudioFile fallback.
    private static func standardPCM16Wave(_ url:URL)->Bool{
        guard let h=try? FileHandle(forReadingFrom:url) else{return false}
        defer{try? h.close()}
        guard let b=try? h.read(upToCount:44),b.count==44 else{return false}
        func word(_ i:Int)->UInt32{
            UInt32(b[i]) | UInt32(b[i+1])<<8 | UInt32(b[i+2])<<16 | UInt32(b[i+3])<<24
        }
        func half(_ i:Int)->UInt16{UInt16(b[i]) | UInt16(b[i+1])<<8}
        guard Array(b[0..<4])==[82,73,70,70],Array(b[8..<12])==[87,65,86,69],
              Array(b[12..<16])==[102,109,116,32],word(16)==16,half(20)==1,
              half(22)==1,word(24)==32000,word(28)==64000,half(32)==2,half(34)==16,
              Array(b[36..<40])==[100,97,116,97] else{return false}
        let size=UInt64(word(40))
        guard size%2==0,size/2>3200,UInt64(word(4))==36+size,
              let length=try? h.seekToEnd(),length==44+size else{return false}
        return true
    }
    private static func hasValidAudio(_ url:URL)->Bool{
        if standardPCM16Wave(url){return true}
        guard let audio=try? AVAudioFile(forReading:url) else{return false}
        return audio.length>3200 && audio.fileFormat.sampleRate==32000 && audio.fileFormat.channelCount==1
    }
    func synthesize(text:String,timeout:TimeInterval=90,lowLatency:Bool?=nil,speculative:Bool=false,privateCall:Bool=false)async throws->URL{
        let text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=1200,!text.contains("\0"),["e4","e6","custom"].contains(version),version != "custom" || profile != nil else{throw Failure()}
        let op=Operation(speculative:speculative && privateCall,privateCall:privateCall,textCount:text.count)
        let budget=timeout.isFinite ? min(300,max(5,timeout)):90
        let deadline=ProcessInfo.processInfo.systemUptime+budget
        let requestFast=lowLatency ?? fast
        var base:URL?
        if version=="custom",profile?.isRVC==true{
            do{base=try await nativeBase(text,lowLatency:requestFast)}catch{try Task.checkCancellation()}
        }
        defer{if let base{try? FileManager.default.removeItem(at:base)}}
        let nativeInput=base
        do {
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation{continuation in
                    // Existing single serial inference lane and fixed worker
                    // compute threads remain unchanged. Only speculative IPC
                    // scheduling uses lower QoS than demand synthesis.
                    lane.async(qos:speculative ? .utility:.userInitiated,flags:.enforceQoS){[self] in
                        var began=false
                        var validatedReply=false
                        do {
                            let remaining=deadline-ProcessInfo.processInfo.systemUptime
                            guard remaining>0 else{op.expire();try op.check();throw Failure()}
                            try begin(op,timeout:remaining);began=true
                            defer{end(op)}
                            let w=try obtain(op)
                            let prefix=privateCall ? ".virtualchat-duplex":(version=="custom" ? "custom-voice":"VirtualChat 伙伴-"+version)
                            let filename=prefix+"-"+UUID().uuidString+".wav"
                            let fm=FileManager.default
                            let out=fm.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs").appendingPathComponent(filename)
                            // Hidden duplex WAVs never surface in VoiceLibrary.
                            // Only our freshly generated unique pathname may be
                            // cleaned up; an existing file/symlink is rejected.
                            var info=stat()
                            guard lstat(out.path,&info) != 0,errno==ENOENT else{throw Failure(reason:"语音临时文件名冲突。")}
                            var keep=false
                            defer{
                                if !keep,lstat(out.path,&info)==0,(info.st_mode & S_IFMT)==S_IFREG,info.st_nlink==1{
                                    try? fm.removeItem(at:out)
                                }
                            }
                            var fields:[String:Any]=["event":"render","id":op.id.uuidString,"text":text,"filename":filename,"fast":requestFast]
                            if let nativeInput{fields["basePath"]=nativeInput.path}
                            try w.sendRender(fields,operation:op)
                            let answer=try w.read()
                            let event=answer["event"] as? String
                            guard answer["id"] as? String==op.id.uuidString else{
                                throw Failure.worker(answer,fallback:"常驻声库返回无效的推理状态。")
                            }
                            if event=="cancelled",op.acceptedCancellation{
                                // Acknowledgement means the worker has reached
                                // its verified terminal boundary, not just read
                                // the command. No WAV may escape this operation.
                                op.finishTerminal();validatedReply=true
                                lock.lock();drainStats.cancelTerminal+=1;lock.unlock()
                                throw CancellationError()
                            }
                            guard event=="done" else{throw Failure.worker(answer,fallback:"常驻声库返回无效的推理状态。")}
                            guard Self.hasValidAudio(out) else{
                                throw Failure(reason:"常驻声库未生成有效的 32 kHz 单声道音频。")
                            }
                            op.finishTerminal();validatedReply=true
                            if op.acceptedCancellation{
                                lock.lock();drainStats.lateDone+=1;lock.unlock()
                            }
                            try check(op)
                            keep=true;continuation.resume(returning:out)
                        }catch{
                            // Only a fully validated old result from the exact
                            // armed speculative operation may preserve the
                            // worker. Its WAV is deleted by the private defer;
                            // cancellation still propagates to the caller.
                            let retained=(validatedReply || op.neverSent) && op.reusableGrace && retainDrainedWorker(op)
                            if began && !retained{dropWorker()}
                            end(op);continuation.resume(throwing:error)
                        }
                    }
                }
            } onCancel:{self.cancel(op)}
        }catch {
            // If the new helper is unavailable, retain the established offline
            // CLI path; never repeat a cancelled or hung-up call.
            try check(op);try Task.checkCancellation()
            let remaining=deadline-ProcessInfo.processInfo.systemUptime
            guard remaining>=5 else {throw Failure(reason:"本机声库合成超时，请重试较短的回复。")}
            let child=try makeFallback(text:text,timeout:remaining)
            defer{clearFallback()}
            do {
                return try await withTaskCancellationHandler {
                    let file=try await child.value
                    do {try check(op);try Task.checkCancellation();return file}
                    catch{try? FileManager.default.removeItem(at:file);throw error}
                } onCancel:{child.cancel()}
            } catch is CancellationError { throw CancellationError() }
            catch let fallbackError {
                // Preserve the actual resident-worker stage rather than only
                // reporting a generic exit code from the one-shot fallback.
                let warmReason=(error as? Failure)?.reason ?? "常驻声库推理失败。"
                let fallbackReason=(fallbackError as? LocalizedError)?.errorDescription ?? "单次本地推理失败。"
                throw Failure(reason:warmReason+"；单次回退："+fallbackReason)
            }
        }
    }
    // Lock protects the launch-vs-hangup race, not asynchronous work.
    private func makeFallback(text:String,timeout:TimeInterval)throws->Task<URL,Error>{
        lock.lock();defer{lock.unlock()}
        guard !closed else{throw CancellationError()}
        let child=Task{[version,profile] in
            try Task.checkCancellation()
            if version=="custom",let profile{return try await CustomVoice.synthesize(text:text,profile:profile,timeout:timeout)}
            return try await VoiceEngine.synthesize(text:text,version:version,timeout:timeout)
        }
        fallback=child
        return child
    }
    private func clearFallback(){lock.lock();fallback=nil;lock.unlock()}
    deinit{
        idleWork?.cancel();memoryPressure?.cancel()
        active?.cancel(forceHard:true);fallback?.cancel()
        if let w=worker{terminate(w)}
    }
}
