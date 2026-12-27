import Foundation
@main struct Cooperative{
 @MainActor static func main()async throws{
  let helper=URL(fileURLWithPath:CommandLine.arguments[1])
  let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs")
  func hidden()->Set<String>{Set(((try? FileManager.default.contentsOfDirectory(atPath:root.path)) ?? []).filter{$0.hasPrefix(".virtualchat-duplex-")})}
  let baseline=hidden()
  for version in ["e4","e6"]{
   let w=CallVoiceSession(version:version,helper:helper,fast:true)
   w.setCallActive(true);w.prewarm();defer{w.close()}
   try await w.waitUntilReady(timeout:30)
   func marker()async throws->Data{
    let f=try await w.synthesize(text:"进程测试",timeout:30,lowLatency:true,privateCall:true)
    defer{try? FileManager.default.removeItem(at:f)}
    return try Data(contentsOf:f)
   }
   func abandoned(_ text:String,arm:Bool=true)async throws->(Data,Double){
    let old=Task{try await w.synthesize(text:text,timeout:30,lowLatency:true,speculative:true,privateCall:true)}
    try await Task.sleep(for:.milliseconds(120))
    if arm{precondition(w.armSpeculativeDiscard())}
    let t=ProcessInfo.processInfo.systemUptime
    old.cancel()
    let next=try await marker()
    do{let stale=try await old.value;try? FileManager.default.removeItem(at:stale);fatalError("cancelled audio escaped")}catch is CancellationError{}
    precondition(hidden()==baseline)
    return (next,ProcessInfo.processInfo.systemUptime-t)
   }
   let original=try await marker()
   let (same,elapsed)=try await abandoned("协作慢句")
   precondition(same==original && w.duplexDrainStats.preserved==1 && w.duplexDrainStats.cancelTerminal==1 && w.duplexDrainStats.cancelSent==1)
   precondition(elapsed < (version=="e4" ? 0.5:1.5))
   print("PASS",version,"cooperative/drain samePID",elapsed,w.duplexDrainStats)
   let (raced,raceTime)=try await abandoned("完成竞态")
   precondition(raced==original && w.duplexDrainStats.preserved==2 && w.duplexDrainStats.lateDone==1)
   print("PASS done race samePID",raceTime,w.duplexDrainStats)
   if version=="e4"{
    let (restarted,t)=try await abandoned("不响应")
    precondition(restarted != original && w.duplexDrainStats.expired==1 && t>=2.7 && t<5.0)
    let (again,err)=try await abandoned("无效终结")
    precondition(again != restarted && w.duplexDrainStats.preserved==2 && err<2.0)
    print("PASS nonresponsive and failed terminal restart",t,err,w.duplexDrainStats)
    let old=Task{try await w.synthesize(text:"协作慢句",timeout:30,speculative:true,privateCall:true)}
    try await Task.sleep(for:.milliseconds(100))
    let next=Task{try await w.synthesize(text:"绝不可发送的句子",timeout:30,privateCall:true)}
    try await Task.sleep(for:.milliseconds(10));next.cancel()
    precondition(w.armSpeculativeDiscard());old.cancel()
    do{_=try await next.value;fatalError("queued cancellation escaped")}catch is CancellationError{}
    do{_=try await old.value;fatalError("old cancellation escaped")}catch is CancellationError{}
    let sameAfterQueue=try await marker()
    precondition(sameAfterQueue==again)
    print("PASS queued cancellation never kills current worker")
   }
   // A first sentence has no speculative flag yet; the user can interrupt
   // it safely without a cold restart only when the worker advertises cancel_v1.
   let demandBefore=try await marker()
   let demand=Task{try await w.synthesize(text:"协作慢句",timeout:30,speculative:false,privateCall:true)}
   try await Task.sleep(for:.milliseconds(120))
   let demandArmed=w.armTurnDiscard()
   precondition(demandArmed == (version=="e4"))
   demand.cancel()
   do{_=try await demand.value;fatalError("old demand escaped")}catch is CancellationError{}
   let demandAfter=try await marker()
   precondition((demandBefore==demandAfter) == demandArmed)
   print("PASS demand takeover",version,"preserved",demandArmed)
   let old=Task{try await w.synthesize(text:"不响应",timeout:30,speculative:true,privateCall:true)}
   try await Task.sleep(for:.milliseconds(100))
   w.close();old.cancel()
   do{_=try await old.value;fatalError("hangup escaped")}catch{}
   precondition(hidden()==baseline)
   print("PASS hard hangup",version)
  }
 }
}
