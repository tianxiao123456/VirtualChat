import Foundation
@main struct ChromeTest {
    @MainActor static func main() async throws {
        let b=WorkChrome();try await b.start();defer{b.stop()}
        for u in ["file:///etc/passwd","data:text/plain,red","javascript:alert(0)","chrome://settings","http://localhost:80","https://user:password@example.org/"]{
            do{try await b.navigate(url:u);fatalError("unexpected URL acceptance")}catch{}
        }
        guard let base=ProcessInfo.processInfo.environment["FIXTURE_ORIGIN"] else{fatalError("local fixture missing")}
        try await b.navigate(url:base,allowLoopback:true)
        let s=try await b.snapshot()
        func id(_ type:String)->String{s.components(separatedBy:"\n").first(where:{$0.contains("] "+type+" · ")})!.components(separatedBy:"]")[0].replacingOccurrences(of:"[",with:"")}
        let search=id("search"),link=id("link")
        try await b.typeText(elementID:search,text:"flower")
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
