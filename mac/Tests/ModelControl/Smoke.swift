import Foundation

@main struct Smoke {
    static func main() async throws {
        let base="http://127.0.0.1:"+CommandLine.arguments[1]
        let messages=[ChatMessage(role:"user",content:"只是一条虚构测试")]
        func request(_ effort:String?, _ mode:String="ok") async throws -> String {
            try await ChatAPI.reply(settings:APISettings(baseURL:base+"/"+mode,model:"test-model",reasoningEffort:effort),
                apiKey:"fixture-not-a-secret",messages:messages,persona:"虚构测试人设")
        }
        func reject(_ effort:String?,_ mode:String,_ contains:String) async {
            do {_=try await request(effort,mode);fatalError("request unexpectedly succeeded")}
            catch {precondition(error.localizedDescription.contains(contains),error.localizedDescription)}
        }
        precondition(ModelSelection.resolvedModel(override:"",defaultModel:" default ")=="default")
        precondition(ModelSelection.resolvedModel(override:" override ",defaultModel:"default")=="override")
        precondition(ModelSelection.validModel("custom/provider:tag"))
        precondition(!ModelSelection.validModel("\n\t"))
        precondition(!ModelSelection.validModel("a\nb"))
        precondition(!ModelSelection.validModel(String(repeating:"z",count:257)))
        let old=try JSONDecoder().decode(APISettings.self,from:Data(#"{"baseURL":"http://localhost:1","model":"old"}"#.utf8))
        precondition(old.reasoningEffort == nil && old.model=="old")
        for effort:String? in [nil,"auto","low","medium","high"] {
            let reply=try await request(effort)
            precondition(reply=="OK")
        }
        await reject("high","bad400","可能不支持")
        await reject("low","bad422","未自动重试")
        await reject("unknown","no-request","推理强度无效")
        await reject("","no-request","推理强度无效")
        do {
            _=try await ChatAPI.reply(settings:APISettings(baseURL:base+"/no-request",model:"one\ntwo",reasoningEffort:nil),apiKey:"",messages:messages,persona:"test")
            fatalError("invalid model accepted")
        } catch {
            precondition(error.localizedDescription.contains("模型 ID"))
        }
        print("PASS model fallback / validation / legacy decoding / reasoning efforts / provider rejects / unknown values")
    }
}
