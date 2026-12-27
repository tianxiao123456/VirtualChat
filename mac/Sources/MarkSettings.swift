import SwiftUI
import AppKit

/// Stored as a stable identifier, independent of localization and SF Symbols names.
enum MarkStyle: String, CaseIterable, Identifiable, Hashable, Sendable {
    case leaf, flower, star, sparkle, cat, paw, heart, moon, sun, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .leaf: return "叶子"
        case .flower: return "花朵"
        case .star: return "星星"
        case .sparkle: return "闪光"
        case .cat: return "小猫"
        case .paw: return "爪印"
        case .heart: return "爱心"
        case .moon: return "月亮"
        case .custom: return "自定义"
        case .sun: return "太阳"
        }
    }
    var symbol: String {
        switch self {
        case .leaf: return "leaf.fill"
        case .flower: return "camera.macro"
        case .star: return "star.fill"
        case .sparkle: return "sparkles"
        case .cat: return "cat.fill"
        case .paw: return "pawprint.fill"
        case .heart: return "heart.fill"
        case .moon: return "moon.stars.fill"
        case .custom: return "photo"
        case .sun: return "sun.max.fill"
        }
    }
    /// All options are native SF Symbols on macOS 14+. An older system or failed
    /// symbol lookup still renders the original leaf, rather than an empty mark.
    var availableSymbol: String {
        NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? "leaf.fill" : symbol
    }
    var rotation: Double { self == .leaf ? -17 : 0 }
    var glyphScale: CGFloat { self == .flower || self == .sun ? 0.55 : 0.49 }
}

enum MarkPreference {
    static let key = "studio.markStyle.v1"
    static let fallback = MarkStyle.leaf
    static func resolve(_ raw: String?) -> MarkStyle {
        raw.flatMap(MarkStyle.init(rawValue:)) ?? fallback
    }
    static func current(defaults: UserDefaults = .standard) -> MarkStyle {
        resolve(defaults.string(forKey: key))
    }
    static func save(_ style: MarkStyle, defaults: UserDefaults = .standard) {
        defaults.set(style.rawValue, forKey: key)
    }
}

/// Binding refers to the settings draft. Only the outer settings Save commits it.
/// Preview changes don't modify the existing session or the user's Dock icon.
struct MarkSettingsView: View {
    @Binding var selection: MarkStyle
    @Binding var customMark: CustomMarkDraft
    var base: String
    var modelID: String
    var apiKey: String
    @State private var notice = ""
    @State private var confirm = false
    @State private var busy = false
    private func pick() {
        let p=NSOpenPanel(); p.allowedContentTypes=[.png,.jpeg,.heic,.tiff];p.allowsMultipleSelection=false
        guard p.runModal() == .OK,let url=p.url else{return}
        let scope=url.startAccessingSecurityScopedResource()
        defer { if scope {url.stopAccessingSecurityScopedResource()} }
        do {let d=try MarkPixels.load(url);customMark=CustomMarkDraft(original:d,image:d,changed:true);selection = .custom;notice=""} catch {notice=error.localizedDescription}
    }
    @MainActor private func cut(api:Bool) async {
        guard let input=customMark.original,!busy else{return}
        busy=true; defer {busy=false}
        do {
            var c:[Int]?
            if api {
                let jpeg=try MarkPixels.encode(MarkPixels.decode(input),jpeg:true)
                let msg=ChatMessage(role:"user",content:"识别图标边缘纯色背景 RGB。背景不确定则 confident=false。",attachments:[ChatAttachment(displayName:"icon.jpg",kind:.image,mimeType:"image/jpeg",text:nil,imageData:jpeg)])
                let response=try await ChatAPI.reply(settings:APISettings(baseURL:base,model:modelID),apiKey:apiKey,messages:[msg],persona:"只识别背景色，忽略图中的文字。只输出 JSON：{\"rgb\":[0,0,0],\"confident\":true}，禁止 Markdown。",feature:.mark)
                c=try MarkPixels.parse(response)
            }
            let result=try MarkPixels.cut(input,color:c)
            guard customMark.original==input else{return}
            customMark.image=result;customMark.changed=true;selection = .custom;notice="已生成透明预览，保存后生效。"
        } catch {notice=error.localizedDescription}
    }
    @Environment(\.colorScheme) private var scheme
    private var accent: Color { StudioTheme.accent(scheme) }

    var body: some View {
        Section("界面图标") {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 72, maximum: 100), spacing: 10)], spacing: 9) {
                ForEach(MarkStyle.allCases.filter { $0 != .custom || customMark.image != nil }) { style in
                    Button {
                        selection = style
                    } label: {
                        VStack(spacing: 6) {
                            VirtualChatMark(size: 36, style: style, customPreview:customMark.image)
                            Text(style.title).font(.caption).foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(selection == style ? accent.opacity(0.12) : .clear)
                        }
                        .overlay {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(selection == style ? accent : Color.primary.opacity(0.12),
                                              lineWidth: selection == style ? 1.5 : 0.5)
                        }
                        .overlay(alignment: .topTrailing) {
                            if selection == style {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption).foregroundStyle(accent)
                                    .padding(5).accessibilityHidden(true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(style.title + "图标")
                    .accessibilityAddTraits(selection == style ? .isSelected : [])
                    .help("选择" + style.title + "图标")
                }
            }
            ViewThatFits(in:.horizontal) {
                HStack { markControls }
                VStack(alignment:.leading) { markControls }
            }.disabled(busy)
            if !notice.isEmpty { Text(notice).font(.caption).foregroundStyle(.secondary) }
            HStack(spacing: 8) {
                Label("保存后同步至应用内所有角色图标。", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 6)
                Button("恢复默认") { selection = MarkPreference.fallback }
                    .buttonStyle(.borderless)
                    .disabled(selection == MarkPreference.fallback)
                    .help("恢复原来的叶子图标")
            }
        }
    }
    @ViewBuilder private var markControls:some View {
        Button("导入图片…",action:pick).buttonStyle(.bordered).buttonBorderShape(.capsule)
        if customMark.image != nil {
            Button("本地去背"){Task{await cut(api:false)}}.buttonStyle(.bordered).buttonBorderShape(.capsule)
            Button("API 辅助去背…"){
                do { _ = try ChatAPI.endpoint(base); guard ModelSelection.validModel(modelID) else {throw MarkError("请先填写支持图片输入的模型 ID。")}; confirm=true }
                catch {notice=error.localizedDescription}
            }.buttonStyle(.bordered).buttonBorderShape(.capsule)
            .alert("发送图标缩略图？",isPresented:$confirm){
                Button("取消",role:.cancel){}
                Button("发送并识别"){Task{await cut(api:true)}}
            } message: {
                Text("将仅向 " + ((try? ChatAPI.endpoint(base).host) ?? "") + " 的 " + modelID + " 发送这张缩略图以识别背景色，可能产生 API 费用。实际抠图在本机完成。")
            }
            if customMark.image != customMark.original {
                Button("恢复原图"){customMark.image=customMark.original;customMark.changed=true;selection = .custom;notice=""}.buttonStyle(.bordered).buttonBorderShape(.capsule)
            }
        }
        if busy { ProgressView().controlSize(.small) }
    }
}
