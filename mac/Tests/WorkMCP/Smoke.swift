import Foundation
@main struct Smoke {
 static func main() async throws {
    let base = CommandLine.arguments[1]
    for url in ["http://example.com/mcp","https://user@example.com","https://example.com?a=secret","https://example.com/#a"] {
        do { _ = try WorkMCPClient(connection:.init(endpoint:url)); fatalError("invalid URL") } catch {}
    }
    func client(_ path:String) throws -> WorkMCPClient { try WorkMCPClient(connection:.init(endpoint:base+path,token:"fixture-only")) }
    let c = try client("/mcp")
    let tools = try await c.listTools(); precondition(tools.map(\.name) == ["first","second"] && tools[0].readOnlyHint == true)
    for n in ["json","sse"] {
        let x = try await c.call(name:n,argumentsJSON:#"{"nest":[{"value":42}],"flag":true}"#); precondition(x.contains("42") && x.contains(n))
    }
    do { _ = try await c.call(name:"x",argumentsJSON:"[]"); fatalError("expected invalid args") } catch {}
    do { _ = try await c.call(name:"bad",argumentsJSON:"{}"); fatalError("expected sanitized error") } catch { precondition(!error.localizedDescription.contains("fixture-only")) }
    do { _ = try await client("/redirect").listTools(); fatalError("followed redirect") } catch { precondition(error.localizedDescription.contains("307")) }
    let t = Task { try await c.call(name:"slow",argumentsJSON:"{}") }; try await Task.sleep(nanoseconds:120_000_000); t.cancel()
    do { _ = try await t.value; fatalError("not cancelled") } catch is CancellationError {}
    print("MCP fixtures passed")
 }
}
