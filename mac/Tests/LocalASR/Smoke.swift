import Foundation
import AVFoundation
struct Failure:Error{let message:String}
@main struct Smoke{
    @MainActor static func start(_ session:LocalASRSession)async throws->Double{
        let t=Date()
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            session.start(ready:{c.resume()},partial:{_ in},failed:{c.resume(throwing:Failure(message:$0))})
        }
        return Date().timeIntervalSince(t)*1000
    }
    @MainActor static func decode(_ session:LocalASRSession,_ samples:[Float])async->String{
        for i in stride(from:0,to:samples.count,by:1600){
            session.feed(Array(samples[i..<min(i+1600,samples.count)]))
        }
        return await withCheckedContinuation{(c:CheckedContinuation<String,Never>) in session.finish{c.resume(returning:$0)}}
    }
    @MainActor static func main()async throws{
        guard LocalASRSession.isAvailable else{throw Failure(message:"Runtime is missing")}
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        guard file.processingFormat.sampleRate==16000,file.processingFormat.channelCount==1,
              let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))else{throw Failure(message:"Unexpected WAV")}
        try file.read(into:pcm)
        guard let p=pcm.floatChannelData?[0]else{throw Failure(message:"Unexpected PCM")}
        let samples=Array(UnsafeBufferPointer(start:p,count:Int(pcm.frameLength)))
        LocalASRSession.prewarm()
        try await Task.sleep(for:.milliseconds(1500))
        let first=LocalASRSession()
        let cold=try await start(first)
        let rival=LocalASRSession()
        let refused=await withCheckedContinuation{(c:CheckedContinuation<Bool,Never>) in rival.start(ready:{c.resume(returning:false)},partial:{_ in},failed:{_ in c.resume(returning:true)})}
        guard refused else{throw Failure(message:"Competing microphone stream accepted")}
        let value=await decode(first,samples)
        guard value.contains("语音通话")else{throw Failure(message:"Unexpected first text: "+value)}
        let second=LocalASRSession(),warm=try await start(second)
        second.feed(Array(samples.prefix(1600)));second.stop()
        let third=LocalASRSession(),handoff=try await start(third)
        let again=await decode(third,samples)
        guard again==value else{throw Failure(message:"Stale canceled stream: "+again)}
        print(String(format:"PASS prewarm owner %.2f ms, warm %.2f ms, cancelled-to-new owner %.2f ms; actual final text %@",cold,warm,handoff,value))
    }
}
