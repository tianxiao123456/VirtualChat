import Foundation
import AVFoundation
import Darwin
private struct Failure:Error{let message:String}
@main struct SwitchRegression {
    static func clock()->Double{ProcessInfo.processInfo.systemUptime}
    @MainActor static func start(_ session:LocalASRSession)async throws{
        try await withCheckedThrowingContinuation{(c:CheckedContinuation<Void,Error>) in
            var ready=false
            session.start(ready:{ready=true;c.resume()},partial:{_ in},failed:{if !ready{ready=true;c.resume(throwing:Failure(message:$0))}else{fputs("live ASR failed: \($0)\n",stderr);exit(2)}})
        }
    }
    static func load(_ path:String)throws->[Float]{
        let f=try AVAudioFile(forReading:URL(fileURLWithPath:path))
        guard let b=AVAudioPCMBuffer(pcmFormat:f.processingFormat,frameCapacity:AVAudioFrameCount(f.length)),f.processingFormat.sampleRate==16000,f.processingFormat.channelCount==1 else{throw Failure(message:"bad fixture")}
        try f.read(into:b);return Array(UnsafeBufferPointer(start:b.floatChannelData![0],count:Int(b.frameLength)))
    }
    static func workers()throws->[Int32]{
        let p=Process(),out=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/pgrep");p.arguments=["-P",String(getpid()),"virtualchat-asr"];p.standardOutput=out;p.standardError=FileHandle.nullDevice;try p.run();p.waitUntilExit()
        return String(decoding:out.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).split(whereSeparator:{$0.isWhitespace}).compactMap{Int32($0)}.sorted()
    }
    @MainActor static func waitCount(_ count:Int)async throws->[Int32]{
        let deadline=clock()+4
        while clock()<deadline{
            let pids=try workers()
            guard pids.count<=2 else{throw Failure(message:"duplicate resident models")}
            if pids.count==count{return pids}
            try await Task.sleep(for:.milliseconds(20))
        }
        throw Failure(message:"worker count was \(try workers()) expected \(count)")
    }
    @MainActor static func decode(_ s:LocalASRSession,_ samples:[Float],replay:Bool=false)async throws->String{
        if replay{
            guard await s.replayPCM(samples) else{throw Failure(message:"replay failed")}
        }else{
            for i in stride(from:0,to:samples.count,by:1600){s.feed(Array(samples[i..<min(i+1600,samples.count)]))}
        }
        return await withCheckedContinuation{(c:CheckedContinuation<String,Never>) in s.finish{c.resume(returning:$0)}}
    }
    @MainActor static func handoff(_ samples:[Float])async throws->(String,String,Double){
        let front=LocalASRSession(role:.probe)
        try await start(front)
        for i in stride(from:0,to:samples.count,by:1600){front.feed(Array(samples[i..<min(i+1600,samples.count)]))}
        return try await withCheckedThrowingContinuation{(c:CheckedContinuation<(String,String,Double),Error>) in
            front.finish{text in
                let full=LocalASRSession(),began=clock()
                // EXACT 2.6.8 listener ordering: rearm the probe VAD before
                // acquiring and replaying the full decoder in one callback.
                front.startVAD(ready:{},vad:{_,_ in},failed:{_ in})
                var accepted=false
                full.start(ready:{
                    accepted=true
                    let readyMS=(clock()-began)*1000
                    Task{@MainActor in
                        do{
                            let final=try await decode(full,samples,replay:true)
                            front.stop();c.resume(returning:(text,final,readyMS))
                        }catch{front.stop();full.stop();c.resume(throwing:error)}
                    }
                },partial:{_ in},failed:{reason in
                    if !accepted{front.stop();c.resume(throwing:Failure(message:reason))}
                    else{fputs("full ASR failed: \(reason)\n",stderr);exit(3)}
                })
            }
        }
    }
    @MainActor static func main()async throws{
        let defaults=UserDefaults.standard
        defaults.set("apple",forKey:"studio.asr.engine.v1")
        defaults.set("zh",forKey:LocalASRSession.languageKey)
        LocalASRSession.setCallActive(true) // initial Apple call in 2.6.8
        defaults.set("local",forKey:"studio.asr.engine.v1")
        let zh=try load(CommandLine.arguments[1]),english=try load(CommandLine.arguments[2]),number=try load(CommandLine.arguments[3])
        let original=try await handoff(zh)
        guard original.0.contains("语音通话"),original.1==original.0 else{throw Failure(message:"original race contaminated final")}
        print("PASS original unconfigured Apple→local stale-retirement race, full ready ms",original.2,"text",original.1)
        LocalASRSession.setCallActive(false);LocalASRSession.trimIdleResources()
        _=try await waitCount(0)

        // Production fixed path: call begins with Apple, selects local, and
        // each actual route capture establishes both worker lifetimes.
        defaults.set("apple",forKey:"studio.asr.engine.v1")
        LocalASRSession.configureCallRoute(local:false,duplex:false)
        defaults.set("local",forKey:"studio.asr.engine.v1")
        LocalASRSession.configureCallRoute(local:true,duplex:true)
        let chinese=try await handoff(zh)
        guard chinese.0.contains("语音通话"),chinese.1==chinese.0 else{throw Failure(message:"Chinese pair failed")}
        let oldPIDs=try await waitCount(2)
        let repeated=try await handoff(zh)
        let samePIDs=try workers()
        guard repeated.1==chinese.1,samePIDs==oldPIDs else{throw Failure(message:"probe not resident across handoffs")}
        print("PASS real route Apple→local both workers retained, warm ready ms",repeated.2,"text",repeated.1)

        // Change the language on the next actual capture within the same call.
        defaults.set("bilingual",forKey:LocalASRSession.languageKey)
        LocalASRSession.configureCallRoute(local:true,duplex:true)
        let en=try await handoff(english)
        let enText=en.1.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        guard ["hello please open the voice call","hello please opened the voice call"].contains(enText) else{throw Failure(message:"New language not applied: "+en.1)}
        let newPIDs=try await waitCount(2)
        guard Set(newPIDs).isDisjoint(with:Set(oldPIDs)) else{throw Failure(message:"old language pair remained")}
        let digits=try await handoff(number)
        guard digits.1.contains("0123") else{throw Failure(message:"English numeric decode failed "+digits.1)}
        print("PASS local zh→bilingual in same call, both PIDs changed, full",en.1,"number",digits.1)

        defaults.set("apple",forKey:"studio.asr.engine.v1")
        LocalASRSession.configureCallRoute(local:false,duplex:false)
        _=try await waitCount(1) // Apple route does not leave probe alive.
        defaults.set("local",forKey:"studio.asr.engine.v1")
        defaults.set("zh",forKey:LocalASRSession.languageKey)
        LocalASRSession.configureCallRoute(local:true,duplex:true)
        let back=try await handoff(zh)
        guard back.1==chinese.1 else{throw Failure(message:"Apple→local recovery failed")}
        print("PASS bilingual→Apple→local Mandarin restored",back.1)

        // Switch duplex off and immediately acquire normal full capture.
        // No artificial pause; the short old-probe exit is a bounded wait.
        LocalASRSession.configureCallRoute(local:true,duplex:false)
        let single=LocalASRSession();let begin=clock();try await start(single)
        let readyMS=(clock()-begin)*1000
        let manual=try await decode(single,zh)
        guard manual==chinese.1 else{throw Failure(message:"single-mode dictation changed")}
        _=try await waitCount(1)
        print("PASS duplex→single/manual actual PCM, ready ms",readyMS,"text",manual)

        LocalASRSession.setCallActive(false);LocalASRSession.trimIdleResources()
        _=try await waitCount(0)
        defaults.removeObject(forKey:"studio.asr.engine.v1")
        defaults.removeObject(forKey:LocalASRSession.languageKey)
        print("PASS all actual route-switch regressions")
    }
}
