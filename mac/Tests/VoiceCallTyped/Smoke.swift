import Foundation

@MainActor private final class Input:CallListening {
 var result:((String)->Void)?
 var fail:((CallListenFailure)->Void)?
 func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){self.result=result;fail=failed;ready()}
 func stop(){result=nil;fail=nil}
}
@MainActor private final class Output:CallPlaying {
 var played=[String]()
 func stop(){}
 func play(_ file:URL,volume:Float)async throws {
    let value=try String(contentsOf:file,encoding:.utf8);played.append(value)
    if value=="长播放。" {try await Task.sleep(for:.seconds(5))}
 }
}
@main struct CallTypedChecks {
 @MainActor static func wait(_ pred:()->Bool)async throws {for _ in 0..<500{if pred(){return};try await Task.sleep(for:.milliseconds(8))};fatalError("timed out")}
 @MainActor static func main()async throws {
 let i=Input(),o=Output();var turns=[[String]]()
 let c=VoiceCallModel(listener:i,player:o,reply:{_,_,msgs,_ in
   let content=msgs.map(\.content);turns.append(content)
   let txt=content.last!;if txt=="慢请求"{try? await Task.sleep(for:.milliseconds(350));return "过期回答。"}
   return txt=="长播放" ? "长播放。":"收到。"
 },synthesize:{word,_,_ in let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav");try Data(word.utf8).write(to:file);return file})
 let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://localhost:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:1)
 precondition(!c.submitTypedTurn("未连接"));c.start(cfg);try await wait{c.phase == .listening}
 precondition(!c.submitTypedTurn(" \n") && !c.submitTypedTurn(String(repeating:"a",count:4001)))
 let exact="版本 2.6.11，访问 example.com。";let stale=i.result;precondition(c.submitTypedTurn("  "+exact+"  "));stale?("晚到识别")
 try await wait{c.phase == .listening && o.played.count==1}
 precondition(turns==[[exact]] && c.latestLatency==nil)
 precondition(c.recentTimings.count==1 && c.recentTimings[0].origin == .typed && c.recentTimings[0].estimatedSpeechEndToPlaybackMS==nil)
 precondition(c.timingAttemptCounts[.typed]==1)
 c.toggleMute();precondition(c.phase == .muted && c.submitTypedTurn("慢请求"))
 try await wait{turns.count==2};precondition(c.submitTypedTurn("新请求"))
 try await wait{c.phase == .muted && o.played.count==2};try await Task.sleep(for:.milliseconds(420))
 precondition(!o.played.contains("过期回答。") && c.muted && turns.count==3)
 c.toggleMute();try await wait{c.phase == .listening}
 precondition(c.submitTypedTurn("长播放"));try await wait{o.played.last=="长播放。"}
 precondition(c.submitTypedTurn("再来"));try await wait{c.phase == .listening && turns.count==5}
 i.result?("语音接续");try await wait{c.phase == .listening && turns.count==6}
 precondition(c.timingAttemptCounts[.typed]==5 && c.timingAttemptCounts[.spoken]==1)
 precondition(c.recentTimings.filter{$0.origin == .typed}.count<5)
 c.hangUp();precondition(!c.submitTypedTurn("挂断") && turns.last?.last=="语音接续" && !turns.flatMap{$0}.contains("晚到识别"))
 print("PASS disconnected, invalid, unicode, stale capture, typed API+playback, muted, preempt stale reply, preempt speech, resume microphone, hang-up")
 }
}
