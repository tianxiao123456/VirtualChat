import Foundation
@MainActor final class StreamingInput:CallListening{
    var normal:((String)->Void)?
    var detected:((String)->Bool)?
    var finishBarge:((String)->Void)?
    var starts=0
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){starts+=1;normal=result;ready()}
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        self.detected=detected;finishBarge=result;ready();return true
    }
    func stop(){normal=nil;detected=nil;finishBarge=nil}
}
@MainActor final class StreamingOutput:CallPlaying{
    var playing=false;var words=[String]();var stops=0
    func stop(){playing=false;stops+=1}
    func play(_ file:URL,volume:Float) async throws{
        words.append(try String(contentsOf:file,encoding:.utf8));playing=true
        defer{playing=false}
        try await Task.sleep(for:.milliseconds(350))
    }
}
@MainActor final class StreamFixture{
    var complete=false;var calls=0;var renders=[String: Int]();var files=[URL]()
    func render(_ text:String)throws->URL{
        renders[text,default:0]+=1
        if text=="第一句。",renders[text]==1{throw CallError("first render failure")}
        let url=FileManager.default.temporaryDirectory.appendingPathComponent("virtualchat-test-"+UUID().uuidString+".wav")
        try Data(text.utf8).write(to:url);files.append(url);return url
    }
}
@main struct StreamingTurns{
    @MainActor static func wait(_ check:@escaping()->Bool)async throws{
        for _ in 0..<350{if check(){return};try await Task.sleep(for:.milliseconds(10))}
        fatalError("wait timeout")
    }
    @MainActor static func main()async throws{
        let first=VoiceCallModel.streamingPieces("今天的天气很好，我们出去吧。",first:true,flush:false)
        precondition(first.pieces==["今天的天气很好，","我们出去吧。"])
        let short=VoiceCallModel.streamingPieces("你好，",first:true,flush:false)
        precondition(short.pieces.isEmpty && short.remainder=="你好，")
        var gate=CallBargeSpeechGate()
        for _ in 0..<15{gate.observe(audible:true,duration:0.02)}
        precondition(!gate.qualified)
        gate.observe(audible:true,duration:0.001);precondition(gate.qualified)
        gate.observe(audible:false,duration:0.09);gate.observe(audible:true,duration:0.02);precondition(!gate.qualified)
        for _ in 0..<20{gate.observe(audible:true,duration:0.01);gate.observe(audible:false,duration:0.08)}
        precondition(!gate.qualified)
        let input=StreamingInput(),output=StreamingOutput(),fixture=StreamFixture()
        let call=VoiceCallModel(listener:input,player:output,synthesize:{text,_,_ in try fixture.render(text)},streamReply:{_,_,messages,_,delta in
            fixture.calls+=1
            if fixture.calls==1{
                precondition(messages.last?.content=="你好。\n我想问问题。")
                try await delta("第一");try await delta("句。")
                try await Task.sleep(for:.seconds(2))
                fixture.complete=true
                try await delta("第二句。")
                return "第一句。第二句。"
            }
            precondition(messages.last?.content=="等一下")
            try await delta("收到。")
            return "收到。"
        },warmup:{try await Task.sleep(for:.milliseconds(150))})
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        call.start(cfg)
        precondition(call.active && call.started==nil && input.starts==0 && call.phase == .connecting)
        try await wait{call.started != nil && call.phase == .listening}
        input.normal?("你好。我想问问题。")
        try await wait{output.playing}
        precondition(!fixture.complete && fixture.calls==1 && fixture.renders["第一句。"]==2 && call.currentSentence=="第一句。")
        precondition(call.latestLatency?.apiFirstDeltaMS != nil && call.latestLatency?.waveformMS != nil && call.latestLatency?.estimatedSpeechEndToPlaybackMS==nil)
        precondition(input.detected?("第一句")==false)
        // Local detector alone does not upload. Only finalized accepted ASR may.
        precondition(input.detected?("等一下")==true)
        precondition(fixture.calls==1 && !output.playing)
        input.finishBarge?("等一下")
        try await wait{call.phase == .listening && fixture.calls==2 && output.words.contains("收到。")}
        precondition(!fixture.complete && !output.words.contains("第二句。"))
        call.hangUp();precondition(!call.active && input.normal==nil && call.currentSentence.isEmpty)
        precondition(fixture.files.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        print("PASS prewarm gate, completed input sentence segmentation, first clause before full API, per-clause retry, echo rejection, barge-in cancels stream/audio, final-only new API, cleanup")
    }
}
