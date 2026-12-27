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
        var typed=CallLatencyTrace(now:began,origin:.typed)
        typed.noteFirstRender(cached:true);typed.noteFirstRender(cached:false)
        precondition(typed.finish(began).firstAudioCached==true && typed.finish(began).estimatedSpeechEndToPlaybackMS==nil)
        let queued=CallLatencyTrace(now:began,origin:.supplement,queueWait:.milliseconds(380)).finish(began)
        precondition(queued.queueWaitMS==380 && queued.estimatedSpeechEndToPlaybackMS==nil)
        var counts=CallTimingPlaybackCounts()
        for _ in 0..<21{counts.record(result)}
        counts.record(unknown)
        counts.record(CallLatencyTrace(endpoint:.milliseconds(1200),now:began).finish(began.advanced(by:.milliseconds(801))))
        counts.record(CallLatencyTrace(endpoint:.milliseconds(1200),now:began).finish(began.advanced(by:.milliseconds(800))))
        counts.record(typed.finish(began));counts.record(queued)
        precondition(counts.spokenStarted==24 && counts.spokenMeasured==23 && counts.spokenWithinTwoSeconds==22)
        let report=counts.tooltip(attempts:[.spoken:26,.typed:1,.supplement:1],recent:Array(repeating:result,count:21)+[queued,typed.finish(began)])
        precondition(report.contains("≤2秒：22/26，>2秒：1") && report.contains("起点未知：1，尚无播放启动记录：2"))
        precondition(report.contains("最近20次播放启动") && !report.contains("21. "))
        precondition(report.contains("补充 说完→启动 未知") && report.contains("排队 380") && report.contains("文字 说完→启动 未知"))
        let empty=CallTimingPlaybackCounts().tooltip(attempts:[:],recent:[])
        precondition(empty.contains("≤2秒：0/0") && empty.contains("最近0次播放启动"))
        print("PASS monotonic stage metrics; absent endpoint never invents speech-end latency")
    }
}
