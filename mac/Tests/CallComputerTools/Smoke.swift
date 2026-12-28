import AppKit
import Foundation

@MainActor private final class FixtureAX: WorkComputerBackend {
    var trusted = true
    var requests = 0
    var runningReads = 0
    var captures = 0
    var clicks = [String]()
    var writes = [String]()
    var apps = [WorkAppTarget]()
    var records = [String:WorkAXInfo]()
    var capturedApp: WorkAppTarget?
    func requestPermission(){requests+=1}
    func runningApps()->[WorkAppTarget]{runningReads+=1;return apps}
    func capture(_ target:WorkAppTarget)throws->[WorkAXRecord]{
        captures+=1;capturedApp=target
        if target.bundleID=="com.apple.calculator" {
            records=[
                "eq":.init(role:"AXButton",subrole:"",title:"=",detail:"",identifier:"eq",value:nil,enabled:true,valueSettable:false,pressable:true),
                "display":.init(role:"AXStaticText",subrole:"",title:"合成结果",detail:"",identifier:"display",value:"SYNTHETIC_SCREEN_4",enabled:true,valueSettable:false,pressable:false),
                "pwd":.init(role:"AXSecureTextField",subrole:"AXSecureTextField",title:"Password",detail:"",identifier:"pwd",value:"DO_NOT_SEND",enabled:true,valueSettable:true,pressable:false)
            ]
        }else if target.bundleID=="com.apple.TextEdit"{
            records=["doc":.init(role:"AXTextArea",subrole:"",title:"合成文档",detail:"",identifier:"doc",value:"旧文",enabled:true,valueSettable:true,pressable:false)]
        }else{throw WorkComputerError.unsupportedApplication}
        return records.sorted{$0.key<$1.key}.map{.init(id:$0.key,depth:1,info:$0.value)}
    }
    func current(_ target:WorkAppTarget,id:String)throws->WorkAXInfo{
        guard capturedApp==target,let record=records[id] else{throw WorkComputerError.stale}
        return record
    }
    func press(_ target:WorkAppTarget,id:String,expected:WorkAXInfo)throws{
        guard try current(target,id:id)==expected else{throw WorkComputerError.changed};clicks.append(id)
    }
    func setText(_ target:WorkAppTarget,id:String,text:String,expected:WorkAXInfo)throws{
        guard try current(target,id:id)==expected else{throw WorkComputerError.changed};writes.append(text)
    }
    func invalidate(){capturedApp=nil;records.removeAll()}
}
@MainActor private final class FixtureListener:CallListening{
    var sink:((String)->Void)?
    var detect:((String)->Bool)?
    var bargeResult:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){sink=result;ready()}
    func stop(){sink=nil;detect=nil;bargeResult=nil}
    func say(_ text:String){sink?(text)}
    func startBargeIn(ready:@escaping()->Void,detected:@escaping(String)->Bool,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void)->Bool{
        detect=detected;bargeResult=result;ready();return true
    }
}
@MainActor private final class FixturePlayer:CallPlaying{
    func play(_ file:URL,volume:Float)async throws{precondition(FileManager.default.fileExists(atPath:file.path))}
    func stop(){}
}
@MainActor private final class FixtureProvider {
    struct Request{
        let messages:[ChatMessage]
        let persona:String
    }
    struct Plan{
        let chunks:[String]
        var fail=false
        var delay:Duration = .zero
    }
    var queue:[Plan]=[]
    var requests:[Request]=[]
    func reply(_ settings:APISettings,_ key:String,_ messages:[ChatMessage],_ persona:String,
               _ send:@escaping @Sendable(String)async throws->Void)async throws->String{
        precondition(settings.baseURL=="https://fixture.invalid/v1" && key=="fixture-key" && settings.model=="fixture-model")
        requests.append(.init(messages:messages,persona:persona))
        precondition(!queue.isEmpty,"unexpected additional API request")
        let plan=queue.removeFirst()
        for (index,chunk) in plan.chunks.enumerated(){
            if index>0,plan.delay != .zero{try await Task.sleep(for:plan.delay)}
            try await send(chunk)
        }
        if plan.fail{throw CallError("Synthetic stream failure")}
        return plan.chunks.joined()
    }
}

@main struct Runner {
    static let snapshot = #"{"type":"tool","name":"computer_snapshot"}"#
    static let press = #"{"type":"tool","name":"computer_press","element":"eq"}"#
    static let edit = #"{"type":"tool","name":"computer_set_text","element":"doc","text":"形成的新文"}"#
    @MainActor static func wait(_ label:String,_ check:()->Bool)async throws{
        for _ in 0..<500{if check(){return};try await Task.sleep(for:.milliseconds(10))}
        fatalError("Timeout " + label)
    }
    @MainActor static func main()async throws{
        // Gate tests independent of any API, OS window, or voicebank.
        let text=CallComputerReplyGate()
        precondition(text.consume("你好。")=="你好。")
        precondition(text.consume(snapshot)==snapshot && text.finish("你好。"+snapshot) == .natural)
        let gate=CallComputerReplyGate()
        precondition(gate.consume("  ")=="" && gate.consume("{")=="" && gate.consume(String(snapshot.dropFirst()))=="")
        precondition(gate.finish(snapshot) == .tool(.snapshot,raw:snapshot))
        let unsupported=CallComputerReplyGate()
        let forbidden = #"{"type":"tool","name":"computer_select","bundleID":"com.apple.calculator"}"#
        precondition(unsupported.consume(forbidden)=="" && unsupported.finish(forbidden) == .rejected)
        let oversized=CallComputerReplyGate()
        precondition(oversized.consume("{"+String(repeating:"a",count:17000))=="" && oversized.finish(snapshot) == .rejected)
        let malformed=CallComputerReplyGate()
        precondition(malformed.consume(snapshot+" trailing")=="")
        precondition(malformed.finish(snapshot+" trailing") == .rejected)
        let fenced=CallComputerReplyGate()
        precondition(fenced.consume("`")=="" && fenced.consume("`")=="" && fenced.consume("`json\n"+snapshot)=="")
        precondition(fenced.finish("```json\n"+snapshot+"\n```") == .rejected)
        let inline=CallComputerReplyGate()
        precondition(inline.consume("`")=="" && inline.consume("这是普通文字")=="`这是普通文字")
        print("PASS strict JSON gate: ordinary streaming/embedded text, fragmented command, fenced JSON rejection, app-select forbidden, bounded malformed and oversized command")

        let backend=FixtureAX(), date=Date(timeIntervalSince1970:10)
        let calc=WorkAppTarget(id:11112,name:"Fixture Calculator",bundleID:"com.apple.calculator",launchedAt:date)
        let editor=WorkAppTarget(id:11113,name:"Fixture TextEdit",bundleID:"com.apple.TextEdit",launchedAt:date)
        let unsupportedApp=WorkAppTarget(id:11114,name:"Fixture Terminal",bundleID:"com.apple.Terminal",launchedAt:date)
        backend.apps=[calc,editor,unsupportedApp]
        let notifications = NotificationCenter()
        let permission = WorkAccessibilityPermission(center: notifications, read: { backend.trusted })
        let computer=WorkComputer(backend:backend, permission:permission)
        let workBackend = FixtureAX()
        workBackend.apps = [calc, editor]
        let work = WorkComputer(backend:workBackend, permission:permission)
        let listener=FixtureListener(),provider=FixtureProvider()
        var renders=[String]()
        let call=VoiceCallModel(listener:listener,player:FixturePlayer(),
                                synthesize:{text,_,_ in
                                    renders.append(text)
                                    let path=FileManager.default.temporaryDirectory.appendingPathComponent("call-tool-fixture-"+UUID().uuidString+".wav")
                                    try Data("synthetic".utf8).write(to:path);return path
                                },
                                streamReply:{settings,key,messages,persona,delta in
                                    try await provider.reply(settings,key,messages,persona,delta)
                                },callComputer:computer,computerApprovalTimeout:.seconds(4))
        func cfg(_ on:Bool)->VoiceCallConfiguration{.init(settings:.init(baseURL:"https://fixture.invalid/v1",model:"fixture-model"),key:"fixture-key",persona:"Fixture persona",voice:"e4",profile:nil,volume:0.6,computerUseEnabled:on)}
        func plan(_ chunks:[String],_ fail:Bool=false,_ delay:Duration = .zero){provider.queue.append(.init(chunks:chunks,fail:fail,delay:delay))}
        func next(_ title:String)async throws->CallComputerApproval{
            try await wait(title){call.computerApproval?.title==title}
            return call.computerApproval!
        }
        func done(_ label:String)async throws {try await wait(label){call.phase == .listening && call.computerApproval==nil}}
        func approveRead()async throws {
            let read=try await next("读取本机应用控件")
            call.approveComputer(read.id)
        }
        func approveSend()async throws->String{
            let send=try await next("确认发送控件快照")
            let preview=send.description.components(separatedBy:"\n\n").last!
            precondition(send.description.contains("https://fixture.invalid/v1/chat/completions") && !send.description.contains("fixture-key"))
            precondition(!send.description.contains("DO_NOT_SEND"))
            call.approveComputer(send.id)
            return preview
        }

        let baselineReads=backend.runningReads
        plan(["你好。"])
        call.start(cfg(false));listener.say("普通通话")
        try await done("default off")
        precondition(provider.requests.count==1 && !provider.requests[0].persona.contains("computer_snapshot"))
        precondition(backend.captures==0 && backend.runningReads==baselineReads && backend.requests==0)
        call.hangUp()
        print("PASS default-off exact normal speech path; no AX reads, permission prompt or tool instruction")

        call.start(cfg(true))
        precondition(call.computerUseEnabled && call.computerTrusted && call.computerSelected==nil)
        precondition(!call.computerApplications.contains(unsupportedApp) && backend.requests==0)
        plan(["选择前正常。"])
        listener.say("选择前")
        try await done("no selection")
        precondition(!provider.requests.last!.persona.contains("computer_snapshot") && provider.requests.last!.persona.contains("尚未选择或授权"))
        let withoutTarget=provider.requests.count
        plan([snapshot]);listener.say("未选应用尝试工具");try await done("blocked unselected tool")
        precondition(provider.requests.count==withoutTarget+1 && call.computerApproval==nil && backend.captures==0)
        call.selectComputerTarget(calc)
        precondition(call.computerSelected==calc)

        // Plain stream remains incremental even with tool scope enabled.
        let before=provider.requests.count, beforeRenders=renders.count
        plan(["第一句。","第二句。"],false,.milliseconds(350))
        listener.say("普通问题")
        try await wait("normal streaming first clause"){renders.count>beforeRenders}
        precondition(renders[beforeRenders]=="第一句。")
        try await done("normal tool-enabled stream")
        precondition(provider.requests.count==before+1 && backend.captures==0 && call.computerApproval==nil)
        print("PASS opt-in without selected app no tool prompt; selected app ordinary response streams naturally")

        let baseCount=provider.requests.count
        let priorRenders=renders.count
        plan(["{",String(snapshot.dropFirst())]);plan([press]);plan(["计算完成。"])
        listener.say("帮我检查并按下等于")
        let read=try await next("读取本机应用控件")
        precondition(read.description.contains("Fixture Calculator") && backend.captures==0 && provider.requests.count==baseCount+1 && renders.count==priorRenders)
        call.approveComputer(read.id)
        let send=try await next("确认发送控件快照")
        precondition(send.description.contains("SYNTHETIC_SCREEN_4") && !send.description.contains("DO_NOT_SEND"))
        precondition(backend.captures==1 && provider.requests.count==baseCount+1 && renders.count==priorRenders)
        let preview=try await approveSend()
        let action=try await next("确认操作本机应用")
        precondition(provider.requests.count==baseCount+2 && provider.requests.last!.messages.last!.content==preview)
        precondition(action.description.contains("Fixture Calculator") && action.description.contains("等于")==false && backend.clicks.isEmpty)
        call.approveComputer(action.id)
        try await done("completed AX turn")
        precondition(provider.requests.count==baseCount+3 && backend.clicks == ["eq"] && renders.last=="计算完成。")
        precondition(!provider.requests.last!.messages.last!.content.contains("SYNTHETIC_SCREEN_4"))
        plan(["下一个问题。"]);listener.say("下一个普通问题");try await done("history privacy")
        precondition(provider.requests.last!.messages.allSatisfy{!$0.content.contains("SYNTHETIC_SCREEN_4") && !$0.content.contains("computer_snapshot")})
        print("PASS exact snapshot read and preview-send approvals; click separately approved; raw controls not spoken or retained in history")

        var count=provider.requests.count
        plan([snapshot]);listener.say("再读一次")
        let deniedRead=try await next("读取本机应用控件")
        call.denyComputer(deniedRead.id);try await done("deny read")
        precondition(provider.requests.count==count+1 && backend.captures==1)
        count=provider.requests.count
        plan([snapshot]);listener.say("读取但拒绝发送")
        try await approveRead()
        let deniedSend=try await next("确认发送控件快照")
        call.denyComputer(deniedSend.id);try await done("deny transmission")
        precondition(provider.requests.count==count+1 && backend.captures==2 && backend.clicks.count==1)
        print("PASS deny read/transmit never sends additional API request or executes")

        // Replacing TextEdit text is approved with exact old/new preview;
        // stale, disabled, and interrupted requests are revoked.
        call.selectComputerTarget(editor)
        count=provider.requests.count
        plan([snapshot]);plan([edit]);plan(["新文已完成。"])
        listener.say("替换正文");try await approveRead();_ = try await approveSend()
        let replace=try await next("确认操作本机应用")
        precondition(replace.description.contains("Fixture TextEdit") && replace.description.contains("旧文") && replace.description.contains("形成的新文") && backend.writes.isEmpty)
        call.approveComputer(replace.id);try await done("approved text")
        precondition(backend.writes==["形成的新文"] && provider.requests.count==count+3)
        count=provider.requests.count
        plan([snapshot]);plan([edit]);listener.say("再改");try await approveRead();_ = try await approveSend()
        let pending=try await next("确认操作本机应用")
        call.setComputerUseEnabled(false)
        call.approveComputer(pending.id)
        try await done("disable cancels")
        precondition(call.computerApproval==nil && !call.computerUseEnabled && backend.writes.count==1 && provider.requests.count==count+2)

        call.setComputerUseEnabled(true);call.selectComputerTarget(calc)
        count=provider.requests.count
        plan([snapshot]);listener.say("打断前")
        let bargeApproval=try await next("读取本机应用控件")
        precondition(listener.detect?("新的打断请求")==true)
        precondition(call.computerApproval==nil)
        call.approveComputer(bargeApproval.id)
        plan(["已打断。"])
        listener.bargeResult?("新的打断请求")
        try await done("barge revokes stale approval")
        precondition(provider.requests.count==count+2)
        count=provider.requests.count
        plan([snapshot]);listener.say("挂断前")
        let hang=try await next("读取本机应用控件")
        call.hangUp();call.approveComputer(hang.id)
        precondition(!call.active && call.computerApproval==nil && provider.requests.count==count+1)
        print("PASS text exact approval; disable, automatic interruption and hangup revoke pending approval, no stale action")

        // A model cannot select apps, request other WorkProtocol tools, or
        // silently retry a failed tool stream. Three approvals max per turn.
        call.start(cfg(true));call.selectComputerTarget(calc)
        count=provider.requests.count
        plan([forbidden]);listener.say("切换电脑应用");try await done("forbidden app")
        precondition(provider.requests.count==count+1 && call.computerSelected==calc && call.computerApproval==nil)
        count=provider.requests.count
        plan(["{",String(snapshot.dropFirst())],true);listener.say("流式错误");try await done("tool stream failure")
        precondition(provider.requests.count==count+1 && call.computerApproval==nil)
        count=provider.requests.count
        for _ in 0..<4 {plan([snapshot])}
        listener.say("重复读")
        for _ in 0..<3{try await approveRead();_ = try await approveSend()}
        try await done("tool budget")
        precondition(provider.requests.count==count+4 && call.computerApproval==nil)
        precondition(provider.requests.last!.persona.contains("还有 0 次工具请求额度"))
        // Separate processes are unnecessary to simulate delayed TCC updates.
        // Work and call have independent backends and share only AX trust.
        try work.select(editor)
        precondition(call.computerSelected == calc && work.selected == editor)
        count = provider.requests.count
        plan([snapshot]); listener.say("撤权测试")
        try await approveRead()
        let revoked = try await next("确认发送控件快照")
        backend.trusted = false
        work.refreshPermission()
        precondition(!work.isTrusted && !call.computerTrusted && call.computerApproval == nil)
        backend.trusted = true
        call.refreshComputerApplications()
        call.approveComputer(revoked.id)
        try await done("revoked snapshot")
        precondition(provider.requests.count == count + 1 && call.computerTrusted && work.isTrusted)
        precondition(work.selected == editor && call.computerSelected == calc && workBackend.captures == 0)
        backend.trusted = false
        notifications.post(name:NSApplication.didBecomeActiveNotification, object:nil)
        precondition(!work.isTrusted && !call.computerTrusted)
        backend.trusted = true
        try await wait("delayed foreground permission refresh"){work.isTrusted && call.computerTrusted}
        call.setComputerUseEnabled(false)
        let reads = backend.runningReads
        backend.trusted = false
        work.refreshPermission()
        backend.trusted = true
        work.refreshPermission()
        precondition(work.isTrusted && !call.computerTrusted && call.computerSelected == nil)
        precondition(backend.runningReads == reads && workBackend.requests == 0)
        print("PASS bidirectional AX sync, foreground recheck, separate targets, revoked preview, disabled call stays off")
        call.hangUp()
        precondition(provider.queue.isEmpty && backend.requests==0)
        print("PASS disallowed model app selection, failed tool stream no retry, 3-tool bound, no permission request")
    }
}
