import Foundation

@MainActor final class DuplexInputFixture:CallListening{
    var normal:((String)->Void)?
    var activity:((String?)->Void)?
    var confirm:((String)->Bool)?
    var detected:((String)->Bool)?
    var final:((String)->Void)?
    var failure:((CallListenFailure)->Void)?
    var normalStarts=0,duplexStarts=0,retained=0,stops=0
    var usesDuplexBarge=false
    var freshPostPlaybackUtterance=false
    var canContinueAfterPlayback:Bool{usesDuplexBarge}
    func playbackEnded(){retained+=1}
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){normalStarts+=1;normal=result;ready()}
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        usesDuplexBarge=true;duplexStarts+=1;confirm=shouldConfirm;activity=activityChanged;self.detected=detected;final=result;failure=failed;ready();return true
    }
    func stop(){stops+=1;usesDuplexBarge=false;freshPostPlaybackUtterance=false;normal=nil;confirm=nil;activity=nil;detected=nil;final=nil;failure=nil}
}
@MainActor final class DuplexPlayerFixture:CallPlaying{
    var playing=false,stops=0
    var words=[String](),started=[TimeInterval](),ended=[TimeInterval]()
    var duration:Duration = .milliseconds(310)
    func stop(){playing=false;stops+=1}
    func play(_ file:URL,volume:Float)async throws{
        words.append(try String(contentsOf:file,encoding:.utf8));started.append(ProcessInfo.processInfo.systemUptime);playing=true
        defer{playing=false}
        try await Task.sleep(for:duration)
        ended.append(ProcessInfo.processInfo.systemUptime)
    }
}
@MainActor final class DuplexProviderFixture{
    struct TurnPlan{
        let chunks:[String]
        let gap:Duration
    }
    var plans=[TurnPlan](),requests=[[ChatMessage]]()
    var rendered=[String](),paths=[URL]()
    func next(_ chunks:[String],gap:Duration = .zero){plans.append(.init(chunks:chunks,gap:gap))}
    func reply(_ messages:[ChatMessage],_ receive:@escaping @Sendable(String)async throws->Void)async throws->String{
        requests.append(messages);precondition(!plans.isEmpty,"extra API request")
        let plan=plans.removeFirst()
        for (i,chunk) in plan.chunks.enumerated(){
            if i>0,plan.gap != .zero{try await Task.sleep(for:plan.gap)}
            try await receive(chunk)
        }
        return plan.chunks.joined()
    }
    func synth(_ text:String)async throws->URL{
        rendered.append(text);try await Task.sleep(for:.milliseconds(25))
        let path=FileManager.default.temporaryDirectory.appendingPathComponent("duplex-model-fixture-"+UUID().uuidString+".wav")
        try Data(text.utf8).write(to:path);paths.append(path);return path
    }
}
@main struct Smoke{
    @MainActor static func wait(_ label:String,_ condition:()->Bool)async throws{
        for _ in 0..<600{if condition(){return};try await Task.sleep(for:.milliseconds(10))}
        fatalError("timeout "+label)
    }
    @MainActor static func main()async throws{
        let input=DuplexInputFixture(),player=DuplexPlayerFixture(),provider=DuplexProviderFixture()
        var trace=[CallDuplexTimingEvent]()
        let model=VoiceCallModel(listener:input,player:player,synthesize:{text,_,_ in try await provider.synth(text)},
                                 streamReply:{_,_,messages,_,receive in try await provider.reply(messages,receive)},
                                 duplexTiming:{trace.append($0)})
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        model.start(cfg)
        // Probe text and even a full-verification callback alone cannot stop
        // playback or send an API request; only matching final commits.
        provider.next(["这是正在朗读的完整第一句。","这句还没有播放，不能重复。"],gap:.seconds(2))
        input.normal?("请回答")
        try await wait("first playing"){player.playing}
        let stops=player.stops
        input.activity?("还没有说完的插话")
        precondition(provider.requests.count==1 && player.playing && player.stops==stops)
        precondition(input.confirm?("这是正在朗读的完整第一句")==false)
        precondition(input.detected?("这是正在朗读的完整第一句")==false)
        precondition(input.confirm?("我有一个新的完整问题")==true)
        precondition(input.detected?("我有一个新的完整问题")==true)
        precondition(provider.requests.count==1 && player.playing && player.stops==stops)
        let oldFinal=input.final
        provider.next(["好的，我会回答新的问题。"])
        oldFinal?("我有一个新的完整问题")
        oldFinal?("过期的重复回调")
        try await wait("new reply complete"){provider.requests.count==2 && model.phase == .listening && input.retained>0}
        precondition(player.words==["这是正在朗读的完整第一句。","好的，我会回答新的问题。"])
        precondition(provider.requests[1].last?.content=="我有一个新的完整问题")
        print("PASS partial/verified-only no playback interruption or API; final once cancels old audio; stale callback ignored")

        // The AI is done; the same active capture must preserve the user's
        // unfinished utterance instead of reopening and losing its prefix.
        let normalStarts=input.normalStarts,retained=input.retained
        input.activity?("接着说我的第二个问题")
        precondition(input.confirm?("接着说我的第二个问题")==true)
        precondition(input.detected?("接着说我的第二个问题")==true)
        provider.next(["现在回答第二个问题。"])
        input.final?("接着说我的第二个问题")
        try await wait("retained capture reply"){provider.requests.count==3 && model.phase == .listening && input.retained>retained}
        precondition(input.normalStarts==normalStarts)
        let history=provider.requests[2]
        precondition(history.filter{$0.role=="assistant" && $0.content=="好的，我会回答新的问题。"}.count==1)
        print("PASS retained capture across playback end, finalized user sentence once, old assistant history committed once")

        // Continuous overlapping user speech throttles speculative synthesis
        // briefly, never interrupting the current WAV or deadlocking the next.
        provider.next(["我们先把第一部分说明清楚。","接下来是第二部分的说明。","这里还有第三部分的说明。","最后我们把四个要点总结。"],gap:.milliseconds(100))
        precondition(input.detected?("请继续详细说明")==true)
        input.final?("请继续详细说明")
        try await wait("overlap first playback"){provider.requests.count==4 && player.playing}
        let beforeStops=player.stops
        input.activity?("用户正在持续说一整句话但尚未结束")
        // The second and later prefetch gates should be deferred but released
        // on deadline/current exhaustion so generation continues.
        let oldRetained=input.retained
        try await wait("long overlap completes"){model.phase == .listening && input.retained>oldRetained}
        let stats=model.duplexSchedulingStats
        precondition(stats.blockedSpeculative+stats.lowWaterPromotions>=1 && stats.deadlinePromotions+stats.demandPromotions+stats.lowWaterPromotions>=1)
        precondition(stats.maximumWaitMS<=450 && stats.peakPrepared<=2 && player.stops==beforeStops && provider.requests.count==4)
        precondition(player.words.suffix(4)==["我们先把第一部分说明清楚。","接下来是第二部分的说明。","这里还有第三部分的说明。","最后我们把四个要点总结。"])
        print("PASS sustained overlap adaptive low-water/bounded gate",stats,"no duplicate API/audio or interruption")
        let stale=input.final
        model.hangUp();stale?("挂断后的旧句")
        try await Task.sleep(for:.milliseconds(40))
        precondition(!model.active && provider.requests.count==4 && provider.paths.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        print("PASS hangup revokes capture and queue, removes all fixture WAVs")
        // Same spoken text is echo WHILE playback / before a silence-bounded
        // fresh utterance, but is valid when spoken again by the user later.
        let i=DuplexInputFixture(),p=DuplexPlayerFixture(),r=DuplexProviderFixture()
        let c=VoiceCallModel(listener:i,player:p,synthesize:{text,_,_ in try await r.synth(text)},
                             streamReply:{_,_,msgs,_,receive in try await r.reply(msgs,receive)})
        c.start(cfg);r.next(["没问题。"]);i.normal?("可以吗")
        try await wait("playing same-echo phrase"){p.playing}
        precondition(i.confirm?("没问题")==false && i.detected?("没问题")==false)
        try await wait("retained same-echo phrase"){c.phase == .listening && i.retained>0}
        precondition(i.confirm?("没问题")==false)
        i.freshPostPlaybackUtterance=true
        precondition(i.confirm?("没问题")==true && i.detected?("没问题")==true)
        r.next(["那就继续。"]);i.final?("没问题")
        try await wait("fresh same words accepted"){r.requests.count==2 && c.phase == .listening}
        precondition(r.requests.last?.last?.content=="没问题")
        c.hangUp();print("PASS fresh post-playback repeated words accepted; old playback echo still rejected")
    }
}
