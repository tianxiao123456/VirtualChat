import Foundation
import AVFoundation

@MainActor private final class SyntheticListener:CallListening {
    var input:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){input=result;ready()}
    func stop(){input=nil}
}
@MainActor private final class CheckedAudio:CallPlaying {
    var renderedDurations=[Double]()
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{
        let wav=try AVAudioFile(forReading:file)
        precondition(wav.fileFormat.sampleRate==32000 && wav.fileFormat.channelCount==1 && wav.length>3200)
        let buffer=AVAudioPCMBuffer(pcmFormat:wav.processingFormat,frameCapacity:AVAudioFrameCount(wav.length))!
        try wav.read(into:buffer)
        let values=UnsafeBufferPointer(start:buffer.floatChannelData![0],count:Int(buffer.frameLength))
        precondition(values.allSatisfy(\.isFinite) && values.map{abs($0)}.max()!>0.001)
        let duration=Double(wav.length)/wav.fileFormat.sampleRate
        renderedDurations.append(duration)
        // Check the actual local WAV as playback would, without audible output.
        let p=try AVAudioPlayer(contentsOf:file)
        precondition(p.prepareToPlay() && p.duration>0.1)
        try await Task.sleep(for:.milliseconds(30))
    }
}
@main struct Runner{
    @MainActor static func main()async throws{
        let port=CommandLine.arguments[1]
        let helper=URL(fileURLWithPath:CommandLine.arguments[2])
        let worker=CallVoiceSession(version:"e4",helper:helper,fast:true)
        worker.setCallActive(true);defer{worker.close()}
        worker.prewarm();try await worker.waitUntilReady(timeout:90)
        // First generated audio is measured after the same e4 prewarm, and not
        // by cache hits from an earlier call.
        let input=SyntheticListener(),player=CheckedAudio()
        var rendered=[String](), paths=[URL]()
        let model=VoiceCallModel(listener:input,player:player,synthesize:{text,_,_ in
            rendered.append(text)
            let wav=try await worker.synthesize(text:text,timeout:90,lowLatency:true)
            paths.append(wav);return wav
        })
        model.start(.init(settings:.init(baseURL:"http://127.0.0.1:"+port+"/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6))
        guard let send=input.input else{throw CallError("Fixture listener not ready")}
        send("请用两句话回答")
        let began=ContinuousClock.now
        while model.phase != .listening && model.phase != .paused {
            guard began.duration(to:.now) < .seconds(100) else{throw CallError("Fixture timeout")}
            try await Task.sleep(for:.milliseconds(15))
        }
        if model.phase == .paused{throw CallError("Fixture paused: "+model.warning)}
        guard let metric=model.latestLatency,let delta=metric.apiFirstDeltaMS,let clause=metric.firstClauseMS,let wave=metric.waveformMS else{throw CallError("Missing metrics")}
        precondition(player.renderedDurations.count==rendered.count && !rendered.isEmpty)
        print("TTFT_MS",delta,"CLAUSE_MS",clause,"WAV_MS",wave,"PLAYBACK_PROXY_MS",metric.finalizedToPlaybackMS,"SEGMENTS",rendered.count)
        for text in rendered{print("CHUNK",text)}
        model.hangUp()
        precondition(paths.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        print("PASS local e4 32 kHz mono finite nonzero WAVs via real streaming model; no microphone/speaker/network provider")
    }
}
