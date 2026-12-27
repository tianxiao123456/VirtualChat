import Foundation

enum WorkMCPAuthMode:String,Codable,Sendable {case bearer,tencentDocs,amap,baidu,dingtalk}

public struct WorkMCPConnection: Sendable {
    public let endpoint: String
    fileprivate let token: String
    let authMode:WorkMCPAuthMode
    public init(endpoint: String, token: String = "") { self.endpoint = endpoint; self.token = token;self.authMode = .bearer }
    init(endpoint:String,token:String,authMode:WorkMCPAuthMode){self.endpoint=endpoint;self.token=token;self.authMode=authMode}
}
public struct WorkMCPTool: Sendable {
    public let name: String, description: String, inputSchemaJSON: String
    public let readOnlyHint: Bool?
}
private enum MCPFailure: LocalizedError {
    case invalid, protocolError, limited, network, remote, http(Int)
    var errorDescription: String? {
        switch self {
        case .invalid: return "MCP 地址、凭据或参数无效。"
        case .protocolError: return "MCP 服务返回了不兼容的协议或数据。"
        case .limited: return "MCP 数据超过安全上限。"
        case .network: return "MCP 连接超时或不可用。"
        case .remote: return "MCP 服务报告操作失败。"
        case let .http(code): return "MCP 服务返回 HTTP \(code)。"
        }
    }
}
private final class MCPRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public actor WorkMCPClient {
    private let url: URL, token: String
    private var session:URLSession?
    private let authMode:WorkMCPAuthMode
    private var version: String?, sid: String?, busy = false
    private static let versions = ["2025-11-25","2025-06-18","2025-03-26"]
    private static let cap = 2 * 1024 * 1024
    public init(connection: WorkMCPConnection) throws {
        let raw = connection.endpoint
        guard raw.utf8.count <= 2048, !raw.contains("\\"), !raw.contains(where: { $0.isWhitespace }),
              let c = URLComponents(string: raw), let host = c.host?.lowercased(), !host.isEmpty,
              c.user == nil, c.password == nil, c.percentEncodedQuery == nil, c.fragment == nil,
              c.scheme?.lowercased() == "https" || (c.scheme?.lowercased() == "http" && ["localhost","127.0.0.1","[::1]","::1"].contains(host)),
              let u = c.url, connection.token.utf8.count <= 8192, connection.token.utf8.allSatisfy({$0 >= 33 && $0 <= 126}) else { throw MCPFailure.invalid }
        // Vendor-specific credentials may only be attached to the exact verified
        // official host/path. Secret query parameters are reconstructed in memory.
        switch connection.authMode {
        case .bearer:break
        case .tencentDocs:guard raw=="https://docs.qq.com/openapi/mcp" else{throw MCPFailure.invalid}
        case .amap:guard raw=="https://mcp.amap.com/mcp" else{throw MCPFailure.invalid}
        case .baidu:guard raw=="https://mcp.map.baidu.com/mcp" else{throw MCPFailure.invalid}
        case .dingtalk:
            let segments=c.path.split(separator:"/")
            guard c.scheme=="https",c.host=="mcp-gw.dingtalk.com",c.port==nil,c.path==c.percentEncodedPath,segments.count==2,
                  ["server","mserver"].contains(String(segments[0])),segments[1].utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||$0==45||$0==95}) else{throw MCPFailure.invalid}
        }
        url = u; token = connection.token;authMode=connection.authMode
        // Validation-only callers do not allocate an HTTP session.
    }
    private func networkSession()->URLSession{
        if let session{return session}
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldSetCookies = false; cfg.httpCookieStorage = nil; cfg.urlCredentialStorage = nil; cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 20; cfg.timeoutIntervalForResource = 45
        let created=URLSession(configuration: cfg, delegate: MCPRedirectGuard(), delegateQueue: nil)
        session=created;return created
    }
    deinit { session?.invalidateAndCancel() }
    private func object(_ data: Data) throws -> [String:Any] {
        guard let obj = try? JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw MCPFailure.protocolError }; return obj
    }
    private func json(_ x: Any) throws -> String {
        guard JSONSerialization.isValidJSONObject(x), let d = try? JSONSerialization.data(withJSONObject:x,options:[.sortedKeys]), d.count <= Self.cap, let s = String(data:d,encoding:.utf8) else { throw MCPFailure.limited }; return s
    }
    private func response(_ data: Data, _ id:String) throws -> [String:Any]? {
        let obj = try object(data)
        guard obj["jsonrpc"] as? String == "2.0" else { throw MCPFailure.protocolError }
        if obj["method"] != nil { return nil } // Never dispatch server-originated actions.
        guard obj["id"] as? String == id else { return nil }
        guard obj["error"] == nil else { throw MCPFailure.remote }
        guard let result = obj["result"] as? [String:Any] else { throw MCPFailure.protocolError }; return result
    }
    private func post(_ method:String, _ params:[String:Any]?, notify:Bool = false) async throws -> [String:Any] {
        try Task.checkCancellation()
        let id = UUID().uuidString
        var envelope:[String:Any] = ["jsonrpc":"2.0","method":method]
        if !notify { envelope["id"] = id }; if let params { envelope["params"] = params }
        var target=url
        if !token.isEmpty {
            let parameter:String? = authMode == .amap || authMode == .dingtalk ? "key":(authMode == .baidu ? "ak":nil)
            if let parameter {
                guard var c=URLComponents(url:url,resolvingAgainstBaseURL:false) else{throw MCPFailure.invalid}
                guard let encoded=token.addingPercentEncoding(withAllowedCharacters:CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) else{throw MCPFailure.invalid}
                c.percentEncodedQuery=parameter+"="+encoded
                guard let completed=c.url else{throw MCPFailure.invalid};target=completed
            }
        }
        var req = URLRequest(url:target); req.httpMethod = "POST"; req.httpBody = try JSONSerialization.data(withJSONObject:envelope)
        req.setValue("application/json",forHTTPHeaderField:"Content-Type")
        req.setValue("application/json, text/event-stream",forHTTPHeaderField:"Accept")
        if !token.isEmpty {
            if authMode == .bearer {req.setValue("Bearer "+token,forHTTPHeaderField:"Authorization")}
            else if authMode == .tencentDocs {req.setValue(token,forHTTPHeaderField:"Authorization")}
        }
        if let sid { req.setValue(sid,forHTTPHeaderField:"Mcp-Session-Id") }
        if let version { req.setValue(version,forHTTPHeaderField:"MCP-Protocol-Version") }
        do {
            let (bytes,meta) = try await networkSession().bytes(for:req)
            defer { bytes.task.cancel() }
            guard let http = meta as? HTTPURLResponse else { throw MCPFailure.protocolError }
            if http.statusCode == 404 && sid != nil { version = nil; sid = nil }
            guard (200..<300).contains(http.statusCode) else { throw MCPFailure.http(http.statusCode) }
            if notify { guard http.statusCode == 202 else { throw MCPFailure.protocolError }; return [:] }
            if method == "initialize", let h = http.value(forHTTPHeaderField:"Mcp-Session-Id") {
                guard !h.isEmpty, h.utf8.count <= 1024, h.utf8.allSatisfy({$0 >= 33 && $0 <= 126}) else { throw MCPFailure.protocolError }; sid = h
            }
            let mime = http.mimeType?.lowercased()
            guard mime == "application/json" || mime == "text/event-stream" else { throw MCPFailure.protocolError }
            var count = 0, buf = Data(), event = Data(), priorCR = false
            func line() throws -> [String:Any]? {
                defer { buf.removeAll(keepingCapacity:true) }
                if buf.isEmpty {
                    defer { event.removeAll(keepingCapacity:true) }
                    guard !event.isEmpty else { return nil }
                    return try response(event,id)
                }
                guard buf.starts(with:"data:".utf8) else { return nil }
                var payload = buf.dropFirst(5)
                if payload.first == 32 { payload = payload.dropFirst() }
                if !event.isEmpty { event.append(10) }; event.append(contentsOf:payload)
                return nil
            }
            for try await b in bytes {
                count += 1; guard count <= Self.cap else { throw MCPFailure.limited }
                if count % 1024 == 0 { try Task.checkCancellation() }
                if mime == "application/json" { buf.append(b); continue }
                if b == 10 && priorCR { priorCR = false; continue }
                priorCR = b == 13
                if b == 10 || b == 13 { if let result = try line() { return result } } else { buf.append(b) }
            }
            if mime == "application/json", let result = try response(buf,id) { return result }
            throw MCPFailure.protocolError
        } catch is CancellationError { throw CancellationError() }
          catch let e as MCPFailure { throw e }
          catch { if Task.isCancelled { throw CancellationError() }; throw MCPFailure.network }
    }
    private func ready() async throws {
        if version != nil { return }
        sid = nil
        do {
            let r = try await post("initialize",["protocolVersion":Self.versions[0],"capabilities":[:],"clientInfo":["name":"VirtualChat","version":"2.3"]])
            guard let v = r["protocolVersion"] as? String, Self.versions.contains(v), let caps = r["capabilities"] as? [String:Any], caps["tools"] is [String:Any] else { throw MCPFailure.protocolError }
            version = v; _ = try await post("notifications/initialized",nil,notify:true)
        } catch { sid = nil; version = nil; throw error }
    }
    public func listTools() async throws -> [WorkMCPTool] {
        guard !busy else { throw MCPFailure.limited }; busy = true; defer { busy = false }
        try await ready()
        var list:[WorkMCPTool] = [], names = Set<String>(), cursors = Set<String>(), cursor:String?, total = 0
        for _ in 0..<16 {
            let result = try await post("tools/list",cursor.map { ["cursor":$0] } ?? [:])
            guard let rows = result["tools"] as? [[String:Any]], rows.count + list.count <= 512 else { throw MCPFailure.limited }
            for row in rows {
                guard let name = row["name"] as? String, !name.isEmpty, name.utf8.count <= 128, names.insert(name).inserted, let schema = row["inputSchema"] as? [String:Any], schema["type"] as? String == "object" else { throw MCPFailure.protocolError }
                let schemaText = try json(schema), desc = row["description"] as? String ?? ""
                guard token.isEmpty || ![schemaText,desc,name].contains(where:{$0.contains(token)}) else{throw MCPFailure.remote}
                total += schemaText.utf8.count + desc.utf8.count; guard total <= Self.cap else { throw MCPFailure.limited }
                list.append(.init(name:name,description:desc,inputSchemaJSON:schemaText,readOnlyHint:(row["annotations"] as? [String:Any])?["readOnlyHint"] as? Bool))
            }
            guard let next = result["nextCursor"] else { return list }
            guard let s = next as? String, !s.isEmpty, s.utf8.count <= 2048, cursors.insert(s).inserted else { throw MCPFailure.protocolError }; cursor = s
        }
        throw MCPFailure.limited
    }
    public func call(name:String,argumentsJSON:String) async throws -> String {
        guard !name.isEmpty, name.utf8.count <= 128, argumentsJSON.utf8.count <= 65536, let args = try? object(Data(argumentsJSON.utf8)) else { throw MCPFailure.invalid }
        guard !busy else { throw MCPFailure.limited }; busy = true; defer { busy = false }
        try await ready()
        let result = try await post("tools/call",["name":name,"arguments":args])
        guard result["isError"] as? Bool != true else { throw MCPFailure.remote }
        let output = try json(result)
        guard token.isEmpty || !output.contains(token) else { throw MCPFailure.remote }
        return output
    }
}
