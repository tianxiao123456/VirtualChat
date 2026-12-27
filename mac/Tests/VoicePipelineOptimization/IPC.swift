import Foundation
import AVFoundation
import Darwin

private struct TestFailure:Error{let reason:String}
private final class VADCounter:@unchecked Sendable{
    private let lock=NSLock();private var values=[(Bool,UInt64)]()
    func add(_ voiced:Bool,_ sample:UInt64){lock.lock();values.append((voiced,sample));lock.unlock()}
    var snapshot:[(Bool,UInt64)]{lock.lock();defer{lock.unlock()};return values}
}
@main struct IPCBenchmark {
    @MainActor static func pid()throws->Int32{
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep")
        p.arguments=["-P",String(getpid()),"virtualchat-asr"];p.standardOutput=out;p.standardError=FileHandle.nullDevice
        try p.run();p.waitUntilExit()
        guard let i=Int32(String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),i>0 else{throw TestFailure(reason:"No owned worker")}
        return i
    }
    static func cpu()->Double{
        var usage=rusage()
        getrusage(RUSAGE_SELF,&usage)
        return Double(usage.ru_utime.tv_sec+usage.ru_stime.tv_sec)+Double(usage.ru_utime.tv_usec+usage.ru_stime.tv_usec)/1e6
    }
    static func stamp()->Double{ProcessInfo.processInfo.systemUptime}
    @MainActor static func start(_ session:LocalASRSession,_ partial:@escaping(String)->Void)async throws{
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var started=false
            session.start(ready:{started=true;c.resume()},partial:partial,failed:{if !started{started=true;c.resume(throwing:TestFailure(reason:$0))}})
        }
    }
    @MainActor static func runVAD(_ samples:[Float])async throws->Double{
        let session=LocalASRSession(),counter=VADCounter()
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var started=false
            session.startVAD(ready:{started=true;c.resume()},vad:{counter.add($0,$1)},failed:{if !started{started=true;c.resume(throwing:TestFailure(reason:$0))}})
        }
        let began=stamp()
        for i in stride(from:0,to:samples.count,by:320){session.feed(Array(samples[i..<min(i+320,samples.count)]))}
        let expected=samples.count/512
        while counter.snapshot.count<expected && stamp()-began<5{try await Task.sleep(for:.milliseconds(1))}
        let received=counter.snapshot
        precondition(received.count==expected && received.allSatisfy{!$0.0})
        precondition(received.enumerated().allSatisfy{$1.1==UInt64(($0+1)*512)})
        session.stop();return stamp()-began
    }
    @MainActor static func runCTC(_ samples:[Float])async throws->(Double,[String],String){
        let session=LocalASRSession();var partials=[String]()
        try await start(session){partials.append($0)}
        let began=stamp()
        for i in stride(from:0,to:samples.count,by:320){session.feed(Array(samples[i..<min(i+320,samples.count)]))}
        let final=await withCheckedContinuation{(c:CheckedContinuation<String,Never>) in session.finish{c.resume(returning:$0)}}
        return(stamp()-began,partials,final)
    }
    @MainActor static func main()async throws{
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:pcm)
        let samples=Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
        LocalASRSession.setCallActive(true)
        try await Task.sleep(for:.seconds(2))
        let first=try pid()
        var ctc=[Double](),vad=[Double](),partialFixture:[String]?
        let began=cpu()
        for _ in 0..<10{
            let v=try await runCTC(samples);ctc.append(v.0)
            precondition(v.2.contains("语音通话"))
            if let partialFixture{precondition(partialFixture==v.1)}else{partialFixture=v.1}
        }
        for _ in 0..<10{vad.append(try await runVAD([Float](repeating:0,count:48000)))}
        let processCPU=cpu()-began
        let retained=try pid();precondition(retained==first)
        print("SWIFT_IPC_CPU_SECONDS",processCPU,"VAD_WALL",vad.sorted()[vad.count/2],"CTC_WALL",ctc.sorted()[ctc.count/2],"PARTIALS",partialFixture ?? [])
        #if OPTIMIZED
        LocalASRSession.trimIdleResources()
        let activeCallPID=try pid();precondition(activeCallPID==first,"active call must never be reaped")
        let owner=LocalASRSession();try await start(owner){_ in}
        LocalASRSession.setCallActive(false)
        LocalASRSession.trimIdleResources()
        let activeOwnerPID=try pid();precondition(activeOwnerPID==first,"active ASR owner must never be reaped")
        owner.stop()
        LocalASRSession.trimIdleResources()
        try await Task.sleep(for:.milliseconds(1200))
        let reopened=try await runCTC(samples)
        let second=try pid()
        precondition(second != first && reopened.2.contains("语音通话"))
        LocalASRSession.trimIdleResources()
        print("PASS pressure trimming only idle, no active call/owner loss; correct reopen")
        #else
        LocalASRSession.setCallActive(false)
        #endif
    }
}
