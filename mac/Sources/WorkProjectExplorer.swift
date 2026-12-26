import SwiftUI
import AppKit

struct WorkProjectExplorer: View {
    let root: URL
    let onInsert: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var files: SandboxedWorkFiles?
    @State private var directory = [String]()
    @State private var lines = [String]()
    @State private var filter = ""
    @State private var selection: String?
    @State private var preview = ""
    @State private var issue: String?
    @State private var truncated = false
    @State private var copied = false
    @AppStorage(DefaultFileOpener.preferenceKey) private var defaultAppPath=""
    @State private var showExternalConfirm=false
    @State private var externalRequested:String?
    @State private var externalApp:URL?

    static func entries(_ text: String) -> ([String], Bool) {
        let limit = "（列表已截断，请进一步缩小目录范围）"
        return (text.components(separatedBy: "\n").filter { !$0.isEmpty && $0 != limit && $0 != "（没有可显示的项目项）" }, text.hasSuffix(limit))
    }
    static func excerpt(_ text: String) -> String {
        String(text.prefix(12000)) + (text.count > 12000 ? "\n\n〔预览已截断〕" : "")
    }
    private var here: String { directory.isEmpty ? "." : directory.joined(separator: "/") }
    private func refresh() {
        selection = nil; preview = ""; issue = nil; copied = false; lines = []; truncated = false
        do {
            if files == nil { files = try SandboxedWorkFiles(root: root) }
            guard let files else { return }
            (lines, truncated) = Self.entries(try files.list(relative: here))
        } catch { issue = error.localizedDescription }
    }
    private func pick(_ item: String) {
        if item.hasSuffix("/") {
            directory.append(String(item.dropLast())); filter = ""; refresh(); return
        }
        selection = nil; preview = ""; issue = nil; copied = false
        let path = (directory + [item]).joined(separator: "/")
        do {
            guard let files else { return }
            // The list already came from the isolated sandbox; validate an exact
            // listed ordinary document before offering an external open action.
            do {preview=Self.excerpt(try files.read(relative:path));selection=path}
            catch {
                _=try DefaultFileOpener.file(root:root,relative:path,listed:lines)
                selection=path;issue="此文件无法在内置文本预览器显示，可用默认应用打开。"
            }
        } catch { issue = error.localizedDescription }
    }
    private func requestExternal(){
        do {
            guard let selected=selection,let files else{return}
            let entries=Self.entries(try files.list(relative:here)).0
            let url=try DefaultFileOpener.file(root:root,relative:selected,listed:entries)
            let app=try DefaultFileOpener.target(for:url,preferred:defaultAppPath)
            externalRequested=selected;externalApp=app;showExternalConfirm=true
        } catch {issue=error.localizedDescription}
    }
    private func openExternal(){
        defer{externalRequested=nil;externalApp=nil}
        do{
            guard let requested=externalRequested,requested==selection,let app=externalApp,let files else{return}
            let entries=Self.entries(try files.list(relative:here)).0
            let url=try DefaultFileOpener.file(root:root,relative:requested,listed:entries)
            guard try DefaultFileOpener.target(for:url,preferred:defaultAppPath)==app else{throw WorkFileFailure.conflict}
            NSWorkspace.shared.open([url],withApplicationAt:app,configuration:.init()){_,error in
                if let error{DispatchQueue.main.async{issue=error.localizedDescription}}
            }
        }catch{issue=error.localizedDescription}
    }
    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Label("项目文件", systemImage: "folder").font(.headline)
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Button { if !directory.isEmpty { directory.removeLast(); filter = ""; refresh() } } label: { Image(systemName: "chevron.left") }.disabled(directory.isEmpty).help("返回上级目录")
                Text(([root.lastPathComponent] + directory).joined(separator: " / ")).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button { refresh() } label: { Image(systemName: "arrow.clockwise") }.help("刷新当前目录")
            }
            HSplitView {
                VStack(alignment: .leading) {
                    TextField("筛选当前目录", text: $filter)
                    List {
                        ForEach(lines.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }, id: \.self) { name in
                            Button { pick(name) } label: {
                                Label(name, systemImage: name.hasSuffix("/") ? "folder" : "doc.text").lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(name.hasSuffix("（超过文件大小上限）"))
                        }
                    }
                    if truncated { Text("目录列表已截断").font(.caption) }
                }.padding(.trailing, 6).frame(minWidth: 175)
                VStack(alignment: .leading) {
                    if let issue { Text(issue).foregroundStyle(.secondary) }
                    else if let selection {
                        Text(selection).font(.headline).lineLimit(1).truncationMode(.middle)
                        ScrollView { Text(verbatim: preview.isEmpty ? "（空文件）" : preview).font(.system(.body, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    } else { Text("选择文本文件以在本机预览").foregroundStyle(.secondary) }
                    Spacer()
                }.padding(8).frame(minWidth: 240, maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("仅浏览所选工作区").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("用默认应用打开…"){requestExternal()}.disabled(selection.map{!DefaultFileOpener.nonExecutableDocuments.contains(($0 as NSString).pathExtension.lowercased())} ?? true)
                Button(copied ? "已复制" : "复制路径") { if let selection { NSPasteboard.general.clearContents(); copied = NSPasteboard.general.setString(selection, forType: .string) } }.disabled(selection == nil)
                Button("插入相对路径") { if let selection { onInsert(selection); dismiss() } }.disabled(selection == nil)
            }
        }.buttonBorderShape(.capsule).padding(18).frame(minWidth: 540, idealWidth: 690, minHeight: 370, idealHeight: 470).onAppear { refresh() }
        .alert("使用外部应用打开文件？",isPresented:$showExternalConfirm){
            Button("取消",role:.cancel){externalRequested=nil;externalApp=nil}
            Button("打开"){openExternal()}
        } message:{Text((externalRequested ?? "")+" → "+(externalApp.map(DefaultFileOpener.display) ?? "")+"\n外部应用不受 VirtualChat 文件沙箱限制。") }
    }
}
