import Foundation
import Darwin
struct SandboxedFileProposal: Identifiable, Sendable {
    let id:UUID, relativePath:String, oldContent:String?, newContent:String, originalHash:String?, summary:String
}
final class SandboxedWorkFiles: @unchecked Sendable {
    let root: URL
    private let proc = Process(), input = Pipe(), output = Pipe(), lock = NSLock()
    static let profile = """
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal (param "HELPER")))
    (allow file-read-metadata (path-ancestors (param "PROJECT")) (path-ancestors (param "BACKUP")) (path-ancestors (param "HELPER")) (literal "/tmp") (literal "/var") (literal "/etc"))
    (allow sysctl-read)
    (allow file-read* (subpath "/System/Library/Frameworks") (subpath "/System/Library/PrivateFrameworks") (subpath "/usr/lib") (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/null") (literal (param "HELPER")))
    (allow file-read* file-write* (subpath (param "PROJECT")) (subpath (param "BACKUP")))
    """
    convenience init(root:URL) throws {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/VirtualChatWorkFileHelper")
        let base = try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:false).appendingPathComponent(Bundle.main.bundleIdentifier ?? "org.virtualchat.app.unbundled").appendingPathComponent("WorkFileBackups")
        try self.init(root:root,helper:helper,backup:base)
    }
    init(root:URL,helper:URL,backup:URL) throws {
        self.root = root.standardizedFileURL
        let dir = self.root.resolvingSymlinksInPath(), helper = helper.resolvingSymlinksInPath()
        let backupPath = backup.standardizedFileURL
        guard backupPath.resolvingSymlinksInPath().path == backupPath.path,
              !backupPath.path.hasPrefix(dir.path + "/"), backupPath.path != dir.path,
              !dir.path.hasPrefix(backupPath.path + "/") else { throw WSWire.failure("恢复目录不能与工作区重叠") }
        try FileManager.default.createDirectory(at:backupPath,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var s = stat()
        guard lstat(backupPath.path,&s) == 0, (s.st_mode & S_IFMT) == S_IFDIR, s.st_uid == getuid(), s.st_mode & 0o077 == 0 else {throw WSWire.failure("恢复目录权限异常")}
        func canonical(_ path:String) throws -> String { guard let rp = realpath(path,nil) else {throw WSWire.failure("隔离路径不存在")}; defer{free(rp)}; return String(cString:rp) }
        let actualDir = try canonical(dir.path), actualBackup = try canonical(backupPath.path), actualHelper = try canonical(helper.path)
        proc.executableURL = URL(fileURLWithPath:"/usr/bin/sandbox-exec")
        proc.arguments = ["-D","PROJECT="+actualDir,"-D","BACKUP="+actualBackup,"-D","HELPER="+actualHelper,"-p",Self.profile,actualHelper,self.root.path,backupPath.path]
        proc.environment = ["HOME":FileManager.default.homeDirectoryForCurrentUser.path,"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8"]
        proc.currentDirectoryURL = URL(fileURLWithPath:"/")
        proc.standardInput=input; proc.standardOutput=output; proc.standardError=FileHandle.nullDevice
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {throw WSWire.failure("无法保护隔离通信，工作区操作已禁用")}
        try proc.run()
        let bootDeadline = Self.watch(proc); defer {bootDeadline.cancel()}
        do { guard try WSWire.receive(output.fileHandleForReading)["ready"] == "1" else {throw WSWire.failure("隔离未就绪")} }
        catch { if proc.isRunning {proc.terminate()}; throw WSWire.failure("文件隔离进程未能启动，工作区操作已禁用") }
    }
    // A stalled filesystem or unresponsive worker must not hang the app indefinitely.
    private static func watch(_ p:Process) -> DispatchWorkItem {
        let item = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline:.now()+10,execute:item); return item
    }
    deinit {try? input.fileHandleForWriting.close(); if proc.isRunning {proc.terminate()} }
    private func call(_ q:[String:String]) throws -> [String:String] {
        lock.lock(); defer{lock.unlock()}
        guard proc.isRunning else {throw WSWire.failure("隔离进程已退出，请重新选择工作区")}
        let deadline = Self.watch(proc); defer {deadline.cancel()}
        try WSWire.send(q,input.fileHandleForWriting)
        let r = try WSWire.receive(output.fileHandleForReading)
        if let e = r["error"] {throw WSWire.failure(e)}
        return r
    }
    func list(relative:String=".") throws -> String {try call(["op":"list","path":relative])["value"] ?? ""}
    func read(relative:String) throws -> String {try call(["op":"read","path":relative])["value"] ?? ""}
    func prepareWrite(relative:String,content:String) throws -> SandboxedFileProposal {
        let r = try call(["op":"prepare","path":relative,"content":content])
        guard let id=UUID(uuidString:r["id"] ?? ""),let path=r["path"],let summary=r["summary"] else {throw WSWire.failure("无效提案")}
        return .init(id:id,relativePath:path,oldContent:r["old"],newContent:content,originalHash:r["hash"],summary:summary)
    }
    func apply(_ p:SandboxedFileProposal) throws -> String {try call(["op":"apply","id":p.id.uuidString])["value"] ?? ""}
}
