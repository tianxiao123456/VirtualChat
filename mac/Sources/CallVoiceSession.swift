import Foundation
import AVFoundation
import Darwin

/// Each call owns one offline CPU TTS subprocess. No sockets, HTTP or persistent
/// request logs. A completed/cancelled call terminates only its own worker.
final class CallVoiceSession: @unchecked Sendable {
    private struct Failure: LocalizedError {
        var reason="通话声库预热失败，请重试。"
        var errorDescription: String? { reason }
    }
    private final class Operation: @unchecked Sendable {
        let id = UUID()
        private let lock = NSLock()
        private var cancelled = false
        private var timedOut = false
        func cancel(){lock.lock();cancelled=true;lock.unlock()}
        func expire(){lock.lock();timedOut=true;lock.unlock()}
        func check() throws {
            lock.lock();defer{lock.unlock()}
            if cancelled{throw CancellationError()}
            if timedOut{throw Failure(reason:"本机声库合成超时，请重试较短的回复。")}
        }
    }
    private final class Worker {
        let process: Process
        let input: FileHandle
        let output: FileHandle
        let scratch: URL
        var pending=Data()
        init(process:Process,input:FileHandle,output:FileHandle,scratch:URL){self.process=process;self.input=input;self.output=output;self.scratch=scratch}
        func read() throws -> [String:Any] {
            while true {
                if let nl=pending.firstIndex(of:10){
                    let line=Data(pending[..<nl]);pending.removeSubrange(...nl)
                    guard let value=try JSONSerialization.jsonObject(with:line) as? [String:Any] else{throw Failure()}
                    return value
                }
                guard pending.count<=65536 else{throw Failure()}
                let more=output.availableData
                guard !more.isEmpty else{throw Failure()}
                pending.append(more)
            }
        }
        func send(_ fields:[String:Any]) throws {
            var body=try JSONSerialization.data(withJSONObject:fields)
            body.append(10);try input.write(contentsOf:body)
        }
    }
    private let version:String
    private let profile:CustomVoiceProfile?
    private let fast:Bool
    private let helper:URL?
    private let runtimeRoot:URL
    private let isolatedRuntime:Bool
    private let lane=DispatchQueue(label:"local.virtualchat.call-warm-inference",qos:.userInitiated)
    private let lock=NSLock()
    private var closed=false
    private var active:Operation?
    private var worker:Worker?
    private var disabled=false
    private var fallback:Task<URL,Error>?
    @MainActor private var nativeWriter:LocalSystemSpeechWriter?
    private func isClosed()->Bool{lock.lock();defer{lock.unlock()};return closed}
    @MainActor private func nativeBase(_ text:String,lowLatency:Bool?=nil)async throws->URL{
        guard !isClosed() else{throw CancellationError()}
        if nativeWriter==nil{nativeWriter=LocalSystemSpeechWriter()}
        return try await nativeWriter!.render(text:text,language:profile?.language ?? "zh",fast:lowLatency ?? fast)
    }
    init(version:String,helper:URL?=nil,profile:CustomVoiceProfile?=nil,fast:Bool=true,runtimeRoot:URL?=nil){
        self.version=version;self.profile=profile;self.fast=fast
        self.isolatedRuntime=runtimeRoot != nil
        self.runtimeRoot=runtimeRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice",isDirectory:true)
        let path=profile?.isRVC == true && version=="custom" ? "voice-discovery/rvc_worker.py":"voice-setup/call_voice_worker.py"
        self.helper=helper ?? Bundle.main.resourceURL?.appendingPathComponent(path)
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
    /// Close even if the child is in native PyTorch inference. No global kill.
    func close(){
        lock.lock();closed=true;active?.cancel();let w=worker;let runningFallback=fallback;lock.unlock()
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
        active=op;lock.unlock()
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+timeout){[weak self,weak op] in
            guard let self,let op else{return}
            self.lock.lock()
            let target=self.active === op ? self.worker:nil
            if self.active === op {op.expire()}
            self.lock.unlock()
            if let target{self.terminate(target)}
        }
    }
    private func end(_ op:Operation){
        lock.lock();if active === op{active=nil};lock.unlock()
    }
    private func cancel(_ op:Operation){
        op.cancel()
        lock.lock();let target=active === op ? worker:nil;lock.unlock()
        if let target{terminate(target)}
    }
    private func check(_ op:Operation)throws{
        try op.check()
        lock.lock();let stopped=closed;lock.unlock()
        if stopped{throw CancellationError()}
    }
    private func dropWorker(){
        lock.lock();let w=worker;worker=nil;lock.unlock()
        if let w{
            terminate(w)
            // Reap only the owned process and clean its isolated config.
            w.process.waitUntilExit()
            try? w.input.close();try? w.output.close()
            try? FileManager.default.removeItem(at:w.scratch)
        }
    }
    private func obtain(_ op:Operation)throws->Worker {
        try check(op)
        if let worker,worker.process.isRunning{return worker}
        dropWorker()
        guard !disabled,let helper else {throw Failure()}
        let fm=FileManager.default
        let root=runtimeRoot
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
            "TMPDIR":scratch.path,"OMP_NUM_THREADS":isRVC ? "1":"4","MKL_NUM_THREADS":isRVC ? "1":"4","OPENBLAS_NUM_THREADS":isRVC ? "1":"4","VIRIDIS_LOW_LATENCY":fast ? "1":"0"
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
            guard response["event"] as? String=="ready" else{throw Failure()}
            return fresh
        } catch {
            if process.isRunning{terminate(fresh);process.waitUntilExit()}
            try? fm.removeItem(at:scratch)
            try check(op)
            throw error
        }
    }
    func synthesize(text:String,timeout:TimeInterval=90,lowLatency:Bool?=nil)async throws->URL{
        let text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty,text.count<=1200,!text.contains("\0"),["e4","e6","custom"].contains(version),version != "custom" || profile != nil else{throw Failure()}
        let op=Operation()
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
                    lane.async{[self] in
                        do {
                            let remaining=deadline-ProcessInfo.processInfo.systemUptime
                            guard remaining>0 else{op.expire();try op.check();throw Failure()}
                            try begin(op,timeout:remaining)
                            defer{end(op)}
                            let w=try obtain(op)
                            let filename=(version=="custom" ? "custom-voice":"VirtualChat 伙伴-"+version)+"-"+UUID().uuidString+".wav"
                            let out=runtimeRoot.appendingPathComponent("outputs").appendingPathComponent(filename)
                            var keep=false
                            defer{if !keep{try? FileManager.default.removeItem(at:out)}}
                            var fields:[String:Any]=["event":"render","id":op.id.uuidString,"text":text,"filename":filename,"fast":requestFast]
                            if let nativeInput{fields["basePath"]=nativeInput.path}
                            try w.send(fields)
                            let answer=try w.read();try check(op)
                            guard answer["event"] as? String=="done",answer["id"] as? String==op.id.uuidString,
                              let audio=try? AVAudioFile(forReading:out),audio.length>3200,
                              audio.fileFormat.sampleRate==32000,audio.fileFormat.channelCount==1 else{throw Failure()}
                            keep=true;continuation.resume(returning:out)
                        }catch{
                            dropWorker();end(op);continuation.resume(throwing:error)
                        }
                    }
                }
            } onCancel:{self.cancel(op)}
        }catch {
            // If the new helper is unavailable, retain the established offline
            // CLI path; never repeat a cancelled or hung-up call.
            try check(op);try Task.checkCancellation()
            if isolatedRuntime{throw error}
            let remaining=deadline-ProcessInfo.processInfo.systemUptime
            guard remaining>=5 else {throw Failure(reason:"本机声库合成超时，请重试较短的回复。")}
            let child=try makeFallback(text:text,timeout:remaining)
            defer{clearFallback()}
            return try await withTaskCancellationHandler {
                let file=try await child.value
                do {try check(op);try Task.checkCancellation();return file}
                catch{try? FileManager.default.removeItem(at:file);throw error}
            } onCancel:{child.cancel()}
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
        active?.cancel();fallback?.cancel()
        if let w=worker{terminate(w)}
    }
}
