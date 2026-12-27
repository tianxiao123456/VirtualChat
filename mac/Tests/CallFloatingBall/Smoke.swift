import AppKit
import SwiftUI
import AVFoundation

@MainActor final class FixtureCallInput:CallListening{
    var result:((String)->Void)?
    var starts=0
    func start(ready:@escaping()->Void,result:@escaping(String)->Void,failed:@escaping(CallListenFailure)->Void){starts+=1;self.result=result;ready()}
    func stop(){result=nil}
}
@MainActor final class FixtureCallOutput:CallPlaying{
    var plays=0
    func stop(){}
    func play(_ file:URL,volume:Float)async throws{plays+=1;try await Task.sleep(for:.milliseconds(1350))}
}
@MainActor final class FloatingFixtureComputer:WorkComputerBackend {
    var trusted:Bool{false}
    func requestPermission(){fatalError("unexpected permission")}
    func runningApps()->[WorkAppTarget]{[]}
    func capture(_ target:WorkAppTarget)throws->[WorkAXRecord]{fatalError("unexpected capture")}
    func current(_ target:WorkAppTarget,id:String)throws->WorkAXInfo{fatalError("unexpected read")}
    func press(_ target:WorkAppTarget,id:String,expected:WorkAXInfo)throws{fatalError("unexpected press")}
    func setText(_ target:WorkAppTarget,id:String,text:String,expected:WorkAXInfo)throws{fatalError("unexpected text")}
    func invalidate(){}
}
@main struct CallFloatingBallSmoke {
    @MainActor static func wait(_ predicate:@escaping()->Bool) async throws{
        for _ in 0..<500{if predicate(){return};try await Task.sleep(for:.milliseconds(10))}
        fatalError("floating ball state did not update")
    }
    @MainActor static func main()async throws{
        NSApplication.shared.setActivationPolicy(.accessory)
        let input=FixtureCallInput(),output=FixtureCallOutput()
        let cfg=VoiceCallConfiguration(settings:.init(baseURL:"http://127.0.0.1:1/v1",model:"fixture"),key:"",persona:"fixture",voice:"e4",profile:nil,volume:0.6)
        var calls=0,returns=0
        let call=VoiceCallModel(listener:input,player:output,reply:{_,_,_,_ in calls+=1;return "这是一句用于检验悬浮字幕居中展开的虚构测试文字。"},synthesize:{_,_,_ in
            let file=FileManager.default.temporaryDirectory.appendingPathComponent("floating-fixture-"+UUID().uuidString+".wav")
            let format=AVAudioFormat(standardFormatWithSampleRate:32000,channels:1)!
            let buffer=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:43200)!
            buffer.frameLength=43200
            for i in 0..<Int(buffer.frameLength){buffer.floatChannelData![0][i]=0}
            let audio=try AVAudioFile(forWriting:file,settings:format.settings)
            try audio.write(from:buffer)
            return file
        },warmup:{try await Task.sleep(for:.milliseconds(170))},callComputer:WorkComputer(backend:FloatingFixtureComputer()))
        let ballDefaults=UserDefaults(suiteName:"virtualchat-ball-settings-"+UUID().uuidString)!
        let ball=CallFloatingBallController(activateMain:false,defaults:ballDefaults)
        ball.bind(call,reopen:{returns+=1})
        precondition(!ball.isVisible)
        let defaults=UserDefaults(suiteName:"virtualchat-floating-fixture-"+UUID().uuidString)!
        let profiles=SavedAPIProfiles(defaults:defaults)
        // Actual original call view, then replace it to simulate switching tabs.
        let window=NSWindow(contentRect:NSRect(x:80,y:80,width:640,height:550),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:VoiceCallPage(call:call,defaultSettings:cfg.settings,defaultKey:{""},savedAPIProfiles:profiles,persona:"fixture",voice:"e4",voiceProfile:nil,voiceReady:true,volume:0.6,blocked:false,onSettings:{}).defaultAppStorage(ballDefaults))
        ball.registerMainWindow(window)
        call.start(cfg)
        precondition(call.active && call.started==nil && !ball.isVisible)
        try await wait{call.started != nil && ball.isVisible}
        let started=call.started,starts=input.starts
        precondition(ball.frame?.size==CallFloatingBallController.size)
        window.contentView=NSHostingView(rootView:Text("其他页面"))
        try await Task.sleep(for:.milliseconds(120))
        precondition(call.active && call.started==started && ball.isVisible && input.starts==starts)
        window.close()
        precondition(call.active && ball.isVisible)
        let original=ball.frame!.origin
        let desired=NSPoint(x:original.x-150,y:original.y-100)
        ball.move(desired)
        precondition(ball.frame!.origin==ball.clamp(desired))
        ball.performClick()
        precondition(returns==1 && call.started==started && input.starts==starts)
        input.result?("测试")
        try await wait{calls==1 && output.plays==1 && call.phase == .speaking}
        precondition(!ball.displaysFloatingCaption && ball.frame?.size==CallFloatingBallController.size,
            "ordinary call never displays desktop transcript")
        try await wait{call.phase == .listening}
        precondition(call.started==started && ball.isVisible)

        // Pure geometry checks include screens with negative origin and every
        // intermediate morph frame. No private window or microphone reads.
        let mockScreens=[NSRect(x:-1440,y:0,width:1440,height:870),NSRect(x:0,y:0,width:1728,height:1000)]
        precondition(CallBallGeometry.nearestScreen(anchor:NSPoint(x:-1200,y:320),screens:mockScreens)==0)
        for screen in mockScreens{
            for anchor in [screen.origin,NSPoint(x:screen.maxX-2,y:screen.maxY-2),NSPoint(x:screen.midX-41,y:screen.midY-41)]{
                let clamped=CallBallGeometry.clamp(anchor,visible:screen)
                let compact=CallBallGeometry.frame(anchor:clamped,target:CallFloatingBallController.size,visible:screen)
                let expanded=CallBallGeometry.frame(anchor:clamped,target:CGSize(width:620,height:230),visible:screen)
                precondition(compact.origin==clamped && screen.contains(compact) && screen.contains(expanded))
                for i in 0...20{precondition(screen.contains(CallBallGeometry.interpolate(compact,expanded,progress:Double(i)/20)))}
                precondition(CallBallGeometry.frame(anchor:clamped,target:CallFloatingBallController.size,visible:screen)==compact)
            }
        }
        print("PASS multi-monitor edge clamp, interpolated geometry, stable collapse anchor")

        ballDefaults.set(true,forKey:CallBallPreference.computerUseKey)
        call.setComputerUseEnabled(true);ball.refresh()
        precondition(ball.displaysFloatingCaption)
        if let screen=NSScreen.main{
            ball.move(NSPoint(x:screen.visibleFrame.maxX-2,y:screen.visibleFrame.maxY-2))
        }
        let actualAnchor=ball.frame!
        let display=NSScreen.screens.first(where:{$0.visibleFrame.contains(NSPoint(x:actualAnchor.midX,y:actualAnchor.midY))})!.visibleFrame
        input.result?("悬浮字幕测试")
        try await wait{call.phase == .speaking && ball.captionStartedAt != nil}
        try await wait{(ball.frame?.width ?? 0)>120}
        let onset=ball.captionStartedAt
        // Real non-activating NSPanel expands inside visible screen bounds.
        precondition(display.contains(ball.frame!))
        ball.dismissForCall()
        precondition(!ball.isVisible && !ball.displaysFloatingCaption && call.active && ball.captionStartedAt==onset,
            "hide keeps the active clause onset for main-view fallback")
        ball.showForCall()
        try await wait{ball.isVisible && ball.displaysFloatingCaption && (ball.frame?.width ?? 0)>120}
        precondition(ball.captionStartedAt==onset && display.contains(ball.frame!))
        try await wait{call.phase == .listening && ball.frame?.size==CallFloatingBallController.size}
        precondition(ball.frame?.origin==actualAnchor.origin && ball.captionStartedAt==nil,
            "collapse restores the original anchor and clears stale caption")
        print("PASS real floating caption expansion, edge containment, hide/reopen mid-clause, collapse, and ordinary-call privacy")
        ballDefaults.set(false,forKey:CallBallPreference.enabledKey);ball.refresh()
        precondition(!ball.isVisible && call.active && call.started==started)
        ballDefaults.set(true,forKey:CallBallPreference.enabledKey);ball.refresh()
        precondition(ball.isVisible && call.active)
        ballDefaults.set("hangup",forKey:CallBallPreference.clickKey);ball.performClick()
        try await wait{!ball.isVisible}
        precondition(!call.active && call.started==nil && returns==1)
        print("PASS native floating panel hidden on dialing, visible on connect, drag clamped, page replacement and window closure preserve call, click returns without restart, disable preserves call, configurable click hangs up and removes panel")
    }
}
