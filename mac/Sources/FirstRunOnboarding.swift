import AppKit
import SwiftUI

/// First run presents a separate, window-filling surface. Parent controls the
/// permanent completion marker and the actual install/permission/config actions.
struct FirstRunOnboarding: View {
    let base: String
    let model: String
    let supportsVoice: Bool
    let voiceInstalled: Bool
    let voiceInstalling: Bool
    let voiceError: String
    let workspaceName: String?
    var workspaceIssue: String = ""
    let accessibilityTrusted: Bool
    let onSaveAPI: (String, String, String) throws -> Void
    let onInstallVoice: () -> Void
    let onChooseWorkspace: () -> Void
    let onRequestAccessibility: () -> Void
    let onRefreshAccessibility: () -> Void
    let onStartExit: () -> Void
    let onFinish: () -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.locale) private var locale
    @AppStorage(AppLanguage.preferenceKey) private var interfaceLanguage = AppLanguage.simplifiedChinese.rawValue
    private func tr(_ key: String) -> String { AppLanguage.localized(key, locale: locale) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var step = FirstRunStep.welcome
    @State private var draftBase = ""
    @State private var draftModel = ""
    @State private var draftKey = ""
    @State private var apiError = ""
    @State private var cursor = CGPoint(x: -200, y: -200)
    @State private var mouseActive = false
    @State private var leaving = false
    @State private var finished = false
    @State private var exitTask: Task<Void, Never>?
    
    // Separate curve/length for each layer gives a controlled parallax motion.
    private var ease: Animation { .timingCurve(0.23, 1, 0.32, 1, duration: 0.65) }
    private var foregroundEase: Animation { .timingCurve(0.19, 1, 0.22, 1, duration: 0.78) }
    private var pointerEase: Animation { .timingCurve(0.22, 0.65, 0.32, 1, duration: 0.18) }
    private var accent: Color { scheme == .dark ? Color(red: 0.70, green: 0.86, blue: 0.67) : Color(red: 0.19, green: 0.40, blue: 0.27) }
    private var pageColor: Color { scheme == .dark ? Color(red: 0.07, green: 0.08, blue: 0.07) : Color(red: 0.985, green: 0.988, blue: 0.979) }

    var body: some View {
        GeometryReader { proxy in
            let h = proxy.size.height
            ZStack {
                pageColor
                OnboardingDotField(pointer: CGPoint(x:cursor.x,y:cursor.y+(reduceMotion ? 0 : CGFloat(step.rawValue)*13)), influence: mouseActive && !reduceMotion ? 1 : 0, isDark: scheme == .dark)
                    .animation(reduceMotion ? nil : pointerEase, value: cursor)
                    .animation(reduceMotion ? nil : pointerEase, value: mouseActive)
                    .offset(y: reduceMotion ? 0 : (leaving ? -h * 1.04 : -CGFloat(step.rawValue) * 13))
                    .opacity(leaving ? 0 : (step == .ready ? 1 : 0.52))
                    .animation(reduceMotion ? nil : .timingCurve(0.31, 0.82, 0.28, 1, duration: 0.85), value: step)
                    .animation(reduceMotion ? nil : .timingCurve(0.31, 0.82, 0.28, 1, duration: 0.85), value: leaving)
                    .accessibilityHidden(true)
                card
                    .offset(y: reduceMotion ? 0 : (leaving ? -h * 1.45 : 0))
                    .opacity(leaving ? 0 : 1)
                    .animation(reduceMotion ? nil : foregroundEase, value: leaving)
                chrome
                    .offset(y: reduceMotion ? 0 : (leaving ? -h * 0.83 : 0))
                    .opacity(leaving ? 0 : 1)
                    .animation(reduceMotion ? nil : ease, value: leaving)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .clipped()
            .onContinuousHover { phase in
                switch phase {
                case .active(let p):
                    cursor = p; mouseActive = true
                case .ended: mouseActive = false
                }
            }
            .onTapGesture { if step == .ready { finish() } }
        }
        .background(pageColor)
        .ignoresSafeArea()
        .onAppear { draftBase = base; draftModel = model; draftKey = "" }
        .onDisappear { exitTask?.cancel(); draftKey = "" }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if step == .permissions { onRefreshAccessibility() }
        }
        .disabled(leaving)
    }

    private var chrome: some View {
        VStack {
            HStack(alignment: .top) {
                // Native names make language selection usable before setup.
                Menu {
                    ForEach(AppLanguage.allCases) { language in
                        Button { interfaceLanguage = language.rawValue } label: {
                            HStack {
                                Text(verbatim: language.displayName)
                                if interfaceLanguage == language.rawValue { Image(systemName: "checkmark") }
                            }
                        }
                    }
                } label: {
                    Label { Text(verbatim: AppLanguage.resolve(interfaceLanguage).displayName) } icon: { Image(systemName: "globe") }
                        .font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("界面语言")
                Spacer()
                Button("暂不设置") { finish() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(12)
                    .contentShape(Rectangle())
                    .help("直接进入应用，之后不会再次弹出首次引导")
            }
            Spacer()
            if step != .ready {
                HStack(spacing: 7) {
                    ForEach(FirstRunStep.allCases, id: \.rawValue) { item in
                        Capsule().fill(item == step ? accent : .secondary.opacity(0.25))
                            .frame(width: item == step ? 25 : 6, height: 6)
                    }
                    Spacer()
                    if step != .welcome {
                        Button { previous() } label: { Label("返回", systemImage: "chevron.left").font(.system(size: 12, weight: .medium)) }
                            .buttonStyle(.plain).foregroundStyle(.secondary).padding(6)
                    }
                    Text("\(step.rawValue + 1) / \(FirstRunStep.allCases.count)").font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("第 \(step.rawValue + 1) 步，共 \(FirstRunStep.allCases.count) 步")
            }
        }
        .padding(.horizontal, 30)
        .padding(.top, 31)
        .padding(.bottom, 24)
    }

    private var card: some View {
        VStack(alignment: .center, spacing: 17) {
            Text(verbatim: tr(step.title))
                .font(.system(size: step == .welcome || step == .ready ? 61 : 49, weight: .black, design: .default))
                .tracking(-1.5)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.62)
                .id("title-\(step.rawValue)")
                .transition(layerTransition(72))
                .animation(reduceMotion ? nil : foregroundEase, value: step)
                .accessibilityAddTraits(.isHeader)
            if step != .ready {
                Text(verbatim: tr(step.subtitle))
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .id("subtitle-\(step.rawValue)")
                    .transition(layerTransition(45))
                    .animation(reduceMotion ? nil : ease, value: step)
            }
            Group {
                switch step {
                case .welcome: welcomePage
                case .voice: voicePage
                case .api: apiPage
                case .permissions: permissionsPage
                case .ready: readyPage
                }
            }
            .id("body-\(step.rawValue)")
            .transition(layerTransition(110))
            .animation(reduceMotion ? nil : .timingCurve(0.28, 0.89, 0.2, 1, duration: 0.76), value: step)
        }
        .frame(maxWidth: 510)
        .padding(.horizontal, 26)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var welcomePage: some View {
        VStack(spacing: 16) {
            HStack(spacing: 7) {
                Image(systemName: "leaf")
                Text("你的本机 AI 伙伴")
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(accent)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(accent.opacity(0.09), in: Capsule())
            action("开始设置", icon: "arrow.right") { advance() }
        }
        .padding(.top, 13)
    }
    private var voicePage: some View {
        VStack(spacing: 14) {
            panel {
                HStack(spacing: 13) {
                    Image(systemName: voiceInstalled ? "checkmark.circle.fill" : "waveform.circle")
                        .font(.system(size: 34, weight: .regular)).foregroundStyle(accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: tr(voiceInstalled ? "本地声库已就绪" : "GPT-SoVITS 本地声库")).font(.system(size: 15, weight: .semibold))
                        Text(verbatim: tr(voiceInstalled ? "可直接用于朗读及语音通话。" : (supportsVoice ? "将模型安装到 Mac，仅在本机生成语音。" : "本设备暂不支持内置声库，可先使用文字功能。")))
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if voiceInstalling { ProgressView().controlSize(.small) }
                    else if supportsVoice && !voiceInstalled {
                        Button("安装") { onInstallVoice() }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                    }
                }
                if !voiceError.isEmpty { Text(voiceError).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
            }
            action(voiceInstalled ? "继续" : "下一步", icon: "arrow.right") { advance() }
        }.padding(.top, 10)
    }

    private var apiPage: some View {
        VStack(spacing: 12) {
            panel {
                Menu {
                    ForEach(APIProviderPreset.choices) { provider in
                        Button(tr(provider.name)) { draftBase = provider.baseURL; draftKey = ""; apiError = "" }
                    }
                } label: {
                    HStack {
                        Text(verbatim: tr(APIProviderPreset.choices.first(where: { $0.baseURL == draftBase })?.name ?? "自定义服务商"))
                        Spacer()
                    }
                }
                .accessibilityLabel("选择 API 服务商")
                labeledField("Base URL") {
                    TextField("https://api.example.com/v1", text: $draftBase)
                        .onChange(of: draftBase) { _, _ in draftKey = ""; apiError = "" }
                }
                labeledField("模型 ID") { TextField("例如 provider-model", text: $draftModel) }
                labeledField("API Key") { SecureField("输入服务商提供的密钥", text: $draftKey) }
                Text("密钥仅保存于本机。配置时不会发送网络请求；本地无鉴权服务可不填密钥。")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !apiError.isEmpty { Text(verbatim: apiError).font(.caption).foregroundStyle(.red).accessibilityLabel("配置错误：\(apiError)") }
            }
            action("保存并继续", icon: "arrow.right") { saveAPI() }
        }.padding(.top, 3)
    }
    private var permissionsPage: some View {
        VStack(spacing: 12) {
            panel {
                permissionRow(icon: "folder", title: "文件阅读权限", summary: workspaceName.map { tr("已选择：") + $0 } ?? "仅选择一个工作目录，不需要全磁盘访问。", granted: workspaceName != nil, button: "选择目录", onAction: onChooseWorkspace)
                if !workspaceIssue.isEmpty {Text(workspaceIssue).font(.caption).foregroundStyle(.secondary).lineLimit(2)}
                Divider()
                permissionRow(icon: "accessibility", title: "无障碍权限", summary: accessibilityTrusted ? "已允许操作指定应用。" : "按需开启，通过系统设置确认授权。", granted: accessibilityTrusted, button: "前往授权", onAction: onRequestAccessibility)
                HStack {
                    Spacer()
                    Button("重新检查权限", action: onRefreshAccessibility)
                        .buttonStyle(.plain).font(.system(size: 12, weight: .medium)).foregroundStyle(accent)
                }
            }
            action("继续", icon: "arrow.right") { advance() }
        }.padding(.top, 5)
    }
    private var readyPage: some View {
        Button { finish() } label: {
            HStack(spacing: 8) {
                Text("点击任意位置开始使用")
                Image(systemName: "arrow.up.right")
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel("开始使用 VirtualChat")
        .padding(.top, 7)
    }

    private func action(_ title: String, icon: String, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Text(verbatim: tr(title)).font(.system(size: 15, weight: .semibold))
                Image(systemName: icon).font(.system(size: 12, weight: .semibold))
            }
            .padding(.horizontal, 24).padding(.vertical, 12)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(scheme == .dark ? Color.black : Color.white)
        .background(scheme == .dark ? Color.white : Color.black, in: Capsule())
        .keyboardShortcut(.defaultAction)
    }
    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13, content: content)
            .padding(19)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(pageColor.opacity(0.96), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.primary.opacity(0.10)))
    }
    private func labeledField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: tr(label)).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content().textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel(tr(label))
        }
    }
    private func permissionRow(icon: String, title: String, summary: String, granted: Bool, button: String, onAction: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : icon)
                .font(.system(size: 24, weight: .medium)).foregroundStyle(accent).frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: tr(title)).font(.system(size: 14, weight: .semibold))
                Text(verbatim: tr(summary)).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            Button(tr(button), action: onAction).buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
    }

    private func layerTransition(_ distance: CGFloat) -> AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(insertion: .offset(y: distance).combined(with: .opacity),
                           removal: .offset(y: -distance).combined(with: .opacity))
    }
    private func advance() {
        guard !leaving, let next = FirstRunStep(rawValue: step.rawValue + 1) else { return }
        if reduceMotion { step = next }
        else { withAnimation(ease) { step = next } }
        if next == .permissions { onRefreshAccessibility() }
    }
    private func previous() {
        guard !leaving, let prior = FirstRunStep(rawValue: step.rawValue - 1) else { return }
        if reduceMotion { step = prior }
        else { withAnimation(ease) { step = prior } }
    }
    private func saveAPI() {
        guard !leaving else { return }
        do {
            let cleanBase = draftBase.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanModel = draftModel.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
            _ = try ChatAPI.endpoint(cleanBase)
            guard ModelSelection.validModel(cleanModel) else { apiError = tr("请填写有效的模型 ID。"); return }
            try onSaveAPI(cleanBase, cleanModel, cleanKey)
            draftKey = ""; apiError = ""
            advance()
        } catch {
            apiError = error.localizedDescription
        }
    }
    private func finish() {
        guard !leaving, !finished else { return }
        draftKey = ""; leaving = true
        onStartExit()
        if reduceMotion { finished = true; onFinish(); return }
        exitTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            guard !finished else { return }
            finished = true; onFinish()
        }
    }
}

/// Keeping the animation state separate from SwiftUI's Canvas makes pointer
/// tracking smooth under rapid hover updates rather than snapping every dot.
private struct OnboardingDotField: View, Animatable {
    var pointer: CGPoint
    var influence: Double
    var isDark: Bool
    var animatableData: AnimatablePair<AnimatablePair<Double, Double>, Double> {
        get { .init(.init(pointer.x, pointer.y), influence) }
        set {
            pointer = CGPoint(x: newValue.first.first, y: newValue.first.second)
            influence = newValue.second
        }
    }
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 21
            let radius: CGFloat = 175
            // Render a spare row at each edge to support parallax movement.
            let columns = Int(ceil(size.width / spacing)) + 2
            let rows = Int(ceil(size.height / spacing)) + 8
            let ink = isDark ? Color.white : Color.black
            for row in 0..<rows {
                let y = CGFloat(row) * spacing - spacing * 3
                for col in 0..<columns {
                    let x = CGFloat(col) * spacing - spacing
                    let dx = pointer.x - x, dy = pointer.y - y
                    let d = sqrt(dx*dx + dy*dy)
                    let t = max(0, min(1, 1 - d / radius))
                    // Cubic Bézier with endpoints 0/1 and horizontal tangents.
                    let eased = t*t*(3-2*t)*CGFloat(max(0,min(1,influence)))
                    let r = 1.2 + 3.4 * eased
                    let dot = CGRect(x: x-r, y: y-r, width: r*2, height: r*2)
                    context.fill(Path(ellipseIn: dot), with: .color(ink.opacity(0.13 + 0.25 * eased)))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

enum FirstRunStep: Int, CaseIterable {
    case welcome, voice, api, permissions, ready
    var title: String {
        switch self {
        case .welcome: return "欢迎初次使用"
        case .voice: return "让文字有声音"
        case .api: return "连接你的模型"
        case .permissions: return "赋予工作能力"
        case .ready: return "欢迎使用"
        }
    }
    var subtitle: String {
        switch self {
        case .welcome: return "几步简单的设置，即可进入 VirtualChat。"
        case .voice: return "安装声库，打开朗读和语音通话的能力。"
        case .api: return "填写服务商信息，在这里完成 API 配置。"
        case .permissions: return "由你选择要开放的能力，授权始终可以撤回。"
        case .ready: return ""
        }
    }
}
