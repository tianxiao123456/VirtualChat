import Foundation
@main struct ChromeTest {
    @MainActor static func main() async throws {
        let b=WorkChrome(managesIdleResources:true,idleDelay:.milliseconds(180))
        let panel=UUID()
        b.panelDidAppear(panel)
        try await b.start();defer{b.stop()}
        try await Task.sleep(for:.milliseconds(350))
        precondition(b.isRunning && !b.releasedForIdle,"visible browser must stay running")
        b.setWorkBusy(true);b.panelDidDisappear(panel)
        try await Task.sleep(for:.milliseconds(350))
        precondition(b.isRunning && !b.releasedForIdle,"work task lease must protect hidden browser")
        b.setWorkBusy(false)
        for _ in 0..<35 {
            if !b.isRunning{break}
            try await Task.sleep(for:.milliseconds(100))
        }
        precondition(!b.isRunning && b.releasedForIdle,"only unused blank browser may be reclaimed")
        try await b.start()
        b.panelDidAppear(panel)
        precondition(b.isRunning && !b.releasedForIdle,"blank browser must restart normally")
        print("blank idle release, visible/work protection, and restart: PASS")
        for u in ["file:///etc/passwd","data:text/plain,red","javascript:alert(0)","chrome://settings","http://localhost:80","https://user:password@example.org/"]{
            do{try await b.navigate(url:u);fatalError("unexpected URL acceptance")}catch{}
        }
        guard let base=ProcessInfo.processInfo.environment["FIXTURE_ORIGIN"] else{fatalError("local fixture missing")}
        try await b.navigate(url:base,allowLoopback:true)
        let s=try await b.snapshot()
        func id(_ type:String)->String{s.components(separatedBy:"\n").first(where:{$0.contains("] "+type+" · ")})!.components(separatedBy:"]")[0].replacingOccurrences(of:"[",with:"")}
        let search=id("search"),link=id("link")
        try await b.typeText(elementID:search,text:"flower")
        b.panelDidDisappear(panel)
        try await Task.sleep(for:.milliseconds(450))
        precondition(b.isRunning && !b.releasedForIdle,"visited page and unsubmitted search must not be discarded")
        b.panelDidAppear(panel)
        print("visited page retained across idle timeout: PASS")
        do{try await b.typeText(elementID:search,text:"sk-example");fatalError("accepted key")}catch{}
        let shot=try await b.screenshot();precondition(shot.prefix(2)==Data([0xff,0xd8]))
        print("JPEG bytes",shot.count,try b.elementSummary(elementID:link))
        try await b.click(elementID:link);let page=try await b.snapshot();precondition(page.contains("second fixture"))
        try await b.back();try await b.reload()
        try await b.navigate(url:base+"/sensitive",allowLoopback:true)
        do{_=try await b.snapshot();fatalError("sensitive page exposed")}catch{}
        b.stop();precondition(!b.isRunning);print("navigation, search, screenshot, back, reload, blocked inputs, stop: PASS")
    }
}
