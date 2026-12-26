import Foundation
// Optional real-network smoke test; only a public synthetic search, no login or private data.
@main struct SearchSmoke {
    @MainActor static func main() async throws {
        let browser=WorkChrome();try await browser.start()
        defer{browser.stop()}
        precondition(browser.searchEngine == .bing)
        try await browser.search(query:"OpenAI")
        let text=try await browser.snapshot(),jpeg=try await browser.screenshot()
        guard browser.currentURL.contains("bing.com"),text.localizedCaseInsensitiveContains("OpenAI"),jpeg.count>1000 else{throw NSError(domain:"PublicSearch",code:1)}
        print("PASS default Bing search, page snapshot and Chrome screenshot (\"\(jpeg.count)\" bytes)")
    }
}
