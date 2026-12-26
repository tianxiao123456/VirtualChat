import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// App-local, user-selected external opener. It never changes LaunchServices
/// associations or lets a model launch an arbitrary app.
enum DefaultFileOpener {
    static let preferenceKey="studio.defaultFileApplication.v1"
    static let nonExecutableDocuments:Set<String>=["txt","md","rtf","pdf","json","yaml","yml","csv","swift","py","js","ts","jsx","tsx","html","css","xml","c","cpp","h","hpp","java","rs","go","toml","ini","log","png","jpg","jpeg","gif","webp","tiff","wav","mp3","mp4","mov","blend","docx","xlsx","pptx","svg"]
    static func app(_ path:String)->URL? {
        guard !path.isEmpty else{return nil}
        let url=URL(fileURLWithPath:path).standardizedFileURL.resolvingSymlinksInPath()
        guard url.pathExtension.lowercased()=="app",let bundle=Bundle(url:url),let executable=bundle.executableURL,
              FileManager.default.isExecutableFile(atPath:executable.path),bundle.bundleIdentifier != nil else{return nil}
        return url
    }
    static func display(_ url:URL)->String {Bundle(url:url)?.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String ?? url.deletingPathExtension().lastPathComponent}
    static func file(root:URL,relative:String,listed:[String])throws->URL {
        let pieces=relative.split(separator:"/",omittingEmptySubsequences:false)
        guard !pieces.isEmpty,pieces.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") && !$0.contains("\\") && !$0.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) }),
              let leaf=pieces.last,listed.contains(String(leaf)) else{throw WorkFileFailure.forbidden}
        let folder=root.standardizedFileURL.resolvingSymlinksInPath()
        let url=folder.appendingPathComponent(relative).standardizedFileURL
        guard url.path.hasPrefix(folder.path+"/"),url.resolvingSymlinksInPath().path==url.path,
              nonExecutableDocuments.contains(url.pathExtension.lowercased()),let attrs=try? FileManager.default.attributesOfItem(atPath:url.path),
              attrs[.type] as? FileAttributeType == .typeRegular,(attrs[.referenceCount] as? NSNumber)?.intValue==1 else{throw WorkFileFailure.forbidden}
        return url
    }
    @MainActor static func target(for document:URL,preferred:String)throws->URL {
        let result:URL?
        if preferred.isEmpty{result=NSWorkspace.shared.urlForApplication(toOpen:document)}else{result=app(preferred)}
        guard let url=result,let id=Bundle(url:url)?.bundleIdentifier,
              !["com.apple.Terminal","com.googlecode.iterm2","com.apple.installer","com.apple.ScriptEditor2"].contains(id) else {
            throw WSWire.failure("没有可用的普通文件打开应用，请在通用设置中选择编辑器或查看器。")
        }
        return url
    }
}
struct DefaultFileOpenerSettingsView:View {
    @AppStorage(DefaultFileOpener.preferenceKey) private var path=""
    @State private var issue=""
    var body:some View {
        Section("默认文件打开应用") {
            HStack{
                Label(path.isEmpty ? "跟随系统默认":(DefaultFileOpener.app(path).map(DefaultFileOpener.display) ?? "所选应用已不可用"),systemImage:"app")
                Spacer()
                Button("选择应用…"){
                    let panel=NSOpenPanel();panel.title="选择默认文件打开应用";panel.prompt="选择应用";panel.directoryURL=URL(fileURLWithPath:"/Applications");panel.canChooseDirectories=false;panel.canChooseFiles=true;panel.allowsMultipleSelection=false;panel.treatsFilePackagesAsDirectories=false;panel.allowedContentTypes=[.applicationBundle]
                    guard panel.runModal() == .OK,let url=panel.url else{return}
                    guard let app=DefaultFileOpener.app(url.path) else{issue="请选择可运行的应用程序。";return}
                    path=app.path;issue=""
                }
                if !path.isEmpty{Button("恢复默认"){path="";issue=""}}
            }
            if !issue.isEmpty{Text(issue).font(.caption).foregroundStyle(.secondary)}
            Text("从项目文件浏览器手动打开文件时使用此应用。不改变 macOS 全局文件关联；外部应用不受 VirtualChat 文件沙箱限制。")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
