import Foundation

/// Monotonic call metrics contain durations only; no text, audio, API keys,
/// provider identity or persistent logs. Device playback start is a software proxy, not
/// an acoustic measurement of actual speaker output.
struct CallLatencySample:Equatable {
    let endpointMS:Int?
    let apiFirstDeltaMS:Int?
    let firstClauseMS:Int?
    let waveformMS:Int?
    let finalizedToPlaybackMS:Int
    var estimatedSpeechEndToPlaybackMS:Int?{endpointMS.map{$0+finalizedToPlaybackMS}}
    var tooltip:String{
        var fields=[String]()
        if let endpointMS{fields.append("本机识别收尾：\(endpointMS) ms")}
        if let apiFirstDeltaMS{fields.append("API 首段文字：\(apiFirstDeltaMS) ms")}
        if let firstClauseMS{fields.append("首句就绪：\(firstClauseMS) ms")}
        if let waveformMS{fields.append("首句合成：\(waveformMS) ms")}
        fields.append("识别结束至设备播放启动：\(finalizedToPlaybackMS) ms")
        if let estimate=estimatedSpeechEndToPlaybackMS{fields.append("估计说完至设备播放启动：\(estimate) ms")}
        return fields.joined(separator:"\n")
    }
}
struct CallLatencyTrace {
    let began:ContinuousClock.Instant
    let endpointMS:Int?
    private(set) var delta:ContinuousClock.Instant?
    private(set) var clause:ContinuousClock.Instant?
    private(set) var wave:ContinuousClock.Instant?
    init(endpoint:Duration?=nil,now:ContinuousClock.Instant=ContinuousClock.now){
        began=now;endpointMS=endpoint.map{Self.ms($0)}
    }
    mutating func noteDelta(_ now:ContinuousClock.Instant=ContinuousClock.now){if delta==nil{delta=now}}
    mutating func noteClause(_ now:ContinuousClock.Instant=ContinuousClock.now){if clause==nil{clause=now}}
    mutating func noteWave(_ now:ContinuousClock.Instant=ContinuousClock.now){if wave==nil{wave=now}}
    func finish(_ now:ContinuousClock.Instant=ContinuousClock.now)->CallLatencySample{
        CallLatencySample(endpointMS:endpointMS,apiFirstDeltaMS:delta.map{Self.ms(began.duration(to:$0))},
            firstClauseMS:clause.map{Self.ms(began.duration(to:$0))},
            waveformMS:wave.flatMap{w in clause.map{Self.ms($0.duration(to:w))}},
            finalizedToPlaybackMS:Self.ms(began.duration(to:now)))
    }
    private static func ms(_ duration:Duration)->Int{
        let v=duration.components
        let seconds=Double(v.seconds)+Double(v.attoseconds)/1e18
        return Int(max(0,min(600_000,seconds*1_000)).rounded())
    }
}
