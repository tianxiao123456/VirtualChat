import Foundation
@main struct Drain{
 @MainActor static func main()async throws{
    let w=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:CommandLine.arguments[1]),fast:true)
    w.setCallActive(true);w.prewarm();defer{w.close()}
    try await w.waitUntilReady(timeout:30)
    let output=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs")
    func hidden()->Set<String>{Set(((try? FileManager.default.contentsOfDirectory(atPath:output.path)) ?? []).filter{$0.hasPrefix(".virtualchat-duplex-")})}
    let baseline=hidden()
    func marker(_ priv:Bool=true)async throws->Data{
        let url=try await w.synthesize(text:"进程测试",timeout:30,lowLatency:true,privateCall:priv)
        defer{try? FileManager.default.removeItem(at:url)}
        precondition(url.lastPathComponent.hasPrefix(".virtualchat-duplex-")==priv)
        return try Data(contentsOf:url)
    }
    let original=try await marker(false)
    let soft=Task{try await w.synthesize(text:"慢速合成",timeout:30,lowLatency:true,speculative:true,privateCall:true)}
    try await Task.sleep(for:.milliseconds(150))
    precondition(w.armSpeculativeDiscard());soft.cancel()
    let t=ProcessInfo.processInfo.systemUptime
    let preserved=try await marker()
    precondition(original==preserved)
    do{_ = try await soft.value;fatalError("old result escaped")}catch is CancellationError{}
    precondition(w.duplexDrainStats.preserved==1 && w.duplexDrainStats.expired==0 && hidden()==baseline)
    print("PASS retained PID exact old WAV discarded, seconds",ProcessInfo.processInfo.systemUptime-t,w.duplexDrainStats)
    let long=Task{try await w.synthesize(text:"等待测试",timeout:30,lowLatency:true,speculative:true,privateCall:true)}
    try await Task.sleep(for:.milliseconds(150))
    precondition(w.armSpeculativeDiscard());long.cancel()
    let t2=ProcessInfo.processInfo.systemUptime
    let restarted=try await marker()
    precondition(restarted != original)
    do{_ = try await long.value;fatalError("long result escaped")}catch is CancellationError{}
    precondition(w.duplexDrainStats.expired==1 && hidden()==baseline)
    print("PASS adaptive legacy watchdog restarts owned worker, seconds",ProcessInfo.processInfo.systemUptime-t2,w.duplexDrainStats)
    let hard=Task{try await w.synthesize(text:"等待测试",timeout:30,lowLatency:true,speculative:true,privateCall:true)}
    try await Task.sleep(for:.milliseconds(150))
    w.close();hard.cancel()
    do{_ = try await hard.value;fatalError("hangup result escaped")}catch{}
    precondition(hidden()==baseline)
    print("PASS hard hangup clears own WAV only")
 }
}
