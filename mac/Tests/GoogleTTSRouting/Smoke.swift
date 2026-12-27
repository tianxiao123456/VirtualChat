import Foundation

@MainActor private final class Input:CallListening {
    var say:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){say=result;ready()}
    func stop(){say=nil}
}
@MainActor private final class Output:CallPlaying {
    var words:[String]=[]
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{precondition(volume==1.8);words.append(try String(contentsOf:file,encoding:.utf8))}
}
@main struct RoutingChecks {
    @MainActor static func wait(_ p:()->Bool)async throws{
        for _ in 0..<500 {if p(){return};try await Task.sleep(for:.milliseconds(8))}
        fatalError("timed out")
    }
    @MainActor static func main()async throws{
        var prefs=GoogleTTSPreferences()
        precondition(GoogleTTSMode.allCases.allSatisfy{StudioTTSRoute($0,prefs).local})
        prefs.setProvider(.gemini,for:.speech);prefs.setProvider(.cloud,for:.call)
        precondition(StudioTTSRoute(.chat,prefs).local && StudioTTSRoute(.speech,prefs).provider == .gemini && StudioTTSRoute(.call,prefs).provider == .cloud)
        func temp(_ text:String)throws->URL{
            let u=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav");try Data(text.utf8).write(to:u);return u
        }
        for mode in ["success-no-local-model","transient","fallback","permanent","cancel","short-circuit"]{
            let i=Input(),o=Output();var cloudN=0,localN=0,chatN=0;var files:[URL]=[]
            let cloud=CallCloudTTS(configured:{r in precondition(r.provider == .cloud);return mode != "short-circuit"},synthesize:{text,r in
                precondition(r.provider == .cloud && text=="合成测试。")
                cloudN += 1
                if mode=="transient" && cloudN==1 || mode=="fallback"{throw GoogleTTSError.http(503)}
                if mode=="permanent"{throw GoogleTTSError.http(403)}
                if mode=="cancel"{try? await Task.sleep(for:.seconds(2))}
                let u=try temp("云："+text);files.append(u);return u
            })
            let local:((String,String,CustomVoiceProfile?)async throws->URL)?
            if mode=="success-no-local-model" {local=nil} else {local={text,_,_ in localN+=1;let u=try temp("本地："+text);files.append(u);return u}}
            let call=VoiceCallModel(listener:i,player:o,synthesize:local,streamReply:{_,_,m,_,delta in
                chatN+=1;precondition(m.last?.content=="隐私输入");try await delta("合成测试。");return "合成测试。"
            },cloudTTS:cloud)
            let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://localhost:1/v1",model:"fixture"),key:"",persona:"不会发给 TTS 的人设",voice:"没有安装的模型",profile:nil,volume:1.8,ttsPreferences:prefs)
            call.start(cfg)
            if mode=="short-circuit"{precondition(!call.active && cloudN==0 && localN==0 && chatN==0 && !call.warning.isEmpty);continue}
            try await wait{call.phase == .listening};i.say?("隐私输入")
            if mode=="cancel"{try await wait{cloudN==1};call.hangUp();try await wait{!files.isEmpty};try await Task.sleep(for:.milliseconds(80));precondition(cloudN==1 && localN==0 && o.words.isEmpty)}
            else {try await wait{!o.words.isEmpty && call.phase == .listening}
                let fallback=(mode=="fallback" || mode=="permanent")
                precondition(o.words == [(fallback ? "本地：" : "云：")+"合成测试。"])
                precondition(localN==(fallback ? 1:0) && cloudN==(["transient","fallback"].contains(mode) ? 2:1));call.hangUp()
            }
            precondition(chatN==1 && files.allSatisfy{!FileManager.default.fileExists(atPath:$0.path)})
            print("PASS",mode)
        }
        print("PASS independent/default routes, sentence-only upload, original 180% volume, cleanup, no network or credentials")
    }
}
