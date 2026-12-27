import Foundation
import SwiftUI

@main struct UsageTests {
    @MainActor static func main() async throws {
        var stream = CallStreamingAPI.TextStream(nativeAnthropic: true)
        func emit(_ event: String) throws {
            _ = try stream.decode(.init(name: "", payload: Data(event.utf8)))
        }
        try emit(#"{"type":"message_start","message":{"usage":{"input_tokens":5,"cache_read_input_tokens":7,"cache_creation_input_tokens":2,"output_tokens":1}}}"#)
        precondition(stream.usage.total == nil)
        try emit(#"{"type":"message_delta","usage":{"output_tokens":3}}"#)
        try emit(#"{"type":"message_delta","usage":{"output_tokens":8}}"#)
        try emit(#"{"type":"message_stop"}"#)
        precondition(stream.usage.total == 22)
        var usage = ResponseUsage()
        for invalid in ["true", "-4", "0.5", "1e30", "null"] {
            usage.read(Data("{\"usage\":{\"total_tokens\":\(invalid)}}".utf8))
            precondition(usage.total == nil)
        }
        usage.read(["usage":["prompt_tokens":9, "completion_tokens":5]])
        precondition(usage.total == 14)
        usage.read(["usage":["total_tokens":19, "completion_tokens":6]])
        precondition(usage.total == 19)
        usage.read(["interaction":["usage":["total_tokens":29]]])
        precondition(usage.total == 29)

        let a = URL(string: "https://api.openai.com/private-path")!
        let b = URL(string: "https://proxy.example:8443/private-path")!
        let suite = "token-tests.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = NotificationCenter()
        let ledger = TokenLedger(defaults: defaults, center: center)
        let report = UsageReport(.chat, url: a, model: "one", total: 20)
        center.post(name: UsageReport.notification, object: report)
        for _ in 0..<100 where ledger.today.tokens == 0 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(ledger.today.tokens == 20)
        ledger.record(.init(.work, url: b, model: "one", total: 14))
        ledger.record(.init(.chat, url: b, model: "one", total: 9))
        ledger.record(.init(.chat, url: b, model: "two", total: nil))
        ledger.record(.init(.chat, url: a, model: "one", total: 3))
        let restored = TokenLedger(defaults: defaults, center: NotificationCenter())
        precondition(restored.today.tokens == 46 && restored.today.missing == 1 && restored.today.requests == 5)
        precondition(restored.history.today.count == 4)
        precondition(restored.history.today.keys.contains { $0.provider == "proxy.example:8443" })
        let encoded = try JSONEncoder().encode(restored.history)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("private-path"))
        var history = restored.history
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!
        history.refresh(at: tomorrow)
        precondition(history.today.isEmpty && history.cumulative.values.reduce(.init(), +).tokens == 46)
        history.record(.init(.call, url: a, model: "x", total: 83, date: tomorrow), now: tomorrow)
        precondition(history.today.values.reduce(.init(), +).tokens == 83)
        precondition(history.cumulative.values.reduce(.init(), +).tokens == 129)
        precondition(SettingsPage.results(for: "Token 用量", locale: .current).contains(.usage))
        _ = NSApplication.shared
        let preview = NSHostingView(rootView: SidebarUsageButton(ledger: restored, canOpenSettings: true, openDetails: {}))
        precondition(preview.fittingSize.width > 30 && preview.fittingSize.width < 112)
        let detail = NSHostingView(rootView: Form { TokenUsageSettings(ledger: restored) }.formStyle(.grouped).frame(width: 600, height: 480))
        precondition(detail.fittingSize.height == 480)
        print("PASS usage parsing, streaming, day rollover, persistence, grouping, sidebar and settings")
    }
}
