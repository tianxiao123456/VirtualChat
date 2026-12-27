import Foundation
import AVFoundation

@MainActor final class FakeListener:CallListening {
    var starts=0,stops=0,finishes=0
    var lastFinalizedSpeechTail:Duration? = .milliseconds(345)
    var ready:(()->Void)?
    var detected:((String)->Bool)?
    var result:((String)->Void)?
    var failed:((CallListenFailure)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        starts+=1;self.ready=ready;self.result=result;self.failed=failed
    }
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        self.detected=detected;start(ready:ready,result:result,failed:failed);return true
    }
    func stop(){stops+=1}
    func finish(){finishes+=1}
}
private final class SampleProbe:@unchecked Sendable{
    private let lock=NSLock()
    private var samples=[Float]()
    private var count=0
    func append(_ block:[Float]){lock.lock();samples+=block;lock.unlock()}
    func promotion(){lock.lock();count+=1;lock.unlock()}
    var audio:[Float]{lock.lock();defer{lock.unlock()};return samples}
    var promotions:Int{lock.lock();defer{lock.unlock()};return count}
}
@main struct LocalASRIntegrationSmoke {
    @MainActor static func main() async throws {
        let local=FakeListener(),apple=FakeListener()
        let wrapper=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local},appleFactory:{apple})
        var ready=0,results=[String](),failures=[CallListenFailure]()
        wrapper.start(ready:{ready+=1},result:{results.append($0)},failed:{failures.append($0)})
        precondition(local.starts==1 && apple.starts==0)
        let stale=local.result
        local.failed?(.transient("fixture startup"))
        precondition(apple.starts==1 && ready==0 && failures.isEmpty)
        stale?("旧请求不可提交")
        local.ready?()
        precondition(ready==0 && results.isEmpty)
        apple.ready?();wrapper.finish();apple.result?("完成")
        precondition(ready==1 && results==["完成"] && apple.finishes==1 && wrapper.lastFinalizedSpeechTail == .milliseconds(345))
        apple.result?("过期")
        precondition(results==["完成"])
        let local2=FakeListener(),apple2=FakeListener()
        let second=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local2},appleFactory:{apple2})
        second.start(ready:{},result:{results.append($0)},failed:{failures.append($0)})
        local2.ready?();local2.failed?(.transient("fixture failure midturn",interruptedSpeech:true))
        precondition(apple2.starts==0 && failures.last?.interruptedSpeech==true)
        second.start(ready:{},result:{_ in},failed:{failures.append($0)})
        precondition(apple2.starts==0 && local2.starts==2)
        local2.ready?();local2.failed?(.transient("second fixture failure",interruptedSpeech:true))
        second.start(ready:{},result:{_ in},failed:{failures.append($0)})
        precondition(apple2.starts==1 && local2.starts==2)
        // Temporary Apple startup failure returns to the local model instead
        // of pausing the conversation for missing Siri/Dictation resources.
        let staleApple=apple2.result
        apple2.failed?(.blocked("fixture missing Apple language",help:.dictation))
        precondition(local2.starts==3 && apple2.starts==1)
        staleApple?("无效回退")
        second.stop()
        let local3=FakeListener(),apple3=FakeListener()
        let third=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local3},appleFactory:{apple3})
        var candidates=[String]()
        precondition(third.startBargeIn(ready:{},detected:{candidates.append($0);return true},result:{results.append($0)},failed:{failures.append($0)}))
        local3.failed?(.transient("fixture startup"))
        precondition(local3.detected?("旧打断")==false)
        precondition(apple3.detected?("有效打断")==true && candidates==["有效打断"])
        third.stop()
        precondition(apple3.detected?("取消后")==false)
        let local4=FakeListener(),apple4=FakeListener()
        let fourth=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local4},appleFactory:{apple4})
        fourth.start(ready:{},result:{_ in},failed:{failures.append($0)})
        local4.failed?(.blocked("fixture microphone",help:.microphone))
        precondition(apple4.starts==0 && failures.last?.help == .microphone)
        let local5=FakeListener(),apple5=FakeListener()
        let fifth=PreferredCallSpeechListener(localAvailable:{false},localFactory:{local5},appleFactory:{apple5})
        fifth.start(ready:{},result:{_ in},failed:{failures.append($0)})
        precondition(local5.starts==0 && apple5.starts==1)
        apple5.failed?(.blocked("explicit Apple",help:.dictation))
        precondition(local5.starts==0 && failures.last?.help == .dictation && failures.last?.recoverable==false)
        fifth.stop()
        // Silence is normal; it must not suppress the local runtime for the next turn.
        let local6=FakeListener(),apple6=FakeListener()
        let sixth=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local6},appleFactory:{apple6})
        sixth.start(ready:{},result:{_ in},failed:{_ in})
        local6.failed?(.silent())
        sixth.start(ready:{},result:{_ in},failed:{_ in})
        precondition(local6.starts==2 && apple6.starts==0)
        sixth.stop()
        // No engine retry may request microphone permissions again after
        // the temporary Apple branch reports denied microphone.
        let local7=FakeListener(),apple7=FakeListener()
        let seventh=PreferredCallSpeechListener(localAvailable:{true},localFactory:{local7},appleFactory:{apple7})
        seventh.start(ready:{},result:{_ in},failed:{failures.append($0)})
        local7.failed?(.transient("fixture startup"))
        apple7.failed?(.blocked("fixture microphone denied",help:.microphone))
        precondition(local7.starts==1 && apple7.starts==1 && failures.last?.help == .microphone)
        seventh.stop()
        let localSwitch=FakeListener(),appleSwitch=FakeListener()
        var localAllowed=true,switchTexts=[String](),switchFailures=0
        let switched=PreferredCallSpeechListener(localAvailable:{localAllowed},localFactory:{localSwitch},appleFactory:{appleSwitch})
        switched.start(ready:{},result:{switchTexts.append($0)},failed:{_ in switchFailures+=1})
        localSwitch.failed?(.transient("fixture temporary startup failure"))
        precondition(appleSwitch.starts==1)
        let staleFirstApple=appleSwitch.result
        LocalASRPreferenceChange.signal() // explicit away/back, same final raw selection
        try await Task.sleep(for:.milliseconds(30))
        precondition(localSwitch.starts==2 && appleSwitch.starts==1)
        staleFirstApple?("old Apple fragment")
        let staleLocal=localSwitch.result
        localAllowed=false
        LocalASRPreferenceChange.signal()
        try await Task.sleep(for:.milliseconds(30))
        precondition(appleSwitch.starts==2)
        staleLocal?("old local fragment")
        localAllowed=true
        LocalASRPreferenceChange.signal()
        try await Task.sleep(for:.milliseconds(30))
        precondition(localSwitch.starts==3)
        LocalASRPreferenceChange.signal() // language/duplex revision
        try await Task.sleep(for:.milliseconds(30))
        precondition(localSwitch.starts==4)
        localSwitch.ready?();localSwitch.result?("new route final")
        precondition(switchTexts==["new route final"] && switchFailures==0)
        switched.stop()
        print("PASS explicit setting changes clear fallback, restart live route, ignore all stale fragments")
        print("PASS preferred local first transient retry, temporary Apple fallback and reverse recovery, stale callbacks, final-tail propagation, explicit Apple/permissions, barge forwarding, silent turn preservation")

        func health(_ age:Int,_ hardware:Int?,_ converted:Int?,running:Bool=true,burst:Double=0,
                    progress:Int?=nil,text:Bool=false,auto:Bool=true,canStall:Bool=true,unaccepted:Bool=false)->CallCaptureHealth{
            CallCaptureHealth.evaluate(engineRunning:running,captureAge:.milliseconds(age),
                hardwareAge:hardware.map{.milliseconds($0)},convertedAge:converted.map{.milliseconds($0)},needsConversion:true,
                voicedBurst:burst,lastTextAge:progress.map{.milliseconds($0)},hasText:text,automaticEndpoint:auto,
                allowRecognitionStall:canStall,rotateUnacceptedBarge:unaccepted)
        }
        precondition(health(1600,nil,nil,running:false) == .healthy)
        precondition(health(1700,nil,nil,running:false) == .hardwareStalled)
        precondition(health(3000,1800,100) == .hardwareStalled)
        precondition(health(3000,100,1800) == .conversionStalled)
        precondition(health(5000,50,50,burst:3.6) == .recognitionStalled)
        precondition(health(5000,50,50,burst:1) == .healthy)
        precondition(health(9000,50,50,burst:4.6,progress:5100,text:true) == .recognitionStalled)
        precondition(health(9000,50,50,burst:4.6,progress:800,text:true) == .healthy)
        precondition(health(9000,50,50,burst:0,progress:5100,text:true) == .healthy)
        precondition(health(35000,50,50,burst:0) == .silentRotation)
        precondition(health(35000,50,50,burst:2.9) == .silentRotation)
        precondition(health(35000,50,50,burst:60,canStall:false,unaccepted:true) == .silentRotation)
        precondition(health(35000,50,50,burst:0,auto:false) == .healthy)
        print("PASS independently dead engine/PCM/conversion, sustained voice stalled decoder, safe pause, background-noise rotation, unaccepted barge rotation and manual dictation")

        // Actual 48 kHz stereo PCM -> 16 kHz mono, without any microphone.
        let fmt=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,channels:2,interleaved:false)!
        var frames=0,observed=0
        let pipe=LocalASRMicrophonePipe(source:fmt,emit:{samples in
            precondition(samples.allSatisfy{$0.isFinite})
            frames+=samples.count
        },observe:{observed+=Int($0.frameLength)})!
        for i in 0..<50{
            let pcm=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:960)!
            pcm.frameLength=960
            for n in 0..<960{
                let x=Float(sin(Double(i*960+n)*0.03)*0.1)
                pcm.floatChannelData![0][n]=x;pcm.floatChannelData![1][n]=x
            }
            pipe.feed(pcm)
        }
        precondition(!pipe.failed && observed==48000 && abs(frames-16000)<300 && pipe.convertedAge != nil)
        pipe.close();let prior=frames
        let after=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:960)!;after.frameLength=960
        pipe.feed(after);precondition(frames==prior)
        print("PASS real PCM resampling 48 kHz stereo → 16 kHz mono, \(frames) output samples / 1 simulated second")
        // Exercise the hardware tap's real bounded asynchronous-copy path
        // with borrowed synthetic PCM; mutate it immediately after enqueue.
        let copied=SampleProbe()
        let queuePipe=LocalASRMicrophonePipe(source:fmt,emit:{copied.append($0)})!
        let borrowed=AVAudioPCMBuffer(pcmFormat:fmt,frameCapacity:960)!
        borrowed.frameLength=960
        for k in 0..<960{borrowed.floatChannelData![0][k]=0.2;borrowed.floatChannelData![1][k]=0.2}
        queuePipe.enqueue(borrowed)
        for k in 0..<960{borrowed.floatChannelData![0][k]=0;borrowed.floatChannelData![1][k]=0}
        let queued=ContinuousClock.now
        while copied.audio.count<250,queued.duration(to:ContinuousClock.now) < .seconds(2){
            try await Task.sleep(for:.milliseconds(10))
        }
        precondition(!queuePipe.failed && copied.audio.count>=250 && copied.audio.contains(where:{$0>0.1}))
        queuePipe.close()
        let closedCount=copied.audio.count
        queuePipe.enqueue(borrowed)
        try await Task.sleep(for:.milliseconds(50))
        precondition(copied.audio.count==closedCount)
        print("PASS audio-tap path owns borrowed samples, serial resampling and closed-queue cancellation")

        // After the first reply the built-in mic exposes the processed mono
        // uplink on nine channels. Frame counts alone missed silent downmix.
        for (width,packed,live) in [(1,false,0),(9,false,0),(9,false,8),(9,true,6),(2,false,0)] {
            let tag:AudioChannelLayoutTag = width==9 ? (kAudioChannelLayoutTag_DiscreteInOrder | 9) :
                (width==1 ? kAudioChannelLayoutTag_Mono:kAudioChannelLayoutTag_Stereo)
            let layout=AVAudioChannelLayout(layoutTag:tag)!
            let format=AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:48000,interleaved:packed,channelLayout:layout)
            let block=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:5184)!
            block.frameLength=5184
            let capture=SampleProbe()
            let mic=LocalASRMicrophonePipe(source:format,emit:{capture.append($0)})!
            for k in 0..<5184 {
                let x=Float(sin(Double(k)*0.06)*0.12)
                for c in 0..<width {
                    let sample:Float = width==2 && c==1 ? -x : (live==0 || c==live ? x:0)
                    block.floatChannelData![packed ? 0:c][packed ? k*width+c:k]=sample
                }
            }
            for _ in 0..<3 {mic.enqueue(block)}
            let deadline=ContinuousClock.now.advanced(by:.seconds(2))
            while capture.audio.count<5000 && ContinuousClock.now<deadline && !mic.failed{
                try await Task.sleep(for:.milliseconds(10))
            }
            let audio=capture.audio
            precondition(!mic.failed && (5000...5300).contains(audio.count))
            let rms=sqrt(audio.reduce(0.0){$0+Double($1)*Double($1)}/Double(audio.count))
            precondition((0.075...0.095).contains(rms),"signal lost: channels=\(width), packed=\(packed), RMS=\(rms)")
            mic.close()
        }
        var conversion=CallConversionHealth()
        for _ in 0..<50 {precondition(!conversion.lostSignal(inputActive:false,outputActive:false,seconds:0.1))}
        precondition(!conversion.lostSignal(inputActive:true,outputActive:false,seconds:0.1))
        precondition(!conversion.lostSignal(inputActive:true,outputActive:true,seconds:0.1))
        precondition(!conversion.lostSignal(inputActive:true,outputActive:false,seconds:0.1))
        precondition(conversion.lostSignal(inputActive:true,outputActive:false,seconds:0.1))
        print("PASS microphone amplitude across mono and nine-channel voice processing, sparse/interleaved and opposite-phase channels, silent conversion recovery threshold")

        // Fast boundary must require BOTH quiet and stable content, and never
        // aggressively cut a hesitation/lead-in. No partial is sent to API.
        func should(_ text:String,_ quiet:Int,_ stable:Int)->Bool{
            LocalASRTurnEndpoint.shouldFinish(text:text,quiet:.milliseconds(quiet),stable:.milliseconds(stable),speechElapsed:.seconds(2))
        }
        precondition(!should("你好",299,300) && should("你好",300,150))
        precondition(!should("你好",350,149) && !should("我想问一下",900,900))
        precondition(!should("我想问一下",1649,900) && should("我想问一下",1650,650))
        precondition(!should("能给我介绍一下这个项目",500,500))
        precondition(should("能给我介绍一下这个项目",850,300))
        precondition(!should("今天几点",400,200) && should("今天几点了？",300,150))
        // Silero gate is sample-clock strict, and missing or unvoiced frames
        // cannot accumulate into another burst. No wait on UI time.
        var vad=LocalVADWindowGate(barge:true)
        for i in 1...9{precondition(!vad.observe(speech:true,end:UInt64(i*512)))}
        precondition(vad.observe(speech:true,end:5120))
        vad.reset()
        for i in 1...20{precondition(!vad.observe(speech:i%3==1,end:UInt64(i*512)))}
        vad.reset(suppressUntilSilence:true)
        for i in 1...20{precondition(!vad.observe(speech:true,end:UInt64(i*512)))}
        for i in 21...24{precondition(!vad.observe(speech:false,end:UInt64(i*512)))}
        for i in 25...33{precondition(!vad.observe(speech:true,end:UInt64(i*512)))}
        precondition(vad.observe(speech:true,end:34*512))
        // A live native VAD classification is not enough: require an
        // independent no-onset window and protect common opening clauses.
        func acoustic(_ text:String,_ quiet:Int,_ onset:Int)->Bool{
            LocalASRTurnEndpoint.shouldFinish(text:text,quiet:.milliseconds(0),stable:.milliseconds(800),
                speechElapsed:.seconds(2),allowLengthCap:false,classifiedQuiet:.milliseconds(quiet),onsetQuiet:.milliseconds(onset))
        }
        precondition(!acoustic("你好",416,416) && acoustic("你好",480,480))
        precondition(!acoustic("我想",1200,1200))
        precondition(!acoustic("打开语音通话",320,25) && acoustic("打开语音通话",320,220))
        precondition(!acoustic("",380,380) && acoustic("",480,480))
        let fresh=LocalVADPCMRouter(barge:true,useVAD:true,forward:{_ in},onPromotion:{})
        for i in 1...5{fresh.feed([Float](repeating:0.05,count:512));fresh.receive(speech:true,position:UInt64(i*512))}
        fresh.playbackEnded()
        for i in 6...9{fresh.feed([Float](repeating:0,count:512));fresh.receive(speech:false,position:UInt64(i*512))}
        fresh.feed([Float](repeating:0.15,count:512));fresh.receive(speech:true,position:5120)
        precondition(fresh.isFreshPostPlayback && fresh.phase == .promoting)
        // Endpoint provenance must not trim soft consonants which Silero
        // classifies as silence. Keep all 500 ms of the next utterance, but
        // not samples captured before playback ended.
        let marked=SampleProbe()
        let onset=LocalVADPCMRouter(barge:true,useVAD:true,forward:{marked.append($0)},onPromotion:{})
        for i in 1...32{
            onset.feed([Float](repeating:Float(i)/100.0,count:512))
            if i==2{onset.playbackEnded()}
            onset.receive(speech:i==32,position:UInt64(i*512))
        }
        precondition(onset.isFreshPostPlayback)
        let originalCount=marked.audio.count
        onset.activateASR()
        let restored=Array(marked.audio.dropFirst(originalCount))
        precondition(restored.count==8000 && restored.first==0.17 && restored.last==0.32)
        let spanning=LocalVADPCMRouter(barge:true,useVAD:true,forward:{_ in},onPromotion:{})
        spanning.feed([Float](repeating:0.05,count:512));spanning.playbackEnded()
        spanning.receive(speech:true,position:512)
        precondition(!spanning.isFreshPostPlayback)
        print("PASS conservative classified endpoint, new-onset veto and captured post-playback provenance")
        precondition(LocalCallRouteDecision.evaluate(running:true,sameFormat:true,elapsed:.milliseconds(120),
            hardwareAge:.milliseconds(20),convertedAge:.milliseconds(28)) == .keep)
        precondition(LocalCallRouteDecision.evaluate(running:true,sameFormat:true,elapsed:.milliseconds(120),
            hardwareAge:.milliseconds(121),convertedAge:nil) == .wait)
        precondition(LocalCallRouteDecision.evaluate(running:true,sameFormat:true,elapsed:.milliseconds(360),
            hardwareAge:.milliseconds(20),convertedAge:.milliseconds(410)) == .reconnect)
        precondition(LocalCallRouteDecision.evaluate(running:true,sameFormat:false,elapsed:.milliseconds(120),
            hardwareAge:.milliseconds(20),convertedAge:.milliseconds(22)) == .reconnect)
        precondition(LocalCallRouteDecision.evaluate(running:false,sameFormat:true,elapsed:.milliseconds(120),
            hardwareAge:.milliseconds(18),convertedAge:.milliseconds(22)) == .reconnect)
        print("PASS route notification cannot reset a live graph, genuine format/engine/PCM interruption recovers within bounded window")
        let probe=SampleProbe()
        let router=LocalVADPCMRouter(barge:true,forward:{probe.append($0)},onPromotion:{probe.promotion()})
        var original=[Float]()
        for i in 1...20{
            let block=[Float](repeating:i<=10 ? 0:Float(i)*0.01,count:512)
            original+=block;router.feed(block);router.receive(speech:i>10,position:UInt64(i*512))
            if i<20{precondition(probe.promotions==0 && router.phase == .vad)}
        }
        precondition(probe.promotions==1 && router.phase == .promoting)
        let next=[Float](repeating:0.4,count:1024),vadCount=probe.audio.count
        router.feed(next);original+=next
        precondition(probe.audio.count==vadCount,"switching PCM must not reach either decoder before ready")
        router.activateASR()
        let expected=Array(original[(20*512-8000)...])
        precondition(router.phase == .asr && Array(probe.audio.dropFirst(vadCount))==expected)
        let live=[Float](repeating:0.5,count:384)
        router.feed(live);precondition(Array(probe.audio.suffix(live.count))==live)
        router.beginVADRearm(suppressUntilSilence:true)
        let countBeforeVAD=probe.audio.count
        router.feed([Float](repeating:0,count:512))
        precondition(probe.audio.count==countBeforeVAD)
        router.activateVAD()
        precondition(router.phase == .vad && probe.audio.count==countBeforeVAD+512)
        router.close()
        // RNNoise is only consulted for VAD. Dry data must reach native full
        // recognizer with identical sample positions and no enhanced artifacts.
        let gateProbe=SampleProbe()
        let dual=LocalVADPCMRouter(barge:true,preserveUtterance:true,forward:{gateProbe.append($0)},onPromotion:{gateProbe.promotion()})
        let dry=[Float](repeating:0.004,count:512),enhanced=[Float](repeating:0.04,count:512)
        for i in 1...10{dual.feed(dry,enhanced:enhanced);dual.receive(speech:true,position:UInt64(i*512))}
        precondition(gateProbe.promotions==1 && dual.phase == .promoting)
        precondition(gateProbe.audio.allSatisfy{$0==0.04})
        dual.activateASR();dual.feed(dry,enhanced:enhanced)
        precondition(Array(gateProbe.audio.dropFirst(5120)).allSatisfy{$0==0.004})
        let verified=dual.takeUtteranceForFullReplay()!;precondition(verified.chunks.flatMap{$0}.allSatisfy{$0==0.004})
        dual.feed(dry,enhanced:enhanced);dual.activateVAD();precondition(gateProbe.audio.suffix(512).allSatisfy{$0==0.04});dual.close()
        let silentProbe=SampleProbe()
        let noiseRouter=LocalVADPCMRouter(barge:true,forward:{silentProbe.append($0)},onPromotion:{silentProbe.promotion()})
        for i in 1...20{noiseRouter.feed([Float](repeating:0.005,count:512));noiseRouter.receive(speech:true,position:UInt64(i*512))}
        precondition(silentProbe.promotions==0 && noiseRouter.phase == .vad)
        print("PASS exact Silero frame duration, impulse/hangover rejection, echo suppression, 500ms indexed pre-roll + live handoff, fresh VAD rearm")
        // Duplex archive uses exact sample ranges and COW chunks. Probe
        // replay is paced, with capture continuing behind the pending batch.
        let duplexProbe=SampleProbe()
        let duplex=LocalVADPCMRouter(barge:true,preserveUtterance:true,forward:{duplexProbe.append($0)},onPromotion:{duplexProbe.promotion()})
        var whole=[Float]()
        for i in 1...30{
            let block=[Float](repeating:i<=20 ? 0:Float(i)*0.01,count:512)
            whole+=block;duplex.feed(block);duplex.receive(speech:i>20,position:UInt64(i*512))
        }
        precondition(duplex.phase == .promoting && duplexProbe.promotions==1)
        let firstReplay=duplex.nextPromotionBatch()!.flatMap{$0}
        precondition(firstReplay==Array(whole.suffix(8000)) && duplex.phase == .promoting)
        let during=[Float](repeating:0.22,count:600)
        duplex.feed(during)
        precondition(duplex.nextPromotionBatch()!.flatMap{$0}==during)
        precondition(duplex.nextPromotionBatch()!.isEmpty && duplex.phase == .asr)
        let liveTail=[Float](repeating:0.7,count:2560)
        duplex.feed(liveTail)
        let unique=firstReplay+during+liveTail
        precondition(duplex.utteranceSamples==unique.count)
        precondition(duplex.beginProbeRotation())
        // 500ms overlap is replayed to probe but not stored twice for full.
        precondition(duplex.nextPromotionBatch()!.flatMap{$0}==Array(unique.suffix(8000)))
        let newTail=[Float](repeating:0.8,count:920)
        duplex.feed(newTail)
        precondition(duplex.nextPromotionBatch()!.flatMap{$0}==newTail)
        precondition(duplex.nextPromotionBatch()!.isEmpty)
        let complete=duplex.takeUtteranceForFullReplay()!
        precondition(complete.discarded==0 && complete.chunks.flatMap{$0}==unique+newTail)
        precondition(duplex.phase == .rearming)
        duplex.activateVAD()
        duplex.playbackEnded()
        // After playback ends, preserve same mic and do not lose brief words.
        duplex.feed([Float](repeating:0.3,count:512));duplex.receive(speech:true,position:512)
        precondition(duplex.phase == .promoting && duplexProbe.promotions==2)
        duplex.close()
        var long=DuplexPCMArchive()
        for i in 0..<370{long.append([Float](repeating:Float(i),count:4096))}
        precondition(long.count==DuplexPCMArchive.capacity && long.discarded==370*4096-DuplexPCMArchive.capacity)
        precondition(long.tail(4096)==[Float](repeating:369,count:4096))
        let retained=long.take();precondition(long.count==0 && retained.count==DuplexPCMArchive.capacity)
        precondition(!LocalASRTurnEndpoint.shouldFinish(text:"我还在讲",quiet:.milliseconds(50),stable:.seconds(10),speechElapsed:.seconds(100),allowLengthCap:false))
        print("PASS duplex exact paced pre-roll, pulse-free gate, no duplicate PCM at 500ms probe rotation, 90s archive retains tail, playback-end short gate, no forced partial endpoint")

        var gate=CallBargeSpeechGate()
        for _ in 0..<15{gate.observe(audible:true,duration:0.02)}
        precondition(!gate.qualified);gate.observe(audible:true,duration:0.001);precondition(gate.qualified)
        let end=ContinuousClock.now
        let stableSince=end.advanced(by:.milliseconds(-500))
        while !LocalASRTurnEndpoint.shouldFinish(text:"你好",quiet:end.duration(to:ContinuousClock.now),
             stable:stableSince.duration(to:ContinuousClock.now),speechElapsed:.seconds(1)){
            try await Task.sleep(for:.milliseconds(50))
        }
        let lag=end.duration(to:ContinuousClock.now)
        precondition(lag >= .milliseconds(300) && lag < .milliseconds(700))
        print("PASS adaptive endpoint, strict 300ms barge gate, synthetic real-clock clear-sentence quiet→endpoint \(lag), not mic/API/TTS")
    }
}
