import Foundation

struct APIProviderPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let baseURL: String
    let documentation: URL

    // Endpoints verified from provider docs 2026-12-26. Never assume model IDs
    // from marketing names: fetch the user's own accessible model catalog.
    static let choices: [Self] = [
        .init(id:"openai", name:"OpenAI", baseURL:"https://api.openai.com/v1",
              documentation:URL(string:"https://developers.openai.com/api/reference/resources/models/methods/list")!),
        .init(id:"deepseek", name:"DeepSeek", baseURL:"https://api.deepseek.com",
              documentation:URL(string:"https://api-docs.deepseek.com/zh-cn/quick_start/your_first_api_call/")!),
        .init(id:"grok", name:"Grok（xAI）", baseURL:"https://api.grok.com/v1",
              documentation:URL(string:"https://docs.grok.com/developers/rest-api-reference/inference/models")!),
        .init(id:"zai", name:"Z.ai（GLM）", baseURL:"https://api.z.ai/api/paas/v4",
              documentation:URL(string:"https://docs.z.ai/api-reference/introduction")!),
        .init(id:"zhipu-cn", name:"智谱 GLM（中国站）", baseURL:"https://open.bigmodel.cn/api/paas/v4",
              documentation:URL(string:"https://docs.bigmodel.cn/cn/guide/start/introduction")!),
        .init(id:"anthropic", name:"Anthropic（Claude 原生）", baseURL:"https://api.anthropic.com/v1",
              documentation:URL(string:"https://platform.claude.com/docs/en/api/messages/create")!),
        .init(id:"anthropic-compatible", name:"Anthropic（OpenAI 兼容）", baseURL:"https://api.anthropic.com/v1/chat/completions",
              documentation:URL(string:"https://platform.claude.com/docs/en/cli-sdks-libraries/libraries/openai-sdk")!),
        .init(id:"qwen-cn", name:"Qwen / 阿里百炼（北京）", baseURL:"https://dashscope.aliyuncs.com/compatible-mode/v1",
              documentation:URL(string:"https://www.alibabacloud.com/help/zh/model-studio/compatibility-of-openai-with-dashscope")!),
        .init(id:"qwen-intl", name:"Qwen / 阿里百炼（新加坡）", baseURL:"https://dashscope-intl.aliyuncs.com/compatible-mode/v1",
              documentation:URL(string:"https://www.alibabacloud.com/help/en/model-studio/compatibility-of-openai-with-dashscope")!),
        .init(id:"qwen-hk", name:"Qwen / 阿里百炼（香港）", baseURL:"https://cn-hongkong.dashscope.aliyuncs.com/compatible-mode/v1",
              documentation:URL(string:"https://docs.modelstudio.console.alibabacloud.com/en/model-studio/base-url")!),
        .init(id:"qwen-us", name:"Qwen / 阿里百炼（美国）", baseURL:"https://dashscope-us.aliyuncs.com/compatible-mode/v1",
              documentation:URL(string:"https://docs.modelstudio.console.alibabacloud.com/en/model-studio/base-url")!),
        .init(id:"minimax", name:"MiniMax", baseURL:"https://api.minimax.io/v1",
              documentation:URL(string:"https://platform.minimax.io/docs/guides/text-generation")!),
        .init(id:"minimax-cn-legacy", name:"MiniMax（中国站旧接口）", baseURL:"https://api.minimax.chat/v1",
              documentation:URL(string:"https://platform.minimaxi.com/document/%E5%AF%B9%E8%AF%9D?key=36954880539f4e2ab8b13067")!),
        .init(id:"tencent-cn", name:"Tencent / TokenHub（广州）", baseURL:"https://tokenhub.tencentmaas.com/v1",
              documentation:URL(string:"https://cloud.tencent.com/document/product/1823/130078")!),
        .init(id:"tencent-intl", name:"Tencent / TokenHub（新加坡）", baseURL:"https://tokenhub-intl.tencentmaas.com/v1",
              documentation:URL(string:"https://cloud.tencent.com/document/product/1823/130078")!),
        .init(id:"hunyuan-legacy", name:"Tencent / 混元（原平台）", baseURL:"https://api.hunyuan.cloud.tencent.com/v1",
              documentation:URL(string:"https://cloud.tencent.com/document/product/1729/111007")!),
        .init(id:"google", name:"Google（Gemini）", baseURL:"https://generativelanguage.googleapis.com/v1beta/openai/",
              documentation:URL(string:"https://ai.google.dev/gemini-api/docs/openai")!),
        .init(id:"ollama", name:"Ollama（本机）", baseURL:"http://localhost:11434/v1",
              documentation:URL(string:"https://docs.ollama.com/api/openai-models")!)
    ]
}

private struct APIExtraFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// URLSession otherwise follows redirects that could leak credentials to a
// different origin. Do not follow redirects at all, including same-origin.
private final class APIExtraNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum APIExtras {
    /// Compare canonical *full* endpoints, rather than only hostname.
    /// Reverse proxies may use path prefixes to separate providers.
    static func credentialDestinationChanged(from old: String, to new: String) -> Bool {
        if let a = try? ChatAPI.endpoint(old), let b = try? ChatAPI.endpoint(new) {
            return a.absoluteString != b.absoluteString
        }
        return old.trimmingCharacters(in:.whitespacesAndNewlines) != new.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    static func modelsEndpoint(_ base: String) throws -> URL {
        let chat = try ChatAPI.endpoint(base)
        guard var components = URLComponents(url:chat,resolvingAgainstBaseURL:false) else {throw APIExtraFailure("API 地址格式无效。")}
        if ChatAPI.isNativeAnthropic(chat) {
            components.path="/v1/models"
        } else {
            guard components.path.hasSuffix("/chat/completions") else {throw APIExtraFailure("API 地址格式无效。")}
            components.path = String(components.path.dropLast("/chat/completions".count)) + "/models"
        }
        guard let result = components.url else { throw APIExtraFailure("模型列表地址无效。") }
        return result
    }

    private static func checkedKey(_ key: String) throws -> String {
        let trimmed = key.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)})
        else { throw APIExtraFailure("API Key 含有无效字符。") }
        return trimmed
    }

    static func models(base: String, apiKey: String) async throws -> [String] {
        let url = try modelsEndpoint(base)
        let key = try checkedKey(apiKey)
        var request = URLRequest(url:url)
        request.httpMethod = "GET"
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        if !key.isEmpty { request.setValue("Bearer " + key,forHTTPHeaderField:"Authorization") }
        if ChatAPI.isAnthropicOfficial(url) {request.setValue(ChatAPI.anthropicVersion,forHTTPHeaderField:"anthropic-version")}
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 30
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration:configuration, delegate:APIExtraNoRedirect(), delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let bytes: URLSession.AsyncBytes, response: URLResponse
        do { (bytes,response) = try await session.bytes(for:request) }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw APIExtraFailure("无法连接模型列表；请核对地址、网络或本机服务是否已启动。")
        }
        guard let http = response as? HTTPURLResponse else { throw APIExtraFailure("服务响应无效。") }
        switch http.statusCode {
        case 200..<300: break
        case 300..<400: throw APIExtraFailure("模型列表发生重定向；为保护密钥未跟随，请填写最终 API 地址。")
        case 401,403: throw APIExtraFailure("模型列表鉴权失败；请核对 API Key 或服务权限。")
        case 404,405,501: throw APIExtraFailure("此服务不提供兼容的 /models 列表；可以手动填写模型 ID。")
        case 429: throw APIExtraFailure("服务限流或额度不足；稍后再试。")
        default: throw APIExtraFailure("模型列表请求失败（HTTP \(http.statusCode)）。")
        }
        let byteLimit = 8 * 1024 * 1024
        var data = Data()
        do {
            for try await byte in bytes {
                guard data.count < byteLimit else { throw APIExtraFailure("模型列表响应过大，请手动填写模型 ID。") }
                data.append(byte)
            }
        } catch let error as APIExtraFailure { throw error }
        catch {
            if Task.isCancelled { throw CancellationError() }
            throw APIExtraFailure("模型列表响应中断。")
        }
        guard let obj = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows = obj["data"] as? [[String:Any]] else {
            throw APIExtraFailure("模型列表格式不兼容；请手动填写模型 ID。")
        }
        let ids = rows.compactMap { row -> String? in
            guard let id = row["id"] as? String, id.count <= 256, !id.isEmpty,
                  id == id.trimmingCharacters(in:.whitespacesAndNewlines),
                  !id.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) else { return nil }
            return id
        }
        return Array(Set(ids)).sorted()
    }

    /// Explicit diagnostic only. Uses the same Chat API path as ordinary
    /// messages, but sends only two fixed strings (no user chat/persona).
    /// The result is intentionally discarded; server output may be sensitive.
    static func testChat(base: String, modelID: String, apiKey: String) async throws {
        let config = APISettings(baseURL:base,model:modelID)
        _ = try await ChatAPI.reply(settings:config,apiKey:apiKey,
                                    messages:[ChatMessage(role:"user",content:"Please reply only OK.")],
                                    persona:"API connection test. Respond only with OK.",feature:.diagnostic)
    }
}
