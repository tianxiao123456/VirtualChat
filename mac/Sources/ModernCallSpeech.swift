import Foundation
import AVFoundation
import Speech
import CoreMedia

/// Accumulate non-overlapping finalized audio ranges and the latest provisional
/// fragment. Never concatenate every revision of the same sentence.
struct CallTranscriptAccumulator {
    struct Segment {
        let start:Double
        let end:Double
        let text:String
    }
    private var committed:[Segment]=[]
    private var provisional:[Segment]=[]
    mutating func receive(text:String,start:Double,end:Double,final:Bool) {
        guard start.isFinite,end.isFinite,end>=start else{return}
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let incoming=Segment(start:start,end:end,text:clean)
        func overlaps(_ a:Segment,_ b:Segment)->Bool{
            abs(a.start-b.start)<0.015 || (a.start<b.end-0.005 && b.start<a.end-0.005)
        }
        if final {
            provisional.removeAll{overlaps($0,incoming)}
            committed.removeAll{overlaps($0,incoming)}
            if !clean.isEmpty{committed.append(incoming)}
        } else {
            // Apple may resend provisional data that was just finalized.
            guard !committed.contains(where:{overlaps($0,incoming)}) else{return}
            provisional.removeAll{overlaps($0,incoming)}
            if !clean.isEmpty{provisional.append(incoming)}
        }
    }
    private func merged(_ segments:[Segment])->String {
        var value=""
        for part in segments.sorted(by:{$0.start<$1.start}){
            if let last=value.last,let first=part.text.first,last.isASCII,first.isASCII,last.isLetter,first.isLetter{value+=" "}
            value+=part.text
        }
        return value
    }
    var finalText:String {merged(committed)}
    var currentText:String {merged(committed+provisional)}
    var isComplete:Bool{!committed.isEmpty && provisional.isEmpty}
}

/// Conversational end-of-turn policy. A short natural pause is sufficient for
/// a completed sentence, while conjunctions, commas and hesitation get a
/// longer window. Speech activity always wins over punctuation; provisional
/// text is never itself sent to the API.
enum CallTurnEndpoint {
    static func shouldFinish(text:String,quiet:Duration?,stable:Duration?,finalized:Bool,speechElapsed:Duration?)->Bool{
        let clean=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains) else{
            // Let delayed recognizer results finalize, but never send silence.
            return speechElapsed != nil && (quiet.map{$0 >= .milliseconds(2350)} ?? false)
        }
        guard let stable else{return false}
        let sentenceEnd=clean.last.map{"。！？!?.".contains($0)} ?? false
        let bare=clean.trimmingCharacters(in:CharacterSet(charactersIn:"。！？!?.,，、；;：:…— "))
        let unfinished=(clean.last.map{"，、；：,;:…—".contains($0)} ?? false)
            || ["然后","因为","所以","但是","可是","而且","比如","或者","如果","就是","那个","我的意思是","我觉得","我想说","嗯","呃"].contains(where:{bare.hasSuffix($0)})
        let silenceNeeded:Duration = unfinished ? .milliseconds(1650) :
            ((sentenceEnd || finalized) ? .milliseconds(730) : .milliseconds(1050))
        let stabilityNeeded:Duration = unfinished ? .milliseconds(650) : .milliseconds(380)
        if let quiet,quiet >= silenceNeeded,stable >= stabilityNeeded{return true}
        // Some quiet voices are below the RMS threshold. A fully finalized
        // result that has not changed for a longer interval is strong evidence
        // that the turn ended; this also handles steady background noise.
        if finalized && stable >= (unfinished ? .milliseconds(3100) : .milliseconds(2500)){return true}
        if quiet==nil && stable >= (unfinished ? .milliseconds(2800) : .milliseconds(2200)){return true}
        // A very long monologue is segmented only at a reasonable safety cap,
        // rather than repeatedly rotating the recognizer during normal speech.
        return speechElapsed.map{$0 >= .seconds(90)} ?? false
    }
}

/// Counts actual voiced PCM duration, not the elapsed time since an initial
/// noise. Small gaps between phonemes are tolerated without counting silence.
/// Qualification is strict (> 300 ms); it expires after a short recognition
/// latency window and cannot accumulate across distinct speech bursts.
struct CallBargeSpeechGate {
    private var audibleNS:Int64=0
    private var silenceNS:Int64=0
    private(set) var qualified=false
    mutating func observe(audible:Bool,duration:Double) {
        guard duration.isFinite,duration>0,duration<=0.5 else{return}
        let ns=Int64((duration*1_000_000_000).rounded())
        if audible{
            if silenceNS>60_000_000{audibleNS=0;qualified=false}
            silenceNS=0
            audibleNS=min(1_000_000_000,audibleNS+ns)
            if audibleNS>300_000_000{qualified=true}
        }else{
            silenceNS=min(2_000_000_000,silenceNS+ns)
            if silenceNS>60_000_000{audibleNS=0}
            if silenceNS>=1_200_000_000{qualified=false}
        }
    }
}

/// A single capture must obtain both sustained PCM evidence and a meaningful
/// on-device recognition candidate before interruption is requested. The
/// candidate is local-only; only the final sentence may be delivered upstream.
@MainActor final class CallBargeCapture{
    private let detected:(String)->Bool
    private var rejected:String?
    private(set) var accepted=false
    init(detected:@escaping(String)->Bool){self.detected=detected}
    func beginIndependentUtterance(){rejected=nil}
    func check(_ text:String,qualified:Bool){
        guard !accepted,qualified else{return}
        let candidate=text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard candidate != rejected,candidate.unicodeScalars.contains(where:CharacterSet.alphanumerics.contains) else{return}
        if detected(candidate){accepted=true}else{rejected=candidate}
    }
}

/// Converts the borrowed hardware PCM buffers synchronously on the audio
/// callback, submitting exclusively owned buffers to the analyzer's bounded
/// stream. No microphone samples are saved or sent to an API.
@available(macOS 26.0, *)
final class CallAnalyzerAudioPipe:@unchecked Sendable {
    private let converter:AVAudioConverter
    private let format:AVAudioFormat
    private let continuation:AsyncStream<AnalyzerInput>.Continuation
    private let lock=NSLock()
    private var didFail=false
    private var closed=false
    private let activity=CallAudioActivity()
    private var lastConverted:ContinuousClock.Instant?
    var bargeQualified:Bool{activity.bargeQualified}
    var hardwareAge:Duration?{activity.hardwareAge}
    var convertedAge:Duration?{lock.lock();defer{lock.unlock()};return lastConverted.map{$0.duration(to:ContinuousClock.now)}}
    var voicedBurst:Double{activity.voicedBurst}
    init?(from source:AVAudioFormat,to target:AVAudioFormat,continuation:AsyncStream<AnalyzerInput>.Continuation) {
        guard source.sampleRate>0,source.channelCount>0,target.sampleRate>0,
              let converter=AVAudioConverter(from:source,to:target) else{return nil}
        self.converter=converter;format=target;self.continuation=continuation
    }
    var failed:Bool{lock.lock();defer{lock.unlock()};return didFail}
    var hasSpeech:Bool{activity.speechElapsed != nil}
    var quietFor:Duration?{activity.quietFor}
    var speechDuration:Duration?{activity.speechElapsed}
    private func markFailed(){lock.lock();didFail=true;lock.unlock()}
    func feed(_ input:AVAudioPCMBuffer){
        lock.lock();let live = !closed && !didFail;lock.unlock()
        guard live,input.frameLength>0, input.format.sampleRate>0 else{return}
        activity.observe(input)
        let estimate=ceil(Double(input.frameLength)*format.sampleRate/input.format.sampleRate)+128
        guard estimate>0,estimate<262144,let output=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(estimate)) else{markFailed();return}
        var supplied=false
        var conversionError:NSError?
        let status=converter.convert(to:output,error:&conversionError){_,state in
            if supplied {state.pointee = .noDataNow;return nil}
            supplied=true;state.pointee = .haveData;return input
        }
        if status == .error || conversionError != nil{markFailed();return}
        guard output.frameLength>0 else{return}
        switch continuation.yield(AnalyzerInput(buffer:output)){
        case .enqueued:
            lock.lock();lastConverted=ContinuousClock.now;lock.unlock()
        case .dropped:markFailed()
        case .terminated:break
        @unknown default:markFailed()
        }
    }
    func close(){lock.lock();closed=true;lock.unlock();continuation.finish()}
}
@available(macOS 26.0, *)
private func analyzerMicTap(_ pipe:CallAnalyzerAudioPipe)->AVAudioNodeTapBlock{
    {audio,_ in pipe.feed(audio)}
}

/// Apple's macOS 26 on-device DictationTranscriber no longer depends on the
/// Siri/Dictation setting that causes legacy kLSRErrorDomain 201. Language
/// assets are installed by the system, not a remote transcription service.
@available(macOS 26.0, *)
@MainActor final class ModernCallSpeechListener:CallListening {
    private(set)var lastFinalizedSpeechTail:Duration?
    private var token:UUID?
    private var engine:AVAudioEngine?
    private var tapInstalled=false
    private var analyzer:SpeechAnalyzer?
    private var pipe:CallAnalyzerAudioPipe?
    private var preparation:Task<Void,Never>?
    private var analysisTask:Task<Void,Never>?
    private var resultsTask:Task<Void,Never>?
    private var monitor:Task<Void,Never>?
    private var finishWatchdog:Task<Void,Never>?
    private var cleanup:Task<Void,Never>?
    private var routeObserver:NSObjectProtocol?
    private var transcript=CallTranscriptAccumulator()
    private var lastTextChange:ContinuousClock.Instant?
    private var finishing=false
    private var finishAction:(()->Void)?
    func finish(){finishAction?()}
    private func stopInput(){
        if let engine{
            engine.stop()
            if tapInstalled{engine.inputNode.removeTap(onBus:0)}
        }
        tapInstalled=false;pipe?.close()
    }
    func stop(){
        token=nil;finishing=false;finishAction=nil
        if let routeObserver{NotificationCenter.default.removeObserver(routeObserver);self.routeObserver=nil}
        stopInput()
        preparation?.cancel();analysisTask?.cancel();resultsTask?.cancel();monitor?.cancel();finishWatchdog?.cancel()
        preparation=nil;analysisTask=nil;resultsTask=nil;monitor=nil;finishWatchdog=nil
        // Wait for the last analyzer to release its module before starting a new
        // one. Cancelling a stale sequence must not interfere with the new turn.
        if let oldAnalyzer=analyzer{
            let previous=cleanup
            cleanup=Task{if let previous{await previous.value};await oldAnalyzer.cancelAndFinishNow()}
        }
        analyzer=nil;engine=nil;pipe=nil;transcript=CallTranscriptAccumulator();lastTextChange=nil
    }
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        capture(ready:ready,barge:nil,result:result,failed:failed)
    }
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        capture(ready:ready,barge:CallBargeCapture(detected:detected),result:result,failed:failed)
        return true
    }
    private func capture(ready:@escaping()->Void,barge:CallBargeCapture?,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        stop();let id=UUID();token=id;lastFinalizedSpeechTail=nil
        let previous=cleanup
        preparation=Task{[weak self] in
            if let previous{await previous.value}
            guard let self,self.token==id,!Task.isCancelled else{return}
            let micStatus=AVCaptureDevice.authorizationStatus(for:.audio)
            let allowed = micStatus == .notDetermined ? await AVCaptureDevice.requestAccess(for:.audio) : micStatus == .authorized
            guard self.token==id,!Task.isCancelled else{return}
            guard allowed else{self.stop();failed(.blocked("请在系统设置允许麦克风。",help:.microphone));return}
            guard let locale=await DictationTranscriber.supportedLocale(equivalentTo:LocalASREnginePreference.appleLocale) else{
                guard self.token==id,!Task.isCancelled else{return}
                self.stop();failed(.blocked("此设备不支持所选语言的新版设备端识别。",help:.dictation));return
            }
            guard self.token==id,!Task.isCancelled else{return}
            let module=DictationTranscriber(locale:locale,preset:.progressiveLongDictation)
            do {
                if await AssetInventory.status(forModules:[module]) != .installed {
                    if let installer=try await AssetInventory.assetInstallationRequest(supporting:[module]){
                        try await installer.downloadAndInstall()
                    }
                    guard self.token==id,!Task.isCancelled else{return}
                    guard await AssetInventory.status(forModules:[module]) == .installed else{
                        self.stop();failed(.blocked("所选语言的设备端识别资源尚未就绪，请联网后轻点继续，等待系统下载。"));return
                    }
                }
            }catch{
                guard self.token==id,!Task.isCancelled else{return}
                self.stop();failed(.blocked("所选语言的识别资源准备失败，请检查网络或存储空间后轻点继续（"+Self.errorDescription(error)+"）。"));return
            }
            guard self.token==id,!Task.isCancelled else{return}
            let engine=AVAudioEngine()
            // Hardware-dependent acoustic echo reduction, not guaranteed for
            // a separate system playback player. The model also rejects echo text.
            if barge != nil{try? engine.inputNode.setVoiceProcessingEnabled(true)}
            let input=engine.inputNode,source=input.outputFormat(forBus:0)
            guard source.sampleRate>0,source.channelCount>0 else{self.stop();failed(.blocked("未检测到可用麦克风。",help:.microphone));return}
            guard let format=await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith:[module],considering:source) else{
                guard self.token==id,!Task.isCancelled else{return}
                self.stop();failed(.blocked("无法配置所选语言的设备端识别音频格式。"));return
            }
            guard self.token==id,!Task.isCancelled else{return}
            let analyzer=SpeechAnalyzer(modules:[module]),stream=AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy:.bufferingOldest(256))
            guard let pipe=CallAnalyzerAudioPipe(from:source,to:format,continuation:stream.continuation) else{
                self.stop();failed(.blocked("麦克风音频格式无法转换。",help:.microphone));return
            }
            self.engine=engine;self.analyzer=analyzer;self.pipe=pipe
            do{try await analyzer.prepareToAnalyze(in:format)}
            catch{
                guard self.token==id,!Task.isCancelled else{return}
                self.stop();failed(Self.classify(error,interrupted:false));return
            }
            guard self.token==id,!Task.isCancelled else{return}
            self.finishAction={[weak self] in self?.beginFinish(id:id,result:result,failed:failed)}
            self.resultsTask=Task{[weak self] in
                do{
                    for try await item in module.results {
                        guard let self,self.token==id,!Task.isCancelled else{return}
                        let before=self.transcript.currentText
                        self.transcript.receive(text:String(item.text.characters),start:item.range.start.seconds,end:item.range.end.seconds,final:item.isFinal)
                        if self.transcript.currentText != before {self.lastTextChange=ContinuousClock.now}
                        barge?.check(self.transcript.currentText,qualified:pipe.bargeQualified)
                    }
                }catch{
                    guard let self,self.token==id,!Task.isCancelled else{return}
                    let interrupted = !self.transcript.currentText.isEmpty
                    self.stop();failed(Self.classify(error,interrupted:interrupted))
                }
            }
            self.analysisTask=Task{[weak self] in
                do{
                    let last=try await analyzer.analyzeSequence(stream.stream)
                    guard let self,self.token==id,!Task.isCancelled else{return}
                    // Input ended only on explicit finish or cancellation.
                    guard self.finishing else{self.stop();failed(.transient("本机识别输入提前结束。"));return}
                    if let last{try await analyzer.finalizeAndFinish(through:last)}
                    else{try await analyzer.finalizeAndFinishThroughEndOfInput()}
                    if let collector=self.resultsTask{await collector.value}
                    guard self.token==id,!Task.isCancelled else{return}
                    let text=self.transcript.finalText
                    let interrupted = self.pipe?.failed == true
                    barge?.check(text,qualified:pipe.bargeQualified)
                    guard self.token==id else{return}
                    self.lastFinalizedSpeechTail=text.isEmpty ? nil : pipe.quietFor
                    self.stop()
                    if interrupted{failed(.transient("音频输入缓冲中断，请再说一次。",interruptedSpeech:true))}
                    else if text.isEmpty || barge?.accepted == false{failed(.silent())}
                    else{result(text)}
                }catch{
                    guard let self,self.token==id,!Task.isCancelled else{return}
                    let interrupted = !self.transcript.currentText.isEmpty
                    self.stop();failed(Self.classify(error,interrupted:interrupted))
                }
            }
            input.installTap(onBus:0,bufferSize:1024,format:source,block:analyzerMicTap(pipe));self.tapInstalled=true
            do{engine.prepare();try engine.start()}
            catch{self.stop();failed(.transient("麦克风暂时无法启动。"));return}
            self.routeObserver=NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:engine,queue:.main){[weak self] _ in
                Task{@MainActor in
                    guard let self,self.token==id,!self.finishing else{return}
                    let interrupted = !self.transcript.currentText.isEmpty
                    self.stop();failed(.transient("麦克风设备配置已变化。",interruptedSpeech:interrupted))
                }
            }
            ready()
            self.monitor=Task{[weak self] in
                let began=ContinuousClock.now
                while !Task.isCancelled{
                    do{try await Task.sleep(for:.milliseconds(barge == nil ? 100:50))}catch{return}
                    guard let self,self.token==id,!self.finishing else{return}
                    barge?.check(self.transcript.currentText,qualified:pipe.bargeQualified)
                    guard self.token==id else{return}
                    if pipe.failed{self.stop();failed(.transient("麦克风音频缓冲出现中断。",interruptedSpeech:true));return}
                    let stable=self.lastTextChange.map{$0.duration(to:ContinuousClock.now)},hasText = !self.transcript.currentText.isEmpty
                    let health=CallCaptureHealth.evaluate(engineRunning:engine.isRunning,captureAge:began.duration(to:ContinuousClock.now),
                        hardwareAge:pipe.hardwareAge,convertedAge:pipe.convertedAge,needsConversion:true,
                        voicedBurst:pipe.voicedBurst,lastTextAge:stable,hasText:hasText,automaticEndpoint:true,
                        allowRecognitionStall:barge == nil || barge?.accepted==true,rotateUnacceptedBarge:barge?.accepted==false)
                    if let failure=health.failure(interruptedSpeech:hasText || pipe.voicedBurst>=1){
                        self.stop();failed(failure);return
                    }
                    if CallTurnEndpoint.shouldFinish(text:self.transcript.currentText,quiet:pipe.quietFor,
                        stable:stable,finalized:self.transcript.isComplete,speechElapsed:pipe.speechDuration) {
                        self.beginFinish(id:id,result:result,failed:failed);return
                    }
                }
            }
        }
    }
    private func beginFinish(id:UUID,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){
        guard token==id,!finishing else{return}
        finishing=true;monitor?.cancel();stopInput()
        finishWatchdog=Task{[weak self] in
            do{try await Task.sleep(for:.seconds(8))}catch{return}
            guard let self,self.token==id else{return}
            let interrupted = !self.transcript.currentText.isEmpty
            self.stop();failed(.transient("本机语音转写未能及时完成，请再说一次。",interruptedSpeech:interrupted))
        }
    }
    private static func errorDescription(_ error:Error)->String{
        let ns=error as NSError
        return ns.domain+" "+String(ns.code)
    }
    private static func classify(_ error:Error,interrupted:Bool)->CallListenFailure {
        let ns=error as NSError
        return CallListenFailure.systemError(domain:ns.domain,code:ns.code,interruptedSpeech:interrupted)
    }
}
