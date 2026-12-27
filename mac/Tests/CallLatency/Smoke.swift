import Foundation
@main struct LatencySmoke{
    static func main(){
        let began=ContinuousClock.now
        var trace=CallLatencyTrace(endpoint:.milliseconds(300),now:began)
        trace.noteDelta(began.advanced(by:.milliseconds(80)))
        trace.noteClause(began.advanced(by:.milliseconds(130)))
        trace.noteWave(began.advanced(by:.milliseconds(650)))
        let result=trace.finish(began.advanced(by:.milliseconds(670)))
        precondition(result.endpointMS==300 && result.apiFirstDeltaMS==80 && result.firstClauseMS==130 && result.waveformMS==520)
        precondition(result.finalizedToPlaybackMS==670 && result.estimatedSpeechEndToPlaybackMS==970)
        let unknown=CallLatencyTrace(now:began).finish(began.advanced(by:.milliseconds(200)))
        precondition(unknown.estimatedSpeechEndToPlaybackMS==nil)
        print("PASS monotonic stage metrics; absent endpoint never invents speech-end latency")
    }
}
