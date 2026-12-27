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
    var canContinueAfterPlayback:Bool{usesDuplexBarge}
    func playbackEnded(){retained+=1}
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){normalStarts+=1;normal=result;ready()}
    func startDuplexBargeIn(ready:@escaping()->Void,shouldConfirm:@escaping(String)->Bool,activityChanged:@escaping(String?)->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        usesDuplexBarge=true;duplexStarts+=1;confirm=shouldConfirm;activity=activityChanged;self.detected=detected;final=result;failure=failed;ready();return true
    }
    func stop(){stops+=1;usesDuplexBarge=false;normal=nil;confirm=nil;activity=nil;detected=nil;final=nil;failure=nil}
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

final class PlaybackHarness:@unchecked Sendable{
    struct Event{
        let tag:String
        let label:String
        let t:Double
        let main:Bool
    }
    private let lock=NSLock()
    private var events=[Event]()
    private var active=Set<UUID>()
    private var peak=0
    private var laneEvents=[CallAudioLaneTiming]()
    func record(_ tag:String,_ label:String){
        lock.lock();events.append(.init(tag:tag,label:label,t:ProcessInfo.processInfo.systemUptime,main:Thread.isMainThread));lock.unlock()
    }
    func emit(_ event:CallAudioLaneTiming){lock.lock();laneEvents.append(event);lock.unlock()}
    func started(_ id:UUID){lock.lock();active.insert(id);peak=max(peak,active.count);lock.unlock()}
    func ended(_ id:UUID){lock.lock();active.remove(id);lock.unlock()}
    var snapshot:[Event]{lock.lock();defer{lock.unlock()};return events}
    var laneSnapshot:[CallAudioLaneTiming]{lock.lock();defer{lock.unlock()};return laneEvents}
    var peakActive:Int{lock.lock();defer{lock.unlock()};return peak}
    var activeCount:Int{lock.lock();defer{lock.unlock()};return active.count}
    func seen(_ tag:String,_ label:String)->Bool{snapshot.contains{$0.tag==tag && $0.label==label}}
    func timestamp(_ tag:String,_ label:String)->Double?{snapshot.first{$0.tag==tag && $0.label==label}?.t}
    func driver(_ file:URL,_ callback:@escaping @Sendable(CallAudioDriverEvent)->Void)throws->CallAudioDriver{
        // Model fixture stores its sentence in the test file, direct cases use
        // path basename; assert that an uncancelled queued file still exists.
        guard FileManager.default.fileExists(atPath:file.path) else{record("missingFile",file.lastPathComponent);throw NSError(domain:"fixture",code:1)}
        let content=(try? String(contentsOf:file,encoding:.utf8)) ?? ""
        let label=content.isEmpty ? file.lastPathComponent:content
        record("create",label)
        return HarnessDriver(label:label,harness:self,callback:callback)
    }
}
final class HarnessDriver:CallAudioDriver{
    private let label:String,harness:PlaybackHarness,id=UUID()
    private let callback:@Sendable(CallAudioDriverEvent)->Void
    private var value:Float=1
    private let length:TimeInterval
    init(label:String,harness:PlaybackHarness,callback:@escaping @Sendable(CallAudioDriverEvent)->Void){
        self.label=label;self.harness=harness;self.callback=callback
        length=label.contains("slow-stop") || label.contains("旧回答第一句") ? 4.0:0.20
    }
    var duration:TimeInterval{harness.record("duration",label);return length}
    var volume:Float{
        get{harness.record("getVolume",label);return value}
        set{value=newValue;harness.record(newValue==0 ? "mute":"volume",label)}
    }
    func prepare()->Bool{
        harness.record("prepare",label)
        if label.contains("blocked-prepare"){Thread.sleep(forTimeInterval:0.40);harness.record("preparedSlow",label)}
        return !label.contains("prepare-fail")
    }
    func play()->Bool{
        harness.record("play",label)
        if label.contains("play-fail"){return false}
        harness.started(id)
        if label.contains("blocked-play"){harness.record(value==0 ? "playWasMuted":"playWasAudible",label);Thread.sleep(forTimeInterval:0.40)}
        let h=harness,i=id,c=callback,l=label,d=length
        if label.contains("watchdog"){return true}
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+(l.contains("decode-error") ? 0.05:d)){
            h.ended(i);h.record("delegate",l);c(l.contains("decode-error") ? .decodeError:.finished(true))
        }
        return true
    }
    func detach(){harness.record("detach",label)}
    func stop(){
        harness.record("stopStart",label)
        if label.contains("slow-stop") || label.contains("旧回答第一句"){Thread.sleep(forTimeInterval:0.97)}
        harness.ended(id);harness.record("stopEnd",label)
        // Deliberately inject a delegate result from the obsolete run even
        // after detach. Exact ticket validation must not terminate later audio.
        let c=callback
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+0.05){c(.decodeError)}
    }
}
@main struct PlaybackLaneSmoke{
    @MainActor static func wait(_ label:String,_ condition:()->Bool)async throws{
        for _ in 0..<2000{if condition(){return};try await Task.sleep(for:.milliseconds(5))}
        fatalError("timeout "+label)
    }
    @MainActor static func main()async throws{
        let h=PlaybackHarness()
        let p=CallAudioPlayer(factory:{file,callback in try h.driver(file,callback)},startupTimeout:0.15,watchdogExtra:0.1,observe:{h.emit($0)})
        let temp=FileManager.default.temporaryDirectory.appendingPathComponent("call-playback-lane-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:temp,withIntermediateDirectories:false);defer{try? FileManager.default.removeItem(at:temp)}
        func file(_ name:String)throws->URL{let f=temp.appendingPathComponent(name);try Data().write(to:f);return f}
        let old=try file("slow-stop"),queued=try file("cancelled-queued"),new=try file("new-after-stop")
        let first=Task{try await p.play(old,volume:0.5)}
        try await wait("first start"){h.seen("play","slow-stop")}
        let t=ProcessInfo.processInfo.systemUptime
        p.stop()
        let stopReturn=ProcessInfo.processInfo.systemUptime-t
        precondition(stopReturn<0.05)
        do{try await first.value;fatalError("old succeeded")}catch is CancellationError{}
        let cancelled=Task{try await p.play(queued,volume:0.5)}
        try await Task.sleep(for:.milliseconds(20));cancelled.cancel()
        try FileManager.default.removeItem(at:queued)
        do{try await cancelled.value;fatalError("cancelled queued succeeded")}catch is CancellationError{}
        // Long startup timeout for a legitimate wait behind the old stop.
        let p2=CallAudioPlayer(factory:{file,callback in try h.driver(file,callback)},startupTimeout:2,watchdogExtra:0.1,observe:{h.emit($0)})
        // Do not use p2 concurrently: same owner p must serialize exact
        // physical old/new. Its short startup timeout intentionally rejects
        // a new ticket that cannot start within 0.15s while hardware is stuck.
        let stale=Task{try await p.play(new,volume:0.5)}
        do{try await stale.value;fatalError("queued timeout omitted")}catch{precondition(!(error is CancellationError))}
        try await wait("old physical stop"){h.seen("stopEnd","slow-stop")}
        precondition(!h.seen("create","cancelled-queued") && !h.seen("missingFile","cancelled-queued") && !h.seen("create","new-after-stop"))
        var startedAt:ContinuousClock.Instant?
        let beforeStart=ContinuousClock.now
        try await p.play(new,volume:0.5,onStart:{startedAt=$0})
        precondition(startedAt != nil && startedAt! >= beforeStart)
        precondition(h.timestamp("mute","slow-stop")! <= h.timestamp("stopStart","slow-stop")! && h.timestamp("stopEnd","slow-stop")! <= h.timestamp("play","new-after-stop")!)
        precondition(h.peakActive==1)
        print("PASS logical cancel",stopReturn,"physical slow stop",h.timestamp("stopEnd","slow-stop")!-h.timestamp("stopStart","slow-stop")!,"cancelled/deleted queued file never opens, queued timeout and stale callback ignored")
        // Startup deadline is independent of a blocked prepare. Old init must
        // not start once timeout won and a subsequent ticket must work.
        let blocked=try file("blocked-prepare")
        let t2=ProcessInfo.processInfo.systemUptime
        var rejectedStart=false
        do{try await p.play(blocked,volume:0.5,onStart:{_ in rejectedStart=true});fatalError("startup timeout omitted")}catch{precondition(!(error is CancellationError))}
        precondition(!rejectedStart && ProcessInfo.processInfo.systemUptime-t2<0.30)
        try await wait("blocked prepare returned"){h.seen("stopEnd","blocked-prepare")}
        precondition(!h.seen("play","blocked-prepare"))
        let blockedPlay=try file("blocked-play")
        let t3=ProcessInfo.processInfo.systemUptime
        do{try await p.play(blockedPlay,volume:0.5);fatalError("play startup timeout omitted")}catch{precondition(!(error is CancellationError))}
        precondition(ProcessInfo.processInfo.systemUptime-t3<0.30)
        try await wait("blocked play returned"){h.seen("stopEnd","blocked-play")}
        precondition(h.seen("playWasMuted","blocked-play") && !h.seen("volume","blocked-play"))
        print("PASS blocked-play cancellation stayed muted throughout startup")
        for name in ["prepare-fail","play-fail","decode-error","watchdog"]{
            let f=try file(name)
            do{try await p2.play(f,volume:0.5);fatalError("expected failure "+name)}catch{precondition(!(error is CancellationError))}
        }
        try await wait("watchdog retired"){h.seen("stopEnd","watchdog")}
        try await p2.play(try file("fresh-after-errors"),volume:0.5)
        precondition(!h.snapshot.filter{["create","duration","volume","mute","prepare","play","detach","stopStart","stopEnd"].contains($0.tag)}.contains{$0.main})
        precondition(h.activeCount==0 && h.peakActive==1)
        print("PASS startup/prepare/play/decode/deadline failures, all device operations non-main, fresh play after failures")
        // Full controller test with the same production ticket/lane and a fake
        // device whose stop is deliberately slow. The new API must start while
        // the old device stop is still waiting, not just after it.
        let mh=PlaybackHarness()
        let mp=CallAudioPlayer(factory:{file,callback in try mh.driver(file,callback)},observe:{mh.emit($0)})
        let input=DuplexInputFixture(),provider=DuplexProviderFixture()
        var trace=[CallDuplexTimingEvent]()
        let model=VoiceCallModel(listener:input,player:mp,synthesize:{text,_,_ in try await provider.synth(text)},
          streamReply:{_,_,messages,_,receive in try await provider.reply(messages,receive)},duplexTiming:{trace.append($0)})
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.5)
        model.start(cfg)
        provider.next(["旧回答第一句现在正在完整朗读。","旧的后续文字不能播放。"],gap:.milliseconds(100))
        input.normal?("第一个问题")
        try await wait("model old physical start"){mh.snapshot.contains{$0.tag=="play" && $0.label.contains("旧回答第一句")}}
        let oldWord=mh.snapshot.first{$0.tag=="play"}!.label
        input.activity?("接下来想问一个新问题")
        precondition(input.confirm?("接下来想问一个新问题")==true && input.detected?("接下来想问一个新问题")==true)
        precondition(provider.requests.count==1 && !mh.seen("stopStart",oldWord))
        provider.next(["新的回复已经准备好了。"])
        let oldFinal=input.final
        oldFinal?("接下来想问一个新问题")
        oldFinal?("重复回调")
        try await wait("new API begins before physical stop"){provider.requests.count==2}
        let commit=trace.first{$0.kind == .commit}!.uptime,newRequest=trace.last{$0.kind == .requestStart}!.uptime
        precondition(newRequest-commit<0.1 && !mh.seen("stopEnd",oldWord))
        try await wait("new play completed"){model.phase == .listening && input.retained>0}
        let plays=mh.snapshot.filter{$0.tag=="play"}
        precondition(plays.count==2 && plays[1].label.contains("新的回复") && mh.peakActive==1)
        precondition(mh.timestamp("stopEnd",oldWord)!<=plays[1].t)
        model.hangUp()
        precondition(provider.requests.count==2 && provider.paths.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        print("PASS complete controller 970ms stop: commit->request",newRequest-commit,"physicalStopEnd->newPlay",plays[1].t-mh.timestamp("stopEnd",oldWord)!,"no duplicate API/WAV")
    }
}
