import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ label: String) {
    precondition(condition(), label)
    print("PASS",label)
}
private func expectError(_ label: String,_ call: () throws -> Void) {
    do { try call(); fatalError("Unexpected success: \(label)") }
    catch { print("PASS rejected:",label) }
}
@MainActor private final class MockComputer: WorkComputerBackend {
    var trusted = false
    var requests = 0
    var apps: [WorkAppTarget] = []
    var data: [WorkAXRecord] = []
    var currentInfos:[String:WorkAXInfo] = [:]
    var activeApp:WorkAppTarget?
    var clicks:[String] = []
    var textWrites:[String] = []
    var captured = 0
    func requestPermission() { requests += 1 }
    func runningApps() -> [WorkAppTarget] { apps }
    func capture(_ target: WorkAppTarget) throws -> [WorkAXRecord] {
        captured += 1
        activeApp = target
        currentInfos = Dictionary(uniqueKeysWithValues:data.map { ($0.id,$0.info) })
        return data
    }
    func current(_ target: WorkAppTarget,id:String) throws -> WorkAXInfo {
        guard activeApp == target, let v = currentInfos[id] else { throw WorkComputerError.changed }
        return v
    }
    func press(_ target: WorkAppTarget,id:String,expected:WorkAXInfo) throws {
        guard try current(target,id:id) == expected else { throw WorkComputerError.changed }
        clicks.append(id)
    }
    func setText(_ target: WorkAppTarget,id:String,text:String,expected:WorkAXInfo) throws {
        guard try current(target,id:id) == expected else { throw WorkComputerError.changed }
        textWrites.append(text)
    }
    func invalidate() { activeApp = nil; currentInfos.removeAll() }
}
private func node(_ id:String,role:String="AXButton",subrole:String="",title:String="",detail:String="",value:String?=nil,enabled:Bool=true,settable:Bool=false,pressable:Bool=true) -> WorkAXRecord {
    WorkAXRecord(id:id,depth:1,info:WorkAXInfo(role:role,subrole:subrole,title:title,detail:detail,identifier:"",value:value,
                                             enabled:enabled,valueSettable:settable,pressable:pressable))
}
@main struct Smoke {
    @MainActor static func main() throws {
        let backend = MockComputer()
        let t = Date(timeIntervalSince1970:10)
        let editor = WorkAppTarget(id:11111,name:"Mock TextEdit",bundleID:"com.apple.TextEdit",launchedAt:t)
        let calc = WorkAppTarget(id:11112,name:"Mock Calculator",bundleID:"com.apple.calculator",launchedAt:t)
        let browser = WorkAppTarget(id:11113,name:"Mock Browser",bundleID:"com.apple.Safari",launchedAt:t)
        let terminal = WorkAppTarget(id:11114,name:"Mock Terminal",bundleID:"com.apple.Terminal",launchedAt:t)
        let own = WorkAppTarget(id:ProcessInfo.processInfo.processIdentifier,name:"Own",bundleID:"com.apple.TextEdit",launchedAt:t)
        backend.apps = [editor,calc,browser,terminal,own]
        var now = t
        let tool = WorkComputer(backend:backend,clock:{now})
        check(backend.requests == 0,"initialization never requests permission")
        check(Set(tool.applications) == Set([editor,calc]),"application allowlist excludes browser/terminal/self")
        let resolved=try tool.resolveTarget(bundleID:"com.apple.calculator")
        check(resolved==calc && tool.selected==nil && backend.captured==0,"model target resolution never selects or captures")
        expectError("model cannot target browser") { _ = try tool.resolveTarget(bundleID:"com.apple.Safari") }
        expectError("supported but not running") { _ = try tool.resolveTarget(bundleID:"com.apple.Preview") }
        backend.apps.append(WorkAppTarget(id:11115,name:"Second Calculator",bundleID:calc.bundleID,launchedAt:t))
        expectError("ambiguous model target") { _ = try tool.resolveTarget(bundleID:calc.bundleID) }
        backend.apps.removeLast()
        try tool.select(editor)
        expectError("snapshot without permission") { _ = try tool.snapshot() }
        check(backend.captured == 0,"permission denial blocks backend")
        tool.requestPermission(); check(backend.requests == 1,"permission request explicit")
        backend.trusted = true; tool.refreshPermission()
        expectError("browser selection") { try tool.select(browser) }
        backend.data = [
            node("doc",role:"AXTextArea",title:"Plain draft",value:"synthetic previous",settable:true,pressable:false),
            node("secure",role:"AXTextField",subrole:"AXSecureTextField",title:"hidden credential",value:"NEVER_LEAK_THIS",settable:true),
            node("pwd",role:"AXTextField",title:"Password",value:"NEVER_LEAK_EITHER",settable:true),
            node("save",title:"Save"),
            node("share",title:"Share")
        ]
        let snap = try tool.snapshot()
        check(snap.contains("doc") && snap.contains("synthetic previous") && !snap.contains("NEVER_LEAK") && !snap.contains("hidden credential"),"selected ordinary content shown, sensitive nodes filtered")
        expectError("save") { _ = try tool.preparePress(elementID:"save") }
        expectError("share") { _ = try tool.preparePress(elementID:"share") }
        expectError("secret field") { _ = try tool.prepareText(elementID:"secure",text:"new") }
        expectError("new text credentials") { _ = try tool.prepareText(elementID:"doc",text:"password=private") }
        expectError("new text NUL") { _ = try tool.prepareText(elementID:"doc",text:"abc\0") }
        expectError("new text size") { _ = try tool.prepareText(elementID:"doc",text:String(repeating:"x",count:4001)) }
        let proposal = try tool.prepareText(elementID:"doc",text:"fixture replacement\nsecond line")
        check(proposal.summary.contains("synthetic previous") && proposal.summary.contains("fixture replacement"),"approval displays exact old/new text")
        check(backend.textWrites.isEmpty,"preparation never acts")
        let result = try tool.apply(proposal)
        check(backend.textWrites == ["fixture replacement\nsecond line"] && result.contains("没有替你保存"),"explicit approved text action once")
        expectError("replayed proposal") { _ = try tool.apply(proposal) }
        _ = try tool.snapshot()
        let pending = try tool.prepareText(elementID:"doc",text:"another fixture")
        backend.currentInfos["doc"] = node("doc",role:"AXTextArea",title:"Plain draft",value:"changed externally",settable:true).info
        expectError("changed control before approval") { _ = try tool.apply(pending) }
        check(backend.textWrites.count == 1,"changed control must not modify")
        _ = try tool.snapshot()
        let stale = try tool.prepareText(elementID:"doc",text:"expires")
        now = now.addingTimeInterval(121)
        expectError("expired approval") { _ = try tool.apply(stale) }
        try tool.select(calc)
        backend.data = [node("one",title:"1"),node("eq",title:"="),node("ok",title:"OK"),
                        node("disabled",title:"2",enabled:false),
                        node("display",role:"AXStaticText",title:"Result",value:"4",pressable:false)]
        let calculator = try tool.snapshot()
        check(calculator.contains("value=\"4\""),"calculator result emitted")
        expectError("unknown OK button") { _ = try tool.preparePress(elementID:"ok") }
        expectError("disabled button") { _ = try tool.preparePress(elementID:"disabled") }
        let oldClick = try tool.preparePress(elementID:"one")
        let click = try tool.preparePress(elementID:"eq")
        expectError("superseded proposal") { _ = try tool.apply(oldClick) }
        _ = try tool.apply(click)
        check(backend.clicks == ["eq"],"only exact approved Calculator action")
        _ = try tool.snapshot()
        let changedSelection = try tool.preparePress(elementID:"one")
        try tool.select(editor)
        expectError("changed selection") { _ = try tool.apply(changedSelection) }
        try tool.select(calc)
        _ = try tool.snapshot()
        let changedProcess = try tool.preparePress(elementID:"eq")
        backend.apps = [editor,WorkAppTarget(id:calc.id,name:calc.name,bundleID:calc.bundleID,launchedAt:t.addingTimeInterval(1))]
        expectError("reused PID") { _ = try tool.apply(changedProcess) }
        check(backend.clicks == ["eq"],"no stale actions performed")
        print("ALL WORK COMPUTER TESTS PASSED (mocked AX backend; no real app inspected)")
    }
}
