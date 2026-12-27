import Foundation
import AVFoundation
@MainActor enum TestTap {
 static let simulateVoiceProcessing=ProcessInfo.processInfo.environment["QA_VP_CHANNELS"]=="1"
 static var format=AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
 static func inputFormat(duringReply:Bool)->AVAudioFormat {
   if simulateVoiceProcessing {
     let tag=duringReply ? (kAudioChannelLayoutTag_DiscreteInOrder | 9):kAudioChannelLayoutTag_Mono
     format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,interleaved:false,channelLayout:AVAudioChannelLayout(layoutTag:tag)!)
     print("INPUT",format.channelCount,format.sampleRate)
   }
   return format
 }
 static weak var pipe:LocalASRMicrophonePipe?
 static var onsets=[Int:Double](),firsts=Set<Int>()
 static func partial(){let i=index;guard let t=onsets[i],firsts.insert(i).inserted else{return};print("PARTIAL",i,"onset_to_internal_partial_ms",(now()-t)*1000)}
 static func captureTrace(_ archive:DuplexPCMArchive){
 let v=archive.chunks.flatMap{$0};let path=CommandLine.arguments[1]+"/archive-"+String(index)+".raw";try? v.withUnsafeBytes{try Data($0).write(to:URL(fileURLWithPath:path))}
 }
 static var stress=false
 static var index=0, began=0.0,ends=[Int:Double](),requests=[Int:Double](), outputs=[Int:Double](), recognized=[Int:String]()
 static func now()->Double{ProcessInfo.processInfo.systemUptime}
 static func feed(_ v:[Float]){
   // Repeat the 16 kHz fixture at the device clock. One uplink is mirrored
   // across the channels just as in the built-in voice-processing tap.
   let samples=simulateVoiceProcessing ? v.flatMap{[$0,$0,$0]}:v
   let b=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(samples.count))!
   b.frameLength=AVAudioFrameCount(samples.count)
   samples.withUnsafeBufferPointer{src in
     for c in 0..<Int(format.channelCount){b.floatChannelData![c].update(from:src.baseAddress!,count:samples.count)}
   }
   pipe?.enqueue(b)
 }
 static func load(_ p:String)throws->[Float]{let f=try AVAudioFile(forReading:URL(fileURLWithPath:p));let b=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(f.length))!;try f.read(into:b);var x=Array(UnsafeBufferPointer(start:b.floatChannelData![0],count:Int(b.frameLength)));while abs(x.last ?? 1)<0.003{x.removeLast()};return x}
}
@MainActor final class Output:CallPlaying{
 let base=CallAudioPlayer(observe:{ event in
 if event.kind == .playStarted {Task{@MainActor in let i=TestTap.index;if let e=TestTap.ends[i]{print("DRIVER",i,"end_to_driver_started_ms",(event.uptime-e)*1000)}}}
 })
 func stop(){base.stop()}
 func play(_ f:URL,volume:Float)async throws{let t=TestTap.now(),i=TestTap.index;try await base.play(f,volume:0); guard let end=TestTap.ends[i] else{return};TestTap.outputs[i]=t;print("ROUND",i,"speech_end_to_player_request_ms",(t-end)*1000,"api_to_player_ms",(t-(TestTap.requests[i] ?? t))*1000);fflush(stdout)}
}
@main struct Soak{
 @MainActor static func main()async throws{
 setbuf(stdout,nil);let dir=CommandLine.arguments[1];TestTap.stress=ProcessInfo.processInfo.environment["QA_STRESS"]=="1";let clips=try (0..<4).map{try TestTap.load(dir+"/\($0).wav")}
 UserDefaults.standard.set("local",forKey:"studio.asr.engine.v1")
 UserDefaults.standard.set(TestTap.simulateVoiceProcessing ? "bilingual":"zh",forKey:LocalASRSession.languageKey)
 let listener=LocalASRMicrophoneListener(),output=Output()
 let fakeVoice:((String,String,CustomVoiceProfile?) async throws ->URL)?=TestTap.stress ? {_,_,_ in
 let f=URL(fileURLWithPath:dir+"/stress-audio.wav"),out=URL(fileURLWithPath:dir+"/.virtualchat-duplex-"+UUID().uuidString+".wav");try FileManager.default.copyItem(at:f,to:out);return out
 }:nil
 let m=VoiceCallModel(listener:listener,player:output,notifyReply:{_ in},synthesize:fakeVoice,streamReply:{_,_,messages,_,delta in
   let (_,reply)=await MainActor.run{()->(Int,String) in let i=TestTap.index,t=TestTap.now(),text=messages.last?.content ?? "";TestTap.recognized[i]=text;TestTap.requests[i]=t;print("ASR",i,text,"tail_ms",(t-(TestTap.ends[i] ?? t))*1000);if TestTap.stress && i==1{return(i,"正在播放一条比较长的测试回复，方便检查你在我说话时有没有办法打断我。")}
   return(i,["我在听。","你好呀。","没问题。","可以呀。","听到了。","好的。","我明白。","接着说。","在这里。","收到。","了解。","请继续。"][i%12])}
   try await Task.sleep(for:.milliseconds(25));try await delta(reply);return reply
 })
 let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0)
 m.start(cfg);defer{m.hangUp()};let dial=TestTap.now()
 while m.started==nil && TestTap.now()-dial<60{try await Task.sleep(for:.milliseconds(20))}
 guard m.started != nil else{print("DIAL_FAILED",m.phase);return}
 print("CONNECTED",TestTap.now()-dial)
 let zero=[Float](repeating:0,count:512),begin=TestTap.now();var n=0,last=0,logphase=""
 let times=TestTap.stress ? [3.0,7.0,18.0,30.0,41.0]:Array((0..<12).map{3.0+Double($0)*15.0});let duration=TestTap.stress ? 52.0:182.0
 while TestTap.now()-begin<duration{
   let tick=Double(n)*0.032,idx=times.filter{$0<=tick}.count,offset=idx==0 ? -1:Int((tick-times[idx-1])*16000)
   var v=zero
   if idx>0,idx<=times.count,offset>=0 {let x=clips[(idx-1)%4];if offset<x.count{TestTap.index=idx;if idx != last{TestTap.onsets[idx]=TestTap.now();print("SPEECH",idx,tick);last=idx};let count=min(v.count,x.count-offset);v.replaceSubrange(0..<count,with:x[offset..<offset+count]);if TestTap.stress && idx==3{v=v.map{$0*0.10}};if offset+512>=x.count{TestTap.ends[idx]=TestTap.now()+Double(count)/16000}}}
   let phase=String(describing:m.phase);if phase != logphase{print("PHASE",tick,phase,"warning",m.warning);logphase=phase}
   TestTap.feed(v);n+=1;let wait=begin+Double(n)*0.032-TestTap.now();if wait>0{try await Task.sleep(nanoseconds:UInt64(wait*1e9))}
 }
 print("DONE",TestTap.now()-begin,"requests",TestTap.requests.count,"replies",TestTap.outputs.count,"phase",m.phase)
 }
}
