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
    let volume:Float
    let blocked:Bool
    let onSettings:()->Void
    @AppStorage("studio.call.providers.v1") private var providerData=Data()
    @AppStorage("studio.call.selectedProvider") private var selection="current"
    @AppStorage("studio.call.currentLowReasoning") private var currentLow=false
    @State private var adding=false
    @State private var confirmRemoval=false
    @State private var confirmMigration=false
    @State private var issue=""
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var providers:[CallProvider] { (try? JSONDecoder().decode([CallProvider].self,from:providerData)) ?? [] }
    private var selected:CallProvider? {providers.first{$0.id.uuidString==selection}}
    private var sharedSelection:(SavedAPIProfile,SavedAPIModel)? {
        let parts=selection.split(separator:":").map(String.init)
        guard parts.count==3,parts[0]=="shared",let profile=savedAPIProfiles.profile(parts[1]),
              let model=profile.models.first(where:{$0.id.uuidString==parts[2]}) else{return nil}
        return (profile,model)
    }
    private var config:APISettings {
        if let selected {return selected.settings}
        if let (profile,model)=sharedSelection{return .init(baseURL:profile.baseURL,model:model.model,reasoningEffort:currentLow ? "low":nil)}
        // Do not inherit a possibly incompatible reasoning option from chat.
        // A user can explicitly enable low reasoning for models that support it.
        var value=defaultSettings
        value.reasoningEffort=currentLow ? "low":nil
        return value
    }
    private var host:String { (try? ChatAPI.endpoint(config.baseURL).host) ?? "尚未配置" }
    private var title:String {selected?.name ?? sharedSelection.map{$0.0.name+" · "+$0.1.model} ?? "当前 API"}
    @Environment(\.studioTone) private var studioTone
    private var accent:Color {studioTone.accent(scheme)}
    var body:some View {
        VStack(spacing:0) {
            HStack {
                Menu {
                    Button {selection="current";issue=""} label:{
                        Label("当前陪聊 API",systemImage:selection=="current" ? "checkmark.circle.fill" : "circle")
                    }
                    ForEach(savedAPIProfiles.profiles){profile in
                        Menu(profile.name){
                            ForEach(profile.models){model in
                                let id="shared:"+profile.id.uuidString+":"+model.id.uuidString
                                Button{selection=id;issue=""}label:{Label(model.model,systemImage:selection==id ? "checkmark.circle.fill":"circle")}
                            }
                        }
                    }
                    if !savedAPIProfiles.profiles.isEmpty && !providers.isEmpty{Divider()}
                    ForEach(providers) { p in
                        Button {selection=p.id.uuidString;issue=""} label:{
                            Label(p.name,systemImage:selection==p.id.uuidString ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    Divider()
                    Button("添加 API 服务…"){adding=true}.disabled(providers.count>=12)
                    Button("配置当前 API…",action:onSettings)
                    Button(config.reasoningEffort=="low" ? "快速模式：低推理 · 切换为模型默认" : "快速模式：模型默认 · 使用低推理"){toggleFast()}
                    if selected != nil {
                        Button("迁移所选服务旧 Key…"){confirmMigration=true}
                        Button("移除所选服务…",role:.destructive){confirmRemoval=true}
                    }
                } label:{
                    HStack(spacing:7) {
                        Image(systemName:"server.rack")
                        Text(title).font(.callout.weight(.medium)).lineLimit(1)
                    }.padding(.horizontal,6)
                }.menuStyle(.borderlessButton).fixedSize().disabled(call.active)
                    .accessibilityLabel("选择通话 API 服务")
                    .studioTip("选择服务和快速模型 · 通话中不能切换")
                Spacer()
                if call.active {
                    Label("语音通话",systemImage:"lock.circle.fill").font(.caption.weight(.medium)).foregroundStyle(accent)
                } else {
                    Button(action:onSettings){Image(systemName:"gearshape")}.buttonStyle(StudioQuietButtonStyle())
                        .studioTip("声库及 API 设置").accessibilityLabel("通话设置")
                }
            }.padding(.horizontal,26).padding(.top,18)
            Spacer(minLength:12)
            VStack(spacing:18) {
                ZStack {
                    Circle().strokeBorder(accent.opacity(0.13),lineWidth:1).frame(width:176,height:176)
                    Circle().strokeBorder(accent.opacity(call.active ? 0.27 : 0.07),lineWidth:1).frame(width:153,height:153)
                    Circle().fill(accent.opacity(call.phase == .speaking || call.phase == .listening ? 0.10 : 0.03)).frame(width:138,height:138)
                    VirtualChatMark(size:118).shadow(color:accent.opacity(0.17),radius:16,y:6)
                }
                .animation(reduceMotion ? nil : .easeInOut(duration:0.35),value:call.phase)
                Text("VirtualChat 伙伴").font(.system(size:28,weight:.semibold,design:.rounded))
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
                    Text(LocalizedStringKey(call.status)).font(.callout.weight(.medium))
                }.foregroundStyle(.secondary)
                if !call.warning.isEmpty || !issue.isEmpty {
                    Text(issue.isEmpty ? call.warning : issue).font(.caption).foregroundStyle(.orange)
                        .multilineTextAlignment(.center).frame(maxWidth:390)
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
                if call.active,!call.heardText.isEmpty,call.phase == .thinking {
                    Text("已识别："+String(call.heardText.prefix(100))).font(.caption).foregroundStyle(.secondary).lineLimit(2).frame(maxWidth:360)
                }
                if call.active,!call.replyText.isEmpty,[.synthesizing,.speaking,.paused].contains(call.phase){
                    Text(String(call.replyText.prefix(160))).font(.caption).foregroundStyle(.secondary).lineLimit(3).frame(maxWidth:370)
                }
                if call.canSkip{Button("跳过本轮"){call.interrupt()}.buttonStyle(.borderless).font(.caption)}
            }
            Spacer(minLength:12)
            VStack(spacing:15) {
                HStack(spacing:24) {
                    if call.active {
                        control(call.muted ? "mic.slash.fill" : "mic.fill", label:call.muted ? "取消静音" : "静音", color:call.muted ? .orange : accent,action:call.toggleMute)
                        control("phone.down.fill",label:"挂断",color:.red,prominent:true,action:call.hangUp)
                        if call.phase == .paused {
                            control("play.fill",label:call.retryTitle,color:accent,action:call.resume)
                        } else if [.thinking,.synthesizing,.speaking].contains(call.phase) {
                            control("forward.end.fill",label:"打断回复",color:accent,action:call.interrupt)
                        }
                    } else {
                        control("phone.fill",label:"开始语音通话",color:accent,prominent:true,action:start)
                            .opacity(blocked ? 0.6:1)
                    }
                }
                // A short, visible disclosure before joining; no audio is sent.
                VStack(spacing:4) {
                    Text("本机识别 · 文字发送至 \(host)").font(.caption).foregroundStyle(.secondary)
                    if call.phase == .listening {Text("自然说话，停顿后自动回复").font(.caption2).foregroundStyle(.secondary)}

                    if #available(macOS 26.0, *), !call.active || call.phase == .connecting {
                        Text("新版设备端识别 · 首次可能需下载 Apple 中文模型资源").font(.caption2).foregroundStyle(.secondary)
                    }
                    if !call.active {
                        Text(voiceReady ? (config.model.isEmpty ? "请先选择 API 快速模型" : config.model) : "需要先安装并选择本机声库")
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.multilineTextAlignment(.center)
            }.padding(.bottom,26)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .onDisappear{call.hangUp()}
        .sheet(isPresented:$adding) { CallProviderForm(count:providers.count,onSave:add) }
        .confirmationDialog("迁移旧版通话 API Key？",isPresented:$confirmMigration,titleVisibility:.visible) {
            Button("取消",role:.cancel){}
            Button("迁移"){migrateSelected()}
        } message:{Text("仅迁移所选服务到对应本机私有文件；可能出现一次钥匙串确认，原密钥不被删除，不发起联网请求。")}
        .alert("移除所选 API 服务？",isPresented:$confirmRemoval) {
            Button("取消",role:.cancel){}
            Button("移除",role:.destructive){remove()}
        } message:{Text("仅移除本应用的通话服务配置与该服务密钥，不影响原 API 账户。")}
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
        guard selection=="current" || selected != nil || sharedSelection != nil else{issue="已保存的通话服务不存在，请重新选择。";return}
        guard !blocked else{issue="请先结束其他语音播放或工作任务。";return}
        guard voiceReady else{issue="声库尚未就绪。请在声音设置选择可用声库。";return}
        guard volume.isFinite,volume>0 else{issue="App 输出音量为 0%，请在声音设置调高。";return}
        guard ModelSelection.validModel(config.model) else{issue="请先选择有效的快速模型。";return}
        do {
            let key: String
            if let selected {try selected.validate();key=try CallKeychain.load(selected.id,baseURL:selected.baseURL)}
            else if let (profile,_)=sharedSelection {key=try savedAPIProfiles.key(for:profile.id.uuidString,expectedBase:config.baseURL)}
            else {key=try defaultKey()}
            let endpoint=try ChatAPI.endpoint(config.baseURL)
            if key.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,
               !["localhost","127.0.0.1","[::1]","::1"].contains(endpoint.host?.lowercased() ?? ""),
               APIProviderPreset.choices.contains(where:{!APIExtras.credentialDestinationChanged(from:$0.baseURL,to:config.baseURL)}){
                throw CallError("该官方服务需要 API Key，请配置当前服务或重新添加通话服务。")
            }
            call.start(.init(settings:config,key:key,persona:persona,voice:voice,profile:voiceProfile,volume:volume))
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
        providerData=next;selection=provider.id.uuidString;issue="";adding=false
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
