import Foundation
import AppKit
import WebKit
@main struct Smoke {
    @MainActor static func main() throws {
        _=NSApplication.shared
        let d=URL(fileURLWithPath:CommandLine.arguments[1]); let res=URL(fileURLWithPath:CommandLine.arguments[2])
        let file=FileManager.default; let project=d.appendingPathComponent("editor-case")
        try file.createDirectory(at:project,withIntermediateDirectories:true)
        let fs=try SandboxedWorkFiles(root:project,helper:d.appendingPathComponent("helper"),backup:d.appendingPathComponent("backup"))
        let p=try fs.prepareWrite(relative:"sample.py",content:"print(42)");precondition(p.oldContent==nil);_=try fs.apply(p)
        let r=try fs.read(relative:"sample.py");precondition(r=="print(42)");do{_=try fs.read(relative:"../sample.py");fatalError()}catch{}
        let edit=try fs.prepareWrite(relative:"sample.py",content:"print(43)");precondition(edit.oldContent==r);_=try fs.apply(edit)
        print("sandbox fixture passed; VS Code: "+(WorkIDE.installed()?.lastPathComponent ?? "not installed"))
        let cb=CB();let conf=WKWebViewConfiguration();conf.userContentController.add(cb,name:"editorEvent")
        let web=WKWebView(frame:NSRect(x:0,y:0,width:450,height:300),configuration:conf)
        cb.web=web;web.loadFileURL(res.appendingPathComponent("index.html"),allowingReadAccessTo:res)
        let until=Date().addingTimeInterval(15)
        while !cb.done && Date()<until{RunLoop.current.run(until:Date().addingTimeInterval(0.01))}
        if !cb.done{print("WK offline editor timed out");exit(2)};print("WK Monaco ready / Python model exact text / live edit bridge passed")
    }
    final class CB:NSObject,WKScriptMessageHandler{
        var done=false
        weak var web:WKWebView?
        func userContentController(_ c:WKUserContentController,didReceive m:WKScriptMessage){
            guard let d=m.body as? [String:Any] else{return}
            if d["ready"] as? Bool==true {web?.callAsyncJavaScript("configureEditor('print(42)','python','t',false);const m=monaco.editor.getModels()[0];if(m.getLanguageId()!=='python'||m.getValue()!=='print(42)') throw Error('language or contents');m.setValue('print(43)');",arguments:[:],in:nil,in:.page){r in if case let .failure(e)=r{print(e)}}}
            if d["id"] as? String=="t" && d["value"] as? String=="print(43)"{done=true}
        }
    }
}
