import Foundation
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
        var request=0
        var notified:[StudioNotificationEvent]=[]
        let helper=URL(fileURLWithPath:CommandLine.arguments[2])
        let backup=privateData.appendingPathComponent("recovery")
        let model=WorkModeModel(archiveURL:privateData.appendingPathComponent("chat.json"),personaURL:privateData.appendingPathComponent("persona.json"),sessionDefaults:defaults,notifyWork:{event,_ in notified.append(event)},fileFactory:{try SandboxedWorkFiles(root:$0,helper:helper,backup:backup)},provider:{ cfg,key,messages,prompt in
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
        model.newSession();model.draft="读取并发送";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalTitle=="确认发送工具结果"};precondition(request==6)
        model.approve(model.pendingApprovalID!);await until{!model.running};precondition(request==7)
        model.setWorkspace(project);precondition(model.permission == .confirmEach)
        try Data("print('COMMAND CHECK PASSED')".utf8).write(to:project.appendingPathComponent("test.py"))
        model.newSession();model.draft="运行测试";model.start(settings:cfg,originalPersona:"温和",testKey:"")
        await until{model.pendingApprovalTitle=="运行受限命令"}
        model.approve(model.pendingApprovalID!);await until{model.pendingApprovalTitle=="确认发送运行结果"};precondition(request==8)
        model.approve(model.pendingApprovalID!);await until{!model.running};precondition(model.messages.last?.content=="命令验证完成")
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
        print("PASS default/explicit project switch and injected notification events")
        print("PASS read-only, confirm-each, scoped automatic files, private data approval, folder resets permissions and approved command results")

    }
}
