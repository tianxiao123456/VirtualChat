import Foundation
import AVFoundation
import Darwin
private struct Failure:Error{let message:String}
@main struct Liveness{
    @MainActor static func pid()throws->Int32{
        let p=Process(),out=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep")
        p.arguments=["-P",String(getpid()),"virtualchat-asr"]
        p.standardOutput=out;p.standardError=FileHandle.nullDevice
        try p.run();p.waitUntilExit()
        guard let id=Int32(String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),id>0 else{throw Failure(message:"No owned test worker")}
        return id
    }
    @MainActor static func start(_ session:LocalASRSession)async throws{
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var started=false
            session.start(ready:{started=true;c.resume()},partial:{_ in},failed:{if !started{c.resume(throwing:Failure(message:$0))}})
        }
    }
    @MainActor static func decode(_ session:LocalASRSession,_ samples:[Float])async->String{
        for i in stride(from:0,to:samples.count,by:1600){session.feed(Array(samples[i..<min(i+1600,samples.count)]))}
        return await withCheckedContinuation{session.finish($0.resume(returning:))}
    }
    @MainActor static func main()async throws{
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:pcm)
        let samples=Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
        LocalASRSession.setCallActive(true)
        try await Task.sleep(for:.seconds(2))
        let first=try pid()
        for i in 0..<20{
            let s=LocalASRSession();try await start(s)
            let transcript=await decode(s,samples)
            guard transcript.contains("语音通话"),try pid()==first else{throw Failure(message:"Turn \(i) lost transcript or resident process")}
        }
        print("PASS 20 resident turns on real model")
        let stalled=LocalASRSession()
        var failed:String?
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var started=false
            stalled.start(ready:{started=true;c.resume()},partial:{_ in},failed:{if started{failed=$0}else{c.resume(throwing:Failure(message:$0))}})
        }
        let now=ContinuousClock.now
        guard kill(first,SIGSTOP)==0 else{throw Failure(message:"Cannot pause owned child")}
        while failed==nil,now.duration(to:ContinuousClock.now) < .seconds(5){
            stalled.feed([Float](repeating:0,count:1600))
            try await Task.sleep(for:.milliseconds(100))
        }
        guard let failed, now.duration(to:ContinuousClock.now) < .seconds(5)else{throw Failure(message:"Stalled worker was not detected")}
        print("PASS paused worker detected in \(now.duration(to:ContinuousClock.now)): \(failed)")
        try await Task.sleep(for:.seconds(3))
        let next=try pid();guard next != first else{throw Failure(message:"Did not reconnect")}
        let s=LocalASRSession();try await start(s)
        let again=await decode(s,samples)
        guard again.contains("语音通话")else{throw Failure(message:"Reconnect transcript failed")}
        guard kill(next,SIGKILL)==0 else{throw Failure(message:"Cannot terminate owned idle child")}
        try await Task.sleep(for:.seconds(3))
        let third=try pid();guard third != next else{throw Failure(message:"Idle worker was not restarted")}
        let end=LocalASRSession();try await start(end)
        guard await decode(end,samples)==again else{throw Failure(message:"Idle restart transcript failed")}
        LocalASRSession.setCallActive(false)
        print("PASS automatic active-call reconnect after stopped and idle-exited subprocesses, correct text")
    }
}
