import Foundation
private final class Reports: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = [UsageReport]()
    func add(_ report: UsageReport) { lock.withLock { storage.append(report) } }
    var values: [UsageReport] { lock.withLock { storage } }
}
@main struct Runner {
    static func main() async throws {
        let port = CommandLine.arguments[1]
        let base = "http://127.0.0.1:" + port
        for bad in ["http://example.com/v1","http://localhost.example.org/v1","https://token@example.com/v1","https://example.com/v1?q=a","ftp://localhost/v1"] {
            do { _ = try ChatAPI.endpoint(bad); fatalError("accepted invalid URL") } catch {}
        }
        let formed = try ChatAPI.endpoint(base + "/v1/chat/completions/")
        precondition(formed.absoluteString == base + "/v1/chat/completions")
        let reports = Reports()
        let observer = NotificationCenter.default.addObserver(forName: UsageReport.notification, object: nil, queue: nil) {
            if let report = $0.object as? UsageReport { reports.add(report) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        for mode in ["ok","parts","auth","rate","bad","empty","redirect"] {
            let s = APISettings(baseURL:base + "/" + mode, model:"local-test")
            do {
                let r = try await ChatAPI.reply(settings:s, apiKey:"fixture-not-a-secret", messages:[
                   ChatMessage(role:"system",content:"must-not-send"), ChatMessage(role:"user",content:"今天好吗？")
                ], persona:"测试自定义人设", feature:mode == "parts" ? .work : .chat)
                precondition(["ok","parts"].contains(mode) && r == "好呀。")
            } catch {
                precondition(!["ok","parts"].contains(mode), "unexpected failure: \(error)")
                precondition(!error.localizedDescription.contains("fixture-not-a-secret") && !error.localizedDescription.contains("must-not-send"))
                if mode == "redirect" { precondition(error.localizedDescription.contains("重定向")) }
            }
        }
        let usage = reports.values
        precondition(usage.map { $0.feature } == [.chat, .work, .chat, .chat])
        precondition(usage.map { $0.total } == [17, 17, nil, nil])
        precondition(usage.allSatisfy { $0.provider == "127.0.0.1:" + port && $0.model == "local-test" })
        print("PASS: API usage attributed once, excludes denied requests, no URL paths")
        print("PASS: routes, auth, persona/history, success/structured reply, 401/429/invalid/empty, no followed redirect")
    }
}
