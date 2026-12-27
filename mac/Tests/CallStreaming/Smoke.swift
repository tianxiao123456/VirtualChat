import Foundation

private actor Capture {
    private(set) var chunks = [String]()
    private(set) var first: ContinuousClock.Instant?
    func append(_ chunk: String) {
        if first == nil { first = .now }
        chunks.append(chunk)
    }
    var joined: String { chunks.joined() }
}

@main struct Smoke {
    static func main() async throws {
        let port = CommandLine.arguments[1]
        let root = "http://127.0.0.1:" + port
        func call(_ route: String, capture: Capture) async throws -> String {
            try await CallStreamingAPI.reply(
                settings: .init(baseURL: root + "/" + route, model: "call-fixture", reasoningEffort: "low"),
                apiKey: "fixture-not-a-secret", messages: [.init(role: "user", content: "fixture")],
                persona: "Call fixture.",
                onDelta: { await capture.append($0) }
            )
        }

        // Native Claude parsing is exercised separately from the strict official
        // HTTPS hostname check. Tests never contact a real external provider.
        var decoder = CallStreamingAPI.SSEDecoder()
        var native = CallStreamingAPI.TextStream(nativeAnthropic: true)
        let frames = """
        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hidden"}}

        event: content_block_start
        data: {"type":"content_block_start","content_block":{"type":"text","text":"你"}}

        event: content_block_delta
        data: {"type":"content_block_delta","delta":{"type":"text_delta","text":"好"}}

        event: message_stop
        data: {"type":"message_stop"}


        """.replacingOccurrences(of: "\n", with: "\r\n")
        var nativeText = ""
        for byte in frames.utf8 { if let frame = try decoder.append(byte) { nativeText += try native.decode(frame) } }
        precondition(nativeText == "你好" && native.complete)
        var errorParser = CallStreamingAPI.TextStream(nativeAnthropic: true)
        do {
            _ = try errorParser.decode(.init(name: "error", payload: Data(#"{"type":"error"}"#.utf8)))
            fatalError("Claude SSE error did not fail")
        } catch is CallStreamingAPI.Failure {}
        let nativeURL = try ChatAPI.endpoint("https://api.anthropic.com/v1")
        precondition(ChatAPI.isNativeAnthropic(nativeURL))

        final class Reports: @unchecked Sendable {
            let lock = NSLock()
            private var totals: [Int] = []
            func add(_ report: UsageReport) {
                precondition(report.feature == .call)
                lock.withLock { totals.append(report.total ?? -1) }
            }
            var values: [Int] { lock.withLock { totals } }
        }
        let reports = Reports()
        let observer = NotificationCenter.default.addObserver(forName: UsageReport.notification, object: nil, queue: nil) {
            if let report = $0.object as? UsageReport { reports.add(report) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        let incremental = Capture()
        let answer = try await call("incremental", capture: incremental)
        let chunks = await incremental.chunks
        let first = await incremental.first!
        precondition(answer == "你好！下一句。")
        precondition(chunks == ["你", "好！", "下一句。"])
        precondition(first.duration(to: .now) > .milliseconds(900), "first text was buffered instead of streamed")
        print("PASS first text before response end; split UTF-8 and CRLF; hidden reasoning ignored")

        let fallback = Capture()
        let f = try await call("fallback", capture: fallback)
        let fj = await fallback.joined
        precondition(f == "兼容回复。" && fj == f)
        let nonStreaming = Capture()
        let n = try await call("normal-json", capture: nonStreaming)
        let nj = await nonStreaming.joined
        precondition(n == "普通 JSON 回复。" && nj == n)
        precondition(reports.values == [31, 45, -1], "Expected one usage report per accepted request")
        print("PASS duplicate SSE totals, non-stream fallback and unreported usage")
        print("PASS one explicit pretoken nonstream fallback; successful JSON without a second request")

        let noDone = Capture()
        let terminal = try await call("finish-eof", capture: noDone)
        precondition(terminal == "已完成。")
        let sseError = Capture()
        do {
            _ = try await call("sse-error", capture: sseError)
            fatalError("partial SSE error did not fail")
        } catch is CallStreamingAPI.Failure {}
        let spoken = await sseError.joined
        precondition(spoken == "已播。")
        let truncated = Capture()
        do {
            _ = try await call("truncated", capture: truncated)
            fatalError("premature EOF reported success")
        } catch is CallStreamingAPI.Failure {}
        let truncatedText = await truncated.joined
        precondition(truncatedText == "收到。")
        let refused = Capture()
        do {
            _ = try await call("ordinary-error", capture: refused)
            fatalError("ordinary invalid request did not fail")
        } catch is CallStreamingAPI.Failure {}
        let rejected = await refused.joined
        precondition(rejected.isEmpty)
        let redirect = Capture()
        do {
            _ = try await call("redirect", capture: redirect)
            fatalError("redirect was followed")
        } catch is CallStreamingAPI.Failure {}
        print("PASS finish_reason at EOF, midstream failure, incomplete EOF, ordinary rejection, redirect blocking")

        let cancelled = Capture()
        let task = Task { try await call("cancel", capture: cancelled) }
        let start = ContinuousClock.now
        while await cancelled.first == nil {
            precondition(start.duration(to: .now) < .seconds(5), "cancellation fixture did not stream first token")
            try await Task.sleep(for: .milliseconds(10))
        }
        let beforeCancel = ContinuousClock.now
        task.cancel()
        do {
            _ = try await task.value
            fatalError("cancelled stream completed")
        } catch is CancellationError {}
        precondition(beforeCancel.duration(to: .now) < .seconds(2), "network cancellation was delayed")
        let final = await cancelled.joined
        precondition(final == "开头")
        print("PASS cancellation during remote generation, no later delta")
        // Reuse the same immutable client across turns, with no speculative
        // request. Test server tracks accepted TCP peer ports for actual reuse.
        let settings = APISettings(baseURL: root + "/reuse", model: "call-fixture", reasoningEffort: "low")
        let client = try CallStreamingAPI.Client(settings: settings, apiKey: "fixture-not-a-secret")
        func reuse(_ current: CallStreamingAPI.Client) async throws -> CallStreamingAPI.Client.Timing {
            let capture = Capture()
            let answer = try await current.reply(messages: [.init(role: "user", content: "fixture")],
                                                 persona: "Call fixture.") { await capture.append($0) }
            precondition(answer == "连接复用测试。")
            let words = await capture.joined
            precondition(words == answer)
            let metric = current.lastTiming!
            precondition(metric.totalMilliseconds > metric.firstTextMilliseconds + 80)
            precondition(!metric.usedNonstreamFallback)
            return metric
        }
        let cold = try await reuse(client)
        let warm1 = try await reuse(client)
        let warm2 = try await reuse(client)
        precondition(cold.firstTextMilliseconds > 130, "fixture cold-connection delay was not observed")
        print(String(format:"TIMING_MS synthetic cold TTFT %.1f, reused TTFT %.1f/%.1f; full %.1f/%.1f/%.1f",
                     cold.firstTextMilliseconds,warm1.firstTextMilliseconds,warm2.firstTextMilliseconds,
                     cold.totalMilliseconds,warm1.totalMilliseconds,warm2.totalMilliseconds))
        client.close()
        client.close()
        do {
            _ = try await reuse(client)
            fatalError("closed client sent another request")
        } catch is CancellationError {}
        print("PASS reuse client close idempotent and blocks post-close requests")
        let fresh = try CallStreamingAPI.Client(settings: settings, apiKey: "fixture-not-a-secret")
        _ = try await reuse(fresh)
        fresh.close()

        // Closing the client itself (with an uncancelled caller task) must win
        // over waiting for remote generation and suppress all subsequent text.
        let closeCapture = Capture()
        let closing = try CallStreamingAPI.Client(settings: .init(baseURL: root + "/close-active", model: "call-fixture", reasoningEffort:"low"),
                                                   apiKey: "fixture-not-a-secret")
        let closeTask = Task {
            try await closing.reply(messages:[.init(role:"user",content:"fixture")],persona:"Call fixture.") { await closeCapture.append($0) }
        }
        let closeStart = ContinuousClock.now
        while await closeCapture.first == nil {
            precondition(closeStart.duration(to:.now) < .seconds(5))
            try await Task.sleep(for:.milliseconds(10))
        }
        let closeAt = ContinuousClock.now
        closing.close()
        do { _ = try await closeTask.value; fatalError("client close did not stop stream") }
        catch is CancellationError {}
        precondition(closeAt.duration(to:.now) < .seconds(2))
        let closeWords = await closeCapture.joined
        precondition(closeWords == "开头")
        print("PASS close invalidates in-flight request even without caller cancellation")

        // Some gateways signal DONE but keep their body open. The terminal
        // drain must remain bounded, preserving perceived response latency.
        let held = try CallStreamingAPI.Client(settings: .init(baseURL:root + "/terminal-held",model:"call-fixture",reasoningEffort:"low"),
                                                apiKey:"fixture-not-a-secret")
        let heldCapture = Capture()
        let heldStart = ContinuousClock.now
        let heldReply = try await held.reply(messages:[.init(role:"user",content:"fixture")],persona:"Call fixture.") { await heldCapture.append($0) }
        precondition(heldReply == "完成。")
        precondition(heldStart.duration(to:.now) < .seconds(2))
        held.close()
        print("PASS terminal stream drain is bounded; no extra request")

        // Reuse client after cancelled old turn: cancellation must not
        // invalidate the whole URLSession and must not replay old text.
        let barge = try CallStreamingAPI.Client(settings:.init(baseURL:root + "/barge",model:"call-fixture",reasoningEffort:"low"),
                                                 apiKey:"fixture-not-a-secret")
        let oldCapture = Capture()
        let old = Task {try await barge.reply(messages:[.init(role:"user",content:"fixture")],persona:"Call fixture.") {await oldCapture.append($0)}}
        let bargeStart = ContinuousClock.now
        while await oldCapture.first == nil {
            precondition(bargeStart.duration(to:.now) < .seconds(5))
            try await Task.sleep(for:.milliseconds(10))
        }
        old.cancel()
        let newCapture = Capture()
        let new = try await barge.reply(messages:[.init(role:"user",content:"next fixture")],persona:"Call fixture.") {await newCapture.append($0)}
        precondition(new == "新回复。")
        do { _ = try await old.value; fatalError("cancelled old turn returned") } catch is CancellationError {}
        let oldWords = await oldCapture.joined
        precondition(oldWords == "开头")
        barge.close()
        print("PASS next turn succeeds on same client after barging in")
    }
}
