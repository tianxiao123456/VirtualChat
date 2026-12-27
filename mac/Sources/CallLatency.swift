import Foundation

/// Monotonic call metrics contain durations only; no text, audio, API keys,
/// provider identity or persistent logs. Device playback start is a software proxy, not
/// an acoustic measurement of actual speaker output.
enum CallTimingOrigin:String,Hashable {case spoken,typed,supplement,interruption}
struct CallLatencySample:Equatable {
    let origin:CallTimingOrigin
    let queueWaitMS:Int?
    let firstAudioCached:Bool?
    let endpointMS:Int?
    let apiFirstDeltaMS:Int?
    let firstClauseMS:Int?
    let waveformMS:Int?
    let finalizedToPlaybackMS:Int
    var estimatedSpeechEndToPlaybackMS:Int?{origin == .spoken ? endpointMS.map{$0+finalizedToPlaybackMS} : nil}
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
    let origin:CallTimingOrigin
    let queueWaitMS:Int?
    private(set) var firstAudioCached:Bool?
    let began:ContinuousClock.Instant
    let endpointMS:Int?
    private(set) var delta:ContinuousClock.Instant?
    private(set) var clause:ContinuousClock.Instant?
    private(set) var wave:ContinuousClock.Instant?
    init(endpoint:Duration?=nil,now:ContinuousClock.Instant=ContinuousClock.now,origin:CallTimingOrigin = .spoken,queueWait:Duration?=nil){
        self.origin=origin
        self.queueWaitMS=origin == .supplement ? queueWait.map{Self.ms($0)} : nil
        began=now;endpointMS=endpoint.map{Self.ms($0)}
    }
    mutating func noteFirstRender(cached:Bool){if firstAudioCached==nil{firstAudioCached=cached}}
    mutating func noteDelta(_ now:ContinuousClock.Instant=ContinuousClock.now){if delta==nil{delta=now}}
    mutating func noteClause(_ now:ContinuousClock.Instant=ContinuousClock.now){if clause==nil{clause=now}}
    mutating func noteWave(_ now:ContinuousClock.Instant=ContinuousClock.now){if wave==nil{wave=now}}
    func finish(_ now:ContinuousClock.Instant=ContinuousClock.now)->CallLatencySample{
        CallLatencySample(origin:origin,queueWaitMS:queueWaitMS,firstAudioCached:firstAudioCached,endpointMS:endpointMS,apiFirstDeltaMS:delta.map{Self.ms(began.duration(to:$0))},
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

/// Accumulates aggregate driver-start counts across the current call, even
/// after older samples roll out of the bounded diagnostic history.
struct CallTimingPlaybackCounts:Equatable {
    private(set) var spokenStarted=0
    private(set) var spokenMeasured=0
    private(set) var spokenWithinTwoSeconds=0
    mutating func record(_ sample:CallLatencySample){
        guard sample.origin == .spoken else{return}
        spokenStarted+=1
        if let total=sample.estimatedSpeechEndToPlaybackMS{
            spokenMeasured+=1
            if total<=2000{spokenWithinTwoSeconds+=1}
        }
    }
    func tooltip(attempts:[CallTimingOrigin:Int],recent:[CallLatencySample])->String{
        let ordinary=attempts[.spoken,default:0]
        let unknownEndpoint=max(0,spokenStarted-spokenMeasured)
        let notMeasured=max(0,ordinary-spokenStarted)
        var lines=[
            "本次通话 · 普通语音已派发：\(ordinary)",
            "有设备播放启动：\(spokenStarted)，其中有收尾估计：\(spokenMeasured)",
            "≤2秒：\(spokenWithinTwoSeconds)/\(ordinary)，>2秒：\(max(0,spokenMeasured-spokenWithinTwoSeconds))",
            "起点未知：\(unknownEndpoint)，尚无播放启动记录：\(notMeasured)",
            "补充：\(attempts[.supplement,default:0])，打断：\(attempts[.interruption,default:0])，文字：\(attempts[.typed,default:0])",
            "最近\(min(20,recent.count))次播放启动（单位ms）"
        ]
        for (i,sample) in recent.suffix(20).enumerated(){
            let label:String
            switch sample.origin{case .spoken:label="语音";case .supplement:label="补充";case .interruption:label="打断";case .typed:label="文字"}
            let end=sample.estimatedSpeechEndToPlaybackMS.map{String($0)} ?? "未知"
            let cache=sample.firstAudioCached.map{$0 ? "1":"0"} ?? "-"
            lines.append("\(i+1). \(label) 说完→启动 \(end) · 派发→启动 \(sample.finalizedToPlaybackMS) · 排队 \(sample.queueWaitMS.map{String($0)} ?? "-") · 缓存 \(cache)")
        }
        lines.append("未识别讲话需人工计数；设备启动不等于实际听到声音。")
        return lines.joined(separator:"\n")
    }
}
