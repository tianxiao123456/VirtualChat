import Foundation
@MainActor final class ContinuityInput:CallListening{
    var starts=0
    var result:((String)->Void)?
    var fail:((CallListenFailure)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){starts+=1;self.result=result;self.fail=failed;ready()}
    func stop(){result=nil;fail=nil}
}
@MainActor final class SilentFixturePlayer:CallPlaying{
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{}
}
@main struct ContinuitySmoke{
    @MainActor static func wait(_ check:@escaping()->Bool)async throws{
        for _ in 0..<200{if check(){return};try await Task.sleep(for:.milliseconds(5))}
        fatalError("continuity wait timed out")
    }
    @MainActor static func main()async throws{
        let input=ContinuityInput()
        var apiRequests=0
        let model=VoiceCallModel(listener:input,player:SilentFixturePlayer(),retryDelays:[.milliseconds(10),.milliseconds(20)],continuousRecovery:true,recoveryCooldown:.milliseconds(40),reply:{_,_,messages,_ in
            apiRequests+=1;precondition(messages.last?.content=="恢复后完整一句");return "收到。"
        },synthesize:{_,_,_ in
            let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
            try Data("fixture".utf8).write(to:url);return url
        })
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        model.start(cfg)
        let connected=model.started
        for i in 0..<18{
            let stale=input.result
            input.fail?(.transient("模拟识别无响应",interruptedSpeech:i%2==0))
            precondition(model.phase == .recovering && model.active)
            stale?("绝不能发送的旧识别结果")
            try await wait{model.phase == .listening}
            precondition(model.started==connected && apiRequests==0)
        }
        input.result?("恢复后完整一句")
        try await wait{apiRequests==1 && model.phase == .listening}
        precondition(model.started==connected)
        input.fail?(.blocked("权限被拒绝",help:.microphone))
        precondition(model.phase == .paused)
        let pausedStarts=input.starts
        try await Task.sleep(for:.milliseconds(80));precondition(input.starts==pausedStarts)
        model.resume();precondition(model.phase == .listening)
        input.fail?(.transient("模拟故障"))
        let before=input.starts;model.hangUp()
        try await Task.sleep(for:.milliseconds(80));precondition(input.starts==before && !model.active)
        // The compact request preserves every user message and all ten recent
        // messages. Original history is never modified.
        var history=[ChatMessage]()
        for i in 0..<12{
            history.append(.init(role:"user",content:"用户原话"+String(i)))
            history.append(.init(role:"assistant",content:String(repeating:"详细信息。",count:65)+String(i)))
        }
        let compact=CallPromptContext.forRequest(history)
        precondition(compact.count==history.count && compact.suffix(10).map(\.content)==history.suffix(10).map(\.content))
        precondition(zip(history,compact).allSatisfy{pair in pair.0.role != "user" || pair.0.content==pair.1.content})
        precondition(compact.reduce(0,{$0+$1.content.count})<history.reduce(0,{$0+$1.content.count}))
        print("PASS 18 consecutive transient errors recover within same call; stale speech never sent; permission denial pauses; hangup cancels retries; old assistant context compressed without modifying user messages")
    }
}
