import AppKit
import SwiftUI
@MainActor final class PreviewInput:CallListening {
    var result:((String)->Void)?
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){self.result=result;ready()}
    func stop(){result=nil}
}
@MainActor final class PreviewPlayback:CallPlaying{
    func stop(){}
    func play(_ file:URL,volume:Float) async throws{try await Task.sleep(for:.seconds(3))}
}
@main struct CallPreview {
    @MainActor static func main() async throws{
        let output=URL(fileURLWithPath:CommandLine.arguments[1])
        let defaults=UserDefaults(suiteName:"virtualchat-call-ui-"+UUID().uuidString)!
        let profiles=SavedAPIProfiles(defaults:defaults)
        let listener=PreviewInput(),player=PreviewPlayback()
        let settings=APISettings(baseURL:"http://127.0.0.1:1/v1",model:"fixture")
        let call=VoiceCallModel(listener:listener,player:player,reply:{_,_,_,_ in "今天也一起加油吧。"},synthesize:{_,_,_ in
            let f=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".wav")
            try Data("fixture".utf8).write(to:f);return f
        })
        let configuration=VoiceCallConfiguration(settings:settings,key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        func render(_ name:String)throws{
            let view=VoiceCallPage(call:call,defaultSettings:settings,defaultKey:{""},savedAPIProfiles:profiles,persona:"fixture",voice:"e4",voiceProfile:nil,voiceReady:true,volume:0.6,blocked:false,onSettings:{})
                .frame(width:760,height:645).background(Color(nsColor:.windowBackgroundColor)).environment(\.colorScheme,.light)
            let renderer=ImageRenderer(content:view);renderer.scale=1
            guard let cg=renderer.cgImage,let data=NSBitmapImageRep(cgImage:cg).representation(using:.png,properties:[:])else{throw CallError("preview failed")}
            try data.write(to:output.appendingPathComponent(name+".png"))
        }
        try render("idle");call.start(configuration)
        // Mount a real AppKit field editor in an unordered window so the test
        // does not touch focus in the user's app or synthesize global events.
        _ = NSApplication.shared
        let page=VoiceCallPage(call:call,defaultSettings:settings,defaultKey:{""},savedAPIProfiles:profiles,persona:"fixture",voice:"e4",voiceProfile:nil,voiceReady:true,volume:0.6,blocked:false,onSettings:{})
        let host=NSHostingView(rootView:page.frame(width:760,height:645))
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:760,height:645),styleMask:[.titled],backing:.buffered,defer:false)
        window.contentView=host;host.layoutSubtreeIfNeeded()
        func editable(_ v:NSView)->NSTextField?{
            if let f=v as? NSTextField,f.isEditable{return f}
            return v.subviews.lazy.compactMap{editable($0)}.first
        }
        guard let field=editable(host) else{throw CallError("native composer missing")}
        field.selectText(nil)
        guard let editor=field.currentEditor() as? NSTextView else{throw CallError("no native field editor")}
        editor.insertText("你好",replacementRange:NSRange(location:0,length:0))
        editor.insertNewline(nil)

        for _ in 0..<120{if call.phase == .speaking{break};try await Task.sleep(for:.milliseconds(20))}
        precondition(call.phase == .speaking && call.currentSentence=="今天也一起加油吧。")
        try render("connected");call.hangUp()
        print("PASS rendered idle and connected sentence UI")
    }
}
