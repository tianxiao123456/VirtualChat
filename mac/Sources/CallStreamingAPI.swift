import Foundation

/// Voice-only text streaming. No audio, attachments, local memory, or workspace
/// context can enter this endpoint. Ordinary chat retains ChatAPI.reply.
enum CallStreamingAPI {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }
    private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    private static let responseLimit = 8 * 1024 * 1024
    private static let textLimit = 256 * 1024
    private static let eventLimit = 512 * 1024

    /// SSE wire framing is independent of transport chunk boundaries (including
    /// split UTF-8 characters). Flush only complete, blank-line-delimited events.
    struct Event {
        let name: String
        let payload: Data
    }
    struct SSEDecoder {
        private var line = Data()
        private var payload = Data()
        private var name = ""
        private var haveData = false
        private var sawCR = false
        private var firstLine = true

        mutating func append(_ byte: UInt8) throws -> Event? {
            if sawCR {
                sawCR = false
                if byte == 10 { return nil }
            }
            if byte == 13 || byte == 10 {
                sawCR = byte == 13
                return try finishLine()
            }
            line.append(byte)
            guard line.count <= CallStreamingAPI.eventLimit else { throw Failure("API 流式事件超过上限。") }
            return nil
        }
        private mutating func finishLine() throws -> Event? {
            var current = line
            line.removeAll(keepingCapacity: true)
            if firstLine {
                firstLine = false
                if current.starts(with: [0xEF, 0xBB, 0xBF]) { current.removeFirst(3) }
            }
            if current.isEmpty {
                defer { payload.removeAll(keepingCapacity: true); name = ""; haveData = false }
                return haveData ? Event(name: name, payload: payload) : nil
            }
            if current.first == 58 { return nil } // heartbeat/comment
            let colon = current.firstIndex(of: 58) ?? current.endIndex
            let field = String(decoding: current[..<colon], as: UTF8.self)
            var value = colon < current.endIndex ? current[current.index(after: colon)...] : current[current.endIndex...]
            if value.first == 32 { value.removeFirst() } // SSE removes at most one space
            switch field {
            case "event":
                name = String(decoding: value, as: UTF8.self)
            case "data":
                if haveData { payload.append(10) }
                payload.append(contentsOf: value)
                haveData = true
                guard payload.count <= CallStreamingAPI.eventLimit else { throw Failure("API 流式事件超过上限。") }
            default: break
            }
            return nil
        }
    }

    struct TextStream {
        let nativeAnthropic: Bool
        private(set) var complete = false
        private(set) var finishedChoice = false
        var usage = ResponseUsage()

        mutating func decode(_ event: Event) throws -> String {
            if complete { return "" }
            if event.name == "error" { throw Failure("API 在生成过程中返回错误，未自动重发。") }
            let raw = String(decoding: event.payload, as: UTF8.self)
            if !nativeAnthropic, raw.trimmingCharacters(in: .whitespacesAndNewlines) == "[DONE]" {
                complete = true
                return ""
            }
            guard let object = try? JSONSerialization.jsonObject(with: event.payload) as? [String: Any] else {
                throw Failure("API 流式事件格式无效，未自动重发。")
            }
            if object["error"] != nil && !(object["error"] is NSNull) {
                throw Failure("API 在生成过程中返回错误，未自动重发。")
            }
            usage.read(object, event: event.name)
            if nativeAnthropic {
                let type = object["type"] as? String ?? event.name
                switch type {
                case "error": throw Failure("Claude 在生成过程中返回错误，未自动重发。")
                case "message_stop": complete = true; return ""
                case "content_block_start":
                    guard let block = object["content_block"] as? [String: Any], block["type"] as? String == "text" else { return "" }
                    return block["text"] as? String ?? ""
                case "content_block_delta":
                    guard let delta = object["delta"] as? [String: Any], delta["type"] as? String == "text_delta" else { return "" }
                    return delta["text"] as? String ?? ""
                default: return "" // thinking, tools, usage, ping, future event types
                }
            } else {
                guard let choices = object["choices"] as? [[String: Any]],
                      let choice = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }) else { return "" }
                if let reason = choice["finish_reason"] as? String, !reason.isEmpty { finishedChoice = true }
                guard let delta = choice["delta"] as? [String: Any] else { return "" }
                // Never read reasoning_content, reasoning, tool_calls or tool results.
                return CallStreamingAPI.visibleText(delta["content"])
            }
        }
    }

    private static func visibleText(_ value: Any?) -> String {
        if let text = value as? String { return text }
        if let parts = value as? [[String: Any]] {
            return parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        }
        return ""
    }
    private static func jsonText(_ data: Data, native: Bool) throws -> String {
        if native { return try ChatAPI.anthropicText(data) }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              obj["error"] == nil || obj["error"] is NSNull,
              let choices = obj["choices"] as? [[String: Any]],
              let first = choices.first(where: { ($0["index"] as? Int ?? 0) == 0 }),
              let message = first["message"] as? [String: Any] else {
            throw Failure("API 响应不是兼容的 Chat Completions 格式。")
        }
        return visibleText(message["content"])
    }
    private static func statusError(_ code: Int, effort: String?) -> Failure {
        switch code {
        case 300..<400: return Failure("API 返回了重定向。为保护对话和密钥，未跟随；请填写最终 API 地址。")
        case 400 where effort != nil, 422 where effort != nil:
            return Failure("API 拒绝了请求（HTTP \(code)）。请检查所选模型与推理强度，未自动降级。")
        case 401, 403: return Failure("鉴权失败：请检查该服务的 Key 及模型权限。")
        case 404: return Failure("接口或模型不存在。请核对 Base URL 和模型 ID。")
        case 429: return Failure("服务限流或额度不足，请稍后重试或检查余额。")
        default: return Failure("API 请求失败（HTTP \(code)）。")
        }
    }
    /// Conservative fallback only for an explicit pre-generation stream-option
    /// rejection. General 4xx, 5xx, malformed data, EOF or disconnect never retry.
    static func explicitlyUnsupportedStream(_ data: Data, status: Int) -> Bool {
        guard [400, 415, 422, 501].contains(status),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        let error = obj["error"] as? [String: Any] ?? obj
        let param = (error["param"] as? String ?? "").lowercased()
        let code = (error["code"] as? String ?? error["type"] as? String ?? "").lowercased()
        let message = (error["message"] as? String ?? "").lowercased()
        let unsupportedCodes = ["unsupported_parameter", "unsupported_value", "not_supported", "stream_not_supported", "streaming_not_supported"]
        if param == "stream" && unsupportedCodes.contains(code) { return true }
        if ["stream_not_supported", "streaming_not_supported"].contains(code) { return true }
        return ["streaming is not supported", "streaming not supported", "does not support streaming",
                "stream is not supported", "unsupported parameter: stream", "unsupported parameter 'stream'",
                "unsupported parameter: 'stream'", "streaming is unsupported", "streaming unsupported",
                "streaming not implemented"].contains(where: message.contains)
    }

    /// One immutable, connection-reusing session per user-initiated call.
    /// There is no cross-call pool and credentials cannot be replaced in place.
    /// Constructing the client does not make a request; closed clients fail
    /// immediately. The only destination remains the canonical chosen endpoint.
    final class Client: @unchecked Sendable {
        struct Timing: Sendable, Equatable {
            let firstTextMilliseconds: Double
            let totalMilliseconds: Double
            let usedNonstreamFallback: Bool
        }
        fileprivate let url: URL
        fileprivate let native: Bool
        fileprivate let model: String
        fileprivate let key: String
        fileprivate let effort: String?
        fileprivate let session: URLSession
        private let lock = NSLock()
        private var closed = false
        private var turn = 0
        private var timing: Timing?

        init(settings: APISettings, apiKey: String,
             requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 90) throws {
            url = try ChatAPI.endpoint(settings.baseURL)
            native = ChatAPI.isNativeAnthropic(url)
            model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ModelSelection.validModel(model) else { throw Failure("请填写有效模型 ID。") }
            key = try APICredentialFiles.validatedKey(apiKey)
            effort = try ModelSelection.checkedEffort(settings.reasoningEffort)
            let cfg = URLSessionConfiguration.ephemeral
            cfg.timeoutIntervalForRequest = requestTimeout.isFinite ? min(max(5, requestTimeout), 120) : 30
            cfg.timeoutIntervalForResource = resourceTimeout.isFinite ? min(max(5, resourceTimeout), 180) : 90
            cfg.urlCache = nil
            cfg.urlCredentialStorage = nil
            cfg.httpShouldSetCookies = false
            cfg.httpCookieStorage = nil
            // Keep DNS/TLS and persistent transport connections scoped to the call.
            // No URLSession.shared, preflight network request, or service-tier changes.
            session = URLSession(configuration: cfg, delegate: RedirectBlocker(), delegateQueue: nil)
        }

        var lastTiming: Timing? {
            lock.lock(); defer { lock.unlock() }
            return timing
        }
        fileprivate func checkOpen() throws {
            lock.lock(); defer { lock.unlock() }
            if closed { throw CancellationError() }
        }
        fileprivate func beginTurn() throws -> Int {
            lock.lock(); defer { lock.unlock() }
            guard !closed else { throw CancellationError() }
            turn += 1
            timing = nil
            return turn
        }
        fileprivate func record(_ value: Timing, for sequence: Int) {
            lock.lock(); defer { lock.unlock() }
            if !closed, turn == sequence { timing = value }
        }
        func close() {
            lock.lock()
            let shouldInvalidate = !closed
            closed = true
            lock.unlock()
            if shouldInvalidate { session.invalidateAndCancel() }
        }
        deinit { close() }
        func reply(messages: [ChatMessage], persona: String,
                   onDelta: @escaping @Sendable (String) async throws -> Void) async throws -> String {
            try await CallStreamingAPI.perform(client: self, messages: messages, persona: persona, onDelta: onDelta)
        }
    }

    /// Single-turn wrapper retained for existing callers/tests. A live call uses
    /// Client directly to reuse the connection between user turns.
    static func reply(settings: APISettings, apiKey: String, messages: [ChatMessage], persona: String,
                      requestTimeout: TimeInterval = 30, resourceTimeout: TimeInterval = 90,
                      onDelta: @escaping @Sendable (String) async throws -> Void) async throws -> String {
        let client = try Client(settings: settings, apiKey: apiKey, requestTimeout: requestTimeout, resourceTimeout: resourceTimeout)
        defer { client.close() }
        return try await client.reply(messages: messages, persona: persona, onDelta: onDelta)
    }

    // Call-specific translation of the lowest supported effort. Unknown
    // compatible servers receive no vendor fields in automatic mode.
    static func flashOptions(url:URL,model:String)->[String:Any]? {
        guard url.scheme=="https",url.port==nil || url.port==443 else{return nil}
        let id=model.lowercased(),host=url.host?.lowercased() ?? ""
        guard id.contains("flash") else{return nil}
        switch host {
        case "open.bigmodel.cn","api.z.ai":
            if id.hasPrefix("glm-5.3-flash") || id.hasPrefix("glm-5.4-flash"){return ["reasoning_effort":"low"]}
            if id.hasPrefix("glm-4.5-flash") || id.hasPrefix("glm-4.7-flash"){return ["thinking":["type":"disabled"]]}
        case "generativelanguage.googleapis.com":
            if id.hasPrefix("gemini-2.5-flash"){return ["reasoning_effort":"none"]}
            if id.hasPrefix("gemini-3-flash") || id.hasPrefix("gemini-3.1-flash-lite"){return ["reasoning_effort":"minimal"]}
        case "api.deepseek.com":
            if id.hasPrefix("deepseek-v4-flash"){return ["thinking":["type":"disabled"]]}
        case "dashscope.aliyuncs.com","dashscope-intl.aliyuncs.com","dashscope-us.aliyuncs.com","cn-hongkong.dashscope.aliyuncs.com":
            if id.hasPrefix("qwen") && id.contains("-flash"){return ["enable_thinking":false]}
        default:break
        }
        return nil
    }
    static func reasoningOptions(url:URL,model:String,effort:String?)->[String:Any] {
        guard let effort else{return [:]}
        if effort=="low",let fields=flashOptions(url:url,model:model){return fields}
        return ["reasoning_effort":effort]
    }

    private static func perform(client: Client, messages: [ChatMessage], persona: String,
                                onDelta: @escaping @Sendable (String) async throws -> Void) async throws -> String {
        try Task.checkCancellation()
        let sequence = try client.beginTurn()
        let url = client.url, native = client.native, model = client.model
        let key = client.key, effort = client.effort, session = client.session
        let outgoing = messages.filter { ["user", "assistant"].contains($0.role) && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard outgoing.last?.role == "user", messages.allSatisfy({ $0.attachments.isEmpty && $0.replyTo == nil }) else {
            throw Failure("通话仅支持文字消息，请先完成一句语音输入。")
        }
        var history: [[String: Any]] = [["role": "system", "content": persona]]
        var inputBytes = persona.utf8.count
        guard inputBytes <= 1048576 else { throw Failure("通话文本超过 1 MiB，请重新通话。") }
        for message in outgoing {
            inputBytes += message.content.utf8.count
            guard inputBytes <= 1048576 else { throw Failure("通话文本超过 1 MiB，请重新通话。") }
            history.append(["role": message.role, "content": message.content])
        }
        let base: [String: Any]
        if native {
            base = try ChatAPI.anthropicBody(model: model, history: history, reasoningEffort: effort)
        } else {
            var body: [String: Any] = ["model": model, "messages": history]
            body.merge(reasoningOptions(url:url,model:model,effort:effort)){_,new in new}
            base = body
        }
        func request(stream: Bool) throws -> URLRequest {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(stream ? "text/event-stream, application/json" : "application/json", forHTTPHeaderField: "Accept")
            if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            if native { request.setValue(ChatAPI.anthropicVersion, forHTTPHeaderField: "anthropic-version") }
            var body = base
            body["stream"] = stream
            if stream && !native && ["api.openai.com", "api.deepseek.com", "api.x.ai", "api.grok.com"].contains(url.host?.lowercased() ?? "") {
                body["stream_options"] = ["include_usage": true]
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            return request
        }
        // Bound both fallback error bodies and JSON responses while streaming
        // them in from URLSession, rather than buffering an unlimited body.
        func bounded(_ bytes: URLSession.AsyncBytes, limit: Int) async throws -> Data {
            var output = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                try client.checkOpen()
                guard output.count < limit else { throw Failure("API 响应超过上限。") }
                output.append(byte)
            }
            return output
        }

        var result = ""
        var resultBytes = 0
        var firstText: ContinuousClock.Instant?
        var endOfAnswer: ContinuousClock.Instant?
        var usedFallback = false
        let streamRequest = try request(stream: true)
        let started = ContinuousClock.now
        func elapsed(_ instant: ContinuousClock.Instant) -> Double {
            let c = started.duration(to: instant).components
            return Double(c.seconds) * 1000 + Double(c.attoseconds) / 1_000_000_000_000_000
        }
        func emit(_ text: String) async throws {
            if text.isEmpty { return }
            try Task.checkCancellation()
            try client.checkOpen()
            let size = text.utf8.count
            guard size <= textLimit - resultBytes else { throw Failure("通话回复过长，已停止读取。") }
            resultBytes += size
            result += text
            if firstText == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                firstText = .now
            }
            try await onDelta(text)
            try Task.checkCancellation()
            try client.checkOpen()
        }
        func finalText() throws -> String {
            try Task.checkCancellation()
            try client.checkOpen()
            let text = result.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, let firstText else { throw Failure("服务未返回可朗读的文字。") }
            client.record(.init(firstTextMilliseconds: elapsed(firstText),
                                totalMilliseconds: elapsed(endOfAnswer ?? .now),
                                usedNonstreamFallback: usedFallback), for: sequence)
            return text
        }

        do {
            try client.checkOpen()
            let (bytes, response) = try await session.bytes(for: streamRequest)
            var drained = false
            // A reusable session must cancel only the unfinished request on an
            // error or barge-in; do not invalidate the whole call's connection.
            defer { if !drained { bytes.task.cancel() } }
            guard let http = response as? HTTPURLResponse else { throw Failure("API 响应无效。") }
            if !(200..<300).contains(http.statusCode) {
                // Only inspect small explicit option errors; never expose raw body.
                guard [400, 415, 422, 501].contains(http.statusCode) else {
                    throw statusError(http.statusCode, effort: effort)
                }
                let errorBody = try await bounded(bytes, limit: 64 * 1024)
                drained = true
                guard explicitlyUnsupportedStream(errorBody, status: http.statusCode) else {
                    throw statusError(http.statusCode, effort: effort)
                }
                try Task.checkCancellation()
                try client.checkOpen()
                usedFallback = true
                let (fallback, fallbackResponse) = try await session.bytes(for: request(stream: false))
                var fallbackDrained = false
                defer { if !fallbackDrained { fallback.task.cancel() } }
                guard let status = (fallbackResponse as? HTTPURLResponse)?.statusCode else { throw Failure("API 响应无效。") }
                guard (200..<300).contains(status) else { throw statusError(status, effort: effort) }
                let payload = try await bounded(fallback, limit: responseLimit)
                fallbackDrained = true
                var usage = ResponseUsage()
                usage.read(payload)
                UsageReport(.call, url: url, model: model, total: usage.total).publish()
                try await emit(try jsonText(payload, native: native))
                return try finalText()
            }

            enum Format { case sse, json, detect }
            var format: Format = http.mimeType == "text/event-stream" ? .sse : (http.mimeType?.contains("json") == true ? .json : .detect)
            var decoder = SSEDecoder()
            var machine = TextStream(nativeAnthropic: native)
            defer { UsageReport(.call, url: url, model: model, total: machine.usage.total).publish() }
            var data = Data()
            var total = 0
            // Consume the normal HTTP end-of-body after SSE [DONE]/message_stop
            // so the connection is reusable. A misbehaving gateway may hold its
            // stream open; cancel only this completed task after a small bounded
            // drain window rather than delaying the next turn indefinitely.
            var terminalDrain: DispatchWorkItem?
            defer { terminalDrain?.cancel() }
            do {
                for try await byte in bytes {
                    try Task.checkCancellation()
                    try client.checkOpen()
                    total += 1
                    if machine.complete {
                        if total > responseLimit { bytes.task.cancel(); break }
                        continue
                    }
                    guard total <= responseLimit else { throw Failure("API 响应超过 8 MiB，已停止读取。") }
                    if format == .detect {
                        if byte == 32 || byte == 10 || byte == 13 || byte == 9 { continue }
                        format = byte == 123 ? .json : .sse // tolerate old local gateways with no MIME type
                    }
                    switch format {
                    case .json: data.append(byte)
                    case .sse:
                        if let event = try decoder.append(byte) {
                            let delta = try machine.decode(event)
                            try await emit(delta)
                            if machine.complete {
                                endOfAnswer = .now
                                let task = bytes.task
                                let drain = DispatchWorkItem { task.cancel() }
                                terminalDrain = drain
                                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(250), execute: drain)
                            }
                        }
                    case .detect: break
                    }
                }
                drained = true
            } catch {
                // A terminal event is authoritative even if the *subsequent*
                // drain timed out; a true caller/close cancellation still wins.
                try Task.checkCancellation()
                try client.checkOpen()
                if !machine.complete { throw error }
            }
            if machine.complete { return try finalText() }
            if format == .json {
                machine.usage.read(data)
                try await emit(try jsonText(data, native: native))
                return try finalText()
            }
            // The OpenAI-compatible finish_reason may be terminal at EOF for
            // some gateways. Claude requires message_stop. A truncated stream
            // must never cause a second request or replay of already-spoken text.
            if format == .sse, !native, machine.finishedChoice { return try finalText() }
            throw Failure("API 流式连接提前结束，未自动重发。")
        } catch is CancellationError {
            throw CancellationError()
        } catch let failure as Failure {
            throw failure
        } catch {
            try Task.checkCancellation()
            try client.checkOpen()
            if (error as? URLError)?.code == .timedOut { throw Failure("API 等待超时，未自动重发。") }
            throw Failure("通话 API 未能完成响应。请检查网络或模型；未自动重发。")
        }
    }
}
