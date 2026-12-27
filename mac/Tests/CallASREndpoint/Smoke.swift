import Foundation
import AVFoundation

private enum E:Error{case invalidFixture,timeout,native(String)}
@main struct CallASREndpointSmoke{
    @MainActor static func run(_ pcm:[Float],gain:Float,noise:Float,label:String)async throws{
        #if OLDASR
        let decoder=LocalASRSession(role:.probe)
        #else
        let decoder=LocalASRSession(role:.probe,trackAcoustics:true,callLatencyPriority:true)
        #endif
        defer{decoder.stop()}
        var ready=false,partial="",updated:ContinuousClock.Instant?,failure:String?
        decoder.start(ready:{ready=true},partial:{v in if partial != v{partial=v;updated = .now}},failed:{failure=$0})
        let launch=ContinuousClock.now
        while !ready{
            if let failure{throw E.native(failure)}
            if launch.duration(to:.now) > .seconds(12){throw E.timeout}
            try await Task.sleep(for:.milliseconds(5))
        }
        // Identical real-time PCM input each run. No actual mic/online service.
        // Preserve normal amplitude for reference endpoint when testing weak/noise.
        let peak=pcm.map{abs($0)}.max() ?? 0
        guard peak>0,let last=pcm.lastIndex(where:{abs($0)>peak*0.01}) else{throw E.invalidFixture}
        let activity=CallAudioActivity();activity.beginRecognizing()
        let format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:16000,channels:1,interleaved:false)!
        let buf=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:512)!
        let t=ContinuousClock.now
        var rng:UInt32=42,doneAt:ContinuousClock.Instant?,final:String?
        let clock=ContinuousClock(),durationMS=Double(last+1)/16
        for off in stride(from:0,to:last+16000*4,by:512){
            let deadline=t.advanced(by:.microseconds(Int64(off+512)*1_000_000/16000));try await clock.sleep(until:deadline)
            var block=[Float]();block.reserveCapacity(512)
            for i in off..<off+512{
                rng=rng &* 1664525 &+ 1013904223
                let n=(Float(rng>>8)/16_777_216*2-1)*noise
                block.append((i<pcm.count ? pcm[i]*gain:0)+n)
            }
            buf.frameLength=512;block.withUnsafeBufferPointer{buf.floatChannelData![0].update(from:$0.baseAddress!,count:512)}
            activity.observe(buf);decoder.feed(block)
            if let failure{throw E.native(failure)}
            let stable=updated?.duration(to:.now)
            #if OLDASR
            let yes=LocalASRTurnEndpoint.shouldFinish(text:partial,quiet:activity.quietFor,stable:stable,speechElapsed:activity.speechElapsed,allowLengthCap:false)
            #else
            let yes=LocalASRTurnEndpoint.shouldFinish(text:partial,quiet:activity.quietFor,stable:stable,speechElapsed:activity.speechElapsed,allowLengthCap:false,classifiedQuiet:decoder.acousticTail.quiet,onsetQuiet:activity.onsetQuietFor)
            #endif
            if yes{doneAt = .now;decoder.finish{final=$0};break}
        }
        guard let doneAt else{
            print("RESULT \(label) noEndpointWithin4000ms partial=\(partial)")
            #if OLDASR
            return
            #else
            throw E.timeout
            #endif
        }
        while final==nil{
            if let failure{throw E.native(failure)}
            if doneAt.duration(to:.now) > .seconds(5){throw E.timeout}
            try await Task.sleep(for:.milliseconds(2))
        }
        let boundary=t.advanced(by:.microseconds(Int64(durationMS*1000)))
        print("RESULT \(label) endToEndpoint=\(boundary.duration(to:doneAt)) endToFinal=\(boundary.duration(to:.now)) text=\(final!)")
        #if !OLDASR
        guard ASRRefinementPolicy.lexical(final!)=="你好请帮我打开语音通话",doneAt>=boundary else{throw E.native("QUALITY_FAIL \(label) premature or incorrect final: \(final!)")}
        #endif
    }
    @MainActor static func main()async throws{
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:CommandLine.arguments[1]),commonFormat:.pcmFormatFloat32,interleaved:false)
        let buf=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length))!
        try file.read(into:buf);let x=Array(UnsafeBufferPointer(start:buf.floatChannelData![0],count:Int(buf.frameLength)))
        LocalASRSession.setDuplexCallActive(true);defer{LocalASRSession.setDuplexCallActive(false)}
        try await run(x,gain:1,noise:0,label:"clean")
        try await run(x,gain:0.12,noise:0,label:"weak")
        try await run(x,gain:1,noise:0.045,label:"steadyNoise")
    }
}
