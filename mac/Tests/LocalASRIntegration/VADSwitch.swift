import Foundation
import AVFoundation
import Darwin

private struct Failure:Error{let message:String}
private final class Probe:@unchecked Sendable{
    private let lock=NSLock()
    private var frames:UInt64=0,triggered=0
    func frame(_ end:UInt64){lock.lock();frames=end;lock.unlock()}
    func trigger(){lock.lock();triggered+=1;lock.unlock()}
    func resetFrames(){lock.lock();frames=0;lock.unlock()}
    var position:UInt64{lock.lock();defer{lock.unlock()};return frames}
    var promotions:Int{lock.lock();defer{lock.unlock()};return triggered}
}
@MainActor private final class NativeProbe{
    let session=LocalASRSession(),probe=Probe()
    var router:LocalVADPCMRouter!
    var ready=false
    var decoding=false
    var lastFailure:String?
    init(){
        router=LocalVADPCMRouter(barge:true,forward:{[session] samples in session.feed(samples)},onPromotion:{[weak self,probe] in
            probe.trigger()
            Task{@MainActor [weak self] in
                guard let self else{return}
                self.decoding=false
                self.session.promoteToASR(ready:{[weak self] in
                    self?.router.activateASR();self?.decoding=true
                },partial:{_ in})
            }
        })
    }
    func start(){
        ready=false;lastFailure=nil;probe.resetFrames()
        let router=self.router!,probe=self.probe
        session.startVAD(ready:{[weak self] in self?.ready=true},vad:{speech,end in
            probe.frame(end);router.receive(speech:speech,position:end)
        },failed:{[weak self] text in self?.lastFailure=text})
    }
    func rearm(){
        ready=false;decoding=false;probe.resetFrames()
        router.beginVADRearm(suppressUntilSilence:true)
        let router=self.router!,probe=self.probe
        session.rearmVAD(ready:{[weak self] in
            self?.router.activateVAD();self?.ready=true
        },vad:{speech,end in
            probe.frame(end);router.receive(speech:speech,position:end)
        })
    }
    func feed(_ samples:[Float])async throws{
        for offset in stride(from:0,to:samples.count,by:512){
            if let lastFailure{throw Failure(message:lastFailure)}
            router.feed(Array(samples[offset..<min(samples.count,offset+512)]))
            try await Task.sleep(for:.milliseconds(12))
        }
    }
    func finish()async throws->String{
        let result=await withCheckedContinuation{continuation in session.finish{continuation.resume(returning:$0)}}
        if let lastFailure{throw Failure(message:lastFailure)}
        return result
    }
    func stop(){router.close();session.stop()}
}

@main struct VADSwitchSmoke{
    @MainActor static func until(_ condition:()->Bool,timeout:Duration = .seconds(12))async throws{
        let began=ContinuousClock.now
        while !condition(){
            if began.duration(to:ContinuousClock.now)>=timeout{throw Failure(message:"Timeout")}
            try await Task.sleep(for:.milliseconds(20))
        }
    }
    @MainActor static func pid() throws->Int32{
        let child=Process(),output=Pipe()
        child.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep")
        child.arguments=["-P",String(getpid()),"virtualchat-asr"]
        child.standardOutput=output;child.standardError=FileHandle.nullDevice
        try child.run();child.waitUntilExit()
        guard let id=Int32(String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)),id>0 else{throw Failure(message:"Missing owned worker")}
        return id
    }
    @MainActor static func main()async throws{
        guard LocalASRSession.isAvailable else{throw Failure(message:"Native runtime missing")}
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        guard file.processingFormat.sampleRate==16000,file.processingFormat.channelCount==1 else{throw Failure(message:"Expected mono 16k synthetic WAV")}
        let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:pcm)
        let speech=Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
        LocalASRSession.setCallActive(true)
        defer{LocalASRSession.setCallActive(false)}
        let capture=NativeProbe();capture.start()
        try await until{capture.ready || capture.lastFailure != nil}
        precondition(capture.ready && capture.lastFailure==nil)
        let worker=try pid()
        let silence=[Float](repeating:0,count:16384)
        try await capture.feed(silence)
        try await until{capture.probe.position>=16384}
        precondition(capture.probe.promotions==0 && capture.router.phase == .vad)
        var clicks=silence
        for at in stride(from:0,to:clicks.count,by:3072){clicks[at]=0.8}
        try await capture.feed(clicks)
        try await until{capture.probe.position>=32768}
        precondition(capture.probe.promotions==0 && capture.router.phase == .vad)
        print("PASS signed native VAD silence and short clicks stay in VAD mode")
        // Treat a first recognized playback-shaped utterance as an echo.
        try await capture.feed(speech)
        try await until{capture.decoding || capture.lastFailure != nil}
        precondition(capture.decoding && capture.probe.promotions==1)
        let actualPID=try pid();precondition(actualPID==worker)
        capture.rearm()
        try await until{capture.ready || capture.lastFailure != nil}
        precondition(capture.ready && capture.router.phase == .vad)
        try await capture.feed(silence)
        try await until{capture.probe.position>=16384}
        let rearmPID=try pid();precondition(capture.probe.promotions==1 && rearmPID==worker)
        print("PASS echo rejection demotes same signed native process to VAD")
        // User speaks after silence: capture has no microphone restart, and
        // the actual VAD→CTC handoff uses the 500ms indexed pre-roll.
        try await capture.feed(speech)
        try await until{capture.decoding || capture.lastFailure != nil}
        precondition(capture.decoding && capture.probe.promotions==2)
        try await capture.feed(silence)
        let transcript=try await capture.finish()
        precondition(transcript.contains("语音通话"))
        let decodePID=try pid();precondition(decodePID==worker)
        print("PASS same worker VAD→ASR twice, actual final text",transcript)
        capture.stop()

        // Pause only the child owned by this synthetic test. VAD must receive
        // ack supervision as ASR did; no stalled partial/echo can be submitted.
        let stalled=NativeProbe();stalled.start()
        try await until{stalled.ready || stalled.lastFailure != nil}
        precondition(stalled.ready)
        guard kill(worker,SIGSTOP)==0 else{throw Failure(message:"Unable to pause owned test worker")}
        let began=ContinuousClock.now
        while stalled.lastFailure==nil,began.duration(to:ContinuousClock.now) < .seconds(5){
            stalled.router.feed([Float](repeating:0,count:1600))
            try await Task.sleep(for:.milliseconds(100))
        }
        precondition(stalled.lastFailure != nil)
        print("PASS VAD native ack stall detected",began.duration(to:ContinuousClock.now))
        try await Task.sleep(for:.seconds(3))
        let recoveredPID=try pid();precondition(recoveredPID != worker)
        stalled.stop()
        let recovered=NativeProbe();recovered.start()
        try await until{recovered.ready || recovered.lastFailure != nil}
        precondition(recovered.ready)
        try await recovered.feed(silence)
        try await recovered.feed(speech)
        try await until{recovered.decoding || recovered.lastFailure != nil}
        precondition(recovered.decoding)
        try await recovered.feed(silence)
        let recoveredText=try await recovered.finish();precondition(recoveredText==transcript)
        recovered.stop()
        print("PASS active-call reconnect and correct text after VAD stall")
    }
}
