import Foundation

@main struct Smoke {
    static func main() async throws {
        let port=CommandLine.arguments[1]
        let local="http://127.0.0.1:" + port
        func check(_ flag: Bool,_ context: String) {
            if !flag { fatalError("Failed " + context) }
        }
        let normalized = try APIExtras.modelsEndpoint(local+"/ok/chat/completions")
        check(normalized.absoluteString == local+"/ok/models","full endpoint to catalog")
        let httpLocal = try APIExtras.modelsEndpoint("http://localhost:11434/v1")
        check(httpLocal.absoluteString == "http://localhost:11434/v1/models","localhost")
        check(APIExtras.credentialDestinationChanged(from:"https://api.openai.com/v1",to:"https://api.deepseek.com"),"cross host")
        check(APIExtras.credentialDestinationChanged(from:"https://api.openai.com/v1",to:"https://api.openai.com/other"),"cross path")
        check(!APIExtras.credentialDestinationChanged(from:"https://api.openai.com/v1/",to:"https://api.openai.com/v1/chat/completions"),"canonical destination")
        let invalid=[
            "http://example.com/v1","https://user:pass@localhost/v1",
            "https://example.com/v1?key=foo","https://example.com/v1#foo",
            "https://example.com/%2f", "https://example.com:0/v1",
            "file:///tmp/model","https://foo.example.com\\example.org/v1"
        ]
        for endpoint in invalid {
            do { _=try APIExtras.modelsEndpoint(endpoint);fatalError("accepted invalid endpoint") }
            catch { }
        }

        let result=try await APIExtras.models(base:local+"/ok/",apiKey:"fixture-not-a-secret")
        check(result == ["chat-a","chat-z"],"models normalized")
        let empty=try await APIExtras.models(base:local+"/empty",apiKey:"")
        check(empty.isEmpty,"empty catalog")
        for (mode,hint) in [("auth","鉴权"),("rate","限流"),("missing","手动"),("bad","格式"),("redirect","重定向"),("large","过大")] {
            do { _=try await APIExtras.models(base:local+"/"+mode,apiKey:"fixture-not-a-secret");fatalError("accepted failed response "+mode) }
            catch {
                check(error.localizedDescription.contains(hint),"wrong error "+mode)
                check(!error.localizedDescription.contains("fixture-not-a-secret"),"secret was echoed")
            }
        }
        do { _=try await APIExtras.models(base:local+"/unexpected",apiKey:"abc\nxyz");fatalError("accepted invalid key") }
        catch { check(error.localizedDescription.contains("无效字符"),"invalid key diagnostic") }
        try await APIExtras.testChat(base:local+"/test",modelID:"chat-a",apiKey:"fixture-not-a-secret")
        do { try await APIExtras.testChat(base:local+"/redirect",modelID:"chat-a",apiKey:"fixture-not-a-secret");fatalError("accepted chat redirect") }
        catch { check(error.localizedDescription.contains("重定向"),"chat redirect diagnostic") }
        print("PASS: 8 invalid destinations, endpoint logic, dedup/sanitize/empty catalog, HTTP errors/oversize/no redirects, invalid key and fixed-only chat diagnostic")
    }
}
