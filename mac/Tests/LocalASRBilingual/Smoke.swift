import Foundation
import AVFoundation
import Darwin

private struct Failure:Error{let message:String}
private final class Frames:@unchecked Sendable{
    private let lock=NSLock()
    private var values:[(Bool,UInt64)]=[]
    func add(_ isSpeech:Bool,_ idx:UInt64){lock.lock();values.append((isSpeech,idx));lock.unlock()}
    var snapshot:[(Bool,UInt64)]{lock.lock();defer{lock.unlock()};return values}
}
@main struct BilingualSessionSmoke {
    @MainActor static func start(_ s:LocalASRSession)async throws{
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            s.start(ready:{ready=true;c.resume()},partial:{_ in},failed:{if !ready{ready=true;c.resume(throwing:Failure(message:$0))}else{fputs("ASR error: \($0)\n",stderr);exit(2)}})
        }
    }
    @MainActor static func decode(_ s:LocalASRSession,_ samples:[Float])async->String{
        for i in stride(from:0,to:samples.count,by:1600){s.feed(Array(samples[i..<min(i+1600,samples.count)]))}
        return await withCheckedContinuation{(c:CheckedContinuation<String,Never>) in s.finish{c.resume(returning:$0)}}
    }
    static func load(_ path:String)throws->[Float]{
        let file=try AVAudioFile(forReading:URL(fileURLWithPath:path))
        guard file.processingFormat.sampleRate==16000,file.processingFormat.channelCount==1,let pcm=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:AVAudioFrameCount(file.length)) else{throw Failure(message:"Bad fixture")}
        try file.read(into:pcm)
        return Array(UnsafeBufferPointer(start:pcm.floatChannelData![0],count:Int(pcm.frameLength)))
    }
    @MainActor static func pid()throws->Int32{
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep");p.arguments=["-P",String(getpid()),"virtualchat-asr"];p.standardOutput=out;p.standardError=FileHandle.nullDevice
        try p.run();p.waitUntilExit()
        guard let id=Int32(String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)) else{throw Failure(message:"Missing unique worker")}
        return id
    }
    static func timestamp()->Double{ProcessInfo.processInfo.systemUptime}
    @MainActor static func main()async throws{
        let defaults=UserDefaults.standard
        defaults.set("local",forKey:"studio.asr.engine.v1")
        defaults.set("zh",forKey:LocalASRSession.languageKey)
        guard LocalASRSession.isMandarinAvailable,LocalASRSession.isBilingualAvailable else{throw Failure(message:"Assets missing")}
        let zh=try load(CommandLine.arguments[1]),en=try load(CommandLine.arguments[2]),numeric=try load(CommandLine.arguments[3]),zhNumeric=try load(CommandLine.arguments[4]),zhCode=try load(CommandLine.arguments[5])
        let first=LocalASRSession();try await start(first)
        let old=try pid()
        defaults.set("bilingual",forKey:LocalASRSession.languageKey)
        let retained=try pid();guard retained==old else{throw Failure(message:"Active worker changed")}
        let zhText=await decode(first,zh)
        guard zhText.contains("语音通话") else{throw Failure(message:"Mandarin result: "+zhText)}
        print("PASS old model retained during active capture:",zhText)
        let session=LocalASRSession(),frames=Frames()
        let switchStart=timestamp()
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            session.startVAD(ready:{ready=true;c.resume()},vad:{frames.add($0,$1)},failed:{if !ready{ready=true;c.resume(throwing:Failure(message:$0))}else{fputs("VAD failure: \($0)\n",stderr);exit(3)}})
        }
        print("TIMING zh→bilingual ready ms", (timestamp()-switchStart)*1000)
        try await Task.sleep(for:.milliseconds(600))
        let new=try pid();guard new != old else{throw Failure(message:"Preference failed to switch")}
        let silence=[Float](repeating:0,count:16384)
        for i in stride(from:0,to:silence.count,by:2048){session.feed(Array(silence[i..<min(i+2048,silence.count)]))}
        let began=ContinuousClock.now
        while frames.snapshot.count<32,began.duration(to:.now) < .seconds(3){try await Task.sleep(for:.milliseconds(10))}
        guard frames.snapshot.count==32,frames.snapshot.enumerated().allSatisfy({!$0.element.0 && $0.element.1==UInt64(($0.offset+1)*512)}) else{throw Failure(message:"Bilingual VAD silence failed")}
        let promotion=timestamp()
        await withCheckedContinuation{(c:CheckedContinuation<Void,Never>) in
            session.promoteToASR(ready:{c.resume()},partial:{_ in})
        }
        print("TIMING bilingual VAD→ASR ready ms",(timestamp()-promotion)*1000)
        let same=try pid();guard same==new else{throw Failure(message:"VAD promotion restarted the worker")}
        let enText=await decode(session,en)
        let enClean=enText.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        guard ["hello please open the voice call","hello please opened the voice call"].contains(enClean) else{throw Failure(message:"English result: "+enText)}
        print("PASS bilingual VAD→ASR, same worker:",enText,"(word errors:",enClean=="hello please open the voice call" ? 0:1,")")
        let numbers=LocalASRSession();let warmStart=timestamp();try await start(numbers)
        print("TIMING warm bilingual ready ms",(timestamp()-warmStart)*1000)
        let warmPID=try pid();guard warmPID==new else{throw Failure(message:"Warm English turn changed worker")}
        let numberText=await decode(numbers,numeric)
        guard numberText.contains("0123") else{throw Failure(message:"English number result: "+numberText)}
        print("PASS bilingual final callback numeric ITN:",numberText)
        defaults.set("zh",forKey:LocalASRSession.languageKey)
        let back=LocalASRSession();let backStart=timestamp();try await start(back)
        print("TIMING bilingual→zh ready ms",(timestamp()-backStart)*1000)
        let again=await decode(back,zh)
        guard again==zhText else{throw Failure(message:"Mandarin mode changed after bilingual: "+again)}
        try await Task.sleep(for:.milliseconds(600))
        let finalPID=try pid();guard finalPID != new else{throw Failure(message:"Mandarin mode failed to restore")}
        let zhNumbers=LocalASRSession();try await start(zhNumbers)
        let zhNumberText=await decode(zhNumbers,zhNumeric)
        guard zhNumberText.contains("2026年") else{throw Failure(message:"Mandarin number result: "+zhNumberText)}
        print("PASS Mandarin final callback numeric ITN:",zhNumberText)
        let code=LocalASRSession();try await start(code)
        let zhCodeText=await decode(code,zhCode)
        guard zhCodeText.contains("0123") else{throw Failure(message:"Mandarin code digits wrong: "+zhCodeText)}
        print("PASS Mandarin code digits, actual label (not corrected):",zhCodeText)
        LocalASRSession.trimIdleResources()
        defaults.removeObject(forKey:LocalASRSession.languageKey)
        defaults.removeObject(forKey:"studio.asr.engine.v1")
        print("PASS switch back to original Mandarin:" ,again)
    }
}
