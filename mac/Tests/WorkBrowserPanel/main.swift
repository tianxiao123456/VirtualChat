import SwiftUI
// swiftc -parse-as-library Sources/WorkChrome.swift Sources/WorkBrowserPanel.swift Tests/WorkBrowserPanel/main.swift -o /tmp/browser-panel-check
@main struct Checks {
    @MainActor static func main() async throws {
        let svc = WorkChrome()
        let panel = WorkBrowserPanel(browser:svc,embedded:true,autoStart:true,locked:false,onClose:{})
        _ = panel.body
        precondition(!svc.isRunning, "Constructing a view must not start Chrome")
        precondition(WorkBrowserPanel.destination(" VirtualChat 伙伴 介绍 ").query)
        precondition(WorkBrowserPanel.destination("example.test/docs").value == "https://example.test/docs")
        precondition(!WorkBrowserPanel.destination("file:///etc/passwd").query)
        let rows = WorkBrowserPanel.controls("标题\n[A09F11-2] link · 详情\n[A09F11-3] search · 搜索\n[note] link · 非控件")
        precondition(rows.map(\.id) == ["A09F11-2","A09F11-3"])
        try await svc.start()
        defer { svc.stop() }
        precondition(svc.isRunning && (svc.currentURL.isEmpty || svc.currentURL == "about:blank"))
        _ = panel.body
        svc.stop()
        precondition(!svc.isRunning)
        print("PASS: embedded panel rendering, isolated blank startup, routing, stop")
    }
}
