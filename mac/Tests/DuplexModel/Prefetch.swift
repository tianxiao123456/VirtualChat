import Foundation

@main struct PrefetchSmoke{
    @MainActor static func elapsed(_ operation:()async throws->Void)async rethrows->Double{
        let start=ProcessInfo.processInfo.systemUptime
        try await operation()
        return ProcessInfo.processInfo.systemUptime-start
    }
    @MainActor static func main()async throws{
        var predictor=CallSynthesisPredictor()
        precondition(predictor.estimate(units:24,pressure:true)>predictor.estimate(units:8,pressure:true))
        precondition(predictor.estimate(units:24,pressure:true)>predictor.estimate(units:24,pressure:false))
        for _ in 0..<4{predictor.record(units:22,pressure:true,seconds:1.79,cached:false)}
        predictor.record(units:22,pressure:true,seconds:0.01,cached:true)
        precondition(predictor.count==4 && predictor.estimate(units:22,pressure:true)>1.79)
        precondition(predictor.estimate(units:22,pressure:true,cached:true)<0.05)
        let gate=CallDuplexPrefetchGate()
        gate.renderMeasured(units:22,pressure:true,seconds:1.79,cached:false)
        let id=UUID();gate.begin(id);gate.preparedChanged(1);gate.speechChanged(true)
        gate.playbackStarted(duration:1.3)
        let immediate=try await elapsed{try await gate.wait(id,units:22)}
        precondition(immediate<0.05 && gate.stats.lowWaterPromotions==1 && gate.stats.blockedSpeculative==0)
        precondition(gate.stats.predictionSamples==1 && gate.stats.lastPredictedMS>=1790)
        print("PASS actual gap shape 1.3s runway vs 1.79s synthesis estimate: immediate permit",immediate)

        let long=UUID();gate.begin(long);gate.preparedChanged(1);gate.speechChanged(true);gate.playbackStarted(duration:4)
        let throttle=try await elapsed{try await gate.wait(long,units:22)}
        precondition(throttle>=0.17 && throttle<0.40 && gate.stats.deadlinePromotions==1 && gate.stats.blockedSpeculative==1)
        print("PASS ample runway still defers overlapping speculative work for bounded deadline",throttle)

        let crossing=CallDuplexPrefetchGate()
        crossing.renderMeasured(units:20,pressure:true,seconds:1,cached:false)
        let crossingID=UUID();crossing.begin(crossingID);crossing.preparedChanged(1);crossing.speechChanged(true)
        crossing.playbackStarted(duration:1.36)
        let wake=try await elapsed{try await crossing.wait(crossingID,units:20)}
        precondition(wake>=0.055 && wake<0.22 && crossing.stats.lowWaterPromotions==1 && crossing.stats.blockedSpeculative==1)
        print("PASS event timer wakes when remaining audio reaches watermark",wake)

        let capacity=CallDuplexPrefetchGate(),capacityID=UUID()
        capacity.begin(capacityID);capacity.preparedChanged(2);capacity.speechChanged(true);capacity.playbackStarted(duration:0.2)
        var granted=false
        let blocked=Task{try await capacity.wait(capacityID,units:40);granted=true}
        try await Task.sleep(for:.milliseconds(70));precondition(!granted)
        capacity.preparedChanged(1);try await blocked.value
        precondition(granted && capacity.stats.peakPrepared==2)
        // Even cache hits may not bypass capacity, but otherwise need no
        // local model resource and should never wait on speech pressure.
        let cached=try await elapsed{try await capacity.wait(capacityID,units:40,cached:true)}
        precondition(cached<0.05)
        let stale=Task{capacity.preparedChanged(2);try await capacity.wait(capacityID,units:2)}
        try await Task.sleep(for:.milliseconds(30))
        capacity.end()
        do{try await stale.value;fatalError("stale admission granted")}catch is CancellationError{}
        let next=UUID();capacity.begin(next);capacity.preparedChanged(2)
        let nextWait=Task{try await capacity.wait(next,units:12)}
        stale.cancel()
        try await Task.sleep(for:.milliseconds(30))
        capacity.preparedChanged(1);try await nextWait.value
        precondition(capacity.stats.peakPrepared==2)
        capacity.end()
        print("PASS queue≤2, cache no throttling, cancelled old generation cannot release new admission")
    }
}
