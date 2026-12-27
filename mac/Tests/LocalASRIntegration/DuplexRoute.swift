import Foundation
import AVFoundation

private struct Failure:Error{let message:String}
@MainActor private final class RouteFixture{
    let probe=LocalASRSession(role:.probe)
    var router:LocalVADPCMRouter!
    var fullActive=false
    var ready=false
    var decoding=false
    var promoting=false
    var failure:String?
    var promotions=0
    var verified=[String]()
    var candidates=[String]()
    init(){
        let probe=self.probe
        router=LocalVADPCMRouter(barge:true,preserveUtterance:true,forward:{probe.feed($0)},onPromotion:{[weak self] in
            Task{@MainActor [weak self] in
                guard let self else{return}
                self.promotions+=1
                self.promoteIfPossible()
            }
        })
    }
    func startVAD(rearm:Bool){
        ready=false;decoding=false
        let router=self.router!
        probe.startVAD(ready:{[weak self] in
            if rearm{router.activateVAD()}
            self?.ready=true
        },vad:{speech,position in router.receive(speech:speech,position:position)},failed:{[weak self] in self?.failure=$0})
    }
    func promoteIfPossible(){
        guard !fullActive,!promoting,router.phase == .promoting else{return}
        promoting=true
        probe.promoteToASR(ready:{[weak self] in
            Task{@MainActor [weak self] in
                guard let self else{return}
                while let batches=self.router.nextPromotionBatch(){
                    if batches.isEmpty{self.decoding=true;self.promoting=false;return}
                    guard await self.probe.replayPCMChunks(batches) else{self.failure="Probe replay failed";return}
                }
                self.failure="Probe buffer failed"
            }
        },partial:{[weak self] text in
            if !text.isEmpty{self?.candidates.append(text)}
            // Intentionally no external request/result in this callback.
        })
    }
    func feed(_ samples:[Float])async throws{
        for i in stride(from:0,to:samples.count,by:512){
            if let failure{throw Failure(message:failure)}
            router.feed(Array(samples[i..<min(i+512,samples.count)]))
            try await Task.sleep(for:.milliseconds(15))
        }
    }
    func wait(_ condition:()->Bool)async throws{
        let began=ContinuousClock.now
        while !condition(){
            if let failure{throw Failure(message:failure)}
            if began.duration(to:.now) > .seconds(12){throw Failure(message:"Timeout phase \(router.phase)")}
            try await Task.sleep(for:.milliseconds(20))
        }
    }
    func endpoint()async throws->(DuplexPCMArchive,String){
        guard decoding,let archive=router.takeUtteranceForFullReplay() else{throw Failure(message:"No recognized endpoint")}
        let probeFinal=await withCheckedContinuation{continuation in probe.finish{continuation.resume(returning:$0)}}
        decoding=false;return(archive,probeFinal)
    }
    func startFull()async throws->LocalASRSession{
        fullActive=true
        let full=LocalASRSession(role:.full)
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            full.start(ready:{ready=true;c.resume()},partial:{_ in},failed:{[weak self] why in
                if !ready{ready=true;c.resume(throwing:Failure(message:why))}
                else{self?.failure=why}
            })
        }
        return full
    }
    func finalFull(_ full:LocalASRSession)async throws->String{
        let result=await withCheckedContinuation{c in full.finish{c.resume(returning:$0)}}
        if let failure{throw Failure(message:failure)}
        fullActive=false;verified.append(result)
        promoteIfPossible()
        return result
    }
    func close(){router.close();probe.stop()}
}

@main struct DuplexRouteSmoke{
    @MainActor static func main()async throws{
        UserDefaults.standard.set("zh",forKey:LocalASRSession.languageKey)
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]))
        guard file.processingFormat.sampleRate==16000,file.processingFormat.channelCount==1 else{throw Failure(message:"Expected mono 16k fixture")}
        let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:pcm)
        let speech=Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
        let silence=[Float](repeating:0,count:8192)
        LocalASRSession.setDuplexCallActive(true)
        defer{LocalASRSession.setDuplexCallActive(false)}
        let route=RouteFixture();defer{route.close()}
        route.startVAD(rearm:false);try await route.wait{route.ready}
        try await route.feed(silence)
        var clicks=silence
        for n in stride(from:0,to:clicks.count,by:2000){clicks[n]=0.9}
        try await route.feed(clicks);try await route.feed(silence)
        precondition(route.promotions==0 && route.verified.isEmpty)
        // Synthetic playback echo: probe recognizes, local lexical filter
        // rejects its finalized candidate, and full is never started.
        try await route.feed(speech);try await route.wait{route.decoding}
        try await route.feed(silence)
        let echo=try await route.endpoint()
        precondition(!echo.1.isEmpty && route.verified.isEmpty && !route.fullActive)
        route.startVAD(rearm:true);try await route.wait{route.ready}
        try await route.feed(silence)
        // Actual first accepted utterance: "model output" remains local
        // until real final CTC result using exactly the indexed archive.
        try await route.feed(speech);try await route.wait{route.decoding}
        try await route.feed(silence)
        let one=try await route.endpoint()
        precondition(!one.0.chunks.isEmpty && route.verified.isEmpty)
        let full=try await route.startFull()
        let replay1=await full.replayPCMChunks(one.0.chunks);precondition(replay1)
        route.startVAD(rearm:true);try await route.wait{route.ready}
        // Speak an intentionally identical next sentence while full still
        // owns the decode lease. VAD qualifies; probe CTC remains paused;
        // the following PCM is queued and not uploaded/interrupted.
        try await route.feed(speech);try await route.feed(silence)
        try await route.wait{route.router.phase == .promoting}
        precondition(route.fullActive && !route.decoding && !route.promoting && route.verified.isEmpty)
        let text1=try await route.finalFull(full)
        precondition(text1.contains("语音通话"))
        try await route.wait{route.decoding}
        let two=try await route.endpoint()
        let full2=try await route.startFull()
        let replay2=await full2.replayPCMChunks(two.0.chunks);precondition(replay2)
        let text2=try await route.finalFull(full2)
        precondition(text2==text1 && route.verified.count==2)
        print("PASS real signed VAD→probe→endpoint→full, reject finalized echo, next utterance queued during full, exact final twice (non-overlap intentional repeat preserved):",text1,text2)
    }
}
