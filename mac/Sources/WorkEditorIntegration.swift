import SwiftUI
import AppKit
import WebKit
import Security

enum WorkIDE {
    static func installed() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [home.appendingPathComponent("Applications/Visual Studio Code.app"), URL(fileURLWithPath:"/Applications/Visual Studio Code.app")] + [NSWorkspace.shared.urlForApplication(withBundleIdentifier:"com.microsoft.VSCode")].compactMap{$0}
        for url in candidates {
            var code:SecStaticCode?, requirement:SecRequirement?
            let flags=SecCSFlags(rawValue:0)
            guard SecStaticCodeCreateWithPath(url as CFURL,flags,&code)==errSecSuccess, let code,
                  SecRequirementCreateWithString("anchor apple generic and identifier \"com.microsoft.VSCode\" and certificate leaf[subject.OU] = \"UBF8T346G9\"" as CFString,flags,&requirement)==errSecSuccess,
                  SecStaticCodeCheckValidity(code,flags,requirement)==errSecSuccess else {continue}
            return url
        };return nil
    }
    static func language(_ path:String)->String {
        let ext=(path as NSString).pathExtension.lowercased()
        return ["swift":"swift","rs":"rust","py":"python","m":"objective-c","c":"c","h":"cpp","hpp":"cpp","cc":"cpp","cpp":"cpp","sh":"shell","zsh":"shell","kt":"kotlin","go":"go","js":"javascript","mjs":"javascript","jsx":"javascript","ts":"typescript","tsx":"typescript","rb":"ruby","java":"java","sql":"sql","cs":"csharp","md":"markdown","yaml":"yaml","yml":"yaml","html":"html","css":"css","json":"json"][ext] ?? "plaintext"
    }
}

private struct WorkMonaco: NSViewRepresentable {
    @Binding var text:String
    let token:String, language:String, dark:Bool
    let failed:()->Void
    class Bridge:NSObject,WKScriptMessageHandler,WKNavigationDelegate {
        var owner:WorkMonaco, ready=false, closed=false, applied:String?, wasDark:Bool?, page:URL?
        weak var web:WKWebView?
        init(_ parent:WorkMonaco){owner=parent}
        func sync(){
            guard !closed,ready,let web else{return}
            if applied != owner.token { applied=owner.token;wasDark=owner.dark
                web.callAsyncJavaScript("window.configureEditor(text,lang,id,dark)",arguments:["text":owner.text,"lang":owner.language,"id":owner.token,"dark":owner.dark],in:nil,in:.page){[weak self] r in if case .failure = r,let self,!self.closed {self.owner.failed()}}
            } else if wasDark != owner.dark {wasDark=owner.dark;web.callAsyncJavaScript("window.setEditorTheme(dark)",arguments:["dark":owner.dark],in:nil,in:.page,completionHandler:nil)}
        }
        func userContentController(_ u:WKUserContentController,didReceive m:WKScriptMessage){
            guard !closed,m.frameInfo.isMainFrame, let d=m.body as? [String:Any] else{return}
            if d["ready"] as? Bool == true {ready=true;sync()}
            else if d["failed"] as? Bool == true {owner.failed()}
            else if let id=d["id"] as? String,id==owner.token,!id.isEmpty,let str=d["value"] as? String {owner.text=str}
        }
        func webView(_ webView:WKWebView,decidePolicyFor a:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){decisionHandler(a.targetFrame?.isMainFrame==true && a.request.url==page ? .allow:.cancel)}
        func webViewWebContentProcessDidTerminate(_ webView:WKWebView){if !closed{owner.failed()}}
    }
    func makeCoordinator()->Bridge{Bridge(self)}
    func makeNSView(context:Context)->WKWebView{
        let c=WKWebViewConfiguration();c.websiteDataStore = .nonPersistent()
        c.userContentController.add(context.coordinator,name:"editorEvent")
        let w=WKWebView(frame:.zero,configuration:c);let b=context.coordinator;b.web=w;w.navigationDelegate=b
        if let dir=Bundle.main.resourceURL?.appendingPathComponent("MonacoOffline"){let page=dir.appendingPathComponent("index.html");b.page=page;w.loadFileURL(page,allowingReadAccessTo:dir)}
        DispatchQueue.main.asyncAfter(deadline:.now()+8){[weak b] in if let b,!b.closed,!b.ready{b.owner.failed()}}
        return w
    }
    func updateNSView(_ web:WKWebView,context:Context){context.coordinator.owner=self;context.coordinator.sync()}
    static func dismantleNSView(_ w:WKWebView,coordinator:Bridge){
        coordinator.closed=true;coordinator.ready=false;coordinator.web=nil
        w.configuration.userContentController.removeScriptMessageHandler(forName:"editorEvent")
        w.navigationDelegate=nil;w.stopLoading()
    }
}

struct WorkEditorIntegrationView:View {
    let root:URL
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var fs:SandboxedWorkFiles?
    @State private var path=""
    @State private var doc=""
    @State private var source=""
    @State private var draft=""
    @State private var note=""
    @State private var token=""
    @State private var extOpen=""
    @State private var native=false
    @State private var listing=""
    @State private var directory="."
    @State private var existing=false
    @State private var pending:SandboxedFileProposal?
    private func load(_ p:String){do{guard let fs else{return};let v=try fs.read(relative:p);path=p;doc=p;source=v;draft=v;existing=true;token=UUID().uuidString;note=""}catch{note=error.localizedDescription}}
    private func showDir(_ p:String){do{guard let fs else{return};listing=try fs.list(relative:p);directory=p;note=""}catch{note=error.localizedDescription}}
    private func propose(){do{guard let fs else{return};let p=try fs.prepareWrite(relative:doc,content:draft);guard p.oldContent == (existing ? source:nil) else{note="文件已在其他位置变动。请先复制草稿，再重新读取。";return};pending=p}catch{note=error.localizedDescription}}
    private func external(_ path:String){do{guard let fs else{return};_=try fs.list()
        let folder=root.standardizedFileURL.resolvingSymlinksInPath()
        var urls=[folder]
        if !path.isEmpty { _=try fs.read(relative:path);let f=folder.appendingPathComponent(path).standardizedFileURL;guard f.resolvingSymlinksInPath().path==f.path, f.path.hasPrefix(folder.path+"/") else{throw WSWire.failure("文件已移动")};urls.append(f)}
        guard let code=WorkIDE.installed() else{throw WSWire.failure("未找到微软签名的 Visual Studio Code。仍可在这里编辑文件。")}
        NSWorkspace.shared.open(urls,withApplicationAt:code,configuration:.init()){_,error in if let error{DispatchQueue.main.async{note=error.localizedDescription}}}
    }catch{note=error.localizedDescription}}
    var body:some View{
        VStack(alignment:.leading,spacing:12){
            HStack{Label("代码工作台",systemImage:"chevron.left.forwardslash.chevron.right").font(.headline);Text(root.lastPathComponent).foregroundStyle(.secondary);Spacer();Button("完成"){dismiss()}.disabled(draft != source)}
            HSplitView{
                VStack(alignment:.leading){Button("上一级"){showDir((directory as NSString).deletingLastPathComponent.isEmpty ? "." : (directory as NSString).deletingLastPathComponent)}.disabled(directory==".")
                    ScrollView{VStack(alignment:.leading){ForEach(listing.components(separatedBy:"\n").filter{!$0.isEmpty},id:\.self){name in
                        Button{let p=(directory=="." ? "" : directory+"/")+name;if name.hasSuffix("/"){showDir(String(p.dropLast()))}else{load(p)}}label:{Label(name,systemImage:name.hasSuffix("/") ? "folder":"doc.text").lineLimit(1)}.buttonStyle(.plain).disabled(draft != source || name.hasPrefix("（") || name.hasSuffix("（超过文件大小上限）"))}}}.frame(maxWidth:.infinity,alignment:.leading)
                }.frame(minWidth:150,idealWidth:190)
                VStack(alignment:.leading){
                    HStack{TextField("工作区相对路径，例如 src/app.py",text:$path);Button("读取"){load(path)}.disabled(path.isEmpty || draft != source);Button("新文件"){doc=path;source="";draft="";existing=false;token=UUID().uuidString;note=""}.disabled(path.isEmpty || draft != source)}
                    Text(doc.isEmpty ? "从左侧选文件，或输入路径新建" : doc+(draft==source ? "" : "  •")).font(.caption)
                    if doc.isEmpty {
                        // No document means no WKWebView/Monaco worker at all.
                        // The editor is created lazily only after an explicit open/new file.
                        VStack(spacing:9){
                            Image(systemName:"doc.text").font(.largeTitle).foregroundStyle(.tertiary)
                            Text("打开或新建文件以启动编辑器").font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                    }else if native{
                        TextEditor(text:$draft).font(.system(.body,design:.monospaced))
                    }else{
                        WorkMonaco(text:$draft,token:token,language:WorkIDE.language(doc),dark:scheme == .dark,failed:{native=true})
                    }
                }.padding(.leading,8)
            }
            if !note.isEmpty{Text(note).font(.callout).foregroundStyle(.secondary)}
            HStack{Text(native ? "本机文本编辑器" : "Monaco 离线编辑器").font(.caption);Spacer();Button("用 VS Code 打开…"){extOpen="ask"}.disabled(fs==nil);Button("放弃草稿"){draft=source;token=UUID().uuidString}.disabled(draft==source);Button("检查并保存…"){propose()}.disabled(doc.isEmpty || (existing && draft==source))}
        }.padding(16).frame(minWidth:660,minHeight:420).buttonBorderShape(.capsule).interactiveDismissDisabled(draft != source)
        .onAppear{do{
            if fs==nil{fs=try SandboxedWorkFiles(root:root);showDir(directory)}
        }catch{note=error.localizedDescription}}
        // Preserve every unsaved draft and approval. A clean, closed editor
        // may release its own sandbox helper and resume on the next appearance.
        .onDisappear{if draft==source && pending==nil{fs=nil}}
        .confirmationDialog("交给外部 VS Code？外部编辑器不受本应用的文件隔离限制。陌生项目请保留受限模式。",isPresented:Binding(get:{!extOpen.isEmpty},set:{if !$0{extOpen=""}}),titleVisibility:.visible){Button("打开项目"){external("")};if existing{Button("打开项目和当前文件"){external(doc)}};Button("取消",role:.cancel){}}
        .sheet(item:$pending){p in VStack(alignment:.leading){Text("核对改动 · "+p.relativePath).font(.headline);Text(p.summary).font(.caption);HSplitView{ForEach([0,1],id:\.self){i in VStack(alignment:.leading){Text(i==0 ? "原文":"写入后").font(.headline);ScrollView{Text(verbatim:i==0 ? (p.oldContent ?? "（新文件）"):p.newContent).font(.system(.body,design:.monospaced)).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}}}};HStack{Spacer();Button("取消"){pending=nil};Button("确认写入"){do{guard let fs else{return};_=try fs.apply(p);source=p.newContent;existing=true;pending=nil;showDir(directory);note="已保存"}catch{pending=nil;note=error.localizedDescription}}}}.padding(16).frame(minWidth:600,minHeight:360).buttonBorderShape(.capsule)}
    }
}
