import SwiftUI

enum SettingsGroup: String, CaseIterable {
    case app = "应用设置", chat = "陪聊", audio = "声音", work = "工作"
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "通用", connection = "连接", usage = "用量统计", appearance = "外观", tone = "界面色调", shortcuts = "快捷键", notifications = "通知"
    case persona = "人设", profile = "个人资料", memory = "长期记忆"
    case voice = "声音与声库", synthesis = "语音合成服务", recognition = "语音识别", call = "语音通话"
    case workspace = "工作区", git = "Git", review = "代码审查"

    var id: Self { self }
    var group: SettingsGroup {
        switch self {
        case .general, .appearance, .tone, .shortcuts, .notifications, .connection, .usage: return .app
        case .persona, .profile, .memory: return .chat
        case .voice, .synthesis, .recognition, .call: return .audio
        case .workspace, .git, .review: return .work
        }
    }

    var icon: String {
        switch self {
        case .usage: return "chart.bar.fill"
        case .general: return "gearshape"
        case .connection: return "link"
        case .appearance: return "paintbrush"
        case .tone: return "paintpalette"
        case .shortcuts: return "keyboard"
        case .notifications: return "bell"
        case .persona: return "person.crop.circle"
        case .profile: return "person.text.rectangle"
        case .memory: return "brain.head.profile"
        case .voice: return "waveform"
        case .synthesis: return "speaker.wave.2"
        case .recognition: return "mic"
        case .call: return "phone"
        case .workspace: return "folder"
        case .git: return "arrow.triangle.branch"
        case .review: return "checkmark.shield"
        }
    }

    // Index labels and aliases only. Never search account values, drafts or memory contents.
    private var keywords: [String] {
        switch self {
        case .usage: return ["今日总用量","累积总用量","Token 消耗 服务商 API 使用量 统计 明细 usage tokens"]
        case .general: return ["显示语言","界面语言","电源","阻止自动休眠","资源占用","CPU RSS 内存 性能 language sleep"]
        case .connection: return ["AI 服务","Base URL","模型 ID","API Key","连接工具","服务商 密钥 地址 测试 获取模型 迁移 推理强度 账号 model endpoint"]
        case .appearance: return ["日夜模式","跟随系统","定时自动","时区","界面图标","背景","壁纸 深色 浅色 白天 黑夜 自定义 logo wallpaper dark"]
        case .tone: return ["打开色盘","颜色 配色 自动匹配背景 HEX color accent"]
        case .shortcuts: return ["组合键","按键","keyboard"] + StudioShortcutAction.allCases.map(\.title)
        case .notifications: return ["系统权限","工作完成","工作阶段回复","提醒 系统通知 消息 任务"]
        case .persona: return ["陪聊角色","自定义人设","提示词 prompt"]
        case .profile: return ["昵称","希望如何称呼你","个人简介","兴趣与偏好","陪聊个性化"]
        case .memory: return ["启用跨陪聊会话记忆","导入与导出","管理记忆","压缩 清空 删除 备份 memory"]
        case .voice: return ["输出音量","默认声线版本","自定义声库","参考音频 模型 搜索 声音发现 本地 GPT-SoVITS RVC volume"]
        case .synthesis: return ["语音模型 ID","朗读风格（可选）","声线名称或 ID","Google Cloud Gemini TTS API Key 文字转语音 授权 朗读"]
        case .recognition: return ["识别引擎","本地识别语言","语音输入","语音降噪增强","疑难句二次复核","低延迟双工打断","中英混合 Apple 麦克风 听写 ASR microphone"]
        case .call: return ["通话音量","语音通话铃声","拨打等待铃声","通话悬浮球","允许语音通话请求电脑操作","Computer Use ringtone"]
        case .workspace: return ["默认工作区","默认智能体权限","默认文件打开应用","启用 MCP 插件","项目 文件夹 目录 自动 只读 逐次确认 权限 permission plugin"]
        case .git: return ["分支前缀","提交和 Pull Request","PR 说明","PR 审查后续说明","commit branch"]
        case .review: return ["默认审查范围","当前工作区","暂存区","对比目标分支","自定义审查规则","diff review"]
        }
    }

    static func results(for query: String, locale: Locale) -> [Self] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return allCases }
        return allCases.filter { page in
            let labels = [page.rawValue, page.group.rawValue] + page.keywords
            let index = labels.flatMap { [$0, AppLanguage.localized($0, locale: locale)] }.joined(separator: " ")
            return words.allSatisfy { index.range(of: String($0), options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: locale) != nil }
        }
    }
}

struct SettingsSidebar: View {
    @Binding var selection: SettingsPage
    @Binding var query: String
    let results: [SettingsPage]
    @FocusState.Binding var searching: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                Button { searching = true } label: { Image(systemName: "magnifyingglass") }
                    .keyboardShortcut("f", modifiers: .command).accessibilityLabel("搜索设置")
                TextField("搜索设置", text: $query)
                    .textFieldStyle(.plain).focused($searching)
                    .onSubmit { searching = false }
                if !query.isEmpty {
                    Button { query = ""; searching = true } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel("清除搜索")
                }
            }
            .buttonStyle(.plain).padding(8)
            .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 9))
            .padding(12)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(SettingsGroup.allCases, id: \.self) { group in
                            let pages = results.filter { $0.group == group }
                            if !pages.isEmpty {
                                Text(LocalizedStringKey(group.rawValue))
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                    .padding(.leading, 10).padding(.top, 8).padding(.bottom, 2)
                                ForEach(pages) { page in
                                    Button { selection = page; searching = false } label: {
                                        HStack(spacing: 8) {
                                            Image(systemName: page.icon).frame(width: 20)
                                            Text(LocalizedStringKey(page.rawValue)).lineLimit(2)
                                            Spacer(minLength: 0)
                                        }
                                        .padding(.horizontal, 9).frame(minHeight: 30)
                                        .foregroundStyle(selection == page ? Color.accentColor : Color.primary)
                                        .background(selection == page ? Color.accentColor.opacity(0.13) : .clear,
                                                    in: RoundedRectangle(cornerRadius: 8))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).accessibilityAddTraits(selection == page ? .isSelected : [])
                                }
                            }
                        }
                    }.padding(.horizontal, 10).padding(.bottom, 12)
                }
                .onAppear { proxy.scrollTo(selection) }
                .onChange(of: results) { _, _ in proxy.scrollTo(selection) }
                .onChange(of: selection) { _, page in proxy.scrollTo(page) }
            }
        }.frame(width: 192)
    }
}
