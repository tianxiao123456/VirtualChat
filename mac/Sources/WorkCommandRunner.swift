import Foundation
import Darwin
import Security

private func wcError(_ text:String)->NSError { NSError(domain:"WorkCommand",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
struct WorkCommandProposal: Identifiable, Sendable {
    let id:UUID, program:String, args:[String], summary:String
    fileprivate let source:String
}

/// A command uses a blocking pipe read on a utility worker, never a 100 Hz
/// actor polling loop. Cancellation/timeout stop only this owned Process.
private final class WorkCommandJob: @unchecked Sendable {
    enum Stop { case cancellation, timeout, outputLimit }
    let process=Process()
    private let lock=NSLock()
    private var reason:Stop?
    func launch() throws {
        lock.lock();defer{lock.unlock()}
        guard reason == nil else{throw CancellationError()}
        try process.run()
    }
    func stop(_ why:Stop){
        lock.lock();defer{lock.unlock()}
        if reason == nil{reason=why}
        if process.isRunning{_ = Darwin.kill(process.processIdentifier,SIGKILL)}
    }
    func check() throws{
        lock.lock();let why=reason;lock.unlock()
        switch why{
        case .cancellation:throw CancellationError()
        case .timeout:throw wcError("命令超时，已停止")
        case .outputLimit:throw wcError("输出超过 64 KiB，已停止")
        case nil:return
        }
    }
    func reap(){
        lock.lock()
        if process.isRunning{_ = Darwin.kill(process.processIdentifier,SIGKILL)}
        lock.unlock()
        process.waitUntilExit()
    }
}

/// A proposal captures the exact, validated single-file source. The tool cannot
/// see the real checkout: only this snapshot and its explicitly allowed runtime.
final class WorkCommandRunner: @unchecked Sendable {
    private static let xcode="/Applications/Xcode.app/Contents/Developer"
    private static let builtinTools:[String:String] = [
        "python3":xcode+"/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
        "clang":xcode+"/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang",
        "swift":xcode+"/Toolchains/XcodeDefault.xctoolchain/usr/bin/swift-frontend"
    ]
    private static var nodePath:String{
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/share/node-v24.24.0-darwin-arm64/bin/node").path
    }
    private static var tools:[String:String] {
        var result=builtinTools
        let node=nodePath
        if trustedNode(node){result["node"]=node}
        return result
    }
    private static func executable(_ program:String)->String?{
        // Do not scan and revalidate a large unrelated Node binary for Swift,
        // C or Python commands. The selected Node binary remains verified anew.
        if program=="node"{let node=nodePath;return trustedNode(node) ? node:nil}
        return builtinTools[program]
    }
    private static func trustedNode(_ path:String)->Bool {
        var code:SecStaticCode?, requirement:SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath:path) as CFURL,[],&code)==errSecSuccess,let code,
              SecRequirementCreateWithString("anchor apple generic and identifier \"node\" and certificate leaf[subject.OU] = \"HX7739G8FX\"" as CFString,[],&requirement)==errSecSuccess,let requirement
        else{return false}
        return SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate),requirement)==errSecSuccess
    }
    let available:[String]
    private let files:WorkFiles, lock=NSLock(), limit:TimeInterval
    private var pending:[UUID:Date]=[:]
    convenience init(root:URL)throws {try self.init(root:root,timeout:10)}
    init(root:URL,timeout:TimeInterval)throws {
        files=try WorkFiles(root:root);limit=min(15,max(0.2,timeout))
        guard FileManager.default.isExecutableFile(atPath:"/usr/bin/sandbox-exec") else {throw wcError("系统沙箱不可用")}
        available=Self.tools.filter{FileManager.default.isExecutableFile(atPath:$0.value)}.map(\.key).sorted()
    }
    func prepare(program:String,args:[String]) throws -> WorkCommandProposal {
        guard available.contains(program),let path=args.last,!path.hasPrefix("-"),path.utf8.count<=512 else{throw wcError("不支持的命令或参数")}
        let ext=(path as NSString).pathExtension.lowercased()
        guard (program=="python3" && args.count==1 && ext=="py") ||
              (program=="node" && (args==[path] || args==["--check",path]) && ["js","mjs","cjs"].contains(ext)) ||
              (program=="swift" && args==["-parse",path] && ext=="swift") ||
              (program=="clang" && args==["-fsyntax-only",path] && ["c","cc","cpp","cxx"].contains(ext)) else {throw wcError("只支持 python3 文件.py、swift -parse 文件.swift、clang -fsyntax-only 文件.c/.cpp；node [--check] 文件.js/.mjs/.cjs；不执行 shell。")}
        let source=try files.read(relative:path)
        let id=UUID();lock.lock();defer{lock.unlock()}
        pending=pending.filter{$0.value>Date()};guard pending.count<32 else{throw wcError("待审批命令过多")}
        pending[id]=Date().addingTimeInterval(300)
        return .init(id:id,program:program,args:args,summary:([program]+args).joined(separator:" ")+"（只读单文件快照，无网络）\n\n将执行或检查的完整源文件：\n"+source,source:source)
    }
    private func consume(_ p:WorkCommandProposal)->Bool {lock.lock();defer{lock.unlock()};return (pending.removeValue(forKey:p.id) ?? .distantPast)>Date()}
    func execute(_ p:WorkCommandProposal) async throws -> String {
        guard consume(p),let exe=Self.executable(p.program),let path=p.args.last else{throw wcError("审批已失效")}
        try Task.checkCancellation()
        let job=WorkCommandJob()
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<String,Error>) in
                DispatchQueue.global(qos:.utility).async{
                    do{continuation.resume(returning:try self.run(p,exe:exe,path:path,job:job))}
                    catch{continuation.resume(throwing:error)}
                }
            }
        },onCancel:{job.stop(.cancellation)})
    }
    private func run(_ p:WorkCommandProposal,exe:String,path:String,job:WorkCommandJob)throws->String{
        try job.check()
        guard try files.read(relative:path)==p.source else{throw wcError("文件已更改，请重新审批")}
        let fm=FileManager.default
        let d=fm.temporaryDirectory.appendingPathComponent("VirtualChatCmd-"+UUID().uuidString)
        try fm.createDirectory(at:d,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:d)}
        guard let r=realpath(d.path,nil) else{throw wcError("无法创建隔离目录")};defer{free(r)}
        let dir=String(cString:r), entry=dir+"/input."+(path as NSString).pathExtension.lowercased()
        try Data(p.source.utf8).write(to:URL(fileURLWithPath:entry),options:.withoutOverwriting)
        let runtime=p.program=="python3" ? Self.xcode+"/Library/Frameworks/Python3.framework" : Self.xcode+"/Toolchains/XcodeDefault.xctoolchain/usr/lib"
        let profile="""
        (version 1)(deny default)(import "dyld-support.sb")
        (allow process-exec (literal (param "EXE")))
        (allow sysctl-read)
        (allow file-read-metadata (path-ancestors (param "DIR")) (path-ancestors (param "EXE")) (path-ancestors (param "LIB")) (literal "/var") (literal "/tmp"))
        (allow file-read* (subpath (param "DIR")) (literal (param "EXE")) (subpath (param "LIB")) (subpath "/usr/lib") (subpath "/System/Library/Frameworks") (subpath "/System/Library/PrivateFrameworks") (literal "/dev/null") (literal "/dev/urandom") (literal "/dev/random"))
        """
        let proc=job.process, pipe=Pipe()
        proc.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        let flags:[String]
        switch p.program{case "python3": flags=["-I","-B","-S"];case "clang":flags=["-cc1","-fsyntax-only"];case "node":flags=["--no-warnings","--max-old-space-size=64","--openssl-config=/dev/null"]+(p.args.count==2 ? ["--check"]:[]);default:flags=["-parse"]}
        proc.arguments=["-D","EXE="+exe,"-D","DIR="+dir,"-D","LIB="+runtime,"-p",profile,exe]+flags+[entry]
        proc.environment=["HOME":dir,"TMPDIR":dir,"PATH":"/nonexistent","LANG":"C"]
        proc.currentDirectoryURL=URL(fileURLWithPath:dir)
        proc.standardInput=FileHandle.nullDevice;proc.standardOutput=pipe;proc.standardError=pipe
        try job.launch()
        defer{job.reap()}
        try pipe.fileHandleForWriting.close()
        let deadline=DispatchWorkItem{job.stop(.timeout)}
        DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now()+limit,execute:deadline)
        defer{deadline.cancel()}
        var result=Data()
        while let chunk=try pipe.fileHandleForReading.read(upToCount:8192),!chunk.isEmpty{
            try job.check()
            guard result.count+chunk.count<=65536 else{job.stop(.outputLimit);try job.check();throw wcError("输出超过 64 KiB，已停止")}
            result.append(chunk)
        }
        proc.waitUntilExit()
        try job.check()
        let output=String(decoding:result,as:UTF8.self).replacingOccurrences(of:dir,with:"<snapshot>")
        return "退出码 "+String(proc.terminationStatus)+"\n"+output
    }
}
