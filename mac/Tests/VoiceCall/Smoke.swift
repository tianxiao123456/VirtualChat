import Foundation
@MainActor final class FakeListener:CallListening {
    var listening=false
    var starts=0
    var sink:((String)->Void)?
    var failure:((CallListenFailure)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void) {
        starts+=1;listening=true;sink=result;failure=failed;ready()
    }
    func stop(){listening=false;sink=nil;failure=nil}
    func say(_ text:String){let callback=sink;callback?(text)}
}
@MainActor final class FakePlayer:CallPlaying {
    var playing=false
    var plays=0
    func stop(){playing=false}
    func play(_ file:URL,volume:Float) async throws {
        precondition(FileManager.default.fileExists(atPath:file.path))
        precondition(volume==0.6)
        plays+=1;playing=true
        defer{playing=false}
        try await Task.sleep(for:.milliseconds(130))
    }
}
@main struct Runner {
    @MainActor static func wait(_ test:@escaping()->Bool) async throws {
        for _ in 0..<400 {if test(){return};try await Task.sleep(for:.milliseconds(10))}
        fatalError("timed out")
    }
    @MainActor static func main() async throws {
        let longAnswer="这一句话用于测试分段播放，接下来继续验证语音通话的低延迟处理。"
        let fragments=VoiceCallModel.lowLatencySegments(longAnswer)
        precondition(fragments.count>1 && fragments[0].count<=16 && fragments.joined()==longAnswer)
        precondition(VoiceCallModel.lowLatencySegments("你好。")==["你好。"])
        let listener=FakeListener(),player=FakePlayer()
        var renders=0
        var paths:[URL]=[]
        let call=VoiceCallModel(listener:listener,player:player,retryDelays:[.milliseconds(25),.milliseconds(40),.milliseconds(60)],stableInterval:.seconds(60),synthesize:{text,voice,profile in
            precondition(text.hasPrefix("模拟回复") && voice=="e4" && profile==nil)
            renders+=1
            let path=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-call-test-"+UUID().uuidString+".wav")
            try Data("synthetic-only".utf8).write(to:path)
            paths.append(path);return path
        })
        let base="http://127.0.0.1:"+CommandLine.arguments[1]
        let a=VoiceCallConfiguration(settings:.init(baseURL:base+"/a",model:"fast-a",reasoningEffort:"low"),key:"fixture-a",persona:"虚构人设",voice:"e4",profile:nil,volume:0.6)
        let b=VoiceCallConfiguration(settings:.init(baseURL:base+"/b",model:"fast-b"),key:"fixture-b",persona:"虚构人设",voice:"e4",profile:nil,volume:0.6)
        precondition(!call.active)
        call.start(a)
        precondition(call.phase == .listening && listener.listening && renders==0)
        let delayedCallback=listener.sink
        let oldFailure=listener.failure
        listener.failure?(.transient("模拟识别服务中断"))
        precondition(call.phase == .recovering && call.active && !listener.listening)
        delayedCallback?("过期中断回调不得发送")
        oldFailure?(.blocked("迟到的错误不得暂停"))
        try await wait{call.phase == .listening}
        precondition(call.active && listener.listening && renders==0)
        // Empty final/silence rotation is also recoverable, without an API request.
        listener.say("")
        precondition(call.phase == .connecting)
        try await wait{call.phase == .listening}
        listener.failure?(.transient("模拟设备切换",interruptedSpeech:true))
        precondition(call.phase == .recovering && call.warning.contains("重复"))
        let beforeMute=listener.starts
        call.toggleMute()
        precondition(call.phase == .muted && !listener.listening)
        try await Task.sleep(for:.milliseconds(100))
        precondition(listener.starts==beforeMute)
        call.toggleMute()
        precondition(call.phase == .listening && listener.listening)
        let stale=listener.sink
        call.toggleMute()
        precondition(call.phase == .muted && !listener.listening)
        stale?("过期不应发送")
        call.toggleMute()
        precondition(call.phase == .listening && listener.listening)
        listener.say("你好")
        try await wait{player.playing}
        precondition(call.phase == .speaking && !listener.listening)
        try await wait{call.phase == .listening}
        precondition(listener.listening && renders==1 && player.plays==1)
        listener.say("第二句")
        try await wait{player.playing}
        call.interrupt()
        precondition(call.phase == .listening && listener.listening && !player.playing)
        let stale2=listener.sink
        call.hangUp()
        stale2?("挂断后的过期录音")
        precondition(!call.active && !listener.listening && !player.playing)
        call.start(b)
        precondition(listener.listening)
        listener.say("新通话")
        try await wait{player.playing}
        try await wait{call.phase == .listening}
        precondition(renders==3 && player.plays==3)
        listener.failure?(.blocked("模拟麦克风权限错误"))
        precondition(call.phase == .paused && !listener.listening)
        call.resume()
        precondition(call.phase == .listening)
        // Fast persistent failures exhaust the bounded retry schedule.
        for _ in 0..<3{
            listener.failure?(.transient("模拟持续中断"))
            precondition(call.phase == .recovering && !listener.listening)
            try await wait{call.phase == .listening}
        }
        listener.failure?(.transient("模拟持续中断"))
        precondition(call.phase == .paused && call.warning.contains("连续多次"))
        call.resume()
        precondition(call.phase == .listening)
        listener.failure?(.transient("模拟设备切换"))
        let beforeHang=listener.starts
        precondition(call.phase == .recovering)
        call.hangUp()
        try await Task.sleep(for:.milliseconds(100))
        precondition(listener.starts==beforeHang && !call.active && call.phase == .idle)
        // Exact Apple domains matter: 201 and missing assets cannot enter a retry loop.
        let error201=CallListenFailure.systemError(domain:"kLSRErrorDomain",code:201)
        precondition(!error201.recoverable && error201.help == .dictation)
        precondition(CallListenFailure.systemError(domain:"kLSRErrorDomain",code:102).help == .dictation)
        precondition(CallListenFailure.systemError(domain:"kAFAssistantErrorDomain",code:1700).help == .speechRecognition)
        precondition(CallListenFailure.systemError(domain:"kAFAssistantErrorDomain",code:1110).noSpeech)
        call.start(a);let startsBefore201=listener.starts
        listener.failure?(error201)
        precondition(call.phase == .paused && call.recognitionHelp == .dictation)
        try await Task.sleep(for:.milliseconds(160))
        precondition(listener.starts==startsBefore201 && call.phase == .paused)
        call.resume()
        precondition(call.phase == .listening && call.recognitionHelp==nil)
        listener.failure?(.silent())
        precondition(call.phase == .connecting)
        try await wait{call.phase == .listening}
        call.hangUp()
        print("PASS exact 201/102/1700 non-retry, permission help, normal silent restart")
        // Conversation policy: short silence in a sentence is not a turn, and
        // late callbacks/empty turns never create extra loopback API requests.
        func ends(_ text:String,_ quiet:Duration?,_ stable:Duration?,_ final:Bool=false)->Bool {
            CallTurnEndpoint.shouldFinish(text:text,quiet:quiet,stable:stable,finalized:final,speechElapsed:.seconds(2))
        }
        precondition(!ends("你好。",.milliseconds(150),.milliseconds(900),true))
        precondition(ends("你好。",.milliseconds(750),.milliseconds(450),true))
        precondition(!ends("我想问一下然后",.milliseconds(1050),.milliseconds(900)))
        precondition(ends("我想问一下然后",.milliseconds(1700),.milliseconds(900)))
        precondition(!ends("我还想问一下",.milliseconds(800),.milliseconds(800)))
        precondition(ends("我还想问一下",.milliseconds(1100),.milliseconds(600)))
        precondition(!ends("我想问一下",.milliseconds(1200),.milliseconds(100)))
        precondition(!ends("",.milliseconds(900),nil))
        precondition(ends("",.milliseconds(2400),nil))
        precondition(ends("你好。",nil,.milliseconds(2500),true))
        print("PASS natural utterance end, ongoing speech/hesitation hold, partial stabilization, silent turn gate")
        var retry=CallRecognitionRetry(delays:[.milliseconds(1),.milliseconds(2)])
        precondition(retry.next(stable:false) == .milliseconds(1))
        precondition(retry.next(stable:false) == .milliseconds(2))
        precondition(retry.next(stable:false)==nil)
        precondition(retry.next(stable:true) == .milliseconds(1))
        precondition(paths.allSatisfy{ !FileManager.default.fileExists(atPath:$0.path) })
        let p=CallProvider(name:"测试",baseURL:base+"/a",model:"fast-a",lowReasoning:true)
        try p.validate();precondition(p.settings.reasoningEffort=="low")
        do{try CallProvider(name:"异常",baseURL:"http://example.com",model:"fast").validate();fatalError("invalid endpoint accepted")}catch{}
        print("PASS: transient recognition auto-recovery, silent rotation, stale callbacks, interrupted fragment handling, mute/hangup cancellation during recovery, bounded retry and stable reset, permission pause/resume, 3 normal reply/synth/play turns")
    }
}
