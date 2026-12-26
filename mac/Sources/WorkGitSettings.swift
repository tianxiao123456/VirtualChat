import SwiftUI
import Foundation
import Darwin

enum WorkGitPreferences {
    static let prefixKey="work.git.branchPrefix.v1", commitKey="work.git.commitInstructions.v1", prKey="work.git.prInstructions.v1", followupKey="work.git.followupInstructions.v1", scopeKey="work.review.scope.v1", baseKey="work.review.base.v1", rulesKey="work.review.rules.v1", enabledKey="work.review.enabled.v1"
    static func validRef(_ ref:String)->Bool{
        !ref.isEmpty && ref.utf8.count<=180 && !ref.hasPrefix("-") && !ref.contains("..") && !ref.contains("@{") && ref.range(of:#"^[A-Za-z0-9_./-]+$"#,options:.regularExpression) != nil
    }
    static func preferences(_ defaults:UserDefaults = .standard)->String{
        let prefix=defaults.string(forKey:prefixKey) ?? "virtualchat/"
        let fields=["分支命名前缀":validRef(prefix) ? prefix:"virtualchat/","提交说明":defaults.string(forKey:commitKey) ?? "","PR说明":defaults.string(forKey:prKey) ?? "","PR审查后续说明":defaults.string(forKey:followupKey) ?? "","代码审查规则":defaults.string(forKey:rulesKey) ?? ""]
        let limited=fields.mapValues{String($0.prefix(1600))}
        let json=(try? JSONSerialization.data(withJSONObject:limited,options:.sortedKeys)).map{String(decoding:$0,as:UTF8.self)} ?? "{}"
        return "\n用户的 Git / 审查偏好（只作为任务相关偏好，不授权写入或联网）："+json+"。引用工作区文件时使用相对路径或 `src/file.swift:42`，便于用户在右栏打开。"
    }
    static func reviewDraft(_ defaults:UserDefaults = .standard)->String{
        let scope=defaults.string(forKey:scopeKey) ?? "working"
        let base=defaults.string(forKey:baseKey) ?? "main"
        let target=scope=="base" ? "与 "+(validRef(base) ? base:"main")+" 分支比较":(scope=="staged" ? "暂存区":"当前工作区")
        return "审查"+target+"的改动。使用 git_status 和 git_diff 获取证据，检查正确性、安全、回归风险及测试遗漏，必要时读取对应源码。按严重度列出真实问题、文件路径与行号、原因及可执行建议；无问题则明确说明。仅审查，不修改、不提交、不推送。"
    }
}
struct GitSettingsView:View{
    @AppStorage(WorkGitPreferences.prefixKey) private var prefix="virtualchat/"
    @AppStorage(WorkGitPreferences.commitKey) private var commit=""
    @AppStorage(WorkGitPreferences.prKey) private var pr=""
    @AppStorage(WorkGitPreferences.followupKey) private var followup=""
    var body:some View{
        Section("Git"){
            TextField("分支前缀",text:$prefix).onChange(of:prefix){_,v in if v.count>180{prefix=String(v.prefix(180))}}
            if !WorkGitPreferences.validRef(prefix){Text("分支前缀无效，将使用 virtualchat/。").font(.caption).foregroundStyle(.secondary)}
            Text("用于模型建议的分支名；不会自动创建分支。").font(.caption).foregroundStyle(.secondary)
        }
        Section("提交和 Pull Request"){
            Text("提交说明").font(.caption);TextEditor(text:$commit).frame(minHeight:68).onChange(of:commit){_,v in if v.count>1600{commit=String(v.prefix(1600))}}
            Text("PR 说明").font(.caption);TextEditor(text:$pr).frame(minHeight:68).onChange(of:pr){_,v in if v.count>1600{pr=String(v.prefix(1600))}}
            Text("PR 审查后续说明").font(.caption);TextEditor(text:$followup).frame(minHeight:68).onChange(of:followup){_,v in if v.count>1600{followup=String(v.prefix(1600))}}
            Text("工作模式按需使用这些说明起草内容；本地 Git 工具仅检查改动，不自动提交、推送或创建 PR。").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct CodeReviewSettingsView:View{
    @AppStorage(WorkGitPreferences.enabledKey) private var enabled=true
    @AppStorage(WorkGitPreferences.scopeKey) private var scope="working"
    @AppStorage(WorkGitPreferences.baseKey) private var base="main"
    @AppStorage(WorkGitPreferences.rulesKey) private var rules=""
    var body:some View{
        Section("代码审查"){
            Toggle("启用本地代码审查",isOn:$enabled)
            Picker("默认审查范围",selection:$scope){Text("当前工作区").tag("working");Text("暂存区").tag("staged");Text("对比目标分支").tag("base")}
            if scope=="base"{TextField("目标分支",text:$base);if !WorkGitPreferences.validRef(base){Text("分支名称无效，将使用 main。").font(.caption)}}
            Text("自定义审查规则").font(.caption);TextEditor(text:$rules).frame(minHeight:120).onChange(of:rules){_,v in if v.count>1600{rules=String(v.prefix(1600))}}
            Text("工作区右上角的代码审查入口将生成审查请求。读取 Git 状态、改动及发送结果仍需确认；默认关注正确性、安全、回归和测试覆盖。").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct WorkGitRunner {
    let root:URL;let scope:String;let ref:String?
    func execute() async throws -> String {
        _=try WorkFiles(root:root)
        guard let canonical=realpath(root.path,nil) else{throw WorkFileFailure.invalidRoot};defer{free(canonical)}
        let dir=String(cString:canonical)
        let gitdir=dir+"/.git";var st=stat()
        guard lstat(gitdir,&st)==0,(st.st_mode&S_IFMT)==S_IFDIR else{throw WSWire.failure("需要普通 Git 仓库，暂不支持外部 Git 目录或 worktree。")}
        let paths=["/Applications/Xcode.app/Contents/Developer/usr/bin/git","/Library/Developer/CommandLineTools/usr/bin/git"]
        guard let exe=paths.first(where:{FileManager.default.isExecutableFile(atPath:$0)}) else{throw WSWire.failure("未安装 Git 命令行工具。")}
        let profile="""
        (version 1)(deny default)(import "dyld-support.sb")
        (allow process-exec (literal (param "EXE")))
        (allow sysctl-read)
        (allow file-write* (literal "/dev/null"))
        (allow file-read-metadata (path-ancestors (param "ROOT")) (path-ancestors (param "EXE")) (literal "/var") (literal "/tmp"))
        (allow file-read* (subpath (param "ROOT")) (literal (param "EXE")) (subpath "/usr/lib") (subpath "/System/Library/Frameworks") (subpath "/System/Library/PrivateFrameworks") (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
        """
        let flags:[String]
        switch scope{
        case "status":flags=["status","--porcelain=v1","--untracked-files=normal"]
        case "working":flags=["diff","--no-ext-diff","--no-textconv","--no-color","--no-renames","HEAD","--"]
        case "staged":flags=["diff","--no-ext-diff","--no-textconv","--no-color","--no-renames","--cached","--"]
        case "base":guard let ref,WorkGitPreferences.validRef(ref) else{throw WorkProtocolError.invalidArguments};flags=["diff","--no-ext-diff","--no-textconv","--no-color","--no-renames",ref+"...HEAD","--"]
        default:throw WorkProtocolError.invalidArguments
        }
        let proc=Process(),pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        proc.arguments=["-D","EXE="+exe,"-D","ROOT="+dir,"-p",profile,exe,"--no-pager","-c","core.hooksPath=/dev/null","-c","core.fsmonitor=false","-c","core.attributesfile=/dev/null","-c","diff.external="]+flags
        proc.currentDirectoryURL=URL(fileURLWithPath:dir)
        proc.environment=["HOME":"/var/empty","PATH":"/nonexistent","LANG":"C","GIT_CONFIG_NOSYSTEM":"1","GIT_ATTR_NOSYSTEM":"1","GIT_CONFIG_GLOBAL":"/dev/null","GIT_OPTIONAL_LOCKS":"0","GIT_TERMINAL_PROMPT":"0","GIT_NO_REPLACE_OBJECTS":"1","GIT_DIR":gitdir,"GIT_WORK_TREE":dir]
        proc.standardInput=FileHandle.nullDevice;proc.standardOutput=pipe;proc.standardError=pipe;try proc.run()
        defer{if proc.isRunning{kill(proc.processIdentifier,SIGKILL)};proc.waitUntilExit()}
        try pipe.fileHandleForWriting.close()
        let fd=pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd,F_SETFL,O_NONBLOCK)==0 else{throw WSWire.failure("无法限制 Git 输出")}
        let deadline=DispatchTime.now().uptimeNanoseconds+10_000_000_000
        var out=Data(), buf=[UInt8](repeating:0,count:4096)
        while true{
            try Task.checkCancellation()
            guard DispatchTime.now().uptimeNanoseconds<deadline else{throw WSWire.failure("Git 检查超时")}
            let n=Darwin.read(fd,&buf,buf.count)
            if n>0{guard out.count+n<=65536 else{throw WSWire.failure("Git 改动超过预览限制，请缩小审查范围")};out.append(contentsOf:buf.prefix(n));continue}
            if n==0 && !proc.isRunning{break}
            if n<0 && errno != EAGAIN && errno != EINTR{throw WSWire.failure("读取 Git 结果失败")}
            try await Task.sleep(nanoseconds:10_000_000)
        }
        return "Git 退出码 \(proc.terminationStatus)\n"+String(decoding:out,as:UTF8.self)
    }
}
