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

/// Trace records all device calls independently of model logical timing.
final class AudioTrace: @unchecked Sendable {
    private let lock=NSLock()
    private var events=[CallAudioLaneTiming]()
    func append(_ event:CallAudioLaneTiming){lock.lock();events.append(event);lock.unlock()}
    var values:[CallAudioLaneTiming]{lock.lock();defer{lock.unlock()};return events}
}
@MainActor final class SilentPlayer:CallPlaying{
    private let backend:CallAudioPlayer
    let audioTrace=AudioTrace()
    var playing=false
    var starts=[Double](),ends=[Double](),durations=[Double](),cancels=0,stopLatencies=[Double]()
    private var runID:UUID?
    private var explicitStops=Set<UUID>()
    init(){
        let trace=audioTrace
        backend=CallAudioPlayer(observe:{trace.append($0)})
    }
    var actualPlaying:Bool{
        let items=audioTrace.values
        guard let start=items.last(where:{$0.kind == .playStarted}) else{return false}
        return playing && !items.contains{$0.id==start.id && ($0.kind == .muting || $0.kind == .finished || $0.kind == .stopped)}
    }
    func stop(){
        if let runID{explicitStops.insert(runID)}
        let t=ProcessInfo.processInfo.systemUptime
        backend.stop()
        let d=ProcessInfo.processInfo.systemUptime-t
        stopLatencies.append(d);print("WRAPPER_LOGICAL_STOP",d)
    }
    func play(_ f:URL,volume:Float)async throws{
        let af=try AVAudioFile(forReading:f)
        let duration=Double(af.length)/af.fileFormat.sampleRate
        let id=UUID();runID=id;playing=true
        let t=ProcessInfo.processInfo.systemUptime
        starts.append(t);durations.append(duration)
        print("LOGICAL_PLAY",starts.count,"duration",duration)
        defer{explicitStops.remove(id);if runID==id{runID=nil;playing=false}}
        do{
            // Actual production AVAudioPlayer driver/lane at local 0 volume,
            // not polling isPlaying and not changing system volume.
            try await backend.play(f,volume:0)
            precondition(!explicitStops.contains(id))
            ends.append(ProcessInfo.processInfo.systemUptime);print("NATURAL_END",ends.last!-t)
        }catch{
            if explicitStops.contains(id) || Task.isCancelled || error is CancellationError{
                cancels+=1;print("INTENTIONAL_CANCEL",ProcessInfo.processInfo.systemUptime-t);throw CancellationError()
            }
            print("PLAYBACK_ERROR",error.localizedDescription);throw error
        }
    }
}
@main struct RealTakeover {
 @MainActor static func wait(_ label:String,_ cond:()->Bool)async throws{
  for _ in 0..<8000{if cond(){return};try await Task.sleep(for:.milliseconds(10))}
  fatalError("timeout "+label)
 }
 @MainActor static func main()async throws{
  setbuf(stdout,nil)
  let arg=CommandLine.arguments
  let w=CallVoiceSession(version:"e4",helper:URL(fileURLWithPath:arg[1]),fast:true)
  w.setCallActive(true);w.prewarm()
  try await w.waitUntilReady(timeout:90)
  print("READY")
  let input=DuplexInputFixture(),p=SilentPlayer()
  let ref=ProcessInfo.processInfo.systemUptime
  var trace=[CallDuplexTimingEvent](),armed=false,committed=false
  var firstRequest:UUID?
  let model=VoiceCallModel(listener:input,player:p,duplexTiming:{e in
   trace.append(e)
   print("TRACE",e.turn.uuidString.prefix(6),e.kind.rawValue,String(format:"%.3f",e.uptime-ref),e.prepared)
   if e.kind == .requestStart && firstRequest == nil{firstRequest=e.turn}
   if e.kind == .renderStart && e.prepared>0 && firstRequest==e.turn && !armed {
    armed=true
    Task{@MainActor in
     do{
      try await Task.sleep(for:.milliseconds(150))
      for _ in 0..<100 where !p.actualPlaying{try await Task.sleep(for:.milliseconds(5))}
     }catch{return}
     precondition(p.actualPlaying,"fixture must interrupt actual old hardware playback")
     let starts=p.starts.count
     input.activity?("我想换一个完整的新问题")
     precondition(p.actualPlaying && p.starts.count==starts)
     precondition(input.confirm?("我想换一个完整的新问题")==true)
     precondition(input.detected?("我想换一个完整的新问题")==true)
     precondition(p.actualPlaying)
     let old=input.final
     committed=true
     old?("我想换一个完整的新问题")
     old?("重复过期回调")
    }
   }
  })
  model.primeVoice(version:"e4",profile:nil,reused:w)
  let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:"+arg[2]+"/v1",model:"fixture"),key:"fixture",persona:"fixture",voice:"e4",profile:nil,volume:0.1)
  model.start(cfg);precondition(model.active,model.warning)
  try await wait("listening"){input.normal != nil}
  input.normal?("请详细说明三个事项")
  try await wait("new reply finished"){committed && model.phase == .listening && input.retained>0}
  precondition(armed && p.starts.count==2 && p.ends.count==1 && p.cancels==1,"old speculative WAV escaped or wrong number of plays")
  let stats=model.duplexDrainStats
  precondition(stats?.cancelTerminal==1 && stats?.preserved==1 && stats?.expired==0)
  let audio=p.audioTrace.values
  let physical=audio.filter{$0.kind == .playStarted}
  precondition(physical.count==2 && audio.filter{$0.kind == .finished}.count==1)
  let first=physical[0],new=physical[1]
  let muted=audio.first{$0.id==first.id && $0.kind == .muted}!
  let stopStart=audio.first{$0.id==first.id && $0.kind == .stopStart}!
  let stopped=audio.first{$0.id==first.id && $0.kind == .stopped}!
  precondition(muted.uptime<=stopStart.uptime && stopStart.uptime<=stopped.uptime && stopped.uptime<=new.uptime)
  precondition(!audio.filter{[.prepareStart,.playStarted,.audible,.muting,.muted,.stopStart,.stopped,.finished].contains($0.kind)}.contains{$0.mainThread})
  for e in audio{print("AUDIO_LANE",e.id.uuidString.prefix(6),e.kind.rawValue,String(format:"%.6f",e.uptime-ref),e.mainThread)}
  let commit=trace.first{$0.kind == .commit}!.uptime
  let newReq=trace.last{$0.kind == .requestStart}!.uptime
  let firstDelta=trace.last{$0.kind == .firstDelta}!.uptime
  let ready=trace.last{$0.kind == .renderReady}!.uptime
  print("TAKEOVER",newReq-commit,firstDelta-newReq,ready-commit,stats as Any,"plays",p.starts.count,"completed",p.ends.count,"cancelled",p.cancels)
  let firstAudible=audio.first{$0.id==first.id && $0.kind == .audible}!
  let newAudible=audio.first{$0.id==new.id && $0.kind == .audible}!
  print("PHYSICAL", "mute_after_commit",muted.uptime-commit,"stop_duration",stopped.uptime-stopStart.uptime,
        "new_actual_play_after_commit",new.uptime-commit,"old_start_to_volume",firstAudible.uptime-first.uptime,
        "new_start_to_volume",newAudible.uptime-new.uptime,"max_logical_stop",p.stopLatencies.max() ?? 0)
  precondition(newReq-commit<0.1 && (p.stopLatencies.max() ?? 0)<0.05)
  model.hangUp()
 }
}
