import Foundation
import CryptoKit
import AVFoundation
import Darwin
@main struct RealCooperative{
 @MainActor static func main()async throws{
  setbuf(stdout,nil)
  let w=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:CommandLine.arguments[1]),fast:true)
  w.setCallActive(true);w.prewarm();defer{w.close()}
  let warm=ProcessInfo.processInfo.systemUptime
  try await w.waitUntilReady(timeout:90)
  print("READY",ProcessInfo.processInfo.systemUptime-warm)
  let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatVoice/outputs")
  func hidden()->Set<String>{Set(((try? FileManager.default.contentsOfDirectory(atPath:root.path)) ?? []).filter{$0.hasPrefix(".virtualchat-duplex-")})}
  let baseline=hidden()
  func render(_ text:String)async throws->(String,Double){
   let t=ProcessInfo.processInfo.systemUptime
   let f=try await w.synthesize(text:text,timeout:60,lowLatency:true,privateCall:true)
   defer{try? FileManager.default.removeItem(at:f)}
   let af=try AVAudioFile(forReading:f)
   precondition(af.length>3200 && af.fileFormat.sampleRate==32000 && af.fileFormat.channelCount==1)
   return (SHA256.hash(data:try Data(contentsOf:f)).map{String(format:"%02x",$0)}.joined(),ProcessInfo.processInfo.systemUptime-t)
  }
  let baselineAudio=try await render("你好，欢迎回来。")
  print("BASELINE_PCM",baselineAudio)
  let pairs=[
   ("我们先完整地介绍整个方案的具体安排，并且需要仔细说明过程中所有可能需要留心的问题，最后才能全面地进行总结。","可以，现在就继续。",150),
   ("现在把接下来主要涉及的事项一项一项地仔细说明，确保每个步骤都清楚无误，然后再详细解答你刚才的问题。","好的，让我再说一下。",800),
   ("这里还有一些需要特别注意的地方，接下来给你具体介绍整个流程和之后的所有准备事项，然后结合实际情况回答。","明白了，我们继续聊。",300)]
  for (index,pair) in pairs.enumerated(){
   let old=Task{try await w.synthesize(text:pair.0,timeout:60,lowLatency:true,speculative:index != 1,privateCall:true)}
   try await Task.sleep(for:.milliseconds(pair.2))
   let armed=index == 1 ? w.armTurnDiscard():w.armSpeculativeDiscard()
   precondition(armed,"old render did not begin; invalid benchmark")
   let before=w.duplexDrainStats
   let t=ProcessInfo.processInfo.systemUptime
   old.cancel()
   let next=try await render(pair.1)
   let elapsed=ProcessInfo.processInfo.systemUptime-t
   do{let f=try await old.value;try? FileManager.default.removeItem(at:f);fatalError("old cancelled audio escaped")}
   catch is CancellationError{}
   let after=w.duplexDrainStats
   precondition(after.preserved==before.preserved+1 && after.expired==before.expired && after.cancelTerminal==before.cancelTerminal+1)
   precondition(hidden()==baseline)
   print("COOPERATIVE",index,"next_WAV_seconds",elapsed,"pcm_hash",next.0,"stats",after)
  }
  // An exact-text cached render can complete before the cancellation.
  // The caller must discard a returned stale file too, and the warmed model
  // must still service a new uncached request without reload.
  let cached=Task{try await w.synthesize(text:"你好，欢迎回来。",timeout:60,lowLatency:true,speculative:true,privateCall:true)}
  try await Task.sleep(for:.milliseconds(5))
  let cacheArm=w.armSpeculativeDiscard()
  cached.cancel()
  if let stale=try? await cached.value{try? FileManager.default.removeItem(at:stale)}
  let afterCache=try await render("现在请听我补充新的内容。")
  print("CACHE_DONE_RACE",cacheArm,"next_uncached_seconds",afterCache.1)
  precondition(afterCache.1<5 && w.duplexDrainStats.expired==0 && hidden()==baseline)
  let afterAudio=try await render("你好，欢迎回来。")
  precondition(afterAudio.0==baselineAudio.0)
  print("PASS unchanged repeated PCM hash, no hidden stale WAV",afterAudio)
 }
}
