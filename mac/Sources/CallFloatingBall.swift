import AppKit
import SwiftUI
import Combine

enum CallBallPreference{
    static let enabledKey="studio.call.floatingBall.enabled.v1"
    static let clickKey="studio.call.floatingBall.click.v1"
    static let computerUseKey="studio.call.computerUseEnabled"
    static func enabled(_ defaults:UserDefaults = .standard)->Bool{
        defaults.object(forKey:enabledKey)==nil || defaults.bool(forKey:enabledKey)
    }
    static func hangsUp(_ defaults:UserDefaults = .standard)->Bool{defaults.string(forKey:clickKey)=="hangup"}
    static func computerUse(_ defaults:UserDefaults = .standard)->Bool{defaults.bool(forKey:computerUseKey)}
}
struct CallFloatingBallSettingsView:View{
    @AppStorage(CallBallPreference.enabledKey) private var enabled=true
    @AppStorage(CallBallPreference.clickKey) private var click="return"
    var body:some View{
        Section("通话悬浮球"){
            Toggle("显示通话悬浮球",isOn:$enabled).toggleStyle(.switch)
            Picker("点击悬浮球",selection:$click){
                Text("返回通话界面").tag("return")
                Text("直接挂断").tag("hangup")
            }.disabled(!enabled)
            Text("关闭悬浮球不会挂断；右键仍可返回、静音或挂断。").font(.caption).foregroundStyle(.secondary)
        }
    }
}
struct CallComputerUseSettingsView:View{
    @AppStorage(CallBallPreference.computerUseKey) private var enabled=false
    var body:some View{
        Section("语音通话 · Computer Use"){
            Toggle("允许语音通话请求电脑操作",isOn:$enabled).toggleStyle(.switch)
            Text("默认关闭。开启后可在通话页选择已运行的受支持应用，读取、操作及发送结果仍逐次确认。若悬浮球已开启，当前合成语音对应的文字会在桌面悬浮球逐字展开；关闭悬浮球即回到通话页字幕。")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }
}

/// The collapsed ball anchor is independent of the current expanded frame.
/// Growth is centered on this anchor until the visible screen edge requires a
/// clamp, and contraction then returns to the original anchored ball.
enum CallBallGeometry{
    static let ballSize=CGSize(width:82,height:82)
    static func frame(anchor:NSPoint,target:CGSize,visible:NSRect)->NSRect{
        let horizontal=min(4,max(0,(visible.width-1)/2))
        let vertical=min(4,max(0,(visible.height-1)/2))
        let area=visible.insetBy(dx:horizontal,dy:vertical)
        let w=max(1,min(target.width,area.width)),h=max(1,min(target.height,area.height))
        let cx=anchor.x+ballSize.width/2,cy=anchor.y+ballSize.height/2
        return NSRect(x:max(area.minX,min(cx-w/2,area.maxX-w)),
                      y:max(area.minY,min(cy-h/2,area.maxY-h)),width:w,height:h)
    }
    static func clamp(_ point:NSPoint,visible:NSRect)->NSPoint{frame(anchor:point,target:ballSize,visible:visible).origin}
    static func interpolate(_ a:NSRect,_ b:NSRect,progress:Double)->NSRect{
        let clamped=max(0,min(1,progress))
        let t=CGFloat(1-pow(1-clamped,3)) // interruptible cubic ease-out
        func lerp(_ x:CGFloat,_ y:CGFloat)->CGFloat{x+(y-x)*t}
        return NSRect(x:lerp(a.minX,b.minX),y:lerp(a.minY,b.minY),width:lerp(a.width,b.width),height:lerp(a.height,b.height))
    }
    static func nearestScreen(anchor:NSPoint,screens:[NSRect])->Int?{
        guard !screens.isEmpty else{return nil}
        let center=NSPoint(x:anchor.x+ballSize.width/2,y:anchor.y+ballSize.height/2)
        if let index=screens.firstIndex(where:{$0.contains(center)}){return index}
        return screens.indices.min{ i,j in
            func distance(_ r:NSRect)->CGFloat{
                let dx=max(0,r.minX-center.x,center.x-r.maxX)
                let dy=max(0,r.minY-center.y,center.y-r.maxY)
                return dx*dx+dy*dy
            }
            return distance(screens[i])<distance(screens[j])
        }
    }
}

private struct CallBallPresentation:Equatable{
    var prefix=""
    var expanded=false
    var trailingAvatar=false
    var fontSize:CGFloat=18
    var radius:CGFloat=41
    var overflow=false
}
@MainActor private final class CallBallVisualState:ObservableObject{
    @Published private(set) var presentation=CallBallPresentation()
    func set(_ next:CallBallPresentation){if presentation != next{presentation=next}}
}

/// The call continues independently of the main window. Only the explicitly
/// enabled desktop Computer Use mode displays the currently spoken response
/// outside that window. It never displays the mic transcript.
@MainActor final class CallFloatingBallController:ObservableObject {
    static let size=CallBallGeometry.ballSize
    @Published private(set) var displaysFloatingCaption=false
    @Published private(set) var captionStartedAt:ContinuousClock.Instant?
    private var panel:CallBallPanel?
    private weak var call:VoiceCallModel?
    private weak var mainWindow:NSWindow?
    private var modelObservations=Set<AnyCancellable>()
    private var terminationObservation:AnyCancellable?
    private var screenObservation:AnyCancellable?
    private var defaultsObservation:AnyCancellable?
    private weak var hitView:CallBallHitView?
    private var reopen:(()->Void)?
    private var anchorOrigin:NSPoint?
    private var lastOrigin:NSPoint?
    private var suppressedStart:Date?
    private var observedRunID:UUID?
    private var captionTask:Task<Void,Never>?
    private var frameTask:Task<Void,Never>?
    private var frameTarget:NSRect?
    private var dragStart:NSPoint?
    private let visual=CallBallVisualState()
    private let activateMain:Bool
    private let defaults:UserDefaults
    init(activateMain:Bool=true,defaults:UserDefaults = .standard){self.activateMain=activateMain;self.defaults=defaults}
    var isVisible:Bool{panel?.isVisible == true}
    var frame:NSRect?{panel?.frame}

    func bind(_ model:VoiceCallModel,reopen:@escaping()->Void){
        self.reopen=reopen
        if call === model {refresh();return}
        hide();modelObservations.removeAll();observedRunID=nil;captionStartedAt=nil;suppressedStart=nil
        call=model
        model.$started.sink{[weak self] _ in Task{@MainActor in self?.refresh()}}.store(in:&modelObservations)
        model.$phase.sink{[weak self] _ in Task{@MainActor in self?.refresh()}}.store(in:&modelObservations)
        model.$captionRunID.sink{[weak self] _ in Task{@MainActor in self?.refresh()}}.store(in:&modelObservations)
        model.$computerApproval.sink{[weak self] _ in Task{@MainActor in self?.refresh()}}.store(in:&modelObservations)
        model.$computerUseEnabled.sink{[weak self] _ in Task{@MainActor in self?.refresh()}}.store(in:&modelObservations)
        if terminationObservation==nil{
            terminationObservation=NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)
                .sink{[weak self] _ in
                    MainActor.assumeIsolated{self?.call?.hangUp();self?.hide()}
                }
        }
        if screenObservation==nil{
            screenObservation=NotificationCenter.default.publisher(for:NSApplication.didChangeScreenParametersNotification)
                .sink{[weak self] _ in Task{@MainActor in self?.repositionIfNeeded()}}
        }
        if defaultsObservation==nil{
            defaultsObservation=NotificationCenter.default.publisher(for:UserDefaults.didChangeNotification)
                .sink{[weak self] _ in Task{@MainActor in self?.preferencesChanged()}}
        }
        refresh()
    }
    private func preferencesChanged(){
        if let call,call.computerUseEnabled != CallBallPreference.computerUse(defaults){
            call.setComputerUseEnabled(CallBallPreference.computerUse(defaults))
        }
        refresh()
    }
    func registerMainWindow(_ window:NSWindow?){
        if let window,!(window is CallBallPanel){mainWindow=window}
    }
    private func observePlayback(){
        let id=call?.phase == .speaking ? call?.captionRunID:nil
        if id != observedRunID{
            observedRunID=id
            captionStartedAt=id == nil ? nil:ContinuousClock.now
            captionTask?.cancel();captionTask=nil
            visual.set(.init())
        }
    }
    func refresh(){
        observePlayback()
        guard CallBallPreference.enabled(defaults),let call,call.active,let started=call.started,started != suppressedStart else{
            hide();return
        }
        let showCaption=CallBallPreference.computerUse(defaults) && call.computerUseEnabled
        let label=CallBallPreference.hangsUp(defaults) ? "语音通话悬浮球，点击头像直接挂断，右键更多操作":"语音通话悬浮球，点击头像返回，右键静音或挂断"
        if panel == nil{
            let size=Self.size
            let window=CallBallPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            window.isReleasedWhenClosed=false;window.isOpaque=false;window.backgroundColor = .clear;window.hasShadow=true
            window.level = .floating;window.hidesOnDeactivate=false;window.becomesKeyOnlyIfNeeded=true
            window.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
            window.isMovableByWindowBackground=false
            let host=NSHostingView(rootView:CallBallFace(call:call,visual:visual))
            let container=NSView(frame:NSRect(origin:.zero,size:size))
            host.frame=container.bounds;host.autoresizingMask=[.width,.height];container.addSubview(host)
            let hit=CallBallHitView(frame:container.bounds)
            hit.autoresizingMask=[.width,.height]
            hit.onClick={[weak self] in self?.performClick()}
            hit.onDragStart={[weak self] in self?.beginDrag()}
            hit.onDrag={[weak self] delta in self?.drag(delta)}
            hit.onDragEnd={[weak self] in self?.endDrag()}
            hit.onClickArea={[weak self] point,size in self?.clickable(point:point,size:size) ?? false}
            hit.onMenu={[weak self] in self?.menu() ?? NSMenu()}
            hit.setAccessibilityElement(true);hit.setAccessibilityRole(.button)
            hitView=hit
            container.addSubview(hit);window.contentView=container
            let preferred=lastOrigin ?? initialOrigin()
            let bounded=clamp(preferred);anchorOrigin=bounded
            window.setFrameOrigin(bounded);panel=window
            window.orderFrontRegardless()
        }
        hitView?.setAccessibilityLabel(label+(call.computerApproval != nil ? "，有电脑操作等待批准":""))
        if displaysFloatingCaption != showCaption{displaysFloatingCaption=showCaption}
        if showCaption,let id=observedRunID,!call.currentSentence.isEmpty,let start=captionStartedAt{
            if captionTask==nil{beginCaption(id,sentence:call.currentSentence,duration:call.currentSentenceDuration,start:start)}
        }else{
            captionTask?.cancel();captionTask=nil
            updatePresentation(prefix:"")
        }
    }
    private func beginCaption(_ runID:UUID,sentence:String,duration:TimeInterval?,start:ContinuousClock.Instant){
        let graphemes=Array(sentence)
        captionTask=Task{[weak self] in
            var shown = -1
            while !Task.isCancelled{
                guard let self,self.displaysFloatingCaption,self.observedRunID==runID,self.call?.phase == .speaking else{return}
                let elapsed=start.duration(to:.now).components
                let seconds=Double(elapsed.seconds)+Double(elapsed.attoseconds)/1e18
                let n=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? graphemes.count:CallCaptionTiming.visibleCount(elapsed:seconds,duration:duration,count:graphemes.count)
                if n != shown{
                    shown=n;self.updatePresentation(prefix:String(graphemes.prefix(n)))
                }
                if n>=graphemes.count{return}
                do{try await Task.sleep(for:.milliseconds(16))}catch{return}
            }
        }
    }
    private func updatePresentation(prefix:String,animate:Bool=true){
        guard let anchor=anchorOrigin,panel != nil else{return}
        let visible=screenFrame(anchor)
        let trailing=anchor.x+Self.size.width/2>visible.midX
        var next=CallBallPresentation(prefix:prefix,expanded:!prefix.isEmpty,trailingAvatar:trailing)
        var target=Self.size
        if !prefix.isEmpty{
            let maximumWidth=max(Self.size.width,min(620,visible.width-8))
            let maximumHeight=max(Self.size.height,min(230,visible.height-8))
            // The avatar/status badge has its own stable leading or trailing slot.
            let available=CGSize(width:max(44,maximumWidth-70+36),height:maximumHeight+10)
            let text=CallCaptionLayout.measure(text:prefix,playback:true,available:available,pointSize:18)
            target=CGSize(width:min(maximumWidth,max(Self.size.width,text.frame.width+70)),
                          height:min(maximumHeight,max(Self.size.height,text.frame.height)))
            next.fontSize=text.fontSize;next.radius=text.overflow || text.radius<text.frame.height/2 ? 24:target.height/2
            next.overflow=text.overflow
        }
        visual.set(next)
        hitView?.setAccessibilityValue(prefix)
        let frame=CallBallGeometry.frame(anchor:anchor,target:target,visible:visible)
        animateFrame(frame,animate:animate && dragStart==nil)
    }
    private func animateFrame(_ target:NSRect,animate:Bool){
        guard let panel else{return}
        if animate,frameTarget==target{return}
        frameTask?.cancel();frameTask=nil;frameTarget=target
        if panel.frame==target{return}
        guard animate,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{panel.setFrame(target,display:true);return}
        let start=panel.frame,clock=ContinuousClock.now
        let duration=target.width>start.width || target.height>start.height ? 0.18:0.24
        frameTask=Task{[weak self,weak panel] in
            while !Task.isCancelled{
                guard let self,let panel,self.panel===panel else{return}
                let e=clock.duration(to:.now).components
                let seconds=Double(e.seconds)+Double(e.attoseconds)/1e18
                let p=min(1,seconds/duration)
                panel.setFrame(CallBallGeometry.interpolate(start,target,progress:p),display:true)
                if p>=1{self.frameTask=nil;return}
                do{try await Task.sleep(for:.milliseconds(16))}catch{return}
            }
        }
    }
    func performClick(){
        guard call?.active == true else{return}
        if CallBallPreference.hangsUp(defaults){call?.hangUp();refresh()}
        else{returnToCall()}
    }
    func returnToCall(){
        guard call?.active == true else{return}
        reopen?()
        guard activateMain else{return}
        if let window=mainWindow,window.isMiniaturized{window.deminiaturize(nil)}
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func dismissForCall(){
        suppressedStart=call?.started
        hide()
    }
    func showForCall(){suppressedStart=nil;refresh()}
    private func hide(){
        captionTask?.cancel();captionTask=nil
        frameTask?.cancel();frameTask=nil;frameTarget=nil
        if let anchorOrigin{lastOrigin=anchorOrigin}
        if let panel{panel.orderOut(nil);panel.contentView=nil}
        panel=nil;hitView=nil;anchorOrigin=nil;dragStart=nil
        visual.set(.init())
        if displaysFloatingCaption{displaysFloatingCaption=false}
    }
    private func initialOrigin()->NSPoint{
        let screen=mainWindow?.screen ?? NSScreen.main ?? NSScreen.screens.first
        let visible=screen?.visibleFrame ?? NSRect(x:0,y:0,width:900,height:600)
        return NSPoint(x:visible.maxX-Self.size.width-20,y:visible.maxY-Self.size.height-30)
    }
    private func screenFrame(_ proposed:NSPoint)->NSRect{
        let screens=NSScreen.screens
        let chosen=CallBallGeometry.nearestScreen(anchor:proposed,screens:screens.map(\.frame)).map{screens[$0]}
        return (chosen ?? mainWindow?.screen ?? NSScreen.main ?? screens.first)?.visibleFrame ?? NSRect(x:0,y:0,width:900,height:600)
    }
    func clamp(_ proposed:NSPoint)->NSPoint{CallBallGeometry.clamp(proposed,visible:screenFrame(proposed))}
    func move(_ origin:NSPoint){
        let bounded=clamp(origin);lastOrigin=bounded;anchorOrigin=bounded
        updatePresentation(prefix:visual.presentation.prefix,animate:false)
    }
    private func beginDrag(){
        frameTask?.cancel();frameTask=nil;frameTarget=nil
        dragStart=anchorOrigin
    }
    private func drag(_ delta:NSPoint){
        guard let dragStart else{return}
        move(NSPoint(x:dragStart.x+delta.x,y:dragStart.y+delta.y))
    }
    private func endDrag(){dragStart=nil;updatePresentation(prefix:visual.presentation.prefix,animate:false)}
    private func repositionIfNeeded(){if let anchorOrigin{move(anchorOrigin)}}
    private func clickable(point:NSPoint,size:NSSize)->Bool{
        // The old click preference remains exclusive to the ball/avatar;
        // reading the expanded text cannot accidentally hang up the call.
        guard visual.presentation.expanded else{return true}
        return visual.presentation.trailingAvatar ? point.x>=size.width-70:point.x<=70
    }
    private func menu()->NSMenu{
        let menu=NSMenu()
        let open=NSMenuItem(title:call?.computerApproval != nil ? "返回通话并审批":"返回语音通话",action:#selector(openCall),keyEquivalent:"");open.target=self;menu.addItem(open)
        let mute=NSMenuItem(title:call?.muted == true ? "取消静音":"静音麦克风",action:#selector(toggleMic),keyEquivalent:"");mute.target=self;menu.addItem(mute)
        let close=NSMenuItem(title:"关闭悬浮球（保留通话）",action:#selector(closeBall),keyEquivalent:"");close.target=self;menu.addItem(close)
        menu.addItem(.separator())
        let end=NSMenuItem(title:"挂断",action:#selector(endCall),keyEquivalent:"");end.target=self;menu.addItem(end)
        return menu
    }
    @objc private func openCall(){returnToCall()}
    @objc private func toggleMic(){call?.toggleMute()}
    @objc private func closeBall(){dismissForCall();if CallBallPreference.computerUse(defaults){returnToCall()}}
    @objc private func endCall(){call?.hangUp();refresh()}
}
@MainActor private final class CallBallPanel:NSPanel{
    override var canBecomeKey:Bool{false}
    override var canBecomeMain:Bool{false}
}

/// Non-activating hit surface. Dragging either part moves the collapsed anchor;
/// a short press on the avatar retains the configured click behavior.
@MainActor private final class CallBallHitView:NSView{
    var onClick:(()->Void)?
    var onDragStart:(()->Void)?
    var onDrag:((NSPoint)->Void)?
    var onDragEnd:(()->Void)?
    var onClickArea:((NSPoint,NSSize)->Bool)?
    var onMenu:(()->NSMenu)?
    private var initialMouse:NSPoint?
    private var initialClickable=false
    private var moved=false
    override func acceptsFirstMouse(for event:NSEvent?)->Bool{true}
    override func mouseDown(with event:NSEvent){
        initialMouse=NSEvent.mouseLocation;moved=false
        initialClickable=onClickArea?(convert(event.locationInWindow,from:nil),bounds.size) ?? true
    }
    override func mouseDragged(with event:NSEvent){
        guard let initialMouse else{return}
        let now=NSEvent.mouseLocation,dx=now.x-initialMouse.x,dy=now.y-initialMouse.y
        if !moved && hypot(dx,dy)>4{moved=true;onDragStart?()}
        if moved{onDrag?(NSPoint(x:dx,y:dy))}
    }
    override func mouseUp(with event:NSEvent){
        if moved{onDragEnd?()}else if initialClickable{onClick?()}
        initialMouse=nil;moved=false;initialClickable=false
    }
    override func rightMouseDown(with event:NSEvent){
        if let menu=onMenu?(){NSMenu.popUpContextMenu(menu,with:event,for:self)}
    }
    override func accessibilityPerformPress()->Bool{onClick?();return true}
}
private struct CallBallFace:View{
    @ObservedObject var call:VoiceCallModel
    @ObservedObject var visual:CallBallVisualState
    @Environment(\.colorScheme) private var scheme
    private var status:Color{
        if call.computerApproval != nil{return .orange}
        if call.muted{return .orange}
        switch call.phase{
        case .speaking:return Color(red:0.29,green:0.67,blue:0.46)
        case .thinking,.synthesizing:return .blue
        case .recovering,.paused:return .orange
        default:return StudioTheme.accent(scheme)
        }
    }
    private var badgeSymbol:String{call.computerApproval != nil ? "exclamationmark.shield.fill":(call.muted ? "mic.slash.fill":"phone.fill")}
    private var timer:some View{
        Group{
            if call.computerApproval != nil{
                Text("待审批").font(.system(size:10,weight:.semibold))
                    .foregroundStyle(.orange).padding(.horizontal,5).padding(.vertical,2)
                    .background(.thickMaterial,in:Capsule())
            }else if let started=call.started{
                TimelineView(.periodic(from:started,by:1)){ctx in
                    let seconds=max(0,Int(ctx.date.timeIntervalSince(started)))
                    Text(String(format:"%02d:%02d",seconds/60,seconds%60)).font(.system(size:10,weight:.semibold,design:.monospaced))
                        .foregroundStyle(.primary).padding(.horizontal,6).padding(.vertical,2)
                        .background(.thickMaterial,in:Capsule())
                }
            }
        }
    }
    private var compact:some View{
        ZStack{
            Circle().fill(.regularMaterial)
            Circle().strokeBorder(status.opacity(0.60),lineWidth:2)
            VirtualChatMark(size:48).offset(y:-4)
            VStack{HStack{Spacer();Image(systemName:badgeSymbol)
                .font(.system(size:9,weight:.semibold))
                .foregroundStyle(.white).frame(width:20,height:20).background(status,in:Circle())
            };Spacer()}.padding(7)
            VStack{Spacer();timer}.padding(.bottom,5)
        }.padding(3)
    }
    private var expandedAvatar:some View{
        VStack(spacing:3){
            ZStack(alignment:.topTrailing){
                VirtualChatMark(size:43)
                Image(systemName:badgeSymbol)
                    .font(.system(size:8,weight:.semibold))
                    .foregroundStyle(.white).frame(width:17,height:17)
                    .background(status,in:Circle()).offset(x:5,y:-4)
            }
            timer
        }.frame(width:54)
    }
    private var spoken:Text{
        Text(verbatim:visual.presentation.prefix).foregroundColor(.primary)
            + Text("  ●").font(.system(size:9,weight:.bold)).foregroundColor(status)
    }
    @ViewBuilder private var spokenContent:some View{
        if visual.presentation.overflow{
            ScrollViewReader{proxy in
                ScrollView(.vertical){
                    spoken.font(.system(size:visual.presentation.fontSize,weight:.medium))
                        .multilineTextAlignment(.center).frame(maxWidth:.infinity).id("floating-caption-tail")
                }.scrollIndicators(.hidden)
                    .task(id:visual.presentation.prefix){proxy.scrollTo("floating-caption-tail",anchor:.bottom)}
            }
        }else{
            spoken.font(.system(size:visual.presentation.fontSize,weight:.medium))
                .multilineTextAlignment(.center).minimumScaleFactor(0.82)
                .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    var body:some View{
        GeometryReader{geometry in
            let size=geometry.size
            if !visual.presentation.expanded && size.width<=85 && size.height<=85{
                compact
            }else{
                let radius=min(size.height/2,visual.presentation.expanded ? visual.presentation.radius:41)
                let shape=RoundedRectangle(cornerRadius:radius,style:.continuous)
                ZStack{
                    shape.fill(.regularMaterial)
                    shape.strokeBorder(status.opacity(0.43),lineWidth:1.2)
                    HStack(spacing:9){
                        if !visual.presentation.trailingAvatar{expandedAvatar}
                        if size.width>100 && visual.presentation.expanded{spokenContent}
                        else{Spacer(minLength:0)}
                        if visual.presentation.trailingAvatar{expandedAvatar}
                    }.padding(.horizontal,8).padding(.vertical,8)
                }.clipShape(shape).padding(3)
            }
        }.accessibilityHidden(true)
    }
}

/// Capture only this app's own main window instead of searching or activating
/// another application's window. Re-register after reopening.
struct CallMainWindowProbe:NSViewRepresentable{
    let onWindow:(NSWindow?)->Void
    func makeNSView(context:Context)->Probe{let view=Probe();view.callback=onWindow;return view}
    func updateNSView(_ nsView:Probe,context:Context){nsView.callback=onWindow;if let window=nsView.window{onWindow(window)}}
    final class Probe:NSView{
        var callback:((NSWindow?)->Void)?
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();callback?(window)}
    }
}
