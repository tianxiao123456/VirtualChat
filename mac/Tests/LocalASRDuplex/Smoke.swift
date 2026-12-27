import Foundation
import AVFoundation
import Darwin

private struct Failure:Error{let message:String}
private final class Frames:@unchecked Sendable{
    private let lock=NSLock();private var values:[(Bool,UInt64)]=[]
    func add(_ voiced:Bool,_ end:UInt64){lock.lock();values.append((voiced,end));lock.unlock()}
    var snapshot:[(Bool,UInt64)]{lock.lock();defer{lock.unlock()};return values}
}
@main struct DuplexSmoke{
    static func clock()->Double{ProcessInfo.processInfo.systemUptime}
    static func load(_ path:String)throws->[Float]{
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:path))
        guard file.processingFormat.sampleRate==16000,file.processingFormat.channelCount==1,let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))else{throw Failure(message:"Bad fixture")}
        try file.read(into:pcm);return Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
    }
    static func workers()throws->[Int32]{
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep");p.arguments=["-P",String(getpid()),"virtualchat-asr"]
        p.standardOutput=out;p.standardError=FileHandle.nullDevice;try p.run();p.waitUntilExit()
        return String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).split(whereSeparator:{$0.isWhitespace}).compactMap{Int32($0)}.sorted()
    }
    static func resources(_ pids:[Int32])throws{
        for pid in pids{
            let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/bin/ps");p.arguments=["-o","rss=,time=,command=","-p",String(pid)];p.standardOutput=out
            try p.run();p.waitUntilExit();let line=String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
            let parts=line.split(whereSeparator:{$0.isWhitespace})
            let t=Process(),tout=Pipe();t.executableURL=URL(fileURLWithPath:"/bin/ps");t.arguments=["-M","-p",String(pid)];t.standardOutput=tout
            try t.run();t.waitUntilExit();let threadLines=String(decoding:tout.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).split(separator:"\n")
            print("worker",pid,"RSS_KiB",parts.first ?? "?", "CPU",parts.dropFirst().first ?? "?", "threads",max(0,threadLines.count-1),"front",line.contains(" front"))
        }
    }
    @MainActor static func waitCount(_ count:Int)async throws->[Int32]{
        let began=clock()
        while clock()-began<4 {
            let pids=try workers()
            if pids.count==count{return pids}
            if pids.count>2{throw Failure(message:"More than two resident workers")}
            try await Task.sleep(for:.milliseconds(30))
        }
        throw Failure(message:"Unexpected worker count: \(try workers())")
    }
    @MainActor static func start(_ s:LocalASRSession)async throws{
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            s.start(ready:{ready=true;c.resume()},partial:{_ in},failed:{if !ready{ready=true;c.resume(throwing:Failure(message:$0))}else{fputs("ASR error: \($0)\n",stderr);exit(2)}})
        }
    }
    @MainActor static func denied(_ s:LocalASRSession)async->Bool{
        await withCheckedContinuation{(c:CheckedContinuation<Bool,Never>) in
            s.start(ready:{c.resume(returning:false)},partial:{_ in},failed:{_ in c.resume(returning:true)})
        }
    }
    @MainActor static func finalize(_ s:LocalASRSession)async->String{
        await withCheckedContinuation{(c:CheckedContinuation<String,Never>) in s.finish{c.resume(returning:$0)}}
    }
    static func chunks(_ samples:[Float],amount:Int=777)->[[Float]]{
        stride(from:0,to:samples.count,by:amount).map{Array(samples[$0..<min($0+amount,samples.count)])}
    }
    @MainActor static func runMode(_ mode:String,speech:[Float],number:[Float])async throws{
        UserDefaults.standard.set(mode,forKey:LocalASRSession.languageKey)
        LocalASRSession.setDuplexCallActive(true)
        _=try await waitCount(2)
        let probe=LocalASRSession(role:.probe),frames=Frames()
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            probe.startVAD(ready:{ready=true;c.resume()},vad:{frames.add($0,$1)},failed:{if !ready{ready=true;c.resume(throwing:Failure(message:$0))}else{fputs("VAD error: \($0)\n",stderr);exit(3)}})
        }
        let workerPIDs=try await waitCount(2)
        probe.feed(Array(repeating:0,count:8192));probe.feed(Array(repeating:0,count:8192))
        let began=clock()
        while frames.snapshot.count<32 && clock()-began<3{try await Task.sleep(for:.milliseconds(10))}
        guard frames.snapshot.count==32,frames.snapshot.enumerated().allSatisfy({!$0.element.0 && $0.element.1==UInt64(($0.offset+1)*512)})else{throw Failure(message:"VAD positions invalid")}
        await withCheckedContinuation{(c:CheckedContinuation<Void,Never>) in probe.promoteToASR(ready:{c.resume()},partial:{_ in})}
        let noFull=await denied(LocalASRSession())
        guard noFull else{throw Failure(message:"Full decode acquired before probe fence")}
        guard await probe.replayPCMChunks(chunks(Array(speech.prefix(12000)),amount:777)) else{throw Failure(message:"Probe backlog replay failed")}
        for c in chunks(Array(speech.dropFirst(12000).prefix(4000)),amount:1600){probe.feed(c)}
        let cancelStart=clock()
        let cancelled=await probe.cancelDecoderForHandoff()
        guard cancelled else{throw Failure(message:"Cancel ACK missing")}
        let cancelMS=(clock()-cancelStart)*1000
        let full=LocalASRSession(),fullReady=clock();try await start(full)
        let fullReadyMS=(clock()-fullReady)*1000
        let noProbe=await denied(LocalASRSession(role:.probe))
        guard noProbe else{throw Failure(message:"Probe decode acquired while full active")}
        let replayStart=clock()
        guard await full.replayPCMChunks(chunks(speech)) else{throw Failure(message:"PCM replay failed")}
        let replayMS=(clock()-replayStart)*1000
        let text=await finalize(full)
        let normalized=text.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        if mode=="zh"{guard normalized=="你好请帮我打开语音通话" else{throw Failure(message:"Chinese final: "+text)}}
        else{guard ["hello please open the voice call","hello please opened the voice call"].contains(normalized)else{throw Failure(message:"English final: "+text)}}
        let after=try workers();guard after==workerPIDs else{throw Failure(message:"Worker restarted unexpectedly")}
        print("PASS",mode,"cancel ms",cancelMS,"full ready ms",fullReadyMS,"replay ms",replayMS,"final",text)
        // Native final event (not cancellation) is a valid, stronger fence.
        let frontNumber=LocalASRSession(role:.probe);try await start(frontNumber)
        for c in chunks(number,amount:1600){frontNumber.feed(c)}
        let frontText=await finalize(frontNumber)
        let fullNumber=LocalASRSession();try await start(fullNumber)
        guard await fullNumber.replayPCMChunks(chunks(number)) else{throw Failure(message:"Numeric replay failed")}
        let numberText=await finalize(fullNumber)
        let expected=mode=="zh" ? "2026年":"0123"
        guard numberText.contains(expected) else{throw Failure(message:"Numeric conversion: "+numberText)}
        let merged=DuplexASRTextMerge.merge(stableProbePrefix:frontText,fullText:numberText)
        guard merged==numberText.trimmingCharacters(in:.whitespacesAndNewlines) else{throw Failure(message:"Full result not authoritative")}
        print("PASS",mode,"probe-final fence and full authoritative ITN",frontText,"=>",numberText)
        // Cancel/reject invalid oversized replay, then verify new owned stream.
        let oversized=LocalASRSession();try await start(oversized)
        let invalid=await oversized.replayPCM([Float](repeating:0,count:1_440_001))
        guard !invalid else{throw Failure(message:"Accepted >90s replay")}
        try await Task.sleep(for:.milliseconds(700))
        // Full may be safely reaped after aborted decode; probe still retained.
        let cancelledReplay=LocalASRSession();try await start(cancelledReplay)
        let task=Task{await cancelledReplay.replayPCMChunks(Array(repeating:Array(repeating:Float(0),count:16000),count:40))}
        try await Task.sleep(for:.milliseconds(10))
        let rivalReplay=await cancelledReplay.replayPCMChunks([[0,0]])
        guard !rivalReplay else{throw Failure(message:"Concurrent replay accepted")}
        task.cancel()
        let cancelledOK=await task.value
        guard !cancelledOK else{throw Failure(message:"Cancellation did not stop long replay")}
        try await Task.sleep(for:.milliseconds(700))
        let retry=LocalASRSession();try await start(retry)
        guard await retry.replayPCMChunks(chunks(speech)) else{throw Failure(message:"Replay after cancellation failed")}
        let retryText=await finalize(retry)
        guard retryText==text else{throw Failure(message:"Stale cancellation contaminated result")}
        let pids=try await waitCount(2)
        try resources(pids)
        LocalASRSession.setDuplexCallActive(false)
        let remaining=try await waitCount(1)
        guard pids.contains(remaining[0]) else{throw Failure(message:"Incorrect hangup retention")}
        print("PASS",mode,"bounded replay, re-open, immediate probe release; full stays resident")
    }
    @MainActor static func main()async throws{
        UserDefaults.standard.set("local",forKey:"studio.asr.engine.v1")
        guard LocalASRSession.isProbeAvailable,LocalASRSession.isBilingualAvailable else{throw Failure(message:"Missing native runtime")}
        let zh=try load(CommandLine.arguments[1]),en=try load(CommandLine.arguments[2]),zhNum=try load(CommandLine.arguments[3]),enNum=try load(CommandLine.arguments[4])
        try await runMode("zh",speech:zh,number:zhNum)
        try await runMode("bilingual",speech:en,number:enNum)
        LocalASRSession.trimIdleResources()
        _=try await waitCount(0)
        UserDefaults.standard.removeObject(forKey:LocalASRSession.languageKey)
        UserDefaults.standard.removeObject(forKey:"studio.asr.engine.v1")
        print("PASS all staged two-worker ASR tests")
    }
}
