import SwiftUI
import AppKit

struct VoiceCallPage: View {
    @ObservedObject var call:VoiceCallModel
    let defaultSettings:APISettings
    let defaultKey:()throws->String
    @ObservedObject var savedAPIProfiles:SavedAPIProfiles
    let persona:String
    let voice:String
    let voiceProfile:CustomVoiceProfile?
    let voiceReady:Bool
    var ttsPreferences:GoogleTTSPreferences = .init()
    let volume:Float
    let blocked:Bool
    let onSettings:()->Void
    var floatingCaptionVisible=false
    var onShowCaptionHere:(()->Void)?=nil
    var captionStartedAt:ContinuousClock.Instant?=nil
    var onRestoreFloatingCaption:(()->Void)?=nil
    // Passed explicitly even when "current" follows a named chat connection.
    // Identical provider endpoints can belong to different accounts.
    var defaultProfileID=""
    @AppStorage(CallModelPolicy.catalogKey) private var catalogData=Data()
    @AppStorage(CallModelPolicy.pinKey) private var modelPins=Data()
    private typealias Choice=CallModelPolicy.Choice
    @State private var pendingChoice:Choice?
    @State private var afterSheetChoice:Choice?
    @Environment(\.locale) private var locale
    private func tr(_ key:String)->String{AppLanguage.localized(key,locale:locale)}
    private func finishModelSheet(){pendingChoice=afterSheetChoice;afterSheetChoice=nil}
    @State private var editingModel=false
    @State private var manualModel=""
    @AppStorage(CallBallPreference.computerUseKey) private var computerUseEnabled=false
    @AppStorage("studio.asr.language.v1") private var asrLanguage="zh"
    @AppStorage(CallBallPreference.enabledKey) private var floatingBallEnabled=true
    @AppStorage("studio.call.providers.v1") private var providerData=Data()
    @AppStorage("studio.call.selectedProvider") private var selection="current"
    @AppStorage("studio.call.currentLowReasoning") private var currentLow=false
    @State private var adding=false
    @State private var confirmRemoval=false
    @State private var confirmMigration=false
    @State private var issue=""
    @State private var typedDraft=""
    @Namespace private var callMotion
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var providers:[CallProvider] { (try? JSONDecoder().decode([CallProvider].self,from:providerData)) ?? [] }
    private var selected:CallProvider? {providers.first{$0.id.uuidString==selection}}
    private struct Source {
        let base:String
        let account:String
        let current:String
        let models:[String]
        let name:String
        let legacyManual:Bool
        let explicitLow:Bool
        var scope:String{CallModelPolicy.scope(base,account:account)}
        var automatic:String{CallModelPolicy.automatic(current:current,models:models)}
    }
    private func savedSource(_ route:String)->(SavedAPIProfile,SavedAPIModel?)? {
        let parts=route.split(separator:":").map(String.init)
        guard parts.count>=2,let profile=savedAPIProfiles.profile(parts[1]) else{return nil}
        if parts.count==2,parts[0]=="auto"{return (profile,nil)}
        guard parts.count==3,parts[0]=="shared",let model=profile.models.first(where:{$0.id.uuidString==parts[2]}) else{return nil}
        return (profile,model)
    }
    private func source(for route:String)->Source? {
        if route=="current" {
            if !defaultProfileID.isEmpty {
                guard let p=savedAPIProfiles.profile(defaultProfileID),
                    let endpoint=try? ChatAPI.endpoint(defaultSettings.baseURL),
                    let saved=try? ChatAPI.endpoint(p.baseURL),endpoint==saved else{return nil}
                return .init(base:p.baseURL,account:"profile:"+p.id.uuidString,current:defaultSettings.model,models:p.models.map(\.model),name:p.name,legacyManual:false,explicitLow:currentLow)
            }
            return .init(base:defaultSettings.baseURL,account:"default",current:defaultSettings.model,models:CallModelPolicy.Catalog.read(catalogData,base:defaultSettings.baseURL),name:"当前陪聊 API",legacyManual:false,explicitLow:currentLow)
        }
        if let (p,m)=savedSource(route) {
            return .init(base:p.baseURL,account:"profile:"+p.id.uuidString,current:m?.model ?? p.models.first?.model ?? "",models:p.models.map(\.model),name:p.name,legacyManual:m != nil,explicitLow:currentLow)
        }
        if let p=providers.first(where:{$0.id.uuidString==route}){
            return .init(base:p.baseURL,account:"call:"+p.id.uuidString,current:p.model,models:[p.model],name:p.name,legacyManual:true,explicitLow:p.lowReasoning)
        }
        return nil
    }
    private var activeSource:Source?{source(for:selection)}
    private var config:APISettings {
        guard let source=activeSource else{return .init(baseURL:"",model:"",reasoningEffort:nil)}
        let pin=CallModelPolicy.Pin.read(modelPins,scope:source.scope)
        let id=pin ?? (source.legacyManual ? source.current:source.automatic)
        let knownFast=(try? ChatAPI.endpoint(source.base)).flatMap{CallStreamingAPI.flashOptions(url:$0,model:id)} != nil
        // Unknown/incompatible endpoints receive no automatic vendor fields.
        // Retain low effort only for explicitly selected configurations there.
        let low=knownFast || ((pin != nil || source.legacyManual) && source.explicitLow)
        return .init(baseURL:source.base,model:id,reasoningEffort:low ? "low":nil)
    }
    private var host:String { (try? ChatAPI.endpoint(config.baseURL).host) ?? "尚未配置" }
    private var title:String {activeSource?.name ?? "当前 API"}
    private func propose(_ route:String,model:String?,afterSheet:Bool=false) {
        guard !call.active,let s=source(for:route),!s.scope.isEmpty else{return}
        let clean=model?.trimmingCharacters(in:.whitespacesAndNewlines)
        let effective=clean ?? s.automatic
        guard ModelSelection.validModel(effective) else{return}
        let choice=Choice(route:route,scope:s.scope,model:clean,effective:effective,provider:s.name)
        if afterSheet{afterSheetChoice=choice}else{pendingChoice=choice}
    }
    private func confirm(_ choice:Choice){
        guard let s=source(for:choice.route),
              let updated=choice.confirmed(pins:modelPins,active:call.active,liveScope:s.scope,liveAuto:s.automatic) else{
            issue=tr("连接或可用模型已变化，请重新选择。");return
        }
        modelPins=updated;selection=choice.route;issue=""
    }
    @Environment(\.studioTone) private var studioTone
    private var accent:Color {studioTone.accent(scheme)}
    // The timer is set only after the voicebank prewarm completes. Keeping the
    // visual state keyed to it avoids moving the avatar during the ring.
    private var connected:Bool {call.started != nil}
    private var connectionMotion:Animation? {
        reduceMotion ? nil : .timingCurve(0.22,0.82,0.24,1,duration:0.46)
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:12) {
                if connected {
                    HStack(spacing:9) {
                        callMark(size:42)
                        Text("VirtualChat 伙伴").font(.headline.weight(.semibold)).lineLimit(1)
                    }
                    .accessibilityElement(children:.combine)
                    .transition(.identity)
                }
                Menu {
                    Button {propose("current",model:nil)} label:{
                        Label("跟随当前陪聊连接 · 自动选 Flash",systemImage:selection=="current" && activeSource.flatMap{CallModelPolicy.Pin.read(modelPins,scope:$0.scope)}==nil ? "checkmark.circle.fill":"circle")
                    }
                    if let s=activeSource {
                        Menu("本连接的通话模型"){
                            Text(verbatim:tr("当前：")+config.model)
                            Group {
                                Button(tr(selected == nil ? "恢复自动选择 Flash":"恢复服务配置的模型")){
                                    let route=selection.hasPrefix("shared:") ? "auto:"+String(selection.split(separator:":")[1]):selection
                                    propose(route,model:nil)
                                }
                            }
                            Divider()
                            ForEach(CallModelPolicy.clean([s.current]+s.models),id:\.self){model in
                                Button{propose(selection,model:model)}label:{Label(model,systemImage:config.model==model ? "checkmark.circle.fill":"circle")}
                            }
                            Button("输入其他模型 ID…"){manualModel="";editingModel=true}
                        }
                    }
                    ForEach(savedAPIProfiles.profiles){profile in
                        Menu(profile.name){
                            Button("自动选 Flash"){propose("auto:"+profile.id.uuidString,model:nil)}
                            Divider()
                            ForEach(profile.models){model in
                                let id="shared:"+profile.id.uuidString+":"+model.id.uuidString
                                Button{propose(id,model:model.model)}label:{Label(model.model,systemImage:selection==id ? "checkmark.circle.fill":"circle")}
                            }
                        }
                    }
                    if !savedAPIProfiles.profiles.isEmpty && !providers.isEmpty{Divider()}
                    ForEach(providers) { p in
                        Button {propose(p.id.uuidString,model:p.model)} label:{
                            Label(p.name,systemImage:selection==p.id.uuidString ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    Divider()
                    Button("添加 API 服务…"){adding=true}.disabled(providers.count>=12)
                    Button("配置当前 API…",action:onSettings)
                    if let s=activeSource,(CallModelPolicy.Pin.read(modelPins,scope:s.scope) != nil || s.legacyManual),
                       (try? ChatAPI.endpoint(s.base)).flatMap({CallStreamingAPI.flashOptions(url:$0,model:config.model)})==nil {
                        Button(config.reasoningEffort=="low" ? "快速模式：低推理 · 切换为模型默认" : "快速模式：模型默认 · 使用低推理"){toggleFast()}
                    }
                    if selected != nil {
                        Button("迁移所选服务旧 Key…"){confirmMigration=true}
                        Button("移除所选服务…",role:.destructive){confirmRemoval=true}
                    }
                } label:{
                    HStack(spacing:7) {
                        Image(systemName:"server.rack")
                        Text(title).font(.callout.weight(.medium)).lineLimit(1).frame(maxWidth:210)
                    }.padding(.horizontal,6)
                }.menuStyle(.borderlessButton).fixedSize().disabled(call.active)
                    .accessibilityLabel("选择通话 API 服务")
                    .studioTip("选择服务和快速模型 · 通话中不能切换")
                Spacer()
                if computerUseEnabled {computerUseMenu}
                if call.active {
                    Label("语音通话",systemImage:"lock.circle.fill").font(.caption.weight(.medium)).foregroundStyle(accent)
                } else {
                    Button(action:onSettings){Image(systemName:"gearshape")}.buttonStyle(StudioQuietButtonStyle())
                        .studioTip("声库及 API 设置").accessibilityLabel("通话设置")
                }
            }.frame(minHeight:42).padding(.horizontal,26).padding(.top,18)
            // Fixed-height status and control regions leave a single, flexible
            // viewport. Caption morphs never participate in those stacks.
            GeometryReader { geometry in
                let available=geometry.size
                if connected {
                    if floatingCaptionVisible {
                        VStack(spacing:10){
                            Image(systemName:"bubble.left.and.bubble.right").font(.title2.weight(.medium)).foregroundStyle(accent)
                            Text("当句字幕显示在悬浮球").font(.callout).foregroundStyle(.secondary)
                            if let onShowCaptionHere{
                                Button("改在这里显示",action:onShowCaptionHere)
                                    .buttonStyle(StudioQuietButtonStyle())
                            }
                        }.position(x:available.width/2,y:available.height/2)
                    }else{
                        CallCaptionMorph(sentence:call.currentSentence,
                            runID:call.phase == .speaking ? call.captionRunID:nil,
                            duration:call.currentSentenceDuration,hint:sentenceHint,
                            available:available,accent:accent,
                            surface:studioTone.surface(scheme,.card),
                            startedAt:captionStartedAt)
                            .transition(reduceMotion ? .identity : .opacity)
                    }
                } else {
                    let diameter=min(176,max(96,available.height-36))
                    VStack(spacing:8) {
                        ZStack {
                            Circle().strokeBorder(accent.opacity(0.13),lineWidth:1).frame(width:diameter,height:diameter)
                            Circle().strokeBorder(accent.opacity(call.active ? 0.27 : 0.07),lineWidth:1).frame(width:diameter*0.87,height:diameter*0.87)
                            Circle().fill(accent.opacity(call.active ? 0.10 : 0.03)).frame(width:diameter*0.78,height:diameter*0.78)
                            callMark(size:diameter*118/176)
                        }
                        Text("VirtualChat 伙伴").font(.system(size:25,weight:.semibold,design:.rounded))
                    }
                    .position(x:available.width/2,y:available.height/2)
                    .transition(.identity)
                }
            }
            VStack(spacing:7) {
                if let started=call.started {
                    TimelineView(.periodic(from:started,by:1)) { context in
                        let seconds=max(0,Int(context.date.timeIntervalSince(started)))
                        Text(String(format:"%02d:%02d",seconds/60,seconds%60))
                            .font(.system(.title3,design:.monospaced)).foregroundStyle(.secondary)
                    }
                } else {
                    Text("语音通话").font(.subheadline).foregroundStyle(.secondary)
                }
                HStack(spacing:8) {
                    Circle().fill(call.phase == .paused ? Color.orange : (call.active ? accent : Color.secondary.opacity(0.5))).frame(width:7,height:7)
                    Text(LocalizedStringKey(call.status)).font(.callout.weight(.medium)).help([call.latestLatency?.tooltip, call.callTimingTooltip].compactMap{$0}.joined(separator:"\n\n"))
                }.foregroundStyle(.secondary)
                if !call.warning.isEmpty || !issue.isEmpty {
                    Text(issue.isEmpty ? call.warning : issue).font(.caption).foregroundStyle(.orange)
                        .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth:390)
                }
                if call.active,call.phase == .paused,let help=call.recognitionHelp {
                    Button(help == .dictation ? "打开系统听写设置" : (help == .microphone ? "打开麦克风权限" : "打开语音识别权限")) {
                        let destination:String
                        switch help {
                        case .dictation:destination="x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
                        case .microphone:destination="x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
                        case .speechRecognition:destination="x-apple.systempreferences:com.apple.preference.security?Privacy_SpeechRecognition"
                        }
                        if let url=URL(string:destination){NSWorkspace.shared.open(url)}
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
                if call.active,!call.queuedSpeech.isEmpty {
                    let latest=call.queuedSpeech.split(separator:"\n").last ?? ""
                    CallInputCaption(label:"补充已排队",text:String(latest.prefix(100))).id(call.queuedSpeech)
                } else if call.active,!call.heardText.isEmpty,call.phase == .thinking || call.phase == .synthesizing {
                    if call.lastInputWasTyped {
                        Text("你："+String(call.heardText.prefix(100))).font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth:360)
                    }else{
                        CallInputCaption(label:"已识别：",text:String(call.heardText.prefix(100))).id(call.heardText)
                    }
                }
                if call.canSkip{Button("跳过本轮"){call.interrupt()}.buttonStyle(.borderless).font(.caption)}
            }.frame(height:102,alignment:.top)
            VStack(spacing:15) {
                HStack(spacing:24) {
                    if call.active {
                        control(call.muted ? "mic.slash.fill" : "mic.fill", label:call.muted ? "取消静音" : "静音", color:call.muted ? .orange : accent,action:call.toggleMute)
                        control("phone.down.fill",label:"挂断",color:.red,prominent:true,action:call.hangUp)
                        if call.phase == .paused {
                            control("play.fill",label:call.retryTitle,color:accent,action:call.resume)
                        } else if [.thinking,.synthesizing,.speaking].contains(call.phase) {
                            control("forward.end.fill",label:"打断回复",color:accent,action:call.interrupt)
                        } else {
                            Color.clear.frame(width:54,height:54).accessibilityHidden(true)
                        }
                    } else {
                        Color.clear.frame(width:54,height:54).accessibilityHidden(true)
                        control("phone.fill",label:"开始语音通话",color:accent,prominent:true,action:start)
                            .opacity(blocked ? 0.6:1)
                        Color.clear.frame(width:54,height:54).accessibilityHidden(true)
                    }
                }.frame(height:72)
                if connected {
                    HStack(spacing:8){
                        TextField("输入文字代替说话…",text:$typedDraft)
                            .textFieldStyle(.plain).onSubmit(sendTypedTurn)
                            .accessibilityIdentifier("call.typedInput")
                        Button(action:sendTypedTurn){
                            Image(systemName:"arrow.up.circle.fill").font(.title3)
                        }.buttonStyle(.plain).foregroundStyle(accent)
                            .disabled(!typedDraftValid)
                            .accessibilityLabel("发送通话文字").accessibilityIdentifier("call.sendTyped")
                    }
                    .padding(.horizontal,12).padding(.vertical,6).frame(maxWidth:340)
                    .background(.thinMaterial,in:Capsule())
                    .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.22),lineWidth:1))
                    if typedDraft.count>4000 {Text("最多输入 4000 个字符").font(.caption2).foregroundStyle(.secondary)}
                }
                // A short, visible disclosure before joining; no audio is sent.
                VStack(spacing:4) {
                    Text("本机识别 · 文字发送至 \(host)").font(.caption).foregroundStyle(.secondary)
                    if call.phase == .listening {Text("自然说话，停顿后自动回复").font(.caption2).foregroundStyle(.secondary)}

                    if !call.active || call.phase == .connecting {
                        if LocalASREnginePreference.usesLocal && LocalASRSession.isAvailable{
                            Text(LocalizedStringKey(asrLanguage == "bilingual" ? "本地中英流式识别 · 音频不上云":"本地轻量流式识别 · 音频不上云")).font(.caption2).foregroundStyle(.secondary)
                        }else if #available(macOS 26.0, *){
                            Text("Apple 设备端识别 · 首次可能需下载语言资源").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if !call.active {
                        Text(voiceReady ? (config.model.isEmpty ? "请先选择 API 快速模型" : config.model) : "请先选择可用的本地声库或 Google TTS")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.multilineTextAlignment(.center).frame(height:50,alignment:.top)
            }.padding(.bottom,26)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .animation(connectionMotion,value:connected)
        .onChange(of:connected){_,isConnected in if !isConnected{typedDraft=""}}
        .onAppear{
            call.setComputerUseEnabled(computerUseEnabled)
            if computerUseEnabled{call.refreshComputerApplications()}
        }
        .onChange(of:computerUseEnabled){_,enabled in
            call.setComputerUseEnabled(enabled)
            if enabled{call.refreshComputerApplications()}
        }
        .sheet(item:Binding(get:{call.computerApproval},set:{_ in})) { approval in
            CallComputerApprovalSheet(call:call,approval:approval)
        }
        .sheet(isPresented:$editingModel,onDismiss:finishModelSheet) {
            VStack(alignment:.leading,spacing:14){
                Text("自定义通话模型").font(.headline)
                TextField("当前连接下的模型 ID",text:$manualModel).textFieldStyle(.roundedBorder)
                HStack{Spacer();Button("取消"){editingModel=false}.keyboardShortcut(.cancelAction)
                    Button("下一步"){propose(selection,model:manualModel,afterSheet:true);editingModel=false}
                        .keyboardShortcut(.defaultAction).disabled(!ModelSelection.validModel(manualModel))}
            }.padding(22).frame(width:380)
        }
        .alert("更改语音通话模型？",isPresented:Binding(get:{pendingChoice != nil},set:{if !$0{pendingChoice=nil}}),presenting:pendingChoice){ choice in
            Button("取消",role:.cancel){}
            Button("确认切换"){confirm(choice)}
        } message:{ choice in
            Text(verbatim:tr("此更改只影响语音通话，可能增加等待时间或费用。若模型不可用，将无法接通。")+"\n"+choice.provider+" · "+choice.effective)
        }
        .sheet(isPresented:$adding,onDismiss:finishModelSheet) { CallProviderForm(count:providers.count,onSave:add) }
        .confirmationDialog("迁移旧版通话 API Key？",isPresented:$confirmMigration,titleVisibility:.visible) {
            Button("取消",role:.cancel){}
            Button("迁移"){migrateSelected()}
        } message:{Text("仅迁移所选服务到对应本机私有文件；可能出现一次钥匙串确认，原密钥不被删除，不发起联网请求。")}
        .alert("移除所选 API 服务？",isPresented:$confirmRemoval) {
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){remove()}
        } message:{Text("仅移除本应用的通话服务配置与该服务密钥，不影响原 API 账户。")}
    }
    private var computerUseMenu:some View{
        Menu {
            if let target=call.computerSelected{
                Text("当前目标："+target.name)
            }else{Text("尚未选择目标应用")}
            Divider()
            if call.computerApplications.isEmpty{Text("没有正在运行的受支持应用")}
            ForEach(call.computerApplications){target in
                Button{call.selectComputerTarget(target)}label:{
                    Label(target.name,systemImage:call.computerSelected==target ? "checkmark.circle.fill":"circle")
                }
            }
            Button("取消选择"){call.selectComputerTarget(nil)}.disabled(call.computerSelected==nil)
            Button("刷新目标应用和权限"){call.refreshComputerApplications()}
            Divider()
            if call.computerTrusted{Text("macOS 辅助功能已授权")}
            else{Button("打开辅助功能授权…"){call.requestComputerPermission()}}
            if floatingBallEnabled && !floatingCaptionVisible,call.active,let onRestoreFloatingCaption{
                Divider();Button("恢复悬浮球字幕",action:onRestoreFloatingCaption)
            }
        }label:{
            Image(systemName:call.computerSelected==nil ? "cursorarrow.rays":"cursorarrow.motionlines")
                .foregroundStyle(call.computerTrusted && call.computerSelected != nil ? accent:.secondary)
                .help(call.computerSelected.map{"电脑操作："+$0.name} ?? "选择电脑操作目标")
        }.menuStyle(.borderlessButton).fixedSize()
            .accessibilityLabel("选择电脑操作目标及授权")
            .studioTip("电脑操作 · 选择应用及授权")
    }
    private func callMark(size:CGFloat)->some View {
        VirtualChatMark(size:size)
            .shadow(color:accent.opacity(connected ? 0.10 : 0.17),radius:connected ? 5 : 16,y:connected ? 2 : 6)
            .matchedGeometryEffect(id:"voice-call-avatar",in:callMotion,properties:.frame)
            .transition(.identity)
    }
    private var typedDraftValid:Bool {
        !typedDraft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && typedDraft.count<=4000
    }
    private func sendTypedTurn(){
        if call.submitTypedTurn(typedDraft){typedDraft=""}
    }
    private var sentenceHint:String {
        if call.muted{return "麦克风已静音"}
        switch call.phase {
        case .thinking,.synthesizing:return "正在准备回复"
        case .paused:return "通话已暂停"
        case .recovering:return "正在恢复识别"
        case .speaking:return "正在说话"
        default:return "等待你说话"
        }
    }
    private func control(_ symbol:String,label:String,color:Color,prominent:Bool=false,action:@escaping()->Void)->some View {
        Button(action:action) {
            Image(systemName:symbol).font(.system(size:prominent ? 25 : 19,weight:.semibold))
                .foregroundStyle(prominent ? Color.white : color)
                .frame(width:prominent ? 72 : 54,height:prominent ? 72 : 54)
                .background(prominent ? color : color.opacity(0.12),in:Circle())
                .overlay(Circle().strokeBorder(color.opacity(0.15),lineWidth:1))
        }.buttonStyle(.plain).accessibilityLabel(label).studioTip(label)
    }
    private func start(){
        issue=""
        guard activeSource != nil else{issue="已保存的通话服务不存在，请重新选择。";return}
        guard !blocked else{issue="请先结束其他语音播放或工作任务。";return}
        guard voiceReady else{issue="请先在语音设置安装本地声库，或选择 Google TTS。";return}
        guard CallVolumePreference.valid(volume) else{issue="通话音量超出有效范围。";return}
        guard ModelSelection.validModel(config.model) else{issue="请先选择有效的快速模型。";return}
        do {
            let key: String
            if let selected {try selected.validate();key=try CallKeychain.load(selected.id,baseURL:selected.baseURL)}
            else if let (profile,_)=savedSource(selection) {key=try savedAPIProfiles.key(for:profile.id.uuidString,expectedBase:config.baseURL)}
            else {key=try defaultKey()}
            let endpoint=try ChatAPI.endpoint(config.baseURL)
            if key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
               !["localhost","127.0.0.1","[::1]","::1"].contains(endpoint.host?.lowercased() ?? ""),
               APIProviderPreset.choices.contains(where:{!APIExtras.credentialDestinationChanged(from:$0.baseURL,to:config.baseURL)}){
                throw CallError("该官方服务需要 API Key，请配置当前服务或重新添加通话服务。")
            }
            call.start(.init(settings:config,key:key,persona:persona,voice:voice,profile:voiceProfile,volume:volume,computerUseEnabled:computerUseEnabled,ttsPreferences:ttsPreferences))
        }catch{issue=error.localizedDescription}
    }
    private func migrateSelected(){
        guard let selected,!call.active else{return}
        do {
            let imported=try CallKeychain.migrateLegacy(selected.id,baseURL:selected.baseURL)
            issue=imported ? "旧密钥已迁移至本机私有文件。" : "没有旧密钥或已存在本机配置。"
        }catch{issue="迁移未完成："+error.localizedDescription}
    }
    private func toggleFast(){
        guard !call.active else{return}
        if let selected{
            do{var next=providers;guard let index=next.firstIndex(where:{$0.id==selected.id})else{return};next[index].lowReasoning.toggle();providerData=try JSONEncoder().encode(next)}
            catch{issue="无法保存快速模式。"}
        }else{currentLow.toggle()}
    }
    private func add(_ provider:CallProvider,key:String) throws{
        try provider.validate()
        guard providers.count<12 else{throw CallError("最多保存12个通话服务。")}
        let next=try JSONEncoder().encode(providers+[provider])
        try CallKeychain.save(key,for:provider.id,baseURL:provider.baseURL)
        providerData=next;issue="";propose(provider.id.uuidString,model:provider.model,afterSheet:true);adding=false
    }
    private func remove(){
        guard let selected,!call.active else{return}
        do{
            let next=try JSONEncoder().encode(providers.filter{$0.id != selected.id})
            try CallKeychain.remove(selected.id,baseURL:selected.baseURL)
            providerData=next;selection="current";issue=""
        }catch{issue=error.localizedDescription}
    }
}
private struct CallComputerApprovalSheet:View {
    @ObservedObject var call:VoiceCallModel
    let approval:CallComputerApproval
    var body:some View{
        VStack(alignment:.leading,spacing:14){
            HStack(spacing:10){
                Image(systemName:"exclamationmark.shield").font(.title2).foregroundStyle(.orange)
                VStack(alignment:.leading,spacing:3){
                    Text(verbatim:approval.title).font(.headline)
                    Text("仅批准此项操作；每次读取、操作及结果发送需要单独确认。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            ScrollView{
                Text(verbatim:approval.description).font(.system(.body,design:.monospaced))
                    .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
            }.frame(height:225).padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:12))
            HStack{
                Button(call.muted ? "取消静音":"静音"){call.toggleMute()}
                Button("挂断",role:.destructive){call.hangUp()}
                Spacer()
                Button("拒绝",role:.cancel){call.denyComputer(approval.id)}
                Button(approval.confirmLabel){call.approveComputer(approval.id)}
                    .buttonStyle(.borderedProminent)
            }.buttonBorderShape(.capsule)
        }.padding(24).frame(width:540).interactiveDismissDisabled(true)
    }
}
private struct CallProviderForm:View {
    let count:Int
    let onSave:(CallProvider,String)throws->Void
    @Environment(\.dismiss) private var dismiss
    @State private var name=""
    @State private var base=""
    @State private var model=""
    @State private var key=""
    @State private var low=false
    @State private var issue=""
    var body:some View {
        VStack(alignment:.leading,spacing:17) {
            HStack{Image(systemName:"server.rack").foregroundStyle(.secondary);Text("添加通话 API").font(.title2.weight(.semibold));Spacer()}
            Menu("从服务商预设填入…"){
                ForEach(APIProviderPreset.choices){preset in
                    Button(preset.name){
                        if APIExtras.credentialDestinationChanged(from:base,to:preset.baseURL){key="";model=""}
                        name=preset.name;base=preset.baseURL
                        // Providers with documented low reasoning support can start
                        // with that choice; the user can change it before saving.
                        low=["anthropic","google","minimax"].contains(preset.id)
                    }
                }
            }
            TextField("服务名称（如 OpenAI、DeepSeek、自定义）",text:$name)
            TextField("兼容 Chat Completions 的 Base URL",text:Binding(get:{base},set:{new in if APIExtras.credentialDestinationChanged(from:base,to:new){key="";model=""};base=new}))
            TextField("该服务的快速模型 ID",text:$model)
            SecureField("该服务的 API Key（本机模型可留空）",text:$key)
            Toggle("使用低推理强度（仅支持此参数的模型）",isOn:$low)
                .help("关闭时不传 reasoning_effort，兼容普通快速模型。")
            Text("密钥保存在本机私有文件，不再自动访问钥匙串。只有你启动该服务通话并说话时，才向该地址发送文字。").font(.caption).foregroundStyle(.secondary)
            if !issue.isEmpty{Text(issue).font(.caption).foregroundStyle(.red)}
            HStack{Spacer();Button("取消"){dismiss()}.keyboardShortcut(.cancelAction)
                Button("保存"){do{try onSave(.init(name:name.trimmingCharacters(in:.whitespacesAndNewlines),baseURL:base.trimmingCharacters(in:.whitespacesAndNewlines),model:model.trimmingCharacters(in:.whitespacesAndNewlines),lowReasoning:low),key);key=""}catch{issue=error.localizedDescription}}
                    .keyboardShortcut(.defaultAction).modifier(StudioActionStyle(prominent:true))
                    .disabled(name.isEmpty || base.isEmpty || model.isEmpty || count>=12)}
        }.padding(26).frame(width:490).textFieldStyle(.roundedBorder)
        .onDisappear{key=""}
    }
}
