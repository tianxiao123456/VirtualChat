import SwiftUI
import AppKit
import Darwin

struct DefaultWorkspaceError: LocalizedError {
    let message:String
    var errorDescription:String? {message}
}
@MainActor final class DefaultWorkspaceSettings:ObservableObject {
    @Published private(set) var location:URL
    let builtIn:URL
    private let home:URL
    private let defaults:UserDefaults
    private let key="default-workspace-path-v1"
    init(defaults:UserDefaults?=nil,home:URL=FileManager.default.homeDirectoryForCurrentUser) {
        let suite=(Bundle.main.bundleIdentifier ?? "org.virtualchat.app.unbundled")+".work-only"
        self.defaults=defaults ?? UserDefaults(suiteName:suite) ?? .standard
        self.home=home.standardizedFileURL.resolvingSymlinksInPath()
        builtIn=self.home.appendingPathComponent("VirtualChat Workspace",isDirectory:true)
        location=self.defaults.string(forKey:key).map{URL(fileURLWithPath:$0,isDirectory:true)} ?? builtIn
    }
    static func validated(_ path:URL,home:URL=FileManager.default.homeDirectoryForCurrentUser) throws ->URL {
        let canonical=path.standardizedFileURL.resolvingSymlinksInPath(), base=home.standardizedFileURL.resolvingSymlinksInPath()
        let exact=["/","/Users","/Volumes",base.path,base.appendingPathComponent("Desktop").path,base.appendingPathComponent("Documents").path,base.appendingPathComponent("Downloads").path]
        let forbidden=["/System","/Library","/Applications","/private","/usr","/etc","/bin","/sbin","/dev","/var",base.appendingPathComponent("Library").path,base.appendingPathComponent(".ssh").path,base.appendingPathComponent(".gnupg").path]
        guard path.isFileURL,!exact.contains(canonical.path),!forbidden.contains(where:{canonical.path==$0 || canonical.path.hasPrefix($0+"/")}),
              canonical.pathComponents.count>=3,canonical.pathComponents.last?.hasPrefix(".") != true,
              !canonical.pathComponents.contains(where:{$0.hasPrefix(".") && $0 != "."}),
              canonical.path != base.path && !base.path.hasPrefix(canonical.path+"/") else {
            throw DefaultWorkspaceError(message:"请选择具体的工作目录，而不是账户、系统、隐藏目录或整个文档目录。")
        }
        var s=stat()
        guard stat(canonical.path,&s)==0,(s.st_mode & S_IFMT)==S_IFDIR,access(canonical.path,R_OK|W_OK|X_OK)==0 else {
            throw DefaultWorkspaceError(message:"工作目录不存在或没有读写权限。请重新选择。")
        }
        return canonical
    }
    func resolve() throws ->URL {
        if location.standardizedFileURL.path == builtIn.path {
            var s=stat()
            if lstat(builtIn.path,&s) != 0 {
                guard errno == ENOENT, mkdir(builtIn.path,0o700)==0 else {throw DefaultWorkspaceError(message:"不能创建专用默认工作目录。")}
            }
            guard lstat(builtIn.path,&s)==0,(s.st_mode & S_IFMT)==S_IFDIR,s.st_uid==getuid(), s.st_mode & 0o077==0 else {
                throw DefaultWorkspaceError(message:"专用默认工作目录已存在但权限或类型不安全。请在设置中选择其他具体目录。")
            }
        }
        let p=try Self.validated(location,home:home)
        // Do not allow a changed symlink to silently redirect a previously selected folder.
        guard p.path == location.standardizedFileURL.path else {throw DefaultWorkspaceError(message:"默认工作区路径已被重定向，请重新选择。")}
        return p
    }
    func setLocation(_ path:URL)throws {
        let candidate=try Self.validated(path,home:home)
        defaults.set(candidate.path,forKey:key);location=candidate
    }
    func reset() throws {
        let previous=location;location=builtIn
        do {_=try resolve(); defaults.removeObject(forKey:key)}
        catch {location=previous;throw error}
    }
    func chooseFolder()throws {
        let panel=NSOpenPanel()
        panel.title="选择默认工作区";panel.prompt="设为默认工作区"
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else{return}
        try setLocation(url)
    }
}
struct DefaultWorkspaceSettingsView:View {
    @ObservedObject var settings: DefaultWorkspaceSettings
    var onChange:()->Void={}
    @State private var error=""
    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            Text("默认工作区").font(.headline)
            Text(verbatim:settings.location.path).font(.caption).textSelection(.enabled)
            Text("没有打开项目时使用此目录。独立文件沙箱及权限确认仍有效；不会自动扫描目录。").font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("选择文件夹…"){change{try settings.chooseFolder()}}
                Button("恢复默认"){change{try settings.reset()}}
            }.buttonBorderShape(.capsule)
            if !error.isEmpty {Text(error).font(.caption).foregroundStyle(.red)}
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    private func change(_ action:()throws->Void) {
        do {let previous=settings.location;try action();error="";if previous != settings.location {onChange()}}
        catch {self.error=error.localizedDescription}
    }
}
