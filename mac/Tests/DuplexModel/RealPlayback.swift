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

import AVFoundation
import Darwin

@MainActor final class SilentPlayer: CallPlaying {
    var p:AVAudioPlayer?
    var starts=[Double](),ends=[Double](),durations=[Double](),cancels=0
    var onStart:(()->Void)?
    func stop(){p?.stop()}
    func play(_ f:URL,volume:Float)async throws{
        let a=try AVAudioPlayer(contentsOf:f)
        a.volume=0
        guard a.prepareToPlay(),a.play() else{fatalError("silent play failed")}
        p=a
        let start=ProcessInfo.processInfo.systemUptime
        starts.append(start);durations.append(a.duration)
        print("PLAY",starts.count,"duration",a.duration)
        onStart?()
        defer{a.stop();if p===a{p=nil}}
        do{while a.isPlaying{try await Task.sleep(for:.milliseconds(15))};ends.append(ProcessInfo.processInfo.systemUptime);print("END",starts.count,"elapsed",ends.last!-start)}
        catch{cancels+=1;throw error}
    }
}
@main struct RealPlayback {
 @MainActor static func wait(_ label:String,_ cond:()->Bool)async throws{
    for _ in 0..<9000 {if cond(){return};try await Task.sleep(for:.milliseconds(10))}
    fatalError("timeout "+label)
 }
 @MainActor static func main()async throws {
    setbuf(stdout,nil)
    let arg=CommandLine.arguments
    let worker=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:arg[1]),fast:true)
    worker.setCallActive(true);worker.prewarm()
    let cold=ProcessInfo.processInfo.systemUptime
    try await worker.waitUntilReady(timeout:90)
    print("READY",ProcessInfo.processInfo.systemUptime-cold)
    let input=DuplexInputFixture(),p=SilentPlayer()
    var trace=[CallDuplexTimingEvent](),jitter=[Double]()
    let ref=ProcessInfo.processInfo.systemUptime
    let jitterTask=Task{@MainActor in
        while !Task.isCancelled {
            let t=ProcessInfo.processInfo.systemUptime
            do{ try await Task.sleep(for:.milliseconds(100)) }catch{break}
            jitter.append(max(0,ProcessInfo.processInfo.systemUptime-t-0.1))
        }
    }
    let model=VoiceCallModel(listener:input,player:p,duplexTiming:{e in trace.append(e);print("TRACE",e.turn.uuidString.prefix(6),e.kind.rawValue,String(format:"%.3f",e.uptime-ref),e.prepared)})
    model.primeVoice(version:"e4",profile:nil,reused:worker)
    let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:"+arg[2]+"/v1",model:"fixture"),key:"fixture",persona:"fixture",voice:"e4",profile:nil,volume:0.1)
    model.start(cfg);precondition(model.active,model.warning)
    try await wait("ready listening"){input.normal != nil}
    p.onStart={input.activity?("用户正在持续表达另外一个完整问题")}
    input.normal?("场景一")
    try await wait("all initial playback"){model.phase == .listening && input.retained>0}
    precondition(p.starts.count>=3 && p.ends.count==p.starts.count)
    let st=model.duplexSchedulingStats
    print("GATE",st)
    for i in 1..<p.starts.count{print("GAP",i,p.starts[i]-p.ends[i-1])}
    precondition(input.confirm?("第二个新问题")==true);precondition(input.detected?("第二个新问题")==true)
    input.final?("第二个新问题")
    try await wait("second reply"){model.phase == .listening && input.retained>1}
    print("COUNTS",p.starts.count,p.ends.count,p.cancels,input.normalStarts,input.retained)
    model.hangUp();jitterTask.cancel()
    let j=jitter.sorted()
    print("JITTER",j.count,j.isEmpty ? 0 : j[min(j.count-1,Int(Double(j.count)*0.95))],j.last ?? 0)
    // independent same worker version, sequential; hard and 900ms bounded drain.
    let w=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:arg[1]),fast:true)
    w.setCallActive(true);w.prewarm();defer{w.close()}
    try await w.waitUntilReady(timeout:90)
    for mode in ["soft","timeout"]{
        let old=Task{try await w.synthesize(text:mode=="timeout" ? "这里是一句会生成比较多语音内容的长句子，需要完整地说明所有考虑的事情和最终的安排，才能进一步回答这个复杂问题。" : "现在我准备说完这句话。",timeout:60,lowLatency:true,speculative:true,privateCall:true)}
        try await Task.sleep(for:.milliseconds(mode=="soft" ? 900:150))
        let armed=mode=="hard" ? false:w.armSpeculativeDiscard()
        let t=ProcessInfo.processInfo.systemUptime
        old.cancel()
        let next=try await w.synthesize(text:"好的，新的回答。",timeout:90,lowLatency:true,privateCall:true)
        let elapsed=ProcessInfo.processInfo.systemUptime-t
        try? FileManager.default.removeItem(at:next)
        if let result=try? await old.value{try? FileManager.default.removeItem(at:result)}
        print("DRAIN",mode,armed,elapsed,w.duplexDrainStats)
    }
 }
}
