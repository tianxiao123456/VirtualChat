import SwiftUI
import Combine

extension UsageFeature {
    var title: String {
        switch self {
        case .chat: return "陪聊"
        case .regenerate: return "重新生成"
        case .work: return "工作区"
        case .call: return "语音通话"
        case .chatVoice: return "朗读回复"
        case .speech: return "文字转语音"
        case .callVoice: return "通话语音合成"
        case .voiceSearch: return "声库搜索"
        case .mark: return "API 辅助去背…"
        case .diagnostic: return "发送测试请求"
        }
    }
}

struct UsageKey: Hashable, Codable {
    let feature: UsageFeature
    let provider: String
    let model: String

    var service: String {
        if provider == "api.anthropic.com" { return "Anthropic · " + provider }
        if provider == "api.x.ai" { return "xAI · " + provider }
        if provider == "texttospeech.googleapis.com" { return "Google Cloud TTS" }
        let preset = APIProviderPreset.choices.first { URL(string: $0.baseURL)?.host == provider }
        return preset.map { $0.name + " · " + provider } ?? provider
    }
}

struct UsageCount: Codable, Equatable {
    var tokens = 0
    var missing = 0
    var requests = 0

    mutating func add(_ total: Int?) {
        requests += 1
        if let total { tokens += total } else { missing += 1 }
    }

    static func + (a: Self, b: Self) -> Self {
        .init(tokens: a.tokens + b.tokens, missing: a.missing + b.missing, requests: a.requests + b.requests)
    }
}

struct UsageHistory: Codable {
    typealias Breakdown = [UsageKey: UsageCount]
    private(set) var cumulative: Breakdown = [:]
    private(set) var today: Breakdown = [:]
    private var day: Date?

    mutating func refresh(at date: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: date)
        if day != start {
            today.removeAll()
            day = start
        }
    }

    mutating func record(_ report: UsageReport, now: Date = .now, calendar: Calendar = .current) {
        refresh(at: now, calendar: calendar)
        let key = UsageKey(feature: report.feature, provider: report.provider, model: report.model)
        cumulative[key, default: .init()].add(report.total)
        if calendar.isDate(report.date, inSameDayAs: now) {
            today[key, default: .init()].add(report.total)
        }
    }
}

// Keep only two aggregates. Publisher delivery on the main queue serializes simultaneous API calls.
@MainActor final class TokenLedger: ObservableObject {
    static let shared = TokenLedger()
    private let defaults: UserDefaults
    private static let key = "studio.tokenUsage.v1"
    @Published private(set) var history: UsageHistory
    private var subscriptions = Set<AnyCancellable>()

    init(defaults: UserDefaults = .standard, center: NotificationCenter = .default) {
        self.defaults = defaults
        var loaded = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(UsageHistory.self, from: $0) } ?? .init()
        loaded.refresh(at: .now)
        history = loaded
        center.publisher(for: UsageReport.notification)
            .compactMap { $0.object as? UsageReport }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.record($0) }.store(in: &subscriptions)
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemTimeZoneDidChange, NSApplication.didBecomeActiveNotification] {
            center.publisher(for: name).receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.history.refresh(at: .now) }.store(in: &subscriptions)
        }
    }

    func record(_ report: UsageReport) {
        history.record(report)
        if let data = try? JSONEncoder().encode(history) { defaults.set(data, forKey: Self.key) }
    }

    var today: UsageCount { history.today.values.reduce(.init(), +) }
    var cumulative: UsageCount { history.cumulative.values.reduce(.init(), +) }
}

private struct UsageMetric: View {
    let title: LocalizedStringKey
    let count: UsageCount
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(count.tokens, format: .number).font(.title2.weight(.semibold)).monospacedDigit()
                Text(verbatim: "Tokens").font(.caption).foregroundStyle(.secondary)
            }
            if count.missing > 0 {
                Text("未提供用量：\(count.missing) 次").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SidebarUsageButton: View {
    @ObservedObject var ledger: TokenLedger
    let canOpenSettings: Bool
    let openDetails: () -> Void
    @State private var open = false
    @State private var hovered = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chart.bar.fill").font(.system(size: 12))
                Text(ledger.today.tokens, format: .number.notation(.compactName))
                    .font(.callout.weight(.medium)).monospacedDigit().lineLimit(1)
                if ledger.today.missing > 0 { Image(systemName: "info.circle").font(.caption) }
            }
            .padding(.horizontal, 8).frame(height: 26)
            .background(.primary.opacity(hovered || open ? 0.10 : 0.045), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }
        .help("今日总用量").accessibilityLabel("今日总用量")
        .accessibilityValue(Text(verbatim: "\(ledger.today.tokens.formatted()) Tokens"))
        .popover(isPresented: $open, arrowEdge: .trailing) {
            VStack(alignment: .leading, spacing: 14) {
                Label("用量统计", systemImage: "chart.bar.fill").font(.headline)
                UsageMetric(title: "今日总用量", count: ledger.today)
                Divider()
                UsageMetric(title: "累积总用量", count: ledger.cumulative)
                Divider()
                Button {
                    open = false
                    DispatchQueue.main.async { openDetails() }
                } label: {
                    HStack { Text("查看用量明细"); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).foregroundStyle(.tint).disabled(!canOpenSettings)
            }.padding(18).frame(width: 260)
        }
    }
}

struct TokenUsageSettings: View {
    @ObservedObject var ledger: TokenLedger
    @State private var todayOnly = true
    private var values: UsageHistory.Breakdown { todayOnly ? ledger.history.today : ledger.history.cumulative }

    var body: some View {
        Section {
            HStack(alignment: .top, spacing: 18) {
                UsageMetric(title: "今日总用量", count: ledger.today)
                Divider()
                UsageMetric(title: "累积总用量", count: ledger.cumulative)
            }.padding(.vertical, 5)
            Text("按本机日期统计，仅累计 API 返回的 Token。未提供用量的请求单独标记。")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section {
            Picker("统计范围", selection: $todayOnly) {
                Text("今日").tag(true)
                Text("累积").tag(false)
            }.pickerStyle(.segmented).labelsHidden()
            if values.isEmpty {
                ContentUnavailableView("暂无用量记录", systemImage: "chart.bar")
            }
        }
        ForEach(UsageFeature.allCases, id: \.self) { feature in
            let rows = values.keys.filter { $0.feature == feature }.sorted {
                ($0.provider, $0.model) < ($1.provider, $1.model)
            }
            if !rows.isEmpty {
                Section {
                    ForEach(rows, id: \.self) { key in
                        if let count = values[key] {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(verbatim: key.service).font(.body.weight(.medium)).textSelection(.enabled)
                                    Text(verbatim: key.model).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 3) {
                                    Text(verbatim: "\(count.tokens.formatted()) Tokens").monospacedDigit()
                                    if count.missing > 0 {
                                        Text("未提供用量：\(count.missing) 次").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.fixedSize()
                            }.padding(.vertical, 2)
                        }
                    }
                } header: {
                    HStack {
                        Text(LocalizedStringKey(feature.title))
                        Spacer()
                        Text(verbatim: "\(rows.compactMap { values[$0]?.tokens }.reduce(0, +).formatted()) Tokens").monospacedDigit()
                    }
                }
            }
        }
    }
}
