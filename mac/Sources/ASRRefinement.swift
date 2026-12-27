import Foundation
import Darwin

/// Refinement is opt-out, local-only, and never invoked for the speculative
/// interruption probe. No recording is persisted; an absent model is harmless.
enum ASRRefinementPreference {
    static let key="studio.asr.adaptiveRefinement.v1"
    static var enabled:Bool{UserDefaults.standard.object(forKey:key) == nil || UserDefaults.standard.bool(forKey:key)}
    static var root:URL?{Bundle.main.resourceURL?.appendingPathComponent("local-asr/runtime",isDirectory:true)}
    static var isAvailable:Bool{root.map(available(at:)) ?? false}
    static func available(at root:URL)->Bool{
        let fm=FileManager.default
        return fm.isExecutableFile(atPath:root.appendingPathComponent("virtualchat-refine").path) && ["refine/model.int8.onnx","refine/tokens.txt","silero_vad.int8.onnx"].allSatisfy{fm.isReadableFile(atPath:root.appendingPathComponent($0).path)}
    }
}

/// Stores already owned, exact submitted PCM blocks. Array storage is shared
/// copy-on-write; no extra audio conversion or copies in the audio callback.
/// An oversized utterance is not truncated for refinement: skip it altogether.
final class ASRRefinementCapture:@unchecked Sendable {
    static let maxSamples=320_000
    struct Quality:Sendable {
        let p10:Float,p90:Float,frames:Int
        var weakOrNoisy:Bool{
            guard frames>=12,p90>=0.001 else{return false}
            return p90<0.035 || (p10>0.005 && p90/p10<6)
        }
    }
    struct Snapshot:Sendable {let chunks:[[Float]],count:Int,confirmedSpeech:Bool,quality:Quality}
    private let lock=NSLock();private var chunks=[[Float]]();private var count=0
    private var rmsFrames=[Float]()
    private var enabled=false,overflow=false,confirmed=false
    func reset(enabled:Bool){lock.lock();self.enabled=enabled;overflow=false;confirmed=false;chunks.removeAll(keepingCapacity:false);rmsFrames.removeAll(keepingCapacity:false);count=0;lock.unlock()}
    func markSpeech(){lock.lock();if enabled{confirmed=true};lock.unlock()}
    func record(_ block:[Float]){
        guard !block.isEmpty else{return}
        lock.lock();defer{lock.unlock()}
        guard enabled,!overflow else{return}
        guard block.count<=Self.maxSamples-count,chunks.count<4096 else{overflow=true;chunks.removeAll(keepingCapacity:false);rmsFrames.removeAll(keepingCapacity:false);count=0;return}
        chunks.append(block);count+=block.count
        // Cheap, downsampled signal quality evidence on the already-owned PCM
        // block, not a fabricated decoder confidence. 16 kHz frame indices,
        // at most 625-ish windows and about 40k sample checks over 20 seconds.
        for start in stride(from:0,to:block.count,by:512){
            let end=min(start+512,block.count)
            if end-start<128{continue}
            var sum:Float=0,n:Float=0
            for i in stride(from:start,to:end,by:8){let x=block[i];if x.isFinite {sum+=x*x;n+=1}}
            if n>0,rmsFrames.count<4096{rmsFrames.append(sqrt(sum/n))}
        }
    }
    func take()->Snapshot?{
        lock.lock();defer{lock.unlock()}
        let sorted=rmsFrames.sorted()
        let quality=Quality(p10:sorted.isEmpty ? 0:sorted[(sorted.count-1)/10],p90:sorted.isEmpty ? 0:sorted[(sorted.count-1)*9/10],frames:sorted.count)
        let value = enabled && !overflow && count>=4_800 ? Snapshot(chunks:chunks,count:count,confirmedSpeech:confirmed,quality:quality):nil
        enabled=false;overflow=false;confirmed=false;chunks.removeAll(keepingCapacity:false);rmsFrames.removeAll(keepingCapacity:false);count=0
        return value
    }
}

/// A conservative ambiguity heuristic, not a fabricated acoustic probability.
/// Stable ordinary sentences take the old fast path. Only evidence-backed
/// ambiguous arrivals are candidates for a second pass.
struct ASRRefinementEvidence {
    private(set) var longest=0,revisions=0
    private var previous=""
    mutating func observe(_ text:String){
        let value=ASRRefinementPolicy.lexical(text)
        guard !value.isEmpty,value != previous else{return}
        longest=max(longest,value.count)
        if previous.count>=4,value.count>=3{
            let prefix=zip(previous,value).prefix{$0.0==$0.1}.count
            if prefix*2<min(previous.count,value.count){revisions+=1}
        }
        previous=value
    }
}
enum ASRRefinementPolicy {
    enum Reason:String {case empty,shortened,unstable,disagreement,weakOrNoisy}
    static func lexical(_ value:String)->String{String(value.lowercased().unicodeScalars.filter{CharacterSet.alphanumerics.contains($0)})}
    static func similarity(_ lhs:String,_ rhs:String)->Double{
        let a=Array(lhs.prefix(160)),b=Array(rhs.prefix(160))
        if a.isEmpty || b.isEmpty{return a==b ? 1:0}
        var previous=Array(0...b.count),next=previous
        for (i,x) in a.enumerated(){next[0]=i+1;for (j,y) in b.enumerated(){next[j+1]=min(previous[j+1]+1,next[j]+1,previous[j]+(x==y ? 0:1))};swap(&next,&previous)}
        return 1-Double(previous[b.count])/Double(max(a.count,b.count))
    }
    static func reason(first:String,hint:String,evidence:ASRRefinementEvidence,pcmCount:Int,quality:ASRRefinementCapture.Quality?=nil)->Reason?{
        guard pcmCount>=4_800,pcmCount<=160_000 else{return nil}
        let a=lexical(first),b=lexical(hint)
        if a.isEmpty{return .empty}
        if evidence.longest>=5,a.count+2<=evidence.longest,Double(a.count)<Double(evidence.longest)*0.75{return .shortened}
        if evidence.revisions>=2,a.count>=3{return .unstable}
        if a.count>=3,b.count>=3,similarity(a,b)<0.65{return .disagreement}
        if a.count<=1,b.count>=4,pcmCount>=16_000{return .disagreement}
        if quality?.weakOrNoisy==true,a.count>=3,pcmCount>=16_000{return .weakOrNoisy}
        return nil
    }
    static func digits(_ text:String)->[String]{
        let regex=try! NSRegularExpression(pattern:"[+-]?[0-9]+(?:[.,][0-9]+)*")
        return regex.matches(in:text,range:NSRange(text.startIndex...,in:text)).compactMap{match in Range(match.range,in:text).map{String(text[$0])}}
    }
    static func select(first:String,second:String,hint:String,voiceDetected:Bool,reason:Reason)->String{
        let a=lexical(first),b=lexical(second),h=lexical(hint)
        guard voiceDetected,!b.isEmpty,b.count<=300,second.count<=450,
              !second.contains("<|"),!second.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t"}) else{return first}
        // Do not treat an isolated repeated acoustic hallucination as a word.
        if b.count>=8,Set(b).count==1{return first}
        guard !a.isEmpty else{return second}
        if a==b{return first}
        // Never change an already-recognized explicit number without reliable
        // agreement. The number formatter runs before this comparison.
        let n=digits(first),m=digits(second)
        if !n.isEmpty && n != m{return first}
        let agreement=similarity(a,b)
        if b.count>=a.count, (b.hasPrefix(a) || b.hasSuffix(a)){return second}
        if agreement>=0.66,Double(b.count)>=Double(a.count)*0.75{return second}
        if reason == .weakOrNoisy,agreement>=0.45,Double(b.count)>=Double(a.count)*0.75{return second}
        if !h.isEmpty,similarity(h,b)>=0.78,similarity(h,a)<0.64,Double(b.count)>=Double(a.count)*0.7{return second}
        // Divergent outputs cannot silently fabricate the user's intention.
        return first
    }
}

struct ASRRefinementResult:Sendable{let text:String,voiceDetected:Bool,vadAvailable:Bool,voicedSamples:Int}

/// One strictly bounded on-demand process, never launched for stable first-pass
/// text. All blocking pipe and process calls are on a serial background lane.
/// No second model is retained when idle; cancellation returns immediately and
/// retires only the exact child. A stalled child blocks later refinements but
/// never blocks the main actor, and later requests fall back to the first pass.
final class ASRRefinementService:@unchecked Sendable {
    static let shared=ASRRefinementService()
    private let queue=DispatchQueue(label:"local.virtualchat.asr-refine",qos:.userInitiated)
    private let lock=NSLock();private var busy=false
    private final class Job:@unchecked Sendable{
        private let lock=NSLock();private var ended=false
        private var pending:CheckedContinuation<ASRRefinementResult?,Never>?
        private var result:ASRRefinementResult?
        private var process:Process?
        var isEnded:Bool{lock.lock();defer{lock.unlock()};return ended}
        func install(_ c:CheckedContinuation<ASRRefinementResult?,Never>){lock.lock();if ended{let r=result;lock.unlock();c.resume(returning:r)}else{pending=c;lock.unlock()}}
        func own(_ p:Process)->Bool{lock.lock();defer{lock.unlock()};if ended{return false};process=p;return true}
        func finish(_ r:ASRRefinementResult?){
            lock.lock();guard !ended else{lock.unlock();return};ended=true;result=r;let c=pending;pending=nil;let p=process;lock.unlock()
            c?.resume(returning:r)
            if r==nil,let p,p.isRunning{_ = Darwin.kill(p.processIdentifier,SIGKILL)}
        }
    }
    private func acquire()->Bool{lock.lock();defer{lock.unlock()};guard !busy else{return false};busy=true;return true}
    private func release(){lock.lock();busy=false;lock.unlock()}
    func recognize(_ snapshot:ASRRefinementCapture.Snapshot,language:String,root:URL?=ASRRefinementPreference.root,timeout:TimeInterval=2.5)async->ASRRefinementResult?{
        guard let root,ASRRefinementPreference.available(at:root),["zh","en","auto"].contains(language),
              snapshot.count>=4800,snapshot.count<=ASRRefinementCapture.maxSamples,!Task.isCancelled else{return nil}
        guard acquire() else{return nil}
        let job=Job()
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+min(5,max(0.3,timeout))){[weak job] in job?.finish(nil)}
        return await withTaskCancellationHandler(operation:{
            await withCheckedContinuation{c in
                job.install(c)
                queue.async{[self] in
                    defer{release()}
                    if job.isEnded{return}
                    job.finish(run(snapshot,language:language,root:root,job:job))
                }
            }
        },onCancel:{job.finish(nil)})
    }
    private func run(_ capture:ASRRefinementCapture.Snapshot,language:String,root:URL,job:Job)->ASRRefinementResult?{
        let child=Process(),input=Pipe(),output=Pipe()
        child.executableURL=root.appendingPathComponent("virtualchat-refine")
        child.arguments=[root.appendingPathComponent("refine/model.int8.onnx").path,root.appendingPathComponent("refine/tokens.txt").path,language]
        child.standardInput=input;child.standardOutput=output;child.standardError=FileHandle.nullDevice
        child.environment=["PATH":"/usr/bin:/bin","LANG":"C.UTF-8"]
        let write=input.fileHandleForWriting,read=output.fileHandleForReading
        _=fcntl(write.fileDescriptor,F_SETNOSIGPIPE,1)
        guard job.own(child),!job.isEnded else{return nil}
        do{try child.run()}catch{return nil}
        defer{
            if child.isRunning{_ = Darwin.kill(child.processIdentifier,SIGKILL)}
            try? write.close();try? read.close();child.waitUntilExit()
        }
        if job.isEnded{return nil}
        do{
            func packet(_ op:UInt32,_ pcm:ArraySlice<Float>)throws{
                if job.isEnded{throw CancellationError()}
                var header=(op.littleEndian,UInt32(1).littleEndian,UInt32(pcm.count).littleEndian)
                try withUnsafeBytes(of:&header){try write.write(contentsOf:Data($0))}
                if !pcm.isEmpty{try pcm.withUnsafeBytes{try write.write(contentsOf:Data($0))}}
            }
            try packet(1,[])
            var submitted=0
            for chunk in capture.chunks{for i in stride(from:0,to:chunk.count,by:4096){let block=chunk[i..<min(i+4096,chunk.count)];try packet(2,block);submitted+=block.count}}
            guard submitted==capture.count else{return nil}
            try packet(3,[]);try write.close()
            var buffered=Data()
            while !job.isEnded,let next=try read.read(upToCount:4096),!next.isEmpty{
                guard buffered.count+next.count<=128*1024 else{return nil};buffered.append(next)
                while let newline=buffered.firstIndex(of:10){
                    let line=buffered[..<newline];buffered.removeSubrange(...newline)
                    guard let obj=try? JSONSerialization.jsonObject(with:Data(line)) as? [String:Any],let event=obj["event"] as? String else{return nil}
                    if event=="error"{return nil}
                    if event=="final"{
                        guard obj["id"] as? Int==1,obj["sampleCount"] as? Int==capture.count,let text=obj["text"] as? String,text.count<=450 else{return nil}
                        let vad=obj["vadAvailable"] as? Bool ?? false,voiced=obj["voicedSamples"] as? Int ?? 0,detected=obj["voiceDetected"] as? Bool ?? false
                        guard voiced>=0,voiced<=capture.count else{return nil}
                        return .init(text:text,voiceDetected:vad && detected,vadAvailable:vad,voicedSamples:voiced)
                    }
                }
            }
        }catch{return nil}
        return nil
    }
}
