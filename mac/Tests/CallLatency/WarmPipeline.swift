import Foundation
import AVFoundation
@MainActor final class SyntheticCallInput:CallListening{
    var result:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){self.result=result;ready()}
    func stop(){result=nil}
}
@MainActor final class SilentCallOutput:CallPlaying{
    var played=0
    func stop(){}
    func play(_ file:URL,volume:Float) async throws{
        let wav=try AVAudioFile(forReading:file)
        precondition(wav.length>3200 && wav.fileFormat.sampleRate==32000 && wav.fileFormat.channelCount==1)
        played+=1
    }
}
@main struct CallWarmPipeline{
    @MainActor static func wait(_ test:@escaping()->Bool,limit:TimeInterval=90) async throws {
        let deadline=ContinuousClock.now.advanced(by:.seconds(limit))
        while ContinuousClock.now<deadline{
            if test(){return};try await Task.sleep(for:.milliseconds(10))
        }
        throw CallError("synthetic pipeline timeout")
    }
    @MainActor static func main()async throws{
        let input=SyntheticCallInput(),output=SilentCallOutput()
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:"+CommandLine.arguments[1]+"/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        let call=VoiceCallModel(listener:input,player:output)
        defer{call.hangUp()}
        let dialing=ContinuousClock.now
        call.start(cfg);try await wait{call.started != nil && call.phase == .listening}
        print("SYNTHETIC_CALL_READY_AFTER",dialing.duration(to:ContinuousClock.now))
        for round in 1...2{
            input.result?("固定测试")
            try await wait{call.latestLatency != nil}
            let timing=call.latestLatency!
            precondition(timing.estimatedSpeechEndToPlaybackMS==nil)
            print("ROUND",round,"LOCAL_LOOPBACK_FIRST_DELTA_MS",timing.apiFirstDeltaMS ?? -1,"FIRST_CLAUSE_MS",timing.firstClauseMS ?? -1,"WAVE_MS",timing.waveformMS ?? -1,"FINAL_TO_PLAYER_MS",timing.finalizedToPlaybackMS)
            try await wait{call.phase == .listening}
        }
        precondition(output.played==3)
        print("PASS real local e4 WAVs with fake microphone, local SSE and silent output; second identical clause uses in-call cache")
    }
}
