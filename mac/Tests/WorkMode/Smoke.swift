import Foundation
@MainActor private final class AppSelectionFixture:WorkComputerBackend {
    let app=WorkAppTarget(id:22222,name:"Fixture Calculator",bundleID:"com.apple.calculator",launchedAt:Date(timeIntervalSince1970:10))
    var trusted=true,captures=0
    func requestPermission(){fatalError("model must never request system permission")}
    func runningApps()->[WorkAppTarget]{[app]}
    func capture(_ target:WorkAppTarget)throws->[WorkAXRecord]{
        precondition(target==app);captures+=1
        return [.init(id:"fixture",depth:0,info:.init(role:"AXStaticText",subrole:"",title:"Fixture result",detail:"",identifier:"",value:"4",enabled:true,valueSettable:false,pressable:false))]
    }
    func current(_ target:WorkAppTarget,id:String)throws->WorkAXInfo{fatalError("unexpected element operation")}
    func press(_ target:WorkAppTarget,id:String,expected:WorkAXInfo)throws{fatalError("unexpected press")}
    func setText(_ target:WorkAppTarget,id:String,text:String,expected:WorkAXInfo)throws{fatalError("unexpected text")}
    func invalidate(){}
}
private final class SleepAssertionFixture:IdleSleepBackend {
    var acquisitions=0,releases:[UInt32]=[]
    func acquire()->UInt32?{acquisitions+=1;return UInt32(acquisitions)}
    func release(_ id:UInt32){releases.append(id)}
}
@main struct Smoke {
    @MainActor static func main() async throws {
        let base=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let project=base.appendingPathComponent("project")
        try FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
        let privateData=base.appendingPathComponent("private")
        try FileManager.default.createDirectory(at:privateData,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let suite="virtualchat.work.fixture."+UUID().uuidString
        let defaults=UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let ax=AppSelectionFixture()
        let permission = WorkAccessibilityPermission(read: { ax.trusted })
        let computer=WorkComputer(backend:ax,permission:permission)
        let callScope = WorkComputer(backend:AppSelectionFixture(),permission:permission)
        var request=0
        var notified:[StudioNotificationEvent]=[]
        let helper=URL(fileURLWithPath:CommandLine.arguments[2])
        let backup=privateData.appendingPathComponent("recovery")
        let model=WorkModeModel(archiveURL:privateData.appendingPathComponent("chat.json"),personaURL:privateData.appendingPathComponent("persona.json"),sessionDefaults:defaults,notifyWork:{event,_ in notified.append(event)},computer:computer,fileFactory:{try SandboxedWorkFiles(root:$0,helper:helper,backup:backup)},provider:{ cfg,key,messages,prompt in
            precondition(cfg.model=="mock" && key.isEmpty && prompt.contains("list_files"))
            request+=1
            switch request {
            case 1: return #"{"type":"tool","name":"write_file","path":"blocked.txt","content":"禁止"}"#
            case 2: return #"{"type":"tool","name":"write_file","path":"approved.txt","content":"逐次确认","summary":"创建测试文件"}"#
            case 3: return #"{"type":"final","text":"已写入"}"#
            case 4: return #"{"type":"tool","name":"write_file","path":"auto.txt","content":"自动"}"#
            case 5: return #"{"type":"final","text":"自动完成"}"#
            case 6: return #"{"type":"tool","name":"read_file","path":"auto.txt"}"#
            case 7: return #"{"type":"final","text":"已读取"}"#
            case 8: return #"{"type":"tool","name":"run_command","program":"python3","args":["test.py"],"summary":"运行虚构测试"}"#
            case 9:
                precondition(messages.last?.content.contains("COMMAND CHECK PASSED")==true)
                return #"{"type":"final","text":"命令验证完成"}"#
            case 10:return #"{"type":"tool","name":"computer_select","bundleID":"com.apple.calculator"}"#
            case 11:
                precondition(messages.last?.content.contains("com.apple.calculator")==true)
                return #"{"type":"tool","name":"computer_snapshot"}"#
            case 12:
                precondition(messages.last?.content.contains("Fixture result")==true)
                return #"{"type":"final","text":"验证应用选择及快照完成"}"#
            case 13:return #"{"type":"tool","name":"computer_select","bundleID":"com.apple.Terminal"}"#
            case 14:
                precondition(messages.last?.replyTo?.excerpt=="不允许的应用")
                precondition(messages.last?.requestText.contains("不允许的应用")==true)
                return #"{"type":"final","text":"引用确认"}"#
            case 15,17,19: return #"{"type":"tool","name":"computer_select","bundleID":"com.apple.calculator"}"#
            case 16,18,20: return #"{"type":"tool","name":"computer_snapshot"}"#
            default:fatalError("unexpected request")
            }
        })
        func until(_ condition:()->Bool) async {
            for _ in 0..<200 {if condition(){return};try? await Task.sleep(for:.milliseconds(10))}
            fatalError("timeout / "+model.status)
        }
        var cfg=APISettings();cfg.model="mock";cfg.baseURL="http://127.0.0.1:1/v1"
        precondition(model.ready);model.setWorkspace(project);precondition(model.workspace != nil);
        model.setPermission(.readOnly);model.draft="只读不能写";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{!model.running};precondition(model.status.contains("只读") && !FileManager.default.fileExists(atPath:project.appendingPathComponent("blocked.txt").path))
        model.newSession();model.setPermission(.confirmEach);model.draft="逐步确认";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalID != nil};precondition(!FileManager.default.fileExists(atPath:project.appendingPathComponent("approved.txt").path))
        model.approve(model.pendingApprovalID!);await until{!model.running}
        precondition(FileManager.default.fileExists(atPath:project.appendingPathComponent("approved.txt").path))
        model.newSession();model.setPermission(.autoWorkspace);model.draft="自动创建";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{!model.running};precondition(model.messages.last?.content=="自动完成")
        precondition(FileManager.default.fileExists(atPath:project.appendingPathComponent("auto.txt").path))
        model.newSession();model.setPermission(.autoWorkspace);model.draft="读取并发送";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalTitle=="确认发送工具结果"};precondition(request==6)
        ax.trusted=false;callScope.refreshPermission()
        precondition(!computer.isTrusted && model.pendingApprovalTitle=="确认发送工具结果")
        ax.trusted=true;computer.refreshPermission()
        model.approve(model.pendingApprovalID!);await until{!model.running};precondition(request==7)
        model.setWorkspace(project);precondition(model.permission == .confirmEach)
        try Data("print('COMMAND CHECK PASSED')".utf8).write(to:project.appendingPathComponent("test.py"))
        model.newSession();model.draft="运行测试";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalTitle=="运行受限命令"}
        model.approve(model.pendingApprovalID!);await until{model.pendingApprovalTitle=="确认发送运行结果"};precondition(request==8)
        model.approve(model.pendingApprovalID!);await until{!model.running};precondition(model.messages.last?.content=="命令验证完成")
        // The model autonomously proposes the target. Even autoWorkspace does not bypass approval.
        model.newSession();model.setPermission(.autoWorkspace);model.draft="使用计算器";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalTitle=="选择目标应用"};precondition(computer.selected==nil && ax.captures==0)
        model.approve(model.pendingApprovalID!);await until{model.pendingApprovalTitle=="读取应用的可访问性控件"}
        precondition(computer.selected==ax.app && ax.captures==0)
        model.approve(model.pendingApprovalID!);await until{model.pendingApprovalTitle=="确认发送工具结果"}
        precondition(ax.captures==1 && request==11)
        model.approve(model.pendingApprovalID!);await until{!model.running};precondition(request==12)
        model.newSession();model.draft="不允许的应用";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{!model.running};precondition(computer.selected==nil && ax.captures==1 && model.pendingApprovalID==nil)
        print("PASS autonomous allowlisted app proposal still requires target, snapshot and transmission approval; forbidden target rejected")
        let prior=model.sessionID!,target=model.messages.last!
        model.setReply(target);precondition(model.replyDraft?.targetID==target.id)
        model.newSession();precondition(model.replyDraft==nil)
        model.selectSession(prior);precondition(model.replyDraft?.targetID==target.id)
        model.draft="补充说明";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{!model.running};precondition(model.replyDraft==nil && model.messages.dropLast().last?.replyTo?.targetID==target.id)
        print("PASS work quote target scoped to session, propagated into model payload and persisted in sent message")
        for step in [16,18,20] {
            model.newSession();model.setPermission(.autoWorkspace)
            model.draft="撤回权限";model.start(settings:cfg,originalPersona:"fixture",testKey:"")
            await until { model.pendingApprovalTitle == "选择目标应用" }
            model.approve(model.pendingApprovalID!)
            await until { model.pendingApprovalTitle == "读取应用的可访问性控件" }
            if step != 16 {
                model.approve(model.pendingApprovalID!)
                await until { model.pendingApprovalTitle == "确认发送工具结果" }
            }
            let stale = model.pendingApprovalID!
            ax.trusted = false
            if step == 20 { model.approve(stale) } else { callScope.refreshPermission() }
            precondition(!computer.isTrusted && !callScope.isTrusted && !model.running && model.pendingApprovalID == nil)
            precondition(model.status.contains("辅助功能"))
            ax.trusted=true;callScope.refreshPermission()
            model.approve(stale)
            precondition(computer.isTrusted && request == step && model.pendingApprovalID == nil && callScope.selected == nil)
        }
        precondition(ax.captures == 3)
        print("PASS AX revocation cancels read and transmission approvals, regrant cannot replay, file approvals unaffected")
        precondition(notified.contains(.workProgress) && notified.contains(.workComplete) && notified.contains(.workNeedsAttention))
        // Default/project switching uses an isolated home fixture, never actual workspace data.
        let testHome=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("VirtualChatWorkspaceSwitchTest-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:testHome,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer {try? FileManager.default.removeItem(at:testHome)}
        let defaultSettings=DefaultWorkspaceSettings(defaults:defaults,home:testHome)
        let model2=WorkModeModel(archiveURL:privateData.appendingPathComponent("chat2.json"),personaURL:privateData.appendingPathComponent("persona2.json"),sessionDefaults:defaults,defaultWorkspaceSettings:defaultSettings,fileFactory:{try SandboxedWorkFiles(root:$0,helper:helper,backup:backup)},provider:{_,_,_,_ in fatalError("no requests")})
        precondition(model2.usingDefaultWorkspace && model2.workspace?.path==defaultSettings.builtIn.path && model2.permission == .confirmEach)
        let custom=testHome.appendingPathComponent("custom")
        try FileManager.default.createDirectory(at:custom,withIntermediateDirectories:false)
        model2.setWorkspace(custom);precondition(!model2.usingDefaultWorkspace && model2.workspace?.path==custom.path)
        try defaultSettings.setLocation(custom)
        model2.refreshDefaultWorkspace();precondition(!model2.usingDefaultWorkspace)
        model2.clearWorkspace();precondition(model2.usingDefaultWorkspace && model2.workspace?.path==custom.path && model2.permission == .confirmEach)
        model2.updateDefaultPermission(.readOnly);precondition(model2.defaultPermission == .readOnly && model2.permission == .readOnly)
        model2.setWorkspace(project);precondition(model2.permission == .readOnly)
        model2.updateDefaultPermission(.autoWorkspace);precondition(model2.defaultPermission == .readOnly)
        let scope=DefaultAgentPermission.scope(model2.workspace)!
        model2.updateDefaultPermission(.autoWorkspace,approvedScope:scope);precondition(model2.defaultAutoApplies && model2.permission == .autoWorkspace)
        model2.setWorkspace(custom);precondition(model2.permission == .confirmEach && !model2.defaultAutoApplies)
        model2.setWorkspace(project);precondition(model2.permission == .autoWorkspace)
        model2.updateDefaultPermission(.confirmEach);precondition(model2.permission == .confirmEach)
        print("PASS default permission persists and auto authorization never expands to another scope")
        let profile=PersonalProfile(nickname:"虚构昵称",preferredAddress:"朋友",introduction:"虚构简介",interests:"音乐",useInCompanion:false)
        precondition(profile.promptFragment==nil)
        var allowedProfile=profile;allowedProfile.useInCompanion=true
        precondition(allowedProfile.promptFragment?.contains("虚构昵称")==true)
        let profileData=try JSONEncoder().encode(allowedProfile);precondition(PersonalProfile.from(profileData)==allowedProfile)
        let textFile=try DefaultFileOpener.file(root:project,relative:"test.py",listed:["test.py"])
        precondition(textFile.lastPathComponent=="test.py")
        do{_=try DefaultFileOpener.file(root:project,relative:"../test.py",listed:["test.py"]);fatalError("path traversal accepted")}catch{}
        let link=project.appendingPathComponent("link.py");try FileManager.default.createSymbolicLink(at:link,withDestinationURL:textFile)
        do{_=try DefaultFileOpener.file(root:project,relative:"link.py",listed:["link.py"]);fatalError("symbolic link accepted")}catch{}
        do{_=try DefaultFileOpener.file(root:project,relative:"test.py",listed:[]);fatalError("unlisted file accepted")}catch{}
        let sleeper=SleepAssertionFixture();let sleep=IdleSleepPrevention(backend:sleeper)
        sleep.update(enabled:false,active:true);precondition(sleeper.acquisitions==0)
        sleep.update(enabled:true,active:true);sleep.update(enabled:true,active:true);precondition(sleeper.acquisitions==1 && sleeper.releases.isEmpty)
        sleep.update(enabled:true,active:false);precondition(sleeper.releases==[1])
        sleep.update(enabled:true,active:true);sleep.update(enabled:false,active:true);precondition(sleeper.releases==[1,2])
        print("PASS profile opt-in, safe external document paths, and idle sleep assertion lifecycle (mock backend)")
        print("PASS default/explicit project switch and injected notification events")
        print("PASS read-only, confirm-each, scoped automatic files, private data approval, folder resets permissions and approved command results")

    }
}
