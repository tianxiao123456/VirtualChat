import Foundation
import Darwin
import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct WorkSkillEntry:Codable,Identifiable,Equatable {
    var id=UUID()
    let name:String,description:String,document:String
    var enabled=false
}
@MainActor final class WorkSkillStore:ObservableObject {
    @Published private(set) var entries:[WorkSkillEntry]=[]
    @Published private(set) var issue:String?
    private let directory:URL
    private var file:URL{directory.appendingPathComponent("skills.json")}
    init(directory:URL?=nil){
        let bundle=Bundle.main.bundleIdentifier ?? "VirtualChat"
        self.directory=directory ?? FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent(bundle+"/ImportedSkills",isDirectory:true)
        if FileManager.default.fileExists(atPath:file.path){
            do{let bytes=try Data(contentsOf:file);guard bytes.count<=4*1024*1024 else{throw WorkPluginFailure("技能配置过大。")};entries=try JSONDecoder().decode([WorkSkillEntry].self,from:bytes)}catch{issue="技能配置无法读取，原文件未覆盖。"}
        }
    }
    private func save(_ next:[WorkSkillEntry])throws {
        guard issue==nil,next.count<=100 else{throw WorkPluginFailure("技能配置不可写或数量过多。")}
        let fm=FileManager.default;try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let data=try JSONEncoder().encode(next);guard data.count<=4*1024*1024 else{throw WorkPluginFailure("技能配置过大。")}
        let temp=directory.appendingPathComponent(".skill-"+UUID().uuidString)
        guard fm.createFile(atPath:temp.path,contents:data,attributes:[.posixPermissions:0o600]) else{throw WorkPluginFailure("无法保存技能。")}
        defer{try? fm.removeItem(at:temp)}
        guard Darwin.rename(temp.path,file.path)==0 else{throw WorkPluginFailure("无法安全替换技能配置。")};entries=next
    }
    func add(from selected:URL)throws {
        guard selected.isFileURL else{throw WorkPluginFailure("请选择本机 SKILL.md。")}
        let initial=try selected.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey]);guard initial.isSymbolicLink != true else{throw WorkPluginFailure("不能导入软链接。")}
        let url=initial.isDirectory==true ? selected.appendingPathComponent("SKILL.md"):selected
        guard url.lastPathComponent.lowercased()=="skill.md",let info=try? url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),info.isRegularFile==true,info.isSymbolicLink != true,(info.fileSize ?? Int.max)<=32*1024 else{throw WorkPluginFailure("请选择普通 SKILL.md 文件，大小最多 32 KiB。")}
        let bytes=try Data(contentsOf:url);guard bytes.count<=32*1024,let text=String(data:bytes,encoding:.utf8),!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,!text.contains("\0") else{throw WorkPluginFailure("技能不是有效 UTF-8 文本。")}
        var name=url.deletingLastPathComponent().lastPathComponent,description="本机导入的技能"
        let lines=text.components(separatedBy:.newlines)
        if lines.first=="---",let end=lines.dropFirst().firstIndex(of:"---"){
            for line in lines[1..<end] {
                if line.hasPrefix("name:"){name=String(line.dropFirst(5)).trimmingCharacters(in:.whitespacesAndNewlines)}
                if line.hasPrefix("description:"){description=String(line.dropFirst(12)).trimmingCharacters(in:.whitespacesAndNewlines)}
            }
        }
        name=String(name.prefix(100));description=String(description.prefix(400))
        guard !name.isEmpty,!entries.contains(where:{$0.name==name && $0.document==text}) else{throw WorkPluginFailure("该技能已导入或名称无效。")}
        try save(entries+[.init(name:name,description:description,document:text)])
    }
    func enable(_ id:UUID,_ enabled:Bool)throws {
        var next=entries;guard let i=next.firstIndex(where:{$0.id==id}) else{throw WorkPluginFailure("技能不存在。")}
        next[i].enabled=enabled;guard next.filter(\.enabled).count<=24 else{throw WorkPluginFailure("最多同时启用 24 个技能。")};try save(next)
    }
    func remove(_ id:UUID)throws{try save(entries.filter{$0.id != id})}
    func enabled(_ id:String)->WorkSkillEntry? {guard let uuid=UUID(uuidString:id) else{return nil};return entries.first{$0.id==uuid && $0.enabled}}
    func catalogForModel()->String {
        let rows=entries.filter(\.enabled).map{["skillID":$0.id.uuidString,"name":$0.name,"description":$0.description]}
        guard let data=try? JSONSerialization.data(withJSONObject:rows,options:[.sortedKeys]) else{return "[]"};return String(decoding:data,as:UTF8.self)
    }
}
struct WorkSkillManagerView:View {
    @ObservedObject var store:WorkSkillStore
    @State private var search=""
    @State private var error=""
    @State private var showAuthorize=false
    @State private var showRemove=false
    @State private var inspecting:WorkSkillEntry?
    @State private var removing:WorkSkillEntry?
    @State private var authorizing:WorkSkillEntry?
    private func report(_ f:()throws->Void){do{try f();error=""}catch{self.error=error.localizedDescription}}
    var body:some View {
        VStack(alignment:.leading,spacing:14){
            HStack{VStack(alignment:.leading,spacing:3){Text("技能").font(.title2.bold());Text("导入并管理工作流程说明").font(.caption).foregroundStyle(.secondary)};Spacer();Button("导入技能…"){
                let panel=NSOpenPanel();panel.title="选择 SKILL.md 或技能文件夹";panel.canChooseDirectories=true;panel.canChooseFiles=true;panel.allowsMultipleSelection=false
                if panel.runModal() == .OK,let url=panel.url{report{try store.add(from:url)}}
            }.buttonStyle(.bordered).buttonBorderShape(.capsule)}
            TextField("搜索技能",text:$search).textFieldStyle(.roundedBorder).frame(maxWidth:280)
            if let issue=store.issue{Text(issue).foregroundStyle(.red)}
            if !error.isEmpty{Text(error).font(.caption).foregroundStyle(.red)}
            ScrollView{LazyVStack(alignment:.leading,spacing:10){
                if store.entries.isEmpty {
                    VStack(alignment:.leading,spacing:9){Image(systemName:"sparkles.rectangle.stack").font(.title2).foregroundStyle(.secondary);Text("尚未导入技能").font(.headline);Text("可选择现有 Codex 技能文件夹或 SKILL.md。只导入说明，不会自动执行脚本或访问文件夹外的资源。").font(.callout).foregroundStyle(.secondary)}.padding(16).frame(maxWidth:.infinity,alignment:.leading).modifier(StudioContentPanel())
                }
                ForEach(store.entries.filter{search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.description.localizedCaseInsensitiveContains(search)}){entry in
                    HStack(spacing:12){Image(systemName:"sparkles.rectangle.stack").font(.title3).frame(width:42,height:42).background(.quaternary,in:RoundedRectangle(cornerRadius:12));VStack(alignment:.leading){Text(verbatim:entry.name).font(.headline);Text(verbatim:entry.description).font(.caption).foregroundStyle(.secondary).lineLimit(2)};Spacer();Button("查看"){inspecting=entry}.buttonStyle(.plain);Toggle("启用",isOn:Binding(get:{entry.enabled},set:{on in if on{authorizing=entry;showAuthorize=true}else{report{try store.enable(entry.id,false)}}})).toggleStyle(.switch).controlSize(.small);Button(role:.destructive){removing=entry;showRemove=true}label:{Image(systemName:"trash")}.buttonStyle(.plain).accessibilityLabel("移除技能")}
                        .padding(12).modifier(StudioContentPanel())
                }
            }}
        }.padding(22).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .sheet(item:$inspecting){entry in VStack(alignment:.leading,spacing:10){HStack{Text(verbatim:entry.name).font(.title2.bold());Spacer();Button("完成"){inspecting=nil}};ScrollView{Text(verbatim:entry.document).font(.system(.body,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}}.padding(22).frame(width:620,height:450)}
        .alert("启用这个技能？",isPresented:$showAuthorize){
            Button("取消",role:.cancel){authorizing=nil};Button("启用"){if let entry=authorizing{report{try store.enable(entry.id,true)}}}
        }message:{Text("技能名称和概要会随工作请求发送给选定 API；模型按需申请读取完整说明并再次确认发送。技能不能改变工作区或系统权限。")}
        .alert("移除导入的技能？",isPresented:$showRemove){
            Button("取消",role:.cancel){};Button("移除",role:.destructive){if let entry=removing{report{try store.remove(entry.id)}}}
        }message:{Text("仅移除本机应用中导入的副本，不删除原始 SKILL.md 或文件夹。")}
    }
}
struct WorkExtensionsView:View {
    @ObservedObject var plugins:WorkPluginStore
    @ObservedObject var skills:WorkSkillStore
    let locked:Bool
    @State private var selection=0
    var body:some View {
        VStack(spacing:0){
            HStack(spacing:16){
                ForEach(Array([(0,"插件","puzzlepiece.extension"),(1,"技能","sparkles.rectangle.stack")]),id:\.0){item in
                    Button{selection=item.0}label:{Label(LocalizedStringKey(item.1),systemImage:item.2).font(.callout.weight(selection==item.0 ? .semibold:.regular)).padding(.horizontal,13).padding(.vertical,8).background(selection==item.0 ? Color.accentColor.opacity(0.12):Color.clear,in:Capsule())}.buttonStyle(.plain)
                };Spacer()
            }.padding(.horizontal,22).padding(.vertical,12)
            Divider()
            if locked {Text("工作任务运行期间暂不能修改扩展配置。").font(.caption).foregroundStyle(.secondary).padding(.top,10)}
            Group{if selection==0{WorkPluginManagerView(store:plugins)}else{WorkSkillManagerView(store:skills)}}.disabled(locked)
        }
    }
}
