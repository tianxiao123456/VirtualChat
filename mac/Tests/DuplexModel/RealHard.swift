import Foundation
import Darwin
@main struct RealHard{
 @MainActor static func main()async throws{
  setbuf(stdout,nil)
  let w=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:CommandLine.arguments[1]),fast:true)
  w.setCallActive(true);w.prewarm();defer{w.close()}
  try await w.waitUntilReady(timeout:90)
  let old=Task{try await w.synthesize(text:"接下来我还要具体介绍几项重要的注意事项，先说明整个流程的具体安排，再把用户可能关心的细节解释清楚。",timeout:90,lowLatency:true,speculative:true,privateCall:true)}
  try await Task.sleep(for:.milliseconds(150))
  let before=ProcessInfo.processInfo.systemUptime
  old.cancel()
  let result=try await w.synthesize(text:"好的，我们继续说吧。",timeout:90,lowLatency:true,privateCall:true)
  let end=ProcessInfo.processInfo.systemUptime
  try? FileManager.default.removeItem(at:result)
  do{_=try await old.value;fatalError("old render unexpectedly succeeded")}catch is CancellationError{}
  print("HARD_UNCACHED",end-before,w.duplexDrainStats)
 }
}
