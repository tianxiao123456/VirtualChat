import Foundation
import SwiftUI

// One editor is owned by the settings sheet, not the individual tab. No network
// request on init, on mode selection, on Save, or on Cancel. Existing secrets
// are never brought into a SwiftUI binding. A changed secret is write-only.
@MainActor final class GoogleTTSSettingsEditor: ObservableObject {
    @Published var prefs: GoogleTTSPreferences
    @Published var geminiKey = ""
    @Published var cloudToken = ""
    @Published private(set) var removed: Set<GoogleTTSProvider> = []
    @Published private(set) var saved: Set<GoogleTTSProvider> = []
    private var original: Data?
    private let has: (GoogleTTSProvider) -> Bool
    private let write: (String, GoogleTTSProvider) throws -> Void
    private let clear: (GoogleTTSProvider) throws -> Void
    private let store: (GoogleTTSPreferences) throws -> Void

    init(initial: GoogleTTSPreferences = .load(),
         has: @escaping (GoogleTTSProvider) -> Bool = { GoogleTTSCredentials.hasCredential($0) },
         write: @escaping (String, GoogleTTSProvider) throws -> Void = { try GoogleTTSCredentials.save($0, for: $1) },
         clear: @escaping (GoogleTTSProvider) throws -> Void = { try GoogleTTSCredentials.clear($0) },
         store: @escaping (GoogleTTSPreferences) throws -> Void = { $0.save() }) {
        self.prefs = initial; self.has = has; self.write = write; self.clear = clear; self.store = store
        self.original = Self.signature(initial)
        self.saved = Set([GoogleTTSProvider.gemini, .cloud].filter(has))
    }
    private static func signature(_ p: GoogleTTSPreferences) -> Data? {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try? encoder.encode(p)
    }
    func choose(_ provider: GoogleTTSProvider, for mode: GoogleTTSMode) {
        prefs.setProvider(provider, for: mode)
    }
    private func draft(_ p: GoogleTTSProvider) -> String {
        (p == .gemini ? geminiKey : cloudToken).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    func stageRemoval(_ p: GoogleTTSProvider) {
        guard p != .local else { return }
        if p == .gemini { geminiKey = "" } else { cloudToken = "" }
        removed.insert(p)
    }
    func undoRemoval(_ p: GoogleTTSProvider) { removed.remove(p) }
    func canRefresh(_ p: GoogleTTSProvider) -> Bool {
        if p == .cloud && prefs.cloudProject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        if p == .cloud && prefs.cloudAuth == .adc { return true }
        return p != .local && saved.contains(p) && !removed.contains(p) && draft(p).isEmpty
    }
    private func invalid(_ message: String) -> NSError {
        NSError(domain:"VirtualChat.GoogleTTS.Settings",code:1,userInfo:[NSLocalizedDescriptionKey:AppLanguage.localized(message)])
    }
    func commit() throws {
        let providers: [GoogleTTSProvider] = [.gemini, .cloud]
        if original == Self.signature(prefs) && removed.isEmpty && providers.allSatisfy({ draft($0).isEmpty }) { return }
        let active = Set(GoogleTTSMode.allCases.map { prefs.provider(for:$0) })
        func available(_ p: GoogleTTSProvider) -> Bool { !draft(p).isEmpty || (has(p) && !removed.contains(p)) }
        if active.contains(.gemini) {
            guard available(.gemini), GoogleTTSClient.valid(.gemini,prefs) else { throw invalid("请补全 Gemini 密钥、模型和声线。") }
        }
        if active.contains(.cloud) {
            guard GoogleTTSClient.valid(.cloud,prefs), prefs.cloudAuth == .adc || available(.cloud) else { throw invalid("请补全 Cloud 项目、语言和授权。") }
        }
        guard let data=Self.signature(prefs), data.count <= 8192 else { throw invalid("语音设置过长，请缩短后保存。") }
        for p in providers where !draft(p).isEmpty { _ = try GoogleTTSCredentials.safe(draft(p)) }
        for p in providers {
            let value = draft(p)
            if !value.isEmpty { try write(value,p) }
            else if removed.contains(p) { try clear(p) }
        }
        try store(prefs)
        original = Self.signature(prefs); geminiKey = ""; cloudToken = ""; removed.removeAll()
        saved = Set(providers.filter(has))
    }
}

struct GoogleTTSSettingsView: View {
    @ObservedObject var editor: GoogleTTSSettingsEditor
    @State private var geminiOpen = false
    @State private var cloudOpen = false
    @State private var choices = [GoogleTTSProvider: [GoogleTTSVoice]]()
    @State private var request: Task<Void,Never>?
    @State private var generation = UUID()
    @State private var fetching: GoogleTTSProvider?
    @State private var status: LocalizedStringKey?
    @State private var statusProvider: GoogleTTSProvider?

    private func modeLabel(_ m: GoogleTTSMode) -> LocalizedStringKey {
        switch m { case .chat: return "陪聊朗读"; case .speech: return "文字转语音"; case .call: return "语音通话" }
    }
    private func bind(_ mode: GoogleTTSMode) -> Binding<GoogleTTSProvider> {
        Binding(get:{ editor.prefs.provider(for:mode) },set:{ editor.choose($0,for:mode) })
    }
    var body: some View {
        Section {
            ForEach(GoogleTTSMode.allCases, id:\.rawValue) { m in
                Picker(selection:bind(m)) {
                    Text("本地声库").tag(GoogleTTSProvider.local)
                    Text(verbatim:"Gemini TTS").tag(GoogleTTSProvider.gemini)
                    Text(verbatim:"Google Cloud TTS").tag(GoogleTTSProvider.cloud)
                } label:{ Text(modeLabel(m)) }.accessibilityIdentifier("googletts.route." + m.rawValue)
            }
            DisclosureGroup(isExpanded:$geminiOpen) { gemini } label:{
                Label("Gemini AI Studio",systemImage:"sparkles")
            }
            DisclosureGroup(isExpanded:$cloudOpen) { cloud } label:{
                Label("Google Cloud TTS",systemImage:"cloud")
            }
        } header:{Text("语音合成服务")} footer:{
            VStack(alignment:.leading,spacing:3){
                Text("选择 Google 后，待朗读文字会发送至 Google，可能产生费用。不会上传麦克风录音。")
                Text("通话按短句优先响应；失败重试一次，再切回本地声库，音色可能改变。")
            }.font(.caption).foregroundStyle(.secondary)
        }.onDisappear { invalidate() }
         .onChange(of:editor.prefs.cloudLanguage){_,_ in choices[.cloud]=nil; invalidate() }
         .onChange(of:editor.prefs.cloudProject){_,_ in choices[.cloud]=nil; invalidate() }
         .onChange(of:editor.prefs.cloudAuth){_,_ in choices[.cloud]=nil; invalidate() }
    }
    @ViewBuilder private var gemini: some View {
        secret(.gemini,$editor.geminiKey)
        HStack {
            TextField("语音模型 ID",text:$editor.prefs.geminiModel)
            Menu {
                ForEach(["gemini-3.8-flash-lite-tts","gemini-3.8-flash-tts"],id:\.self){ id in
                    Button(id) { editor.prefs.geminiModel = id }
                }
            } label:{Image(systemName:"list.bullet")}.fixedSize().help("选择预设语音模型").accessibilityLabel("选择预设语音模型")
        }
        voice(.gemini,$editor.prefs.geminiVoice)
        TextField("朗读风格（可选）",text:$editor.prefs.geminiStyle)
        Link("Gemini 语音合成文档",destination:URL(string:"https://ai.google.dev/gemini-api/docs/speech-generation")!)
    }
    @ViewBuilder private var cloud: some View {
        TextField("Google Cloud 项目 ID",text:$editor.prefs.cloudProject)
        Text("先在项目启用 Cloud Text-to-Speech API 和结算。").font(.caption).foregroundStyle(.secondary)
        Picker("Cloud 授权方式",selection:$editor.prefs.cloudAuth) {
            Text("本机 ADC").tag(GoogleTTSCloudAuth.adc)
            Text("临时 OAuth 令牌").tag(GoogleTTSCloudAuth.manualToken)
        }
        if editor.prefs.cloudAuth == .manualToken { secret(.cloud,$editor.cloudToken) }
        else {
            Text("安装 Google Cloud CLI 后，在终端运行：").font(.caption).foregroundStyle(.secondary)
            Text(verbatim:"gcloud auth application-default login").font(.caption.monospaced()).textSelection(.enabled)
        }
        TextField("语言代码（BCP 47）",text:$editor.prefs.cloudLanguage)
        voice(.cloud,$editor.prefs.cloudVoice)
        Link("Cloud TTS 授权文档",destination:URL(string:"https://docs.cloud.google.com/text-to-speech/docs/authentication")!)
    }
    @ViewBuilder private func secret(_ p:GoogleTTSProvider,_ value:Binding<String>) -> some View {
        LabeledContent { HStack {
            SecureField(editor.saved.contains(p) && !editor.removed.contains(p) ? "已保存，留空保留" : "输入专用凭据", text:value)
                .accessibilityIdentifier("googletts.secret." + p.rawValue)
            if editor.removed.contains(p) {
                Button("撤销移除"){editor.undoRemoval(p)}.buttonStyle(.borderless)
            } else if editor.saved.contains(p) {
                Button {editor.stageRemoval(p)} label:{Image(systemName:"trash")}
                    .buttonStyle(.borderless).help("保存时移除凭据").accessibilityLabel("保存时移除凭据")
            }
        } } label:{Text(verbatim:p == .gemini ? "API Key" : "Access token")}
    }
    @ViewBuilder private func voice(_ p:GoogleTTSProvider,_ value:Binding<String>) -> some View {
        HStack {
            TextField("声线名称或 ID",text:value)
            if let list=choices[p], !list.isEmpty {
                Menu {
                    ForEach(list,id:\.id){ v in Button {value.wrappedValue=v.id} label:{
                        Text(verbatim:v.displayName.isEmpty ? v.id : v.displayName)
                    } }
                } label:{Image(systemName:"waveform")}.fixedSize().help("选择声线").accessibilityLabel("选择声线")
            }
            Button { refresh(p) } label:{
                if fetching == p { ProgressView().controlSize(.small) }
                else {Image(systemName:"arrow.clockwise")}
            }.buttonStyle(.borderless).disabled(fetching != nil || !editor.canRefresh(p))
             .help("向 Google 刷新声线，不发送对话").accessibilityLabel("向 Google 刷新声线，不发送对话")
        }
        if statusProvider == p, let status { Text(status).font(.caption).foregroundStyle(.secondary) }
        else if !editor.canRefresh(p) {
            Text("保存凭据后可刷新声线；也可手动填写。").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func invalidate() {
        generation=UUID(); request?.cancel(); request=nil; fetching=nil; status=nil; statusProvider=nil
    }
    @MainActor private func refresh(_ p: GoogleTTSProvider) {
        guard fetching == nil, editor.canRefresh(p) else { return }
        invalidate()
        let id=generation, snapshot=editor.prefs
        fetching=p
        request=Task { @MainActor in
            defer { if generation==id {fetching=nil; request=nil} }
            do {
                let list=try await GoogleTTSClient.listVoices(provider:p,preferences:snapshot)
                guard !Task.isCancelled,generation==id else{return}
                choices[p]=list; statusProvider=p; status=list.isEmpty ? "未找到声线，可手动输入。" : "已更新声线列表。"
            } catch {
                guard !Task.isCancelled,generation==id else{return}
                statusProvider=p; status="刷新失败，请检查联网、授权和项目配置。"
            }
        }
    }
}
