import Foundation
@MainActor final class Input:CallListening{
    var listener:((String)->Void)?
    var errors:((CallListenFailure)->Void)?
    var isListening=false
    var finished=0
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){listener=result;errors=failed;isListening=true;ready()}
    func stop(){listener=nil;errors=nil;isListening=false}
    func finish(){finished+=1}
}
@MainActor final class Output:CallPlaying{
    var times=0;var fail=true
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{times+=1;if fail{fail=false;throw CallError("synthetic speaker failure")}}
}
@main struct Tests{
    @MainActor static func wait(_ pred:@escaping()->Bool)async throws{for _ in 0..<300{if pred(){return};try await Task.sleep(for:.milliseconds(10))};fatalError("timeout")}
    @MainActor static func main()async throws{
        let input=Input(),output=Output()
        var calls=0,renders=0,notifications=0
        var files:[URL]=[]
        let model=VoiceCallModel(listener:input,player:output,notifyReply:{_ in notifications+=1},reply:{_,_,messages,_ in
            calls+=1;precondition(messages.last?.content=="模拟一句话")
            if calls==1{throw CallError("synthetic API timeout")}
            return "你好，今天过得怎么样？"
        },synthesize:{text,_,_ in
            renders+=1;precondition(text=="你好，今天过得怎么样？")
            if renders==1{throw CallError("synthetic voice failure")}
            let file=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav");try Data("fixture".utf8).write(to:file);files.append(file);return file
        })
        let good=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"虚构",voice:"e4",profile:nil,volume:0.6)
        let silent=VoiceCallConfiguration(settings:good.settings,key:"",persona:"虚构",voice:"e4",profile:nil,volume:0)
        model.start(silent);precondition(model.active && input.isListening)
        model.hangUp();precondition(!model.active)
        let excessive=VoiceCallConfiguration(settings:good.settings,key:"",persona:"fixture",voice:"e4",profile:nil,volume:1.81)
        model.start(excessive);precondition(!model.active)
        model.start(good);precondition(model.active && input.isListening)
        model.finishListening();precondition(input.finished==1)
        input.listener?("模拟一句话")
        try await wait{model.phase == .paused}
        precondition(calls==1 && renders==0 && model.retryTitle=="重试 API 回复" && model.canSkip && model.heardText=="模拟一句话")
        model.resume();try await wait{model.phase == .paused}
        precondition(calls==2 && renders==2 && output.times==1 && model.retryTitle=="重试朗读" && !model.replyText.isEmpty)
        model.resume();try await wait{model.phase == .listening}
        precondition(calls==2 && renders==3 && output.times==2 && !model.canSkip && notifications==1)
        model.hangUp();precondition(model.heardText.isEmpty && model.replyText.isEmpty)
        precondition(files.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        precondition(VoiceCallModel.speakable("**你好** https://example.com").contains("链接"))
        precondition(VoiceCallModel.speakable("😂")=="")
        print("PASS: volume preflight, manual finish, API error explicit retry, synthesis/playback retries without repeat API, context cleanup and spoken text sanitation")
    }
}
