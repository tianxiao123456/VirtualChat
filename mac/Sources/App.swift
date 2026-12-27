import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

private enum StudioTab: String, CaseIterable { case chat = "陪聊", call = "语音通话", work = "工作", speech = "朗读", library = "音频库", extensions = "扩展" }
private func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
private enum Persona {
    static let text: String = {
        guard let url = Bundle.main.url(forResource: "persona", withExtension: "txt"),
              let s = try? String(contentsOf: url, encoding: .utf8), !clean(s).isEmpty else {
            return "你是 VirtualChat 的通用 AI 伙伴，不是真人。自然、友善地交流，尊重隐私，不冒充现实人物。"
        }
        return clean(s)
    }()
    // Default voice-call persona is deliberately compact; user-authored
    // persona text remains unchanged. Stable prompt across turns aids caching.
    static let callText:String = """
你是 VirtualChat 的通用 AI 陪聊伙伴，不是真人或任何组织的代表。自然、友善、具体地交流；先回应用户的实际内容，简单话题简短作答，复杂问题清楚解释。不确定时诚实说明。尊重隐私，避免虚构真人经历。
"""
}

@MainActor final class StudioAppDelegate:NSObject,NSApplicationDelegate{
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{false}
}
@main struct VirtualChatStudio: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    @StateObject private var persistentCall=VoiceCallModel()
    @StateObject private var callBall=CallFloatingBallController()
    @State private var selectedTab:StudioTab? = .chat
    init(){KeyStore.recordLegacyDestinationIfNeeded()}
    var body: some Scene {
        Window("VirtualChat", id: "studio") { StudioView(call:persistentCall,tab:$selectedTab,callBall:callBall) }
            .defaultSize(width: 1000, height: 720)
            .windowStyle(.automatic)
    }
}

@MainActor private final class StudioModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var history = [ChatMessage]()
    @Published var chatDraft = "" { didSet { saveDraft() } }
    @Published var chatAttachments: [ChatAttachment] = []
    @Published var pending: ChatMessage?
    @Published private(set) var pendingAccepted=false
    @Published private(set) var replyDraft:ChatReplyReference?
    var waitingForReply:Bool { pending != nil || busy == "正在重新生成回复…" }
    @Published var speechDraft = ""
    @Published var busy = ""
    @Published var status = ""
    @Published var lastFile: URL?
    @Published private(set) var playingMessageID:UUID?
    @Published private(set) var messageAudioRevision=0
    @Published var playing = false
    @Published var paused = false
    @Published var position: Double = 0
    @Published var duration: Double = 0
    @Published private(set) var outputVolume:Float = {
        let defaults=UserDefaults.standard
        guard defaults.object(forKey:"studio.outputVolume") != nil else {return 1}
        let volume=defaults.float(forKey:"studio.outputVolume")
        return volume.isFinite ? min(1,max(0,volume)) : 1
    }()
    @Published private(set) var callOutputVolume:Float = CallVolumePreference.load()
    @Published var playbackRate: Float = {
        let r = UserDefaults.standard.float(forKey:"studio.playbackRate")
        return [Float(0.75),1,1.25,1.5,2].contains(r) ? r : 1
    }()
    @Published private(set) var conversations = [SavedConversation]()
    @Published private(set) var conversationID: UUID?
    @Published private(set) var archiveIssue = ""
    @Published var memoryConsentMessage: String?
    @Published private(set) var outgoingContextPreview:ContextPreviewSnapshot?
    let userMemory = LongMemoryController()
    private var memoryConsentAction: ((Bool)->Void)?
    private var memoryConsentEndpoint: String?
    private var store: ConversationStore?
    private let draftCache = try? LocalDraftCache(mode:"chat")
    private let replyCache = try? LocalDraftCache(mode:"chat-reply")
    private var unsentReplies:[UUID:ChatReplyReference]=[:]
    private var unsentDrafts: [UUID:String] = [:]
    private var unsentAttachments: [UUID:[ChatAttachment]] = [:]
    private var clockTimer: Timer?
    private var archiveDirty = false
    private var warmVoice:CallVoiceSession?
    private var warmVersion=""
    private var warmProfile:CustomVoiceProfile?
    private var warmIdleTask:Task<Void,Never>?
    func prepareWarmVoice(version:String,profile:CustomVoiceProfile?) -> CallVoiceSession?{
        guard VoiceSetup.isReadyForVoice(version,profile:profile) else{releaseWarmVoice();return nil}
        let selected=version=="custom" ? profile:nil
        if warmVoice==nil || warmVersion != version || warmProfile != selected{
            releaseWarmVoice();let session=CallVoiceSession(version:version,profile:selected,fast:false)
            warmVoice=session;warmVersion=version;warmProfile=selected;session.prewarm()
        }
        warmIdleTask?.cancel()
        warmIdleTask=Task{[weak self] in
            do{try await Task.sleep(for:.seconds(90))}catch{return}
            guard let self,!Task.isCancelled else{return}
            if self.busy.isEmpty{self.releaseWarmVoice()}
            else{_ = self.prepareWarmVoice(version:version,profile:selected)}
        }
        return warmVoice
    }
    func takeWarmVoice(version:String,profile:CustomVoiceProfile?)->CallVoiceSession?{
        guard busy.isEmpty,warmVersion==version,warmProfile==(version=="custom" ? profile:nil) else{return nil}
        warmIdleTask?.cancel();warmIdleTask=nil;let worker=warmVoice;warmVoice=nil;warmVersion="";warmProfile=nil;return worker
    }
    func adoptWarmVoice(_ worker:CallVoiceSession,version:String,profile:CustomVoiceProfile?){
        releaseWarmVoice();warmVoice=worker;warmVersion=version;warmProfile=version=="custom" ? profile:nil
        _ = prepareWarmVoice(version:version,profile:profile)
    }
    func releaseWarmVoice(){warmIdleTask?.cancel();warmIdleTask=nil;warmVoice?.close();warmVoice=nil;warmVersion="";warmProfile=nil}
    private var active: UUID?
    private var job: Task<Void,Never>?
    private var audio: AVAudioPlayer?
    private var clips: [String: URL] = [:]
    private let messageAudio=MessageAudioIndex()
    private let historyKey = "virtualchat.studio.history.v1"
    override init() {
        super.init()
        do {
            store = try ConversationStore()
            loadSelected()
        } catch {
            archiveIssue = "会话档案暂不可用，旧记录不会被覆盖：" + error.localizedDescription
            if let d=UserDefaults.standard.data(forKey:historyKey), let old=try? JSONDecoder().decode([ChatMessage].self,from:d) { history=old }
            status=archiveIssue
        }
    }
    var conversationTitle: String {
        conversations.first(where:{ $0.id == conversationID })?.title ?? "未保存对话"
    }
    var archiveAvailable: Bool { store != nil }
    private func refreshConversations() {
        conversations = store?.conversations ?? []
        conversationID = store?.selectedID
    }
    private func loadSelected() {
        outgoingContextPreview=nil
        guard let store else { return }
        refreshConversations()
        userMemory.sync(conversations)
        history=store.selected.messages
        chatDraft=unsentDrafts[store.selectedID] ?? draftCache?.text(for:store.selectedID) ?? ""
        chatAttachments=unsentAttachments[store.selectedID] ?? []
        let ref=unsentReplies[store.selectedID]?.targetID ?? replyCache?.text(for:store.selectedID).flatMap(UUID.init(uuidString:))
        replyDraft=ref.flatMap{target in history.first{$0.id==target}}.flatMap(ChatReplyReference.make)
        pending=nil;pendingAccepted=false; archiveDirty=false; archiveIssue=""
    }
    func setReply(_ message:ChatMessage?) {
        guard busy.isEmpty,let session=conversationID else{return}
        let selected=message.flatMap{m in history.first{$0.id==m.id}}.flatMap(ChatReplyReference.make)
        replyDraft=selected;unsentReplies[session]=selected
        try? replyCache?.set(selected?.targetID.uuidString ?? "",for:session)
    }
    private func clearReplyAfterSend(){
        if let session=conversationID {unsentReplies[session]=nil;try? replyCache?.remove(session)}
        replyDraft=nil
    }
    private func saveDraft() {
        guard let id=conversationID else{return}
        unsentDrafts[id]=chatDraft
        guard let draftCache else { if !chatDraft.isEmpty {status="草稿缓存不可用，内容暂保留在内存"};return }
        do {try draftCache.set(chatDraft,for:id)} catch {status="草稿仅暂存在内存："+error.localizedDescription}
    }
    @discardableResult func persist() -> Bool {
        guard let store, let id=conversationID else {
            archiveIssue="会话档案不可用；当前回复仅保存在本次内存中，可手动导出。"
            status=archiveIssue; archiveDirty=true
            return false
        }
        do {
            try store.updateMessages(history,for:id)
            archiveDirty=false; archiveIssue=""; refreshConversations()
            userMemory.sync(conversations)
            return true
        } catch {
            archiveDirty=true; archiveIssue="保存聊天失败，当前内容暂留内存：" + error.localizedDescription
            status=archiveIssue; return false
        }
    }
    private func safeToSwitch() -> Bool {
        guard busy.isEmpty, store != nil else { return false }
        if archiveDirty && !persist() { return false }
        if let id=conversationID { unsentDrafts[id]=chatDraft;unsentAttachments[id]=chatAttachments }
        return true
    }
    func newConversation() {
        guard safeToSwitch(), let store else { return }
        do { _ = try store.create(); loadSelected(); stopAudio(); status=chatDraft.isEmpty && chatAttachments.isEmpty ? "已打开新对话" : "已恢复未发送草稿" }
        catch { status="新建失败：" + error.localizedDescription }
    }
    func selectConversation(_ id:UUID) {
        guard id != conversationID, safeToSwitch(), let store else { return }
        do { try store.select(id); loadSelected(); stopAudio(); status="已切换对话。" }
        catch { status="切换失败：" + error.localizedDescription }
    }
    func renameConversation(_ id:UUID, title:String) {
        guard busy.isEmpty, let store else { return }
        do { try store.rename(id,title:title); refreshConversations(); status="已重命名。" }
        catch { status="重命名失败：" + error.localizedDescription }
    }
    func removeConversation(_ id:UUID) {
        guard safeToSwitch(), let store else { return }
        do { let removed=conversations.first(where:{$0.id==id})?.messages ?? [];try store.remove(id);for m in removed {messageAudio.forget(m.id)}; unsentDrafts[id]=nil;unsentAttachments[id]=nil;unsentReplies[id]=nil;try? replyCache?.remove(id); try? draftCache?.remove(id);loadSelected(); stopAudio(); status="已删除所选对话；语音文件未删除。" }
        catch { status="删除失败：" + error.localizedDescription }
    }
    func search(_ text:String) -> [SavedConversation] { store?.search(text) ?? [] }
    func exportConversation(_ id:UUID?, markdown:Bool) {
        let panel=NSSavePanel()
        panel.allowedContentTypes = markdown ? [UTType(filenameExtension:"md") ?? .plainText] : [.json]
        panel.nameFieldStringValue="VirtualChat 伙伴对话-" + String(Date().timeIntervalSince1970.rounded()) + (markdown ? ".md" : ".json")
        guard panel.runModal() == .OK, let dest=panel.url else { return }
        do {
            let data:Data
            if let store, let id, !(id == conversationID && archiveDirty) {
                data = markdown ? Data(try store.markdown(for:id).utf8) : try store.json(for:id)
            } else {
                if markdown {
                    data=Data(history.map { ($0.role == "user" ? "## 你" : "## VirtualChat 伙伴 AI") + "\n\n" + $0.content }.joined(separator:"\n\n").utf8)
                } else { data=try JSONEncoder().encode(history) }
            }
            try data.write(to:dest,options:.atomic); status="对话已导出。"
        } catch { status="导出对话失败：" + error.localizedDescription }
    }
    func copy(_ text:String) {
        let board=NSPasteboard.general; board.clearContents(); board.setString(text,forType:.string); status="已复制。"
    }
    func stopAudio() {
        audio?.stop(); audio=nil; playing=false; paused=false; playingMessageID=nil; position=0; duration=0
        clockTimer?.invalidate(); clockTimer=nil
    }
    func cancel() {
        outgoingContextPreview=nil
        active = nil; job?.cancel(); job = nil; pending = nil;pendingAccepted=false; busy = ""; stopAudio()
        status = "已停止。"
    }
    func play(_ file: URL, autoplay:Bool=true, messageID:UUID?=nil) {
        do {
            stopAudio(); let player = try AVAudioPlayer(contentsOf: file)
            audio = player; player.delegate = self; player.enableRate=true; player.rate=messageID.map{messageAudio.rate(for:$0,fallback:playbackRate)} ?? playbackRate; player.volume=outputVolume;playingMessageID=messageID
            player.prepareToPlay(); lastFile=file; duration=player.duration; position=0
            playing = autoplay && player.play(); paused = !playing
            status = autoplay ? (playing ? "正在播放" : "无法开始播放，可导出 WAV 后再试。") : "生成完成，点击播放即可试听。"
            if playing { startPlaybackTimer() }
        } catch { status = "播放失败：" + error.localizedDescription }
    }
    private func startPlaybackTimer() {
        clockTimer?.invalidate()
        clockTimer=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let p=self.audio, self.playing else { return }
                self.position=p.currentTime
            }
        }
    }
    func togglePlayback() {
        if let audio {
            if playing { audio.pause(); playing=false; paused=true; position=audio.currentTime; clockTimer?.invalidate(); clockTimer=nil; status="已暂停。" }
            else {
                if position >= duration-0.05 { audio.currentTime=0; position=0 }
                playing=audio.play(); paused = !playing; if playing { startPlaybackTimer() }; status=playing ? "正在播放" : "播放失败。"
            }
        } else if let file=lastFile { play(file) }
    }
    func seek(_ value:Double) {
        guard let audio else { return }
        let t=min(max(0,value),duration); audio.currentTime=t; position=t
    }
    func setOutputVolume(_ value:Float) {
        guard value.isFinite else{return}
        outputVolume=min(1,max(0,value));audio?.volume=outputVolume
        UserDefaults.standard.set(outputVolume,forKey:"studio.outputVolume")
    }
    func setCallOutputVolume(_ value:Float) {
        guard value.isFinite else{return};callOutputVolume=CallVolumePreference.normalized(value);CallVolumePreference.save(callOutputVolume)
    }
    func setRate(_ rate:Float) {
        guard [Float(0.75),1,1.25,1.5,2].contains(rate) else { return }
        playbackRate=rate; audio?.rate=rate; UserDefaults.standard.set(rate,forKey:"studio.playbackRate")
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard self?.audio === player else { return }
            self?.playing = false; self?.paused=false; self?.position=self?.duration ?? 0; self?.clockTimer?.invalidate(); self?.clockTimer=nil
            self?.status = flag ? "播放结束。" : "播放中断。"
        }
    }
    func audioForMessage(_ id:UUID)->URL? {messageAudio.file(for:id)}
    func rateForMessage(_ id:UUID)->Float {messageAudio.rate(for:id,fallback:playbackRate)}
    func setMessageRate(_ rate:Float,for id:UUID) {
        messageAudio.setRate(rate,for:id);messageAudioRevision &+= 1
        if playingMessageID==id {audio?.rate=rateForMessage(id)}
    }
    func replayMessage(_ id:UUID){
        guard busy.isEmpty,let file=messageAudio.file(for:id) else{return}
        play(file,messageID:id)
    }
    func exportMessage(_ id:UUID){
        guard let file=messageAudio.file(for:id) else{return};exportWAV(file)
    }
    private func bindMessageAudio(_ file:URL,to id:UUID?){
        if let id {messageAudio.remember(file,for:id);messageAudioRevision &+= 1}
    }
    func speak(_ text: String, version: String, profile: CustomVoiceProfile? = nil, for message: UUID? = nil, playAfter: Bool = true) {
        guard busy.isEmpty, !clean(text).isEmpty else { return }
        let route=StudioTTSRoute(message == nil ? .speech : .chat, GoogleTTSPreferences.load())
        if !route.local && !GoogleTTSClient.isConfigured(provider:route.provider,preferences:route.preferences) {
            status="请先在设置 → 语音配置所选 Google TTS。";return
        }
        let profileKey = version == "custom" ? ((try? JSONEncoder().encode(profile))?.base64EncodedString() ?? "") : ""
        let cacheKey = (route.local ? message : nil).map { $0.uuidString + ":" + version + ":" + profileKey }
        if let cacheKey, let file = clips[cacheKey], FileManager.default.fileExists(atPath: file.path) {
            bindMessageAudio(file,to:message);lastFile = file; play(file, autoplay:playAfter,messageID:message); return
        }
        let warmed=route.local ? prepareWarmVoice(version:version,profile:profile) : nil
        let warmProducer:(@Sendable(String)async throws->URL)?
        if !route.local { warmProducer={ @Sendable text in try await route.synthesize(text,call:false) } }
        else if let warmed{warmProducer={@Sendable text in try await warmed.synthesize(text:text,timeout:180,lowLatency:false)}}else{warmProducer=nil}
        stopAudio(); let id = UUID(); active = id; let rendering=route.local ? "正在本机合成" : "正在使用 "+route.name+" 合成"; busy = rendering+"语音…"; status = ""
        job = Task { [weak self] in
            guard let self else { return }
            do {
                let generated = try await LongSpeech.synthesize(text: clean(text), version: version, profile: profile,warmProducer:warmProducer) { [weak self] done,total in
                    Task { @MainActor [weak self] in
                        guard let self, self.active == id else { return }
                        self.busy = total > 1 ? "\(rendering) · \(done)/\(total) 段" : rendering+"语音…"
                    }
                }
                guard active == id, !Task.isCancelled else { try? FileManager.default.removeItem(at:generated);return }
                let voiceName=route.local ? (version=="custom" ? (profile?.name ?? "自定义声库") : "VirtualChat 伙伴"+version) : route.name
                let file:URL
                do {file=try VoiceFileNaming.publish(generated,voice:voiceName,text:clean(text))}
                catch {file=generated} // Preserve valid generated audio if a rename is unavailable.
                if let cacheKey { clips[cacheKey] = file }
                bindMessageAudio(file,to:message)
                lastFile = file; play(file,autoplay:playAfter,messageID:message)
                if file==generated {status="语音已生成，但命名未能更新；原文件已保留。"}
            } catch {
                if active == id { status = "朗读失败：" + error.localizedDescription }
            }
            if active == id { active = nil; busy = ""; job = nil }
        }
    }
    private func compactMemory() -> String? {
        guard let store, let conversationID else { return nil }
        do {
            if try store.compactMemory(for: conversationID) {
                refreshConversations()
                return "会话记忆已在本机更新。"
            }
        } catch { return "聊天已保存，记忆整理未完成，下次发送时重试。" }
        return nil
    }
    private func requestMemoryConsent(settings:APISettings,action:@escaping(Bool)->Void){
        guard memoryConsentMessage==nil else{return}
        guard let url=try? ChatAPI.endpoint(settings.baseURL) else {
            status="API 地址无效。";return
        }
        memoryConsentEndpoint=settings.baseURL;memoryConsentAction=action
        memoryConsentMessage="长期记忆包含其他陪聊会话的用户陈述和偏好。允许今后在你主动发送陪聊时，将相关记忆文字连同请求发送至 "+url.absoluteString+" 吗？不会发送到工作模式，也不会后台调用 API。"
    }
    func resolveMemoryConsent(_ allowed:Bool?){
        let action=memoryConsentAction, endpoint=memoryConsentEndpoint
        memoryConsentAction=nil;memoryConsentEndpoint=nil;memoryConsentMessage=nil
        guard let allowed,let action else{return}
        if allowed {
            guard let endpoint else{return}
            do{try userMemory.permit(endpoint)}catch{status="无法保存记忆授权："+error.localizedDescription;return}
        }
        action(allowed)
    }
    func contextPreview(settings:APISettings,persona:String)->ContextPreviewSnapshot {
        if let outgoingContextPreview{return outgoingContextPreview}
        let context=ConversationMemory.context(store?.selected.memory,in:history)
        var messages=context.messages
        let draft=clean(chatDraft)
        if !draft.isEmpty || !chatAttachments.isEmpty {messages.append(ChatMessage(role:"user",content:draft,attachments:chatAttachments,replyTo:replyDraft))}
        let longMemory=userMemory.permitted(settings.baseURL) && conversationID != nil ? userMemory.context(excluding:conversationID) : nil
        return ContextPreviewSnapshot.make(messages:messages,applicationPrompt:ContextTextMeasure(persona),
            conversationMemory:context.memory.map(ContextTextMeasure.init),longTermMemory:longMemory.map(ContextTextMeasure.init),
            note:"预估下次发送的上下文（含未发送草稿）；未授权的跨会话记忆不计入。")
    }
    func send(settings: APISettings, persona: String, autoRead: Bool, version: String, profile: CustomVoiceProfile? = nil, useLongMemory:Bool?=nil, apiKey:String?=nil) {
        let text = clean(chatDraft)
        guard busy.isEmpty, !text.isEmpty || !chatAttachments.isEmpty else { return }
        do {try AttachmentLoader.validateBatch(chatAttachments)} catch {status=error.localizedDescription;return}
        guard !clean(settings.model).isEmpty else { status = "先打开右上角「设置」，填写 API 地址和模型名称。"; return }
        let longMemory=conversationID == nil ? nil:userMemory.context(excluding:conversationID)
        if useLongMemory==nil,longMemory != nil,!userMemory.permitted(settings.baseURL){
            requestMemoryConsent(settings:settings){[weak self] allowed in
                self?.send(settings:settings,persona:persona,autoRead:autoRead,version:version,profile:profile,useLongMemory:allowed,apiKey:apiKey)
            };return
        }
        let approvedMemory=(useLongMemory != false && userMemory.permitted(settings.baseURL)) ? longMemory:nil
        let key:String
        do {key=try apiKey ?? KeyStore.load(baseURL:settings.baseURL)}
        catch {status="API 密钥不可用："+error.localizedDescription;return}
        if autoRead,GoogleTTSPreferences.load().provider(for:.chat) == .local{_ = prepareWarmVoice(version:version,profile:profile)}
        stopAudio(); let id = UUID(); active = id; busy = "正在等待 AI 回复…"; status = ""
        let turn = ChatMessage(role: "user", content: text,attachments:chatAttachments,replyTo:replyDraft)
        pendingAccepted=false;pending = turn
        let context = ConversationMemory.context(store?.selected.memory, in: history)
        outgoingContextPreview=ContextPreviewSnapshot.make(messages:context.messages+[turn],applicationPrompt:ContextTextMeasure(persona),
            conversationMemory:context.memory.map(ContextTextMeasure.init),longTermMemory:approvedMemory.map(ContextTextMeasure.init),
            note:"当前实际请求的源文本；服务商编码与图像 token 无法精确得知。")
        job = Task { [weak self] in
            guard let self else { return }
            do {
                let answer = try await ChatAPI.reply(settings: settings, apiKey: key, messages: context.messages + [turn], persona: persona, conversationMemory: context.memory,userMemory:approvedMemory,onAccepted:{[weak self] in
                    guard let self,self.active==id,self.pending?.id==turn.id,!Task.isCancelled else{return}
                    self.pendingAccepted=true
                })
                guard active == id, !Task.isCancelled else { return }
                let msg = ChatMessage(role: "assistant", content: answer)
                history += [turn, msg]
                StudioNotifications.shared.emit(.chatReply,id:msg.id)
                outgoingContextPreview=nil
                let saved=persist()
                let memoryStatus = saved ? compactMemory() : nil
                chatDraft = ""; chatAttachments=[]; clearReplyAfterSend(); if let id=conversationID {unsentAttachments[id]=nil}; pending = nil;pendingAccepted=false; active = nil; busy = ""; job = nil
                if autoRead && saved { speak(answer, version: version, profile: profile, for: msg.id) }
                else if saved { status = memoryStatus ?? "回复已保存到本机。" }
            } catch {
                guard active == id else { return }
                pending = nil;pendingAccepted=false; active = nil; busy = ""; job = nil;outgoingContextPreview=nil
                status = "发送失败：" + error.localizedDescription
            }
        }
    }
    func regenerate(settings: APISettings, persona: String, autoRead: Bool, version: String, profile:CustomVoiceProfile?,useLongMemory:Bool?=nil,apiKey:String?=nil) {
        guard busy.isEmpty, history.last?.role == "assistant", history.dropLast().last?.role == "user" else { return }
        guard !clean(settings.model).isEmpty else { status="请先配置 API。"; return }
        let longMemory=conversationID == nil ? nil:userMemory.context(excluding:conversationID)
        if useLongMemory==nil,longMemory != nil,!userMemory.permitted(settings.baseURL){
            requestMemoryConsent(settings:settings){[weak self] allowed in
                self?.regenerate(settings:settings,persona:persona,autoRead:autoRead,version:version,profile:profile,useLongMemory:allowed,apiKey:apiKey)
            };return
        }
        let approvedMemory=(useLongMemory != false && userMemory.permitted(settings.baseURL)) ? longMemory:nil
        let key:String
        do {key=try apiKey ?? KeyStore.load(baseURL:settings.baseURL)}
        catch {status="API 密钥不可用："+error.localizedDescription;return}
        if autoRead,GoogleTTSPreferences.load().provider(for:.chat) == .local{_ = prepareWarmVoice(version:version,profile:profile)}
        stopAudio(); let id=UUID(); active=id; busy="正在重新生成回复…"; status=""
        let context=ConversationMemory.context(store?.selected.memory, in: Array(history.dropLast()))
        outgoingContextPreview=ContextPreviewSnapshot.make(messages:context.messages,applicationPrompt:ContextTextMeasure(persona),
            conversationMemory:context.memory.map(ContextTextMeasure.init),longTermMemory:approvedMemory.map(ContextTextMeasure.init),
            note:"当前实际重新生成请求。")
        job=Task { [weak self] in
            guard let self else { return }
            do {
                let answer=try await ChatAPI.reply(settings:settings,apiKey:key,messages:context.messages,persona:persona,conversationMemory:context.memory,userMemory:approvedMemory)
                guard active == id,!Task.isCancelled else { return }
                let msg=ChatMessage(role:"assistant",content:answer)
                let replaced=history[history.count-1].id
                history[history.count-1]=msg
                if replyDraft?.targetID==replaced {clearReplyAfterSend()};messageAudio.forget(replaced)
                StudioNotifications.shared.emit(.chatReply,id:msg.id)
                outgoingContextPreview=nil
                let saved=persist(); let memoryStatus = saved ? compactMemory() : nil; active=nil; busy=""; job=nil
                if saved && autoRead { speak(answer,version:version,profile:profile,for:msg.id) }
                else if saved { status=memoryStatus ?? "已重新生成回复。" }
            } catch {
                guard active == id else { return }
                active=nil; busy=""; job=nil;outgoingContextPreview=nil;status="重新生成失败，原回复已保留：" + error.localizedDescription
            }
        }
    }
    func exportWAV(_ selected:URL?=nil) {
        guard let file = selected ?? lastFile else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.wav]; panel.nameFieldStringValue = file.lastPathComponent
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            if file.standardizedFileURL != dest.standardizedFileURL {
                try Data(contentsOf: file, options: .mappedIfSafe).write(to: dest, options: .atomic)
            }
            status = "已导出 " + dest.lastPathComponent
        } catch { status = "导出失败：" + error.localizedDescription }
    }
}

private struct StudioView: View {
    @State private var onboardingVisible:Bool = {
        let archiveExists = (try? ConversationStore.defaultArchiveURL()).map {FileManager.default.fileExists(atPath:$0.path)} ?? false
        let defaults=UserDefaults.standard
        let priorSettings=["studio.base","studio.model","savedAPIProfiles.v1",ConversationStore.legacyKey].contains{defaults.object(forKey:$0) != nil}
        return FirstRunGate.shouldShow(existingInstall:archiveExists || priorSettings)
    }()
    @State private var onboardingTrusted=false
    @State private var onboardingWorkspaceAttempted=false
    @StateObject private var model = StudioModel()
    @StateObject private var work = WorkModeModel()
    @ObservedObject var call:VoiceCallModel
    @ObservedObject var callBall:CallFloatingBallController
    @Environment(\.openWindow) private var openWindow
    @StateObject private var savedAPIProfiles=SavedAPIProfiles()
    @AppStorage(AppLanguage.preferenceKey) private var interfaceLanguage=AppLanguage.simplifiedChinese.rawValue
    @Binding var tab: StudioTab?
    private struct SettingsRoute: Identifiable { let id: Int }
    @State private var settingsRoute: SettingsRoute?
    @State private var query = ""
    @State private var workQuery = ""
    @State private var renameTarget: UUID?
    @State private var renameTitle = ""
    @State private var chatActionsOpen = false
    @State private var chatAppearanceOpen = false
    @State private var renameDialog = false
    @State private var deleteTarget: UUID?
    @State private var deleteDialog = false
    @AppStorage("studio.speakAfterGenerate") private var speakAfterGenerate = true
    @AppStorage("studio.quietWhenNight") private var quietWhenNight = false
    @State private var nightStatus = false
    private var quietNow: Bool { quietWhenNight && nightStatus }
    @State private var installed = VoiceSetup.isInstalled
    @State private var installing = false
    @State private var installError = ""
    @AppStorage("studio.base") private var base = "https://api.openai.com/v1"
    @AppStorage("studio.model") private var apiModel = ""
    @AppStorage("studio.chat.modelOverride") private var chatModelOverride = ""
    @AppStorage("studio.chat.profileSelection") private var chatProfileSelection = ""
    @AppStorage("studio.work.profileSelection") private var workProfileSelection = ""
    @AppStorage("studio.chat.reasoningEffort") private var chatEffort = "auto"
    @AppStorage("studio.work.modelOverride") private var workModelOverride = ""
    @AppStorage("studio.work.reasoningEffort") private var workEffort = "auto"
    @AppStorage("studio.custom") private var custom = false
    @AppStorage("studio.prompt") private var prompt = ""
    @AppStorage("studio.autoRead") private var autoRead = true
    @AppStorage("studio.voice") private var voice = "e4"
    @AppStorage("studio.appearance") private var appearance = "scheduled"
    @AppStorage("studio.timeZone") private var timeZone = "system"
    @AppStorage("studio.background.v1") private var backgroundData = Data()
    @AppStorage(StudioTonePreference.key) private var toneData=Data()
    @State private var previewTone:StudioTonePreference?
    private var activeTone:StudioTonePreference{previewTone ?? StudioTonePreference.load(toneData)}
    @AppStorage("studio.customVoice.v1") private var voiceData = Data()
    @AppStorage("studio.personalProfile.v1") private var personalProfileData=Data()
    @AppStorage(IdleSleepPrevention.preferenceKey) private var preventIdleSleep=false
    @AppStorage(StudioShortcutPreferences.key) private var shortcutData=Data()
    private var shortcuts:StudioShortcutPreferences{.load(shortcutData)}
    @StateObject private var idleSleep=IdleSleepPrevention()
    @State private var resolvedScheme: ColorScheme?
    @State private var themeInitialized = false
    @State private var themeRefresh = 0
    @State private var fadeColor = Color.black
    @State private var fadeOpacity = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @FocusState private var composerFocused: Bool
    private var background: BackgroundPref { (try? JSONDecoder().decode(BackgroundPref.self,from:backgroundData)) ?? BackgroundPref() }
    private var voiceProfile: CustomVoiceProfile { (try? JSONDecoder().decode(CustomVoiceProfile.self,from:voiceData)) ?? CustomVoiceProfile() }
    @State private var ttsPreferences = GoogleTTSPreferences.load()
    private func canSpeak(_ mode:GoogleTTSMode)->Bool {ttsPreferences.provider(for:mode) != .local || voiceReady}
    private var voiceReady: Bool {
        VoiceSetup.isReadyForVoice(voice,profile:voiceProfile)
    }
    init(call:VoiceCallModel,tab:Binding<StudioTab?>,callBall:CallFloatingBallController){
        _call=ObservedObject(wrappedValue:call);_tab=tab;_callBall=ObservedObject(wrappedValue:callBall)
    }
    private func showSettings(_ section: Int = 0) { settingsRoute=SettingsRoute(id:section) }
    private var effectivePrompt: String { custom && !clean(prompt).isEmpty ? clean(prompt) : Persona.text }
    private var companionPrompt:String {effectivePrompt+(PersonalProfile.from(personalProfileData).promptFragment ?? "")}
    private var callPrompt:String{custom && !clean(prompt).isEmpty ? clean(prompt):Persona.callText}
    private var locked: Bool { !model.busy.isEmpty || call.active }
    private var agentResponding:Bool {
        model.waitingForReply || (work.running && work.pendingApprovalID==nil) || (call.active && [.thinking,.synthesizing,.speaking].contains(call.phase)) || (model.playing && model.playingMessageID != nil)
    }
    private var shouldPreventSleep:Bool {preventIdleSleep && agentResponding}
    private var supportsVoice: Bool {
        #if arch(arm64)
        true
        #else
        false
        #endif
    }
    private var current: StudioTab { tab ?? .chat }
    private var defaultAPISettings:APISettings {.init(baseURL:base,model:apiModel)}
    private var chatSettings:APISettings {
        (try? savedAPIProfiles.resolve(selection:chatProfileSelection,fallback:defaultAPISettings,modelOverride:chatModelOverride,effort:chatEffort)) ?? .init(baseURL:base,model:"")
    }
    private var workSettings:APISettings {
        (try? savedAPIProfiles.resolve(selection:workProfileSelection,fallback:defaultAPISettings,modelOverride:workModelOverride,effort:workEffort)) ?? .init(baseURL:base,model:"")
    }
    private func sendSelectedChat(regenerate:Bool=false){
        do{
            let cfg=try savedAPIProfiles.resolve(selection:chatProfileSelection,fallback:defaultAPISettings,modelOverride:chatModelOverride,effort:chatEffort)
            let key=try savedAPIProfiles.key(for:chatProfileSelection,expectedBase:cfg.baseURL)
            if regenerate{
                model.regenerate(settings:cfg,persona:companionPrompt,autoRead:autoRead && canSpeak(.chat) && !quietNow,version:voice,profile:voiceProfile,apiKey:key)
            }else{
                model.send(settings:cfg,persona:companionPrompt,autoRead:autoRead && canSpeak(.chat) && !quietNow,version:voice,profile:voiceProfile,apiKey:key)
            }
        }catch{model.status="API 配置不可用："+error.localizedDescription}
    }
    private var accent: Color { activeTone.accent(scheme) }
    private let pageCurve = Animation.timingCurve(0.22,0.82,0.24,1,duration:0.38)
    var body: some View {
        Group {
            if onboardingVisible {
                FirstRunOnboarding(base:base,model:apiModel,supportsVoice:supportsVoice,voiceInstalled:installed,voiceInstalling:installing,voiceError:installError,
                    workspaceName:work.usingDefaultWorkspace ? nil : work.workspace?.lastPathComponent,workspaceIssue:(onboardingWorkspaceAttempted && work.workspace == nil) ? work.status : "",accessibilityTrusted:onboardingTrusted,
                    onSaveAPI:{b,m,k in
                        _=try ChatAPI.endpoint(b)
                        guard ModelSelection.validModel(m),!m.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw NSError(domain:"VirtualChat.Onboarding",code:1,userInfo:[NSLocalizedDescriptionKey:"请输入有效的模型 ID。"])}
                        // Returning to this step leaves the secure field blank. Keep an
                        // already-saved key at this exact endpoint unless replaced.
                        let existing=try KeyStore.load(baseURL:b)
                        if !k.isEmpty || existing.isEmpty {
                            try KeyStore.save(k,baseURL:b)
                            if k != existing {DefaultModelEfforts.rotateCredentialScope(baseURL:b)}
                        }
                        base=b;apiModel=m;chatModelOverride="";workModelOverride="";chatEffort="auto";workEffort="auto";chatProfileSelection="";workProfileSelection=""
                    },
                    onInstallVoice:{chooseInstall()},onChooseWorkspace:{work.chooseFolder();onboardingWorkspaceAttempted=true},
                    onRequestAccessibility:{work.computer.requestPermission()},onRefreshAccessibility:{work.computer.refreshPermission()},
                    onStartExit:{FirstRunGate.finish()},
                    onFinish:{
                        if reduceMotion {onboardingVisible=false}
                        else {withAnimation(pageCurve){onboardingVisible=false}}
                    })
                    .onAppear{installed=VoiceSetup.isInstalled;work.computer.refreshPermission();onboardingTrusted=work.computer.isTrusted}
                    .onReceive(work.computer.$isTrusted){onboardingTrusted=$0}
                    .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in work.computer.refreshPermission();installed=VoiceSetup.isInstalled}
                    .frame(minWidth:760,minHeight:530)
            } else {
                studioWorkspace.transition(.opacity)
            }
        }
        .environment(\.locale,AppLanguage.resolve(interfaceLanguage).locale)
        .environment(\.studioTone,activeTone)
        .tint(accent).accentColor(activeTone.isCustom ? accent:nil)
        .onAppear{
            StudioNotifications.shared.setLocalizationResolver {AppLanguage.localized($0)}
            StudioNotifications.shared.activate()
        }
    }
    private func toneSidebarRow(_ item:StudioTab,_ title:String,_ icon:String)->some View{
        Button{tab=item}label:{
            Label(LocalizedStringKey(title),systemImage:icon).font(.callout.weight(current==item ? .semibold:.regular))
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,9).padding(.vertical,7)
                .foregroundStyle(current==item ? accent:Color.primary)
                .background(current==item ? accent.opacity(scheme == .dark ? 0.20:0.13):Color.clear,in:RoundedRectangle(cornerRadius:10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current==item ? .isSelected:[])
        .listRowBackground(Color.clear)
    }
    private var studioWorkspace: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 11) {
                    VirtualChatMark(size: 42)
                    Text("VirtualChat")
                        .font(.system(size: 19, weight: .bold, design: .default))
                        .foregroundStyle(.primary)
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .accessibilityLabel("VirtualChat")
                }.padding(.horizontal, 16).padding(.top, 18).padding(.bottom, 19)
                List(selection:activeTone.isCustom ? nil:$tab) {
                    Section("工作室") {
                        if activeTone.isCustom {
                            toneSidebarRow(.chat,"陪聊","bubble.left.and.bubble.right")
                            toneSidebarRow(.call,"语音通话","phone")
                            toneSidebarRow(.work,"工作","briefcase")
                            toneSidebarRow(.extensions,"扩展","puzzlepiece.extension")
                            toneSidebarRow(.speech,"文字转语音","waveform")
                            toneSidebarRow(.library,"音频库","folder")
                        }else{
                            Label("陪聊",systemImage:"bubble.left.and.bubble.right").tag(StudioTab.chat)
                            Label("语音通话",systemImage:"phone").tag(StudioTab.call)
                            Label("工作",systemImage:"briefcase").tag(StudioTab.work)
                            Label("扩展",systemImage:"puzzlepiece.extension").tag(StudioTab.extensions)
                            Label("文字转语音",systemImage:"waveform").tag(StudioTab.speech)
                            Label("音频库",systemImage:"folder").tag(StudioTab.library)
                        }
                    }
                    if current == .work && work.ready {
                        Section {
                            HStack(spacing:5) {
                                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).font(.caption)
                                TextField("搜索工作对话",text:$workQuery).textFieldStyle(.plain).font(.caption)
                            }
                            ForEach(work.sessions.filter { !$0.messages.isEmpty && (workQuery.isEmpty || $0.title.localizedStandardContains(workQuery)) }) { session in
                                Button {work.selectSession(session.id)} label:{
                                    Label(session.title,systemImage:"briefcase").font(.callout).lineLimit(1)
                                        .foregroundStyle(session.id==work.sessionID ? accent : .primary)
                                }.buttonStyle(.plain).disabled(work.running)
                            }
                        } header:{
                            HStack {
                                Text("最近工作")
                                Spacer()
                                Button {work.newSession();workQuery=""} label:{Image(systemName:"plus")}
                                    .buttonStyle(.plain).disabled(work.running).help("新建工作对话 · ⌘N").accessibilityLabel("新建工作对话")
                            }
                        }
                    } else if current != .call && current != .extensions && model.archiveAvailable {
                        Section {
                            HStack(spacing:5) {
                                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).font(.caption)
                                TextField("搜索对话",text:$query).textFieldStyle(.plain).font(.caption)
                            }
                            let matches=model.search(query).filter{!$0.messages.isEmpty}
                            if !query.isEmpty && matches.isEmpty {
                                Text("没有匹配的对话").foregroundStyle(.secondary).font(.caption)
                            }
                            ForEach(matches) { item in
                                Button {
                                    model.selectConversation(item.id); tab = .chat
                                } label: {
                                    Label(item.title,systemImage:item.id==model.conversationID ? "bubble.fill" : "bubble")
                                        .font(.callout).lineLimit(1)
                                        .foregroundStyle(item.id==model.conversationID ? accent : .primary)
                                }.buttonStyle(.plain).disabled(locked)
                                    .contextMenu {
                                        Button("重命名…") { renameTarget=item.id; renameTitle=item.title; renameDialog=true }.disabled(locked)
                                        Button("导出 Markdown…") { model.exportConversation(item.id,markdown:true) }
                                        Button("导出 JSON…") { model.exportConversation(item.id,markdown:false) }
                                        Divider()
                                        Button("删除对话…",role:.destructive) { deleteTarget=item.id; deleteDialog=true }.disabled(locked)
                                    }
                            }
                        } header: {
                            HStack {
                                Text("最近对话")
                                Spacer()
                                Button { model.newConversation(); tab = .chat; query="" } label:{ Image(systemName:"plus") }
                                    .buttonStyle(.plain).disabled(locked).help(shortcuts.hint("新建对话，保留原记录",.newConversation)).accessibilityLabel("新建对话")
                            }
                        }
                    }
                }.listStyle(.sidebar).scrollContentBackground(activeTone.isCustom ? .hidden:.automatic)
                VStack(alignment: .leading, spacing: 10) {
                    Divider()
                    HStack(spacing: 7) {
                        Circle().fill(installed ? accent : Color.orange).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text(installed ? "本地声库就绪" : "声库尚未安装").font(.caption.weight(.medium)).help(installed ? "GPT-SoVITS 在本机运行" : "未安装声库仍可文字陪聊")
                    }
                    if !installed {
                        if supportsVoice {
                            Button { chooseInstall() } label: {
                                Label(installing ? "正在安装…" : "安装声库", systemImage: "arrow.down.circle")
                            }.disabled(installing).buttonStyle(.bordered).buttonBorderShape(.capsule).help("校验并安装离线声库包，建议预留 8 GB 空间")
                        } else { Text("Intel Mac 支持文字陪聊").font(.caption).foregroundStyle(.secondary) }
                    }
                    if !installError.isEmpty {
                        Text(installError).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                    Button { showSettings() } label: { Label("设置", systemImage: "gearshape") }
                        .buttonStyle(.plain).disabled(locked).keyboardShortcut(current == .call || current == .extensions ? shortcuts.keyboard(.settings):nil).help(shortcuts.hint("打开设置",.settings))
                        .padding(.top, 4)
                    Text("独立 AI 伙伴").font(.caption2).foregroundStyle(.secondary)
                }.padding(16)
            }.background(activeTone.surface(scheme,.sidebar)).navigationSplitViewColumnWidth(min: 196, ideal: 218, max: 260)
        } detail: {
            ZStack {
                StudioBackdrop(background: background)
                Group {
                if current == .chat { chat }
                else if current == .call {
                    VoiceCallPage(call:call,defaultSettings:chatSettings,defaultKey:{try savedAPIProfiles.key(for:chatProfileSelection,expectedBase:chatSettings.baseURL)},savedAPIProfiles:savedAPIProfiles,persona:callPrompt,
                        voice:voice,voiceProfile:voiceProfile,voiceReady:canSpeak(.call),ttsPreferences:ttsPreferences,volume:model.callOutputVolume,
                        blocked:!model.busy.isEmpty || model.playing || work.running,onSettings:{showSettings()},floatingCaptionVisible:callBall.displaysFloatingCaption,onShowCaptionHere:{callBall.dismissForCall()},captionStartedAt:callBall.captionStartedAt,onRestoreFloatingCaption:{callBall.showForCall()},defaultProfileID:chatProfileSelection)
                }
                else if current == .speech { speech }
                else if current == .extensions {WorkExtensionsView(plugins:work.plugins,skills:work.skills,locked:work.running)}
                else if current == .work { WorkModeView(model:work,computer:work.computer,settings:workSettings,defaultBase:base,defaultModel:apiModel,modelChoice:$workModelOverride,reasoning:$workEffort,apiProfiles:savedAPIProfiles,profileSelection:$workProfileSelection,originalPersona:effectivePrompt,audioBusy:locked || model.playing,onSettings:{showSettings()}) }
                else {
                    VStack(spacing:0) {
                        VoiceLibraryView(busy:locked,onPlay:{model.play($0)},onExport:{model.exportWAV($0)})
                        transport.padding(.horizontal,24).padding(.bottom,16)
                    }
                }
                }
                .id(current)
                .transition(.asymmetric(insertion:.opacity.combined(with:.offset(y:reduceMotion ? 0 : 14)),removal:.opacity.combined(with:.offset(y:reduceMotion ? 0 : -10))))
            }
            .animation(reduceMotion ? nil : pageCurve,value:current)
            .modifier(StudioTooltipHost())
            .navigationTitle(LocalizedStringKey(current == .chat ? "会客室" : (current == .call ? "语音通话" : (current == .speech ? "语音工作室" : (current == .work ? "工作区" : (current == .extensions ? "扩展":"音频库"))))))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    if current == .chat {
                        chatToolbarActions
                    } else if current == .speech || current == .library {
                        Button { showSettings() } label: { Label("设置", systemImage: "gearshape") }.disabled(locked).keyboardShortcut(shortcuts.keyboard(.settings)).help(shortcuts.hint("打开设置",.settings))
                        if locked || model.playing {
                            Button { model.cancel() } label: { Label("停止", systemImage: "stop.fill") }.keyboardShortcut(shortcuts.keyboard(.stop)).help(shortcuts.hint("停止生成或播放",.stop))
                        }
                    }
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .buttonBorderShape(.capsule)
        .frame(minWidth: 760, minHeight: 530)
        .tint(accent)
        .preferredColorScheme(resolvedScheme)
        .overlay { fadeColor.opacity(fadeOpacity).ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true) }
         .background(CallMainWindowProbe{window in callBall.registerMainWindow(window)})
         .onAppear {
            let route=$tab,reopen=openWindow
            callBall.bind(call,reopen:{route.wrappedValue = .call;reopen(id:"studio")})
            installed = VoiceSetup.isInstalled;idleSleep.update(enabled:preventIdleSleep,active:agentResponding)
            StudioResourceGovernor.shared.bind { [weak model = model, weak work = work, weak call = call] in
                BackgroundStore.trimDecodedCache()
                if let model, model.busy.isEmpty { model.releaseWarmVoice() }
                call?.discardIdleWarmVoice()
                LocalASRSession.trimIdleResources()
                work?.chrome.trimIdleResources()
            }
        }
        .onChange(of:shouldPreventSleep){_,_ in idleSleep.update(enabled:preventIdleSleep,active:agentResponding)}
        .onDisappear{idleSleep.update(enabled:false,active:false)}
        .onChange(of:tab){_,_ in chatActionsOpen=false;chatAppearanceOpen=false
            // Only transfer an already-warm worker; merely opening the call
            // page, work page, or chat page must not launch either model.
            if current == .call,!call.active,model.busy.isEmpty {
                if ttsPreferences.provider(for:.call) == .local,let worker=model.takeWarmVoice(version:voice,profile:voiceProfile){call.primeVoice(version:voice,profile:voiceProfile,reused:worker)}
                else{model.releaseWarmVoice()}
            }else if !call.active{
                if current == .chat,autoRead,!quietNow,ttsPreferences.provider(for:.chat) == .local,voiceReady,
                   let worker=call.takeIdleWarmVoice(version:voice,profile:voiceProfile){model.adoptWarmVoice(worker,version:voice,profile:voiceProfile)}
                else{call.discardIdleWarmVoice()}
                if current != .chat && current != .speech && model.busy.isEmpty{model.releaseWarmVoice()}
            }
        }
        .onChange(of:call.active){_,active in
            // Hangup releases its worker in VoiceCallModel, never reload here.
            if active,model.busy.isEmpty{model.releaseWarmVoice()}
        }
        .onChange(of:autoRead){_,enabled in
            if !enabled && model.busy.isEmpty && current != .speech{model.releaseWarmVoice()}
        }
        .onChange(of:voice){_,_ in
            model.releaseWarmVoice();call.discardIdleWarmVoice()
        }
        .onChange(of:voiceData){_,_ in
            if voice=="custom"{model.releaseWarmVoice();call.discardIdleWarmVoice()}
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in themeRefresh += 1;installed=VoiceSetup.isInstalled }
        .onReceive(NotificationCenter.default.publisher(for:.NSSystemClockDidChange)){_ in themeRefresh += 1}
        .onReceive(NotificationCenter.default.publisher(for:.NSSystemTimeZoneDidChange)){_ in themeRefresh += 1}
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for:NSWorkspace.didWakeNotification)){_ in themeRefresh += 1}
        .task(id: appearance + ":" + timeZone + ":" + String(quietWhenNight) + ":" + String(themeRefresh)) {
            while !Task.isCancelled {
                nightStatus = !AppearanceClock.daylight(at:Date(),zone:AppearanceClock.zone(timeZone))
                await applyTheme()
                guard (appearance == "scheduled" || quietWhenNight), !Task.isCancelled else { break }
                let now=Date()
                let next=AppearanceClock.next(at:now,zone:AppearanceClock.zone(timeZone))
                let delay=max(0.1,next?.timeIntervalSince(now) ?? 1800)
                do { try await Task.sleep(for:.seconds(delay)) } catch { break }
            }
        }
        .sheet(item: $settingsRoute) { route in
            SettingsCard(base: base, modelID: apiModel, custom: custom, prompt: prompt, version: voice, voiceProfile: voiceProfile,
                         background: background, appearance:appearance, timeZone:timeZone, tone:StudioTonePreference.load(toneData),onTonePreview:{value in withAnimation(reduceMotion ? nil:.timingCurve(0.22,0.82,0.24,1,duration:0.18)){previewTone=value}},onToneSave:{if let data=try? JSONEncoder().encode($0){toneData=data};previewTone=nil}, outputVolume:Double(model.outputVolume),callOutputVolume:Double(model.callOutputVolume),initialSection:route.id,userMemory:model.userMemory,conversations:model.conversations,apiProfiles:savedAPIProfiles,work:work,interfaceLanguage:$interfaceLanguage,personalProfileData:$personalProfileData,voiceSearchConnection:{
                            let cfg=try savedAPIProfiles.resolve(selection:chatProfileSelection,fallback:defaultAPISettings,modelOverride:chatModelOverride,effort:chatEffort)
                            return (cfg,try savedAPIProfiles.key(for:chatProfileSelection,expectedBase:cfg.baseURL))
                         },onDefaultCredentialChanged:{
                            if chatProfileSelection.isEmpty{chatEffort="auto"}
                            if workProfileSelection.isEmpty{workEffort="auto"}
                         }) { b,m,c,p,v,profile,bg,app,tz,volume,callVolume in
                if APIExtras.credentialDestinationChanged(from:base,to:b) { chatModelOverride="";workModelOverride="";chatEffort="auto";workEffort="auto" }
                ttsPreferences=GoogleTTSPreferences.load()
                if ttsPreferences.provider(for:.call) != .local {call.discardIdleWarmVoice()}
                if model.busy.isEmpty {model.releaseWarmVoice()}
                base=b; apiModel=m; custom=c; prompt=p; voice=v
                if let data=try? JSONEncoder().encode(profile) { voiceData=data }
                if let data=try? JSONEncoder().encode(bg) { backgroundData=data }
                appearance=app; timeZone=tz;model.setOutputVolume(Float(volume));model.setCallOutputVolume(Float(callVolume)); model.status="设置已保存。"
            }
        }
        .alert("允许此 API 使用长期记忆？",isPresented:Binding(get:{model.memoryConsentMessage != nil},set:{_ in})) {
            Button("取消",role:.cancel){model.resolveMemoryConsent(nil)}
            Button("仅本次不使用"){model.resolveMemoryConsent(false)}
            Button("允许此 API"){model.resolveMemoryConsent(true)}
        } message:{Text(model.memoryConsentMessage ?? "")}
        .alert("重命名对话",isPresented:$renameDialog) {
            TextField("标题",text:$renameTitle)
            Button("取消",role:.cancel) {}
            Button("保存") { if let id=renameTarget { model.renameConversation(id,title:renameTitle) } }
        }
        .alert("删除这条对话？",isPresented:$deleteDialog) {
            Button("取消",role:.cancel) {}
            Button("删除",role:.destructive) { if let id=deleteTarget { model.removeConversation(id) } }
        } message: { Text("只删除所选对话。已生成音频不会删除。") }
    }
    @MainActor private func applyTheme() async {
        let target: ColorScheme?
        switch appearance {
        case "light": target = .light
        case "dark": target = .dark
        case "scheduled": target = AppearanceClock.daylight(at:Date(),zone:AppearanceClock.zone(timeZone)) ? .light : .dark
        default: target = nil
        }
        guard resolvedScheme != target || !themeInitialized else {
            if fadeOpacity > 0 { withAnimation(.easeOut(duration:0.25)) { fadeOpacity=0 } }
            return
        }
        if !themeInitialized || reduceMotion {
            resolvedScheme=target; fadeOpacity=0; themeInitialized=true; return
        }
        fadeColor = (target ?? scheme) == .dark ? .black : .white
        withAnimation(.easeInOut(duration:0.16)) { fadeOpacity=0.32 }
        do { try await Task.sleep(for:.milliseconds(160)) } catch { fadeOpacity=0; return }
        withAnimation(.easeInOut(duration:0.34)) { resolvedScheme=target; fadeOpacity=0 }
    }
    private func chooseInstall() {
        guard !installing, supportsVoice else { return }
        let folder: URL
        if let suggested = VoiceSetup.suggestedFolder { folder = suggested }
        else {
            let panel = NSOpenPanel()
            panel.title = "选择 VoiceInstallKit 或 VoiceInstallKitPortable 文件夹"
            panel.prompt = "安装声库"; panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
            guard panel.runModal() == .OK, let selected = panel.url else { return }
            folder = selected
        }
        installing = true; installError = ""; model.status = "正在安装声库；你仍然可以聊天。"
        Task {
            do {
                try await VoiceSetup.install(from: folder)
                installed = VoiceSetup.isInstalled
                model.status = installed ? "声库已安装，可以朗读了。" : "安装完成但还未检测到声库。"
            } catch { installError = error.localizedDescription; model.status = "声库安装未完成。" }
            installing = false
        }
    }
    private var chat: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label(custom ? "自定义人设" : "VirtualChat 伙伴", systemImage: custom ? "person.crop.circle" : "sparkles")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                Text(model.conversationTitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if quietNow { Label("夜间静音",systemImage:"moon.fill").font(.caption).foregroundStyle(.secondary) }

            }.padding(.horizontal, 28).padding(.vertical, 13)
            Divider().opacity(0.55)
            if !model.archiveIssue.isEmpty {
                HStack { Image(systemName:"exclamationmark.triangle.fill"); Text(model.archiveIssue).lineLimit(3); Spacer(); Button("导出") { model.exportConversation(model.conversationID,markdown:true) } }
                    .font(.caption).padding(10).foregroundStyle(.orange).background(.regularMaterial)
            }
            if model.history.isEmpty && model.pending == nil {
                ScrollView {
                    VStack(spacing: 19) {
                        VirtualChatMark(size: 96)
                        VStack(spacing: 8) {
                            Text("今天，聊点什么？").font(.system(size: 32, weight: .semibold, design: .rounded))
                        }
                        if clean(chatSettings.model).isEmpty {
                            Button { showSettings() } label: {
                                Label("配置陪聊 API", systemImage: "link").font(.subheadline.weight(.semibold))
                            }.modifier(StudioActionStyle(prominent: true)).studioTip("配置 API 后即可聊天；无需声库")
                        } else {
                            HStack(spacing: 10) {
                                suggestion("今天过得怎么样", icon: "sun.max")
                                suggestion("聊聊窗边的植物", icon: "leaf")
                            }.padding(.top, 3)
                        }
                    }.frame(maxWidth: 520).padding(.vertical, 52).padding(.horizontal, 24)
                        .frame(maxWidth: .infinity)
                }.defaultScrollAnchor(.center)
            } else {
                HistoryViewport(messages:model.history,sessionID:model.conversationID,followID:model.pending?.id,waiting:model.waitingForReply,maxWidth:780,horizontalPadding:27,verticalPadding:20,row:{msg,read in bubble(msg,read:read)}) {
                    if let pending=model.pending {bubble(pending,read:model.pendingAccepted)}
                    if model.waitingForReply { MessageWaitingLine(text:model.busy,shortcut:shortcuts.keyboard(.stop),onCancel:{model.cancel()}).padding(.leading,45).padding(.top,4) }
                }.id(model.conversationID)
            }
            VStack(spacing: 10) {
                if !model.waitingForReply {HStack(spacing:10) { transportStatus
                    if !model.busy.isEmpty && !model.playing {MessageRailButton(icon:"stop.fill",label:"停止",shortcut:shortcuts.keyboard(.stop)){model.cancel()}}
                    Spacer(minLength:0) }.padding(.horizontal,8)}
                if let ref=model.replyDraft,!model.waitingForReply {
                    MessageReplyComposer(reference:ref,onCancel:{model.setReply(nil)}).padding(.horizontal,8)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    TextField("给伙伴发消息…", text: $model.chatDraft, axis: .vertical)
                        .lineLimit(1...5).textFieldStyle(.plain).font(.body)
                        .focused($composerFocused).disabled(locked)
                        .padding(.vertical, 9)
                        .accessibilityLabel("输入消息")
                    VoiceInputButton(disabled:locked || model.playing,onText:{ [id=model.conversationID] value in
                        guard model.conversationID==id,!locked else {return}
                        model.chatDraft += (model.chatDraft.isEmpty ? "" : " ")+value
                        composerFocused=true
                    }).id(model.conversationID)
                    Button {
                        sendSelectedChat()
                    } label: {
                        Image(systemName: "arrow.up").font(.system(size: 16, weight: .semibold))
                        .frame(width: 24, height: 24)
                    }.modifier(StudioActionStyle(prominent: true)).buttonBorderShape(.circle)
                        .keyboardShortcut(shortcuts.keyboard(.send))
                        .disabled(locked || (clean(model.chatDraft).isEmpty && model.chatAttachments.isEmpty)).accessibilityLabel("发送").studioTip(shortcuts.hint("发送消息",.send))
                }.padding(.horizontal, 15).padding(.vertical, 10).modifier(StudioFloatingSurface()).attachmentDropTarget(attachments:$model.chatAttachments,disabled:locked).id(model.conversationID)
                HStack {
                    AttachmentControls(attachments:$model.chatAttachments,disabled:locked,destination:(try? ChatAPI.endpoint(chatSettings.baseURL).host) ?? "当前 API")
                        .id(model.conversationID)
                    ModelControlView(base:base,defaultModel:apiModel,modelOverride:$chatModelOverride,effort:$chatEffort,profiles:savedAPIProfiles,profileSelection:$chatProfileSelection).disabled(locked)
                    ContextPreviewButton(snapshot:model.contextPreview(settings:chatSettings,persona:companionPrompt))
                    Button{showSettings(4)}label:{Image(systemName:"brain.head.profile").foregroundStyle(.secondary)}
                        .buttonStyle(.plain).accessibilityLabel("管理记忆")
                        .studioTip("长期记忆管理；每 7 轮自动压缩本会话")
                    Spacer(minLength:0)
                    chatReadToggle
                }.padding(.horizontal,8)
            }.frame(maxWidth: 790).padding(.horizontal, 26).padding(.bottom, 16).frame(maxWidth: .infinity)
        }
    }
    @ViewBuilder private var chatToolbarActions:some View {
        // Four standard buttons, rather than native Menu controls, allow macOS
        // to combine them into one title-bar capsule exactly like WorkMode.
        Button { model.newConversation();query="" } label:{Image(systemName:"square.and.pencil")}
            .keyboardShortcut(shortcuts.keyboard(.newConversation)).disabled(locked || !model.archiveAvailable)
            .accessibilityLabel("新对话").help(shortcuts.hint("新建或恢复未发送草稿",.newConversation))
        Button {chatAppearanceOpen=false;chatActionsOpen.toggle()} label:{Image(systemName:"ellipsis.circle")}
            .keyboardShortcut(shortcuts.keyboard(.chatActions)).accessibilityLabel("对话操作").help(shortcuts.hint("对话操作",.chatActions))
            .popover(isPresented:$chatActionsOpen,arrowEdge:.top){chatActionsPanel}
        Button {chatActionsOpen=false;chatAppearanceOpen.toggle()} label:{Image(systemName:"circle.lefthalf.filled")}
            .keyboardShortcut(shortcuts.keyboard(.appearance)).accessibilityLabel("切换外观").help(shortcuts.hint("切换外观",.appearance))
            .popover(isPresented:$chatAppearanceOpen,arrowEdge:.top){chatAppearancePanel}
        Button {showSettings()} label:{Image(systemName:"gearshape")}.disabled(locked).keyboardShortcut(shortcuts.keyboard(.settings)).accessibilityLabel("设置").help(shortcuts.hint("打开设置",.settings))
    }
    private func toolbarPanelRow(_ name:String,icon:String,action:@escaping()->Void)->some View {
        Button(action:action){
            HStack(spacing:9){Image(systemName:icon).frame(width:18);Text(name);Spacer(minLength:0)}
                .padding(.horizontal,8).padding(.vertical,7).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var chatActionsPanel:some View {
        VStack(alignment:.leading,spacing:3) {
            if let cid=model.conversationID {
                toolbarPanelRow("重命名…",icon:"pencil"){
                    chatActionsOpen=false;renameTarget=cid;renameTitle=model.conversationTitle
                    DispatchQueue.main.async{renameDialog=true}
                }.disabled(locked)
            }
            toolbarPanelRow("导出 Markdown…",icon:"doc.text"){
                let cid=model.conversationID;chatActionsOpen=false
                DispatchQueue.main.async{model.exportConversation(cid,markdown:true)}
            }
            toolbarPanelRow("导出 JSON…",icon:"curlybraces"){
                let cid=model.conversationID;chatActionsOpen=false
                DispatchQueue.main.async{model.exportConversation(cid,markdown:false)}
            }
            if let cid=model.conversationID {
                Divider()
                toolbarPanelRow("删除对话…",icon:"trash"){
                    chatActionsOpen=false;deleteTarget=cid
                    DispatchQueue.main.async{deleteDialog=true}
                }.foregroundStyle(.red).disabled(locked)
            }
        }.padding(9).frame(width:206)
    }
    private var chatAppearancePanel:some View {
        VStack(alignment:.leading,spacing:3) {
            ForEach([("system","跟随系统","circle.lefthalf.filled"),("light","浅色","sun.max"),("dark","深色","moon"),("scheduled","定时日夜切换","clock")],id:\.0){ option in
                Button{appearance=option.0;chatAppearanceOpen=false}label:{
                    HStack(spacing:9){Image(systemName:option.2).frame(width:18);Text(option.1);Spacer();if appearance==option.0{Image(systemName:"checkmark")}}
                        .padding(.horizontal,8).padding(.vertical,7).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider()
            Toggle("夜间自动静音",isOn:$quietWhenNight).toggleStyle(.switch).controlSize(.small).padding(6)
            toolbarPanelRow("背景与时区设置…",icon:"paintbrush"){chatAppearanceOpen=false;DispatchQueue.main.async{showSettings(3)}}
        }.padding(9).frame(width:230)
    }
    private var chatReadToggle:some View {
        Toggle("朗读回复", isOn: Binding(get: { autoRead && canSpeak(.chat) && !quietNow }, set: { autoRead = $0 }))
            .toggleStyle(.switch).controlSize(.small).font(.caption).fixedSize()
            .disabled(!canSpeak(.chat) || quietNow)
            .studioTip(quietNow ? "夜间静音，仍可手动播放" : (canSpeak(.chat) ? "自动朗读 AI 回复" : "安装本地声库或选择 Google TTS 后即可朗读"))
    }
    private func suggestion(_ title: String, icon: String) -> some View {
        Button {
            model.chatDraft = title; composerFocused = true
        } label: { Label(title, systemImage: icon).font(.callout) }
            .modifier(StudioActionStyle(prominent: false))
            .studioTip("将建议填入输入框")
    }
    private func bubble(_ msg: ChatMessage, read:Bool) -> some View {
        let mine=msg.role=="user"
        let isPending=msg.id==model.pending?.id
        return HStack(alignment:.top,spacing:11) {
            if mine {Spacer(minLength:64)} else {VirtualChatMark(size:34)}
            MessageHoverGroup(mine:mine,receipt:mine && read) {
                VStack(alignment:mine ? .trailing:.leading,spacing:5) {
                    Text(mine ? "你":"VirtualChat 伙伴 · AI").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    if !msg.attachments.isEmpty {MessageAttachmentsBadge(attachments:msg.attachments)}
                    if !msg.content.isEmpty || msg.replyTo != nil {
                        VStack(alignment:.leading,spacing:7){
                            if let q=msg.replyTo {MessageReplyQuote(reference:q)}
                            if !msg.content.isEmpty {Text(verbatim:msg.content).font(.body).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)}
                        }.padding(.horizontal,15).padding(.vertical,12)
                            .background(mine ? accent.opacity(scheme == .dark ? 0.22:0.13):activeTone.surface(scheme,.bubble),in:RoundedRectangle(cornerRadius:18,style:.continuous))
                    }
                }
            } actions:{
                MessageRailButton(icon:"arrowshape.turn.up.left",label:"回复这条消息",disabled:locked || isPending){model.setReply(msg);composerFocused=true}
                MessageRailButton(icon:"doc.on.doc",label:"复制",disabled:msg.content.isEmpty){model.copy(msg.content)}
                if !mine {
                    let hasClip=model.audioForMessage(msg.id) != nil
                    if canSpeak(.chat) {MessageRailButton(icon:"speaker.wave.2",label:"朗读",disabled:locked || msg.content.isEmpty){model.speak(msg.content,version:voice,profile:voiceProfile,for:msg.id)}}
                    MessageRailButton(icon:"arrow.counterclockwise",label:"重播",disabled:locked || !hasClip){model.replayMessage(msg.id)}
                    MessageRailButton(icon:"square.and.arrow.up",label:"导出 WAV",disabled:locked || !hasClip){model.exportMessage(msg.id)}
                    MessageRateMenu(rate:model.rateForMessage(msg.id),disabled:locked,onChange:{model.setMessageRate($0,for:msg.id)})
                    if (model.playing || model.paused) && model.playingMessageID==msg.id {MessageRailButton(icon:"stop.fill",label:"停止",shortcut:shortcuts.keyboard(.stop)){model.cancel()}}
                }
                if !mine && msg.id==model.history.last?.id {MessageRailButton(icon:"arrow.clockwise",label:"重新生成",disabled:locked){sendSelectedChat(regenerate:true)}}
            }.contextMenu {
                Button("回复这条消息"){model.setReply(msg);composerFocused=true}.disabled(locked || isPending)
                Button("复制"){model.copy(msg.content)}.disabled(msg.content.isEmpty)
                if !mine {
                    Button("重播"){model.replayMessage(msg.id)}.disabled(locked || model.audioForMessage(msg.id)==nil)
                    Button("导出 WAV"){model.exportMessage(msg.id)}.disabled(locked || model.audioForMessage(msg.id)==nil)
                    Menu("倍速"){ForEach(MessageAudioIndex.rates,id:\.self){rate in Button(String(format:"%g×",rate)){model.setMessageRate(rate,for:msg.id)}}}.disabled(locked)
                }
            }
            if !mine {Spacer(minLength:64)}
        }.id(msg.id)
    }
    private var speech: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .center, spacing: 15) {
                    VirtualChatMark(size: 64)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("让文字有声音。").font(.system(size: 30, weight: .semibold, design: .rounded))
                    }
                    Spacer()
                }
                VStack(alignment: .leading, spacing: 14) {
                    HStack {
                        Text("朗读文本").font(.headline)
                        Spacer()
                        Button { importSpeechText() } label: { Label("导入文本",systemImage:"doc.badge.plus").font(.caption) }.buttonStyle(StudioQuietButtonStyle()).disabled(locked).studioTip("导入 TXT 或 Markdown，最多 6000 字")
                        Text("\(model.speechDraft.count) / 6000 字").font(.caption.monospacedDigit()).foregroundStyle(model.speechDraft.count>6000 ? .red : .secondary)
                    }
                    ZStack(alignment: .topLeading) {
                        if model.speechDraft.isEmpty { Text("写下想让她读出来的话…").font(.body).foregroundStyle(.tertiary).padding(.top, 10).padding(.leading, 7) }
                        TextEditor(text: $model.speechDraft).font(.body).scrollContentBackground(.hidden)
                            .padding(5).frame(minHeight: 160, idealHeight: 200)
                            .accessibilityLabel("朗读内容")
                    }.padding(9).background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(Color.primary.opacity(0.09)))
                    Toggle("生成后自动播放",isOn:$speakAfterGenerate).toggleStyle(.switch).controlSize(.small).studioTip("合成完成后自动试听")
                    if quietNow { Label("夜间静音",systemImage:"moon.fill").font(.caption).foregroundStyle(.secondary).studioTip("生成后仍可手动试听") }
                    HStack(spacing: 12) {
                        if ttsPreferences.provider(for:.speech) == .local {
                        Picker("声线版本", selection: $voice) {
                            Text("第二版 · e4").tag("e4"); Text("新版 · e6").tag("e6"); Text(voiceProfile.name.isEmpty ? "自定义声库" : voiceProfile.name).tag("custom")
                        }.frame(maxWidth: 250).disabled(locked).studioTip("选择本地声线；无需 API")
                        } else {Button(StudioTTSRoute(.speech,ttsPreferences).name){showSettings(2)}.buttonStyle(.plain).studioTip("更改文字转语音提供方")}
                        Spacer()
                        if installed && !canSpeak(.speech) {
                            Button { showSettings(2) } label: { Label("配置自定义声库", systemImage:"gearshape") }.modifier(StudioActionStyle(prominent:true)).studioTip("选择自定义模型与参考音频")
                        } else if canSpeak(.speech) {
                            Button { model.speak(model.speechDraft, version: voice, profile: voiceProfile, playAfter:speakAfterGenerate && !quietNow) } label: {
                                Label(speakAfterGenerate && !quietNow ? "生成并播放" : "生成语音", systemImage: "waveform")
                            }.modifier(StudioActionStyle(prominent: true)).keyboardShortcut(shortcuts.keyboard(.send))
                                .disabled(locked || clean(model.speechDraft).isEmpty || model.speechDraft.count>6000).studioTip("生成语音 · ⌘↩；长文自动分段合并为 WAV")
                        } else if supportsVoice {
                            Button { chooseInstall() } label: { Label(installing ? "正在安装…" : "安装本地声库", systemImage: "arrow.down.circle.fill") }
                                .modifier(StudioActionStyle(prominent: true)).disabled(installing).studioTip("选择离线包并校验安装，建议预留 8 GB 空间")
                        } else { Text("暂不支持 Intel 本地声库").font(.caption).foregroundStyle(.secondary) }
                    }
                }.padding(21).modifier(StudioContentPanel())
                transport
            }.frame(maxWidth: 690).padding(32).frame(maxWidth: .infinity)
        }
    }
    private func importSpeechText() {
        let panel=NSOpenPanel()
        panel.title="导入朗读文本"; panel.allowedContentTypes=[.plainText,UTType(filenameExtension:"md") ?? .plainText]
        panel.canChooseDirectories=false; panel.allowsMultipleSelection=false
        guard panel.runModal() == .OK,let url=panel.url else { return }
        do {
            let info=try url.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
            guard info.isRegularFile==true,(info.fileSize ?? Int.max)<=128*1024 else {
                model.status="请选择 128 KB 以下的普通文本文件。";return
            }
            let data=try Data(contentsOf:url)
            guard let text=String(data:data,encoding:.utf8) ?? String(data:data,encoding:.utf16),
                  !text.contains("\0"), text.count<=6000 else {
                model.status="文件必须为 UTF-8/UTF-16 文本，且不超过 6000 字。";return
            }
            if !model.speechDraft.isEmpty {
                let alert=NSAlert(); alert.messageText="替换当前未生成文本？"; alert.informativeText="原文本不会保留在朗读输入框中。"
                alert.addButton(withTitle:"替换"); alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            model.speechDraft=text; model.status="已导入文本。"
        } catch { model.status="导入失败：" + error.localizedDescription }
    }
    private func timeLabel(_ seconds:Double)->String {
        guard seconds.isFinite,seconds>=0 else { return "0:00" }
        let n=Int(seconds); return String(format:"%d:%02d",n/60,n%60)
    }
    private var transportStatus:some View {
        HStack(spacing:8) {
            if locked || installing { ProgressView().controlSize(.small) }
            else { Image(systemName: model.playing ? "waveform" : "checkmark.circle").font(.callout).foregroundStyle(accent) }
            Text(locked ? model.busy : (installing ? "正在安装本地声库…" : (model.status.isEmpty ? "已就绪" : model.status)))
                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
        }
    }
    private var transport:some View { transportContent(showStatus:true) }
    private func transportContent(showStatus:Bool)->some View {
        VStack(spacing:8) {
            HStack(spacing:10) {
                if showStatus {transportStatus}
                Spacer(minLength:10)
                if locked || model.playing || model.paused {
                    Button { model.cancel() } label:{ Label("停止",systemImage:"stop.fill") }.buttonStyle(.bordered).buttonBorderShape(.capsule).studioTip("停止生成或播放")
                }
                if let last=model.lastFile {
                    Button { model.play(last) } label:{ Label("重播",systemImage:"arrow.counterclockwise") }.buttonStyle(StudioQuietButtonStyle()).disabled(locked).studioTip("从头播放上次生成的语音")
                    Button { model.exportWAV() } label:{ Label("导出 WAV",systemImage:"square.and.arrow.up") }.buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(locked).studioTip("保存语音文件")
                }
            }
            if model.lastFile != nil && model.duration>0 {
                HStack(spacing:8) {
                    Button { model.togglePlayback() } label:{ Image(systemName:model.playing ? "pause.fill" : "play.fill").frame(width:19) }
                        .buttonStyle(.bordered).buttonBorderShape(.capsule).disabled(locked).accessibilityLabel(model.playing ? "暂停":"播放").studioTip(model.playing ? "暂停播放" : "继续播放")
                    Text(timeLabel(model.position)).font(.caption.monospacedDigit())
                    Slider(value:Binding(get:{min(model.position,model.duration)},set:{model.seek($0)}),in:0...max(0.01,model.duration))
                        .accessibilityLabel("播放进度").disabled(locked).studioTip("拖动调整播放位置")
                    Text(timeLabel(model.duration)).font(.caption.monospacedDigit())
                    Picker("倍速",selection:Binding(get:{model.playbackRate},set:{model.setRate($0)})) {
                        ForEach([Float(0.75),1,1.25,1.5,2],id:\.self) { rate in Text(String(format:"%g×",rate)).tag(rate) }
                    }.labelsHidden().frame(width:76).studioTip("调整试听倍速，不改变导出音频")
                }
            }
        }.padding(.horizontal,7).padding(.vertical,5)
    }

}
private struct SettingsCard: View {
    @StateObject private var googleTTS = GoogleTTSSettingsEditor()
    @AppStorage("studio.asr.engine.v1") private var asrEngine="local"
    @AppStorage("studio.asr.language.v1") private var asrLanguage="zh"
    @AppStorage("studio.asr.inputEnhancement.v1") private var asrEnhancement=true
    @AppStorage("studio.asr.adaptiveRefinement.v1") private var asrRefinement=true
    @AppStorage("studio.call.duplexBarge.v1") private var duplexBarge=true
    @AppStorage("studio.asr.appleLocale.v1") private var appleASRLocale="zh-CN"

    @ObservedObject var userMemory:LongMemoryController
    @ObservedObject var apiProfiles:SavedAPIProfiles
    @ObservedObject var work:WorkModeModel
    @Binding var interfaceLanguage:String
    let conversations:[SavedConversation]
    @State private var markStyle = MarkPreference.current()
    @State private var customMark = CustomMarkDraft.current()
    @State private var outputVolume:Double
    @State private var ringVolume:Double
    @State private var callCatalog:CallModelPolicy.Catalog?
    @State private var callOutputVolume:Double
    @Environment(\.dismiss) private var dismiss
    @State private var base: String
    @State private var modelID: String
    @State private var custom: Bool
    @State private var prompt: String
    @State private var version: String
    @State private var voiceProfile: CustomVoiceProfile
    @State private var background: BackgroundPref
    @State private var toneDraft:StudioTonePreference
    @Environment(\.colorScheme) private var toneScheme
    let onTonePreview:(StudioTonePreference?)->Void
    let onToneSave:(StudioTonePreference)->Void
    @State private var appearance: String
    @State private var timeZone: String
    @State private var key: String
    @State private var err = ""
    @State private var reset = false
    @State private var section = 0
    @State private var personalProfile:PersonalProfile
    @Binding private var personalProfileData:Data
    private let originalBase: String
    @State private var originalKey: String
    @State private var migrationConfirm=false
    @State private var migrationStatus=""
    private let originalVersion: String
    private let originalVoiceProfile: CustomVoiceProfile
    let voiceSearchConnection:()throws->(APISettings,String)
    let onDefaultCredentialChanged:()->Void
    let onSave: (String,String,Bool,String,String,CustomVoiceProfile,BackgroundPref,String,String,Double,Double)->Void
    init(base: String, modelID: String, custom: Bool, prompt: String, version: String, voiceProfile: CustomVoiceProfile,
         background: BackgroundPref, appearance: String, timeZone: String,tone:StudioTonePreference,onTonePreview:@escaping(StudioTonePreference?)->Void,onToneSave:@escaping(StudioTonePreference)->Void, outputVolume:Double,callOutputVolume:Double,initialSection: Int,userMemory:LongMemoryController,conversations:[SavedConversation],apiProfiles:SavedAPIProfiles,work:WorkModeModel,interfaceLanguage:Binding<String>,personalProfileData:Binding<Data>,voiceSearchConnection:@escaping ()throws->(APISettings,String),onDefaultCredentialChanged:@escaping()->Void,
         onSave: @escaping (String,String,Bool,String,String,CustomVoiceProfile,BackgroundPref,String,String,Double,Double)->Void) {
        self.voiceSearchConnection=voiceSearchConnection
        self._toneDraft=State(initialValue:tone); self.onTonePreview=onTonePreview; self.onToneSave=onToneSave
        self._userMemory=ObservedObject(wrappedValue:userMemory);self._apiProfiles=ObservedObject(wrappedValue:apiProfiles);self._work=ObservedObject(wrappedValue:work);self._interfaceLanguage=interfaceLanguage;self._personalProfileData=personalProfileData;self._personalProfile=State(initialValue:PersonalProfile.from(personalProfileData.wrappedValue));self.conversations=conversations
        self._base = State(initialValue: base); self._modelID = State(initialValue: modelID)
        self._custom = State(initialValue: custom); self._prompt = State(initialValue: prompt)
        self._version = State(initialValue: version)
        self._voiceProfile=State(initialValue:voiceProfile); self._background=State(initialValue:background)
        self._appearance=State(initialValue:appearance); self._timeZone=State(initialValue:timeZone)
        self._ringVolume=State(initialValue:Double(RingVolume.load(inheriting:Float(callOutputVolume))))
        self._section=State(initialValue:initialSection);self._outputVolume=State(initialValue:outputVolume);self._callOutputVolume=State(initialValue:callOutputVolume)
        let k = (try? KeyStore.load(baseURL:base)) ?? ""; self._key = State(initialValue: k)
        self._originalKey = State(initialValue:k); self.originalBase = base; self.originalVersion = version; self.originalVoiceProfile = voiceProfile;self.onDefaultCredentialChanged=onDefaultCredentialChanged; self.onSave = onSave
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                VirtualChatMark(size: 40, style:markStyle,customPreview:customMark.image)
                VStack(alignment: .leading, spacing: 3) {
                    Text("VirtualChat 设置").font(.title2.weight(.semibold))
                    Text("连接、角色、声音、外观、记忆、通用与通知").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }.padding(.horizontal, 24).padding(.vertical, 18)
            Divider()
            HStack(alignment:.top,spacing:0){
                ScrollView {
                VStack(alignment:.leading,spacing:5){
                    ForEach(Array([(0,"连接","link"),(1,"人设","person.crop.circle"),(2,"声音","waveform"),(3,"外观","paintbrush"),(11,"界面色调","paintpalette"),(4,"记忆","brain.head.profile"),(7,"个人资料","person.text.rectangle"),(5,"通用","switch.2"),(8,"快捷键","keyboard"),(9,"Git","arrow.triangle.branch"),(10,"代码审查","checkmark.shield"),(6,"通知","bell")]),id:\.0){item in
                        Button {section=item.0} label:{
                            HStack(spacing:9){
                                Image(systemName:item.2).font(.system(size:15,weight:.medium)).frame(width:20)
                                Text(LocalizedStringKey(item.1)).font(.callout.weight(section==item.0 ? .semibold:.regular))
                                Spacer(minLength:0)
                            }.padding(.horizontal,11).padding(.leading,item.0==7 ? 9:0).padding(.vertical,9)
                                .frame(maxWidth:.infinity,alignment:.leading)
                                .foregroundStyle(section==item.0 ? (toneDraft.isCustom ? toneDraft.accent(toneScheme):Color(nsColor:.controlAccentColor)):Color.primary)
                                .background(section==item.0 ? (toneDraft.isCustom ? toneDraft.accent(toneScheme):Color(nsColor:.controlAccentColor)).opacity(0.13):Color.clear,in:RoundedRectangle(cornerRadius:10))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(Text(LocalizedStringKey(item.1)))
                            .accessibilityAddTraits(section==item.0 ? .isSelected:[])
                    }
                    Spacer(minLength:0)
                }.padding(11)
                }.frame(width:155).frame(maxHeight:.infinity,alignment:.topLeading)
                    .background(toneDraft.isCustom ? toneDraft.surface(toneScheme,.sidebar):Color(nsColor:.windowBackgroundColor).opacity(0.7))
                Divider()
                Form {
                if section == 0 {
                    Section("AI 服务") {
                        TextField("Base URL", text: Binding(get:{base},set:{new in if APIExtras.credentialDestinationChanged(from:base,to:new) { key=""; modelID="" }; base=new}), prompt: Text("https://api.openai.com/v1"))
                        TextField("模型 ID", text: $modelID, prompt: Text("服务商的模型名称"))
                        SecureField("API Key", text: $key, prompt: Text("仅保存在本机"))
                        if !APIExtras.credentialDestinationChanged(from:originalBase,to:base) && KeyStore.canMigrateLegacy(baseURL:originalBase) && key.isEmpty {
                            Button("迁移旧版 API Key…") {migrationConfirm=true}
                                .help("仅主动迁移时才读取一次旧钥匙串；不修改旧凭据")
                        }
                        if !migrationStatus.isEmpty {Text(migrationStatus).font(.caption).foregroundStyle(.secondary)}
                    }
                    Section("连接工具") {
                        APIConnectionPanel(base:$base, modelID:$modelID, key:$key){ids in
                            callCatalog = .init(base:base,models:ids)
                        }
                    }
                    SavedAPIProfilesSettings(store:apiProfiles)
                    Section {
                        Label("API Key 只保存在本机受文件权限保护的目录，不再自动访问钥匙串。同一账号运行的其他程序仍可能读取。切换地址时请确认该地址的密钥。", systemImage: "info.circle")
                            .foregroundStyle(.secondary).font(.callout)
                        Label("发送时，当前人设、会话上下文和已授权的长期记忆交给所选 API。聊天记录保存在本机，语音仅在本机生成。", systemImage: "lock")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                } else if section == 1 {
                    Section("陪聊角色") {
                        Picker("人设", selection: $custom) { Text("默认").tag(false); Text("自定义").tag(true) }.pickerStyle(.segmented)
                        if custom {
                            TextEditor(text: $prompt).font(.body).frame(minHeight: 150)
                                .accessibilityLabel("自定义人设")
                            Button("用默认人设覆盖草稿…") { reset = true }
                        } else {
                            Text(Persona.text).font(.callout).lineSpacing(3).textSelection(.enabled).foregroundStyle(.secondary)

                        }
                    }
                } else if section == 2 {
                    GoogleTTSSettingsView(editor:googleTTS)
                    Section("语音") {
                        HStack(spacing:10) {
                            Label("输出音量",systemImage:outputVolume==0 ? "speaker.slash":"speaker.wave.2")
                            Slider(value:$outputVolume,in:0...1,step:0.01).accessibilityLabel("App 输出音量").help("仅调整本 App 的朗读和试听，不改变系统音量。")
                            Text("\(Int((outputVolume*100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width:42,alignment:.trailing)
                        }
                        HStack(spacing:10) {
                            Label("通话音量",systemImage:callOutputVolume==0 ? "speaker.slash":"speaker.wave.3")
                            Slider(value:$callOutputVolume,in:0...1.8,step:0.01).accessibilityLabel("通话音量").help("仅调整语音通话，超过100%时启用限幅保护，提示音最高100%。")
                            Text("\(Int((callOutputVolume*100).rounded()))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width:48,alignment:.trailing)
                        }
                        Picker("默认声线版本", selection: $version) {
                            Text("第二版 · e4").tag("e4"); Text("新版 · e6").tag("e6"); Text("自定义声库").tag("custom")
                        }
                        Label("声库在设备端推理。未安装时可先使用文字陪聊。离线包约 2.54 GB，建议预留 8 GB 空间。", systemImage: "externaldrive").font(.callout).foregroundStyle(.secondary)
                    }
                    if version == "custom" { CustomVoiceSettings(profile:$voiceProfile);VoiceDiscoverySettingsView(profile:$voiceProfile,connection:voiceSearchConnection) }
                    Section("语音识别"){
                        Picker("识别引擎",selection:$asrEngine){
                            Text("本地轻量模型（推荐）").tag("local")
                            Text("Apple 设备端识别").tag("apple")
                        }
                        if asrEngine != "apple" {
                            Picker("本地识别语言",selection:$asrLanguage){
                                Text("中文（低占用）").tag("zh")
                                Text("中英混合").tag("bilingual").disabled(!LocalASRSession.isBilingualAvailable)
                            }
                            if asrLanguage == "bilingual" && !LocalASRSession.isBilingualAvailable {
                                Label("中英模型未就绪",systemImage:"info.circle").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Picker("Apple 识别 / 回退语言",selection:$appleASRLocale){
                            Text("简体中文").tag("zh-CN")
                            Text("繁體中文").tag("zh-TW")
                            Text("English").tag("en-US")
                            Text("日本語").tag("ja-JP")
                            Text("한국어").tag("ko-KR")
                            Text("Français").tag("fr-FR")
                            Text("Deutsch").tag("de-DE")
                        }
                        if asrEngine != "apple" {
                            let available = LocalASRSession.isAvailable
                            let bilingual = asrLanguage == "bilingual" && LocalASRSession.isBilingualAvailable
                            Label(LocalizedStringKey(available ? (bilingual ? "本地中英流式模型已就绪":"本地中文流式模型已就绪"):"本地模型未就绪，将使用 Apple 设备端识别"),systemImage:available ? "checkmark.circle":"info.circle").font(.caption).foregroundStyle(.secondary)
                        }
                        Text("中文和中英模式支持阿拉伯数字格式化。音频不上传。").font(.caption).foregroundStyle(.secondary)
                        Toggle("语音降噪增强",isOn:$asrEnhancement).toggleStyle(.switch).disabled(asrEngine == "apple")
                            .help("降噪用于语音活动检测，保留原始音频用于识别。")
                        Toggle("疑难句二次复核",isOn:$asrRefinement).toggleStyle(.switch).disabled(asrEngine == "apple" || !ASRRefinementPreference.isAvailable)
                            .help("仅在疑似识别不稳定时按需运行本地复核模型，可能增加此句延迟。")
                        Toggle("低延迟双工打断",isOn:$duplexBarge)
                            .toggleStyle(.switch).disabled(asrEngine == "apple")
                        Text("通话时预热完整识别模型，边听边说；关闭可节省内存。").font(.caption).foregroundStyle(.secondary)
                    }
                    .onChange(of:asrEngine){_,_ in LocalASRPreferenceChange.signal()}
                    .onChange(of:asrLanguage){_,_ in LocalASRPreferenceChange.signal()}
                    .onChange(of:appleASRLocale){_,_ in LocalASRPreferenceChange.signal()}
                    .onChange(of:duplexBarge){_,_ in LocalASRPreferenceChange.signal()}
                    CallRingtoneSettingsView(ringVolume:$ringVolume)
                    CallFloatingBallSettingsView()
                    CallComputerUseSettingsView()
                } else if section == 4 {
                    UserMemorySettings(memory:userMemory,conversations:conversations)
                } else if section == 7 {
                    PersonalProfileSettings(profile:$personalProfile)
                } else if section == 5 {
                    Section("界面语言") {
                        Picker("显示语言",selection:$interfaceLanguage){
                            ForEach(AppLanguage.allCases,id:\.rawValue){language in
                                Text(verbatim:language.displayName).tag(language.rawValue)
                            }
                        }
                        Text("切换语言立即生效，仅改变应用界面，不改动对话或模型输出。").font(.caption).foregroundStyle(.secondary)
                    }
                    DefaultWorkspaceSettingsView(settings:work.defaultWorkspaceSettings,onChange:{work.refreshDefaultWorkspace()})
                        .disabled(work.running)
                    DefaultAgentPermissionSettingsView(model:work)
                    DefaultFileOpenerSettingsView()
                    IdleSleepPreventionSettingsView()
                    ResourceUsageSettingsView()
                    WorkPluginSettingsToggle(store:work.plugins,locked:work.running)
                } else if section == 8 {
                    StudioShortcutSettingsView()
                } else if section == 11 {
                    StudioToneSettingsView(preference:$toneDraft,background:background)
                } else if section == 9 {
                    GitSettingsView().disabled(work.running)
                } else if section == 10 {
                    CodeReviewSettingsView().disabled(work.running)
                } else if section == 6 {
                    StudioNotificationSettings()
                } else {
                    Section("日夜模式") {
                        Picker("外观",selection:$appearance) {
                            Text("跟随系统").tag("system"); Text("白天").tag("light"); Text("黑夜").tag("dark"); Text("定时自动").tag("scheduled")
                        }
                        if appearance == "scheduled" {
                            Picker("时区",selection:$timeZone) {
                                Text("设备当前时区").tag("system")
                                ForEach(TimeZone.knownTimeZoneIdentifiers.sorted(),id:\.self) { id in Text(id).tag(id) }
                            }
                            Label("每天当地时间 07:30 切换白天，18:00 切换黑夜。",systemImage:"clock").font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    MarkSettingsView(selection:$markStyle,customMark:$customMark,base:base,modelID:modelID,apiKey:key)
                    BackgroundSettingsView(background:$background)
                }
                }.formStyle(.grouped).frame(maxWidth:.infinity,maxHeight:.infinity)
            }
            Divider()
            HStack {
                Text(err).font(.caption).foregroundStyle(.red).lineLimit(3)
                Spacer(); Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).help("关闭设置，不保存 · Esc")
                Button("保存") { save() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).buttonBorderShape(.capsule).help("保存设置 · ↩")
            }.padding(18)
        }.background(toneDraft.surface(toneScheme,.settings))
        .environment(\.studioTone,toneDraft).tint(toneDraft.isCustom ? toneDraft.accent(toneScheme):Color(nsColor:.controlAccentColor)).accentColor(toneDraft.isCustom ? toneDraft.accent(toneScheme):nil)
        .onChange(of:key){_,_ in callCatalog=nil}
        .onChange(of:base){_,_ in callCatalog=nil}
        .onChange(of:toneDraft){_,value in onTonePreview(value)}
        .onChange(of:background){old,value in if toneDraft.autoMatch && (old.selection != value.selection || old.customPath != value.customPath){toneDraft.match(value)}}
        .onDisappear{onTonePreview(nil)}
        .buttonBorderShape(.capsule).frame(width: 780, height: 610)
.alert("覆盖自定义草稿？", isPresented: $reset) {
             Button("取消", role: .cancel) {}; Button("覆盖") { prompt = Persona.text }
         } message: { Text("保存设置后生效。") }
        .alert("迁移旧版 API Key？",isPresented:$migrationConfirm) {
            Button("取消",role:.cancel){}
            Button("迁移"){migrateDefaultKey()}
        } message:{Text("仅将旧版默认 Key 绑定到当前原地址（"+originalBase+"）。系统可能弹出一次钥匙串确认；原凭据不会删除，也不会发送网络请求。")}
    }
    private func migrateDefaultKey(){
        do {
            let imported=try KeyStore.migrateLegacy(baseURL:originalBase)
            let local=try KeyStore.load(baseURL:originalBase)
            key=local;originalKey=local
            migrationStatus=imported ? "旧密钥已迁移至本机私有文件。" : "未迁移：没有旧密钥或已经存在本机配置。"
        }catch{migrationStatus="迁移未完成："+error.localizedDescription}
    }
    private func save() {
        if custom && clean(prompt).isEmpty { err = "请输入自定义人设，或选择「默认」。"; return }
        if version == "custom" && (version != originalVersion || voiceProfile != originalVoiceProfile) {
            do { try CustomVoice.validate(voiceProfile) }
            catch { err = error.localizedDescription; section=2; return }
        }
        let b = clean(base)
        do { _ = try ChatAPI.endpoint(b) } catch { err = error.localizedDescription; return }
        do {
            do {try googleTTS.commit()} catch {err=error.localizedDescription;section=2;return}
            let destinationChanged=APIExtras.credentialDestinationChanged(from:originalBase,to:b)
            let changedKey=destinationChanged ? !clean(key).isEmpty : clean(key) != originalKey
            let previousKey=try KeyStore.load(baseURL:b)
            if changedKey {try KeyStore.save(clean(key),baseURL:b)}
            do {try CustomMarkStore.commit(customMark)} catch {
                if changedKey {try? KeyStore.save(previousKey,baseURL:b)}
                err=error.localizedDescription;section=3;return
            }
            if changedKey {
                DefaultModelEfforts.rotateCredentialScope(baseURL:b)
                onDefaultCredentialChanged()
            }
            if let callCatalog,callCatalog.scope==CallModelPolicy.scope(b,account:"default"),
               let encoded=try? JSONEncoder().encode(callCatalog){
                UserDefaults.standard.set(encoded,forKey:CallModelPolicy.catalogKey)
            }else if changedKey || destinationChanged {
                UserDefaults.standard.removeObject(forKey:CallModelPolicy.catalogKey)
            }
            if changedKey || destinationChanged {
                // A replaced default credential must not invalidate named-account choices.
                let defaults=UserDefaults.standard
                var pins=defaults.data(forKey:CallModelPolicy.pinKey) ?? Data()
                let scopes=Set([originalBase,b].map{CallModelPolicy.scope($0,account:"default")})
                for scope in scopes {
                    if let updated=CallModelPolicy.Pin.updated(pins,scope:scope,model:nil){pins=updated}
                }
                defaults.set(pins,forKey:CallModelPolicy.pinKey)
            }
            UserDefaults.standard.set(ringVolume,forKey:RingVolume.key)
            MarkPreference.save(markStyle)
            if let data=try? JSONEncoder().encode(personalProfile.normalized){personalProfileData=data}
            onToneSave(toneDraft);onSave(b,clean(modelID),custom,prompt,version,voiceProfile,background,appearance,timeZone,outputVolume,callOutputVolume); dismiss()
        } catch { err = "保存密钥失败：" + error.localizedDescription }
    }
}
