import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct ConversationFileReference: Hashable, Identifiable {
    let path: String
    let line: Int?
    var id: String { path + "#" + String(line ?? 0) }
    static func parse(_ text: String, root: URL) -> [Self] {
        let pattern = #"(?:\]\(([^)\r\n]{1,600})\)|`([^`\r\n]{1,600})`|(?:^|\s)((?:\.?/?[\p{L}\p{N}_-]+/)+[\p{L}\p{N}_.-]+(?::[0-9]+(?::[0-9]+)?)?))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let src = String(text.prefix(100_000)) as NSString
        var seen = Set<Self>(), out = [Self]()
        for match in regex.matches(in: src as String, range: NSRange(location:0,length:src.length)) {
            guard out.count < 16 else { break }
            for i in 1..<match.numberOfRanges where match.range(at:i).location != NSNotFound {
                let raw = src.substring(with:match.range(at:i))
                if let item = reference(raw,root:root), seen.insert(item).inserted {out.append(item)}
            }
        }
        return out
    }
    static func reference(_ raw:String,root:URL)->Self? {
        var value = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        var line: Int?
        if let re = try? NSRegularExpression(pattern:#"(?::|#L)([0-9]{1,7})(?::[0-9]+)?$"#),
           let m = re.firstMatch(in:value,range:NSRange(value.startIndex...,in:value)),
           let whole=Range(m.range,in:value), let digits=Range(m.range(at:1),in:value) {
            line=Int(value[digits]);value.removeSubrange(whole)
        }
        if value.hasPrefix("file://") {
            guard let u=URL(string:value),u.isFileURL,(u.host ?? "").isEmpty || u.host=="localhost" else{return nil}
            value=u.path
        } else if value.contains("://") {return nil}
        value=value.removingPercentEncoding ?? value
        let canonical=root.standardizedFileURL.resolvingSymlinksInPath().path
        if value.hasPrefix("/") {
            guard value.hasPrefix(canonical+"/") else{return nil}
            value=String(value.dropFirst(canonical.count+1))
        }
        if value.hasPrefix("./"){value=String(value.dropFirst(2))}
        let parts=value.split(separator:"/",omittingEmptySubsequences:false)
        guard !parts.isEmpty, value.utf8.count<=600, !value.contains("\\"), !value.contains("?"),
              !value.contains("#"), !value.contains(where:{$0.isNewline || $0.isASCII && $0.asciiValue!<32}),
              parts.allSatisfy({!$0.isEmpty && !$0.hasPrefix(".")}),
              let last=parts.last, last.contains(".") || ["Makefile","Dockerfile","LICENSE","README"].contains(String(last)),
              !value.hasPrefix("~") else{return nil}
        return Self(path:value,line:line.flatMap{$0>0 ? $0:nil})
    }
}
struct ConversationFileTab: Identifiable, Equatable {
    let id:String
    let name:String
    let reference:ConversationFileReference?
    let attachment:ChatAttachment?
    init(_ ref:ConversationFileReference){id="path:"+ref.path;name=ref.path;reference=ref;attachment=nil}
    init(_ a:ChatAttachment){id="attachment:"+a.id.uuidString;name=a.displayName;reference=nil;attachment=a}
}
struct WorkConversationFilesPanel:View {
    let root:URL?
    @Binding var tabs:[ConversationFileTab]
    @Binding var selected:String?
    @State private var text=""
    @State private var issue=""
    @State private var loadedID=""
    private var tab:ConversationFileTab?{tabs.first{$0.id==selected}}
    @AppStorage(DefaultFileOpener.preferenceKey) private var defaultApp=""
    private func localDocument() throws -> URL {
        guard let ref=tab?.reference,let root else{throw WSWire.failure("附件是对话快照，请先另存为本机文件。")}
        let parent=(ref.path as NSString).deletingLastPathComponent
        let fs=try SandboxedWorkFiles(root:root)
        let listed=WorkProjectExplorer.entries(try fs.list(relative:parent.isEmpty ? "." : parent)).0
        return try DefaultFileOpener.file(root:root,relative:ref.path,listed:listed)
    }
    private func saveCopy() {
        guard let tab,loadedID==tab.id else{return}
        let panel=NSSavePanel();panel.title="另存为";panel.prompt="保存"
        let name=(tab.name as NSString).lastPathComponent
        let stem=(name as NSString).deletingPathExtension
        panel.nameFieldStringValue=tab.attachment?.kind == .image ? stem+".jpg" : (tab.attachment?.kind == .pdf ? stem+"-提取文本.txt" : name)
        guard panel.runModal() == .OK,let url=panel.url else{return}
        do{try (tab.attachment?.imageData ?? Data(text.utf8)).write(to:url,options:.atomic)}
        catch{issue=error.localizedDescription}
    }
    private func openInApp(choose:Bool){
        do{
            let file=try localDocument()
            var app:URL
            if choose{
                let picker=NSOpenPanel();picker.title="选择打开应用";picker.prompt="打开";picker.directoryURL=URL(fileURLWithPath:"/Applications");picker.allowedContentTypes=[.applicationBundle];picker.canChooseDirectories=false;picker.allowsMultipleSelection=false
                guard picker.runModal() == .OK,let selected=picker.url else{return}
                app=try DefaultFileOpener.target(for:file,preferred:selected.path)
            }else{app=try DefaultFileOpener.target(for:file,preferred:defaultApp)}
            guard try localDocument()==file else{throw WorkFileFailure.conflict}
            let confirm=NSAlert();confirm.messageText="在 "+DefaultFileOpener.display(app)+" 中打开文件？";confirm.informativeText="外部应用不受 VirtualChat 沙箱限制。";confirm.addButton(withTitle:"打开");confirm.addButton(withTitle:"取消")
            guard confirm.runModal() == .alertFirstButtonReturn,try localDocument()==file else{return}
            NSWorkspace.shared.open([file],withApplicationAt:app,configuration:.init()){_,failure in if let failure{DispatchQueue.main.async{issue=failure.localizedDescription}}}
        }catch{issue=error.localizedDescription}
    }
    private func refresh(){
        text="";issue="";loadedID=""
        guard let tab else{return}
        if let a=tab.attachment{ text=a.text ?? "";loadedID=tab.id;return }
        do{
            guard let ref=tab.reference,let root else{throw WSWire.failure("当前工作区不可用")}
            text=try SandboxedWorkFiles(root:root).read(relative:ref.path);loadedID=tab.id
        }catch{issue=error.localizedDescription}
    }
    var body:some View{
        VStack(alignment:.leading,spacing:0){
            if tabs.isEmpty{ContentUnavailableView("没有打开的文件",systemImage:"doc.text",description:Text("点击对话中的文件引用或附件进行预览。"))}
            else {
                ScrollView(.horizontal,showsIndicators:false){HStack(spacing:5){
                    ForEach(tabs){t in HStack(spacing:4){
                        Button{selected=t.id}label:{Label(t.name,systemImage:"doc.text").lineLimit(1).truncationMode(.middle).frame(maxWidth:180)}.buttonStyle(.plain)
                        Button{tabs.removeAll{$0.id==t.id};if selected==t.id{selected=tabs.last?.id}}label:{Image(systemName:"xmark").font(.caption2)}.buttonStyle(.plain).help("关闭文件")
                    }.padding(8).background(selected==t.id ? Color.secondary.opacity(0.15):Color.clear,in:RoundedRectangle(cornerRadius:9))}
                }.padding(6)}
                Divider()
                HStack(spacing:12){
                    Button{saveCopy()}label:{Image(systemName:"square.and.arrow.down")}.buttonStyle(.plain).help("另存为").accessibilityLabel("另存为").disabled(loadedID != selected)
                    Menu{Button("使用默认应用打开"){openInApp(choose:false)};Button("选择打开应用…"){openInApp(choose:true)}}label:{Image(systemName:"arrow.up.right.square")}.menuStyle(.borderlessButton).fixedSize().disabled(tab?.reference==nil).help("选择打开应用")
                    Button{refresh()}label:{Image(systemName:"arrow.clockwise")}.buttonStyle(.plain).help("重新读取文件")
                    Text(tab?.name ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle);Spacer()
                }.padding(10)
                if !issue.isEmpty{ContentUnavailableView("无法预览",systemImage:"exclamationmark.triangle",description:Text(issue))}
                else if let image=tab?.attachment?.imageData.flatMap({NSImage(data:$0)}){ScrollView{Image(nsImage:image).resizable().scaledToFit().padding(12)}}
                else if loadedID==selected{
                    GeometryReader{geometry in
                        ScrollViewReader{proxy in
                            ScrollView([.horizontal,.vertical]){
                                LazyVStack(alignment:.leading,spacing:2){
                                    ForEach(Array(text.components(separatedBy:"\n").enumerated()),id:\.offset){i,line in
                                        HStack(alignment:.top,spacing:12){
                                            Text(String(i+1)).foregroundStyle(.secondary).frame(width:42,alignment:.trailing)
                                            Text(verbatim:line.isEmpty ? " ":line).textSelection(.enabled).fixedSize(horizontal:true,vertical:false)
                                            Spacer(minLength:8)
                                        }.frame(minWidth:max(0,geometry.size.width-16),alignment:.leading)
                                            .font(.system(.body,design:.monospaced))
                                            .padding(.vertical,2).background(tab?.reference?.line==i+1 ? Color.accentColor.opacity(0.13):Color.clear).id(i+1)
                                    }
                                }.padding(8).frame(minWidth:geometry.size.width,alignment:.topLeading)
                            }.defaultScrollAnchor(.topLeading)
                            .onAppear{if let line=tab?.reference?.line{proxy.scrollTo(line,anchor:.topLeading)}}
                            .onChange(of:loadedID){_,_ in if let line=tab?.reference?.line{proxy.scrollTo(line,anchor:.topLeading)}}
                            .onChange(of:tab?.reference?.line){_,line in if let line{proxy.scrollTo(line,anchor:.topLeading)}}
                        }
                    }
                    .background(Color(nsColor:.textBackgroundColor).opacity(0.96))
                }
            }
        }.frame(minWidth:300,maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
         .onAppear{refresh()}.onChange(of:selected){_,_ in refresh()}
    }
}
