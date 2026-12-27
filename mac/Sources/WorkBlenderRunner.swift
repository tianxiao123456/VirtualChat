import Foundation
import Darwin
import CryptoKit

private func blenderError(_ s:String)->NSError { NSError(domain:"VirtualChat.Blender",code:1,userInfo:[NSLocalizedDescriptionKey:s]) }
private func blenderCanonical(_ u:URL)throws->URL{guard let p=realpath(u.path,nil) else{throw blenderError("路径不存在")};defer{free(p)};return URL(fileURLWithPath:String(cString:p))}
struct WorkBlenderProposal: Identifiable, Sendable {
    let id: UUID
    let script:String, blend:String?, summary:String
    fileprivate let source:Data, blendDigest:SHA256.Digest?, owner:UUID
}
private final class BlenderJob: @unchecked Sendable {
    let lock=NSLock(), p=Process()
    var cancelled=false
    func stop() {lock.lock(); defer{lock.unlock()}; cancelled=true; if p.isRunning {kill(p.processIdentifier,SIGKILL)}}
    func launch() throws {lock.lock(); defer{lock.unlock()}; guard !cancelled else{throw CancellationError()};try p.run()}
}
final class WorkBlenderRunner: @unchecked Sendable {
    let root:URL
    private let exe:URL, bundle:URL, owner=UUID()
    private let lock=NSLock()
    private var used=Set<UUID>()
    init(root:URL) throws {
        self.root=try blenderCanonical(root)
        let home=FileManager.default.homeDirectoryForCurrentUser
        let privateHome = try blenderCanonical(home)
        let forbidden = ["/", "/Applications", "/System", "/Library", "/Users", "/Volumes", "/private", "/private/tmp", "/private/var", privateHome.path, privateHome.appendingPathComponent("Library").path]
        guard !forbidden.contains(self.root.path), !privateHome.path.hasPrefix(self.root.path + "/"), FileManager.default.isExecutableFile(atPath:"/usr/bin/sandbox-exec") else {throw blenderError("请选择单独的项目文件夹，且系统必须支持进程隔离。")}
        let choices=[Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Blender.app"),URL(fileURLWithPath:"/Applications/Blender.app"),home.appendingPathComponent("Applications/Blender.app")]
        guard let b=choices.first(where:{FileManager.default.isExecutableFile(atPath:$0.appendingPathComponent("Contents/MacOS/Blender").path)}) else {throw blenderError("未找到 Blender 运行时。")}
        bundle=b.resolvingSymlinksInPath();exe=bundle.appendingPathComponent("Contents/MacOS/Blender")
        guard !bundle.path.hasPrefix(self.root.path+"/"),bundle.path != self.root.path else { throw blenderError("工作区不能包含运行时。") }
    }
    // Resolve relative components using directory descriptors: traversal never follows a symlink.
    private func read(_ path:String,_ ext:String,_ limit:Int) throws->Data {
        let parts=path.components(separatedBy:"/")
        guard path.utf8.count<4096,!path.utf8.contains(0),parts.allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}),path.lowercased().hasSuffix("."+ext) else {throw blenderError("需要项目内相对路径："+ext)}
        var fd=open(root.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw blenderError("工作区无法打开")};defer{close(fd)}
        for (i,part) in parts.enumerated(){let next=openat(fd,part,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK|(i==parts.count-1 ? 0:O_DIRECTORY));guard next>=0 else{throw blenderError("文件不存在或路径含符号链接")};close(fd);fd=next}
        var st=stat();guard fstat(fd,&st)==0,st.st_mode&S_IFMT==S_IFREG,st.st_nlink==1,st.st_size<=limit else{throw blenderError("输入文件类型或大小不合规")}
        let h=FileHandle(fileDescriptor:fd,closeOnDealloc:false);var data=Data()
        while let chunk=try h.read(upToCount:min(65536,limit+1-data.count)),!chunk.isEmpty{data.append(chunk);guard data.count<=limit else{throw blenderError("文件过大")}}
        return data
    }
    func prepare(script:String,blend:String?=nil)throws->WorkBlenderProposal{
        let src=try read(script,"py",32*1024)
        guard let body=String(data:src,encoding:.utf8) else{throw blenderError("脚本不是 UTF-8 文本")}
        let hash=try blend.map{SHA256.hash(data:try read($0,"blend",128*1024*1024))}
        return .init(id:UUID(),script:script,blend:blend,summary:"运行 Blender（无网络，可能覆盖所选项目内的文件）\n输入："+(blend ?? "空场景")+"\n脚本："+script+"\n"+body,source:src,blendDigest:hash,owner:owner)
    }
    private func consume(_ q:WorkBlenderProposal)->Bool{lock.lock();defer{lock.unlock()};return q.owner==owner && used.insert(q.id).inserted}
    static let profile="""
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal (param "EXE")))
    (allow sysctl-read)
    (allow iokit-open (iokit-user-client-class "IOSurfaceRootUserClient") (iokit-user-client-class "AGXDeviceUserClient"))
    (allow file-read-metadata (path-ancestors (param "PROJ")) (path-ancestors (param "TEMP")) (path-ancestors (param "APP")) (literal "/tmp") (literal "/var") (literal "/etc"))
    (allow file-read* (subpath "/System/Library") (subpath "/usr/lib") (subpath (param "APP")) (literal "/dev/random") (literal "/dev/urandom") (literal "/dev/null") (literal "/dev/zero"))
    (allow file-read* file-write* (subpath (param "PROJ")) (subpath (param "TEMP")))
    (deny file-link)
    """
    func execute(_ q:WorkBlenderProposal) async throws->String{
        guard consume(q) else{throw blenderError("提案无效或已使用")}
        let job=BlenderJob()
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{(cont:CheckedContinuation<String,Error>) in
                DispatchQueue.global(qos:.userInitiated).async{
                    do{cont.resume(returning:try self.run(q,job))}catch{cont.resume(throwing:error)}
                }
            }
        },onCancel:{job.stop()})
    }
    private func run(_ q:WorkBlenderProposal,_ j:BlenderJob)throws->String{
        guard try read(q.script,"py",32768)==q.source else{throw blenderError("脚本已更改，请重新审批")}
        let tmp=try blenderCanonical(FileManager.default.temporaryDirectory).appendingPathComponent("virtualchat-blender-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:tmp)}
        let py=tmp.appendingPathComponent("approved.py");try q.source.write(to:py)
        var args=["-D","EXE="+exe.path,"-D","APP="+bundle.path,"-D","PROJ="+root.path,"-D","TEMP="+tmp.path,"-p",Self.profile,exe.path,"--background","--factory-startup","--disable-autoexec","--threads","2"]
        if let b=q.blend{let data=try read(b,"blend",128*1024*1024);guard SHA256.hash(data:data)==q.blendDigest else{throw blenderError("场景已更改，请重新审批")};let file=tmp.appendingPathComponent("input.blend");try data.write(to:file);args.append(file.path)}
        args += ["--python-exit-code","7","--python",py.path]
        let p=j.p,pipe=Pipe()
        p.executableURL=URL(fileURLWithPath:"/usr/bin/sandbox-exec");p.arguments=args;p.currentDirectoryURL=root
        p.environment=["USER":"virtualchat","LOGNAME":"virtualchat","HOME":tmp.path,"TMPDIR":tmp.path+"/","LANG":"en_US.UTF-8","PATH":"","PYTHONNOUSERSITE":"1","BLENDER_USER_RESOURCES":tmp.path,"VIRTUALCHAT_WORKSPACE":root.path]
        p.standardInput=FileHandle.nullDevice;p.standardOutput=pipe;p.standardError=pipe
        try j.launch()
        // Every failure, including unexpected pipe errors, reaps our child.
        defer{if p.isRunning{j.stop()};p.waitUntilExit()}
        try pipe.fileHandleForWriting.close()
        let timer=DispatchWorkItem{j.stop()};DispatchQueue.global().asyncAfter(deadline:.now()+120,execute:timer);defer{timer.cancel()}
        var buf=Data(),size=0
        while let data=try pipe.fileHandleForReading.read(upToCount:8192),!data.isEmpty{size+=data.count;buf.append(data.prefix(max(0,16384-buf.count)));if size>1024*1024{j.stop();break}}
        p.waitUntilExit()
        let out=String(decoding:buf,as:UTF8.self)
        guard p.terminationReason == .exit,p.terminationStatus==0 else{throw blenderError("Blender 失败（退出码 \(p.terminationStatus)，可能超时或被取消）\n"+out)}
        return "Blender 已结束（退出码 0）\n"+out
    }
}
