import Foundation

@MainActor private final class LongInput:CallListening{
    var sink:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){sink=result;ready()}
    func stop(){sink=nil}
}
@MainActor private final class LongOutput:CallPlaying{
    var played=[String]()
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{
        played.append(try String(contentsOf:file,encoding:.utf8))
        try await Task.sleep(for:.milliseconds(25))
    }
}
@main struct LongTurn{
    @MainActor static func main()async throws{
        let input=LongInput(),output=LongOutput()
        let answer=String(repeating:"这样做可以保持自然的语言节奏并且完整读出需要表达的内容。",count:23)
        precondition(answer.count>360)
        var paths=[URL](),produced=[String](),requests=0,peak=0
        let call=VoiceCallModel(listener:input,player:output,synthesize:{text,_,_ in
            produced.append(text)
            let file=FileManager.default.temporaryDirectory.appendingPathComponent("natural-long-fixture-"+UUID().uuidString+".wav")
            try Data(text.utf8).write(to:file)
            paths.append(file)
            peak=max(peak,paths.filter{FileManager.default.fileExists(atPath:$0.path)}.count)
            return file
        },streamReply:{_,_,_,_,delta in
            requests+=1
            let a=Array(answer)
            for i in stride(from:0,to:a.count,by:7){
                try await delta(String(a[i..<min(i+7,a.count)]))
            }
            return answer
        })
        call.start(.init(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6))
        input.sink?("请给我完整答案")
        let start=ContinuousClock.now
        while call.phase != .listening && call.phase != .paused{
            precondition(start.duration(to:.now) < .seconds(10))
            try await Task.sleep(for:.milliseconds(10))
        }
        precondition(call.phase == .listening && requests==1 && call.replyText==answer)
        precondition(produced.joined()==answer && output.played.joined()==answer)
        precondition(peak<=2 && paths.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
        call.hangUp()
        print("PASS",answer.count,"characters all synthesized and played exactly once, one request, peak prepared WAVs",peak)
    }
}
