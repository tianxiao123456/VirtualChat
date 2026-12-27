import SwiftUI
import AppKit

@main struct ComposerSmoke {
    @MainActor static func main() {
        let zh = Locale(identifier: "zh-Hans")
        func find(_ term: String) -> [SettingsPage] { SettingsPage.results(for: term, locale: zh) }
        precondition(find("  ") == SettingsPage.allCases)
        precondition(find("api KEY").contains(.connection))
        precondition(find("语音 降噪") == [.recognition])
        precondition(find("MCP 插件") == [.workspace])
        precondition(find("铃声") == [.call] && find("默认声线") == [.voice])
        precondition(find("昵称") == [.profile] && find("长期记忆") == [.memory])
        precondition(find("no-such-option").isEmpty)
        precondition(SettingsPage.results(for: "speech recognition", locale: .init(identifier: "en")) == [.recognition])
        _ = NSApplication.shared
        for width: CGFloat in [312, 740] {
            let host = NSHostingView(rootView: ComposerFixture().frame(width: width).padding(12))
            let size = host.fittingSize
            precondition(size.width <= width + 25 && size.height >= 100 && size.height < 155, "Unexpected size: \(size)")
            print("PASS composer", size)
        }
        print("PASS settings search")
    }
}

private struct ComposerFixture: View {
    @FocusState private var focused: Bool
    var body: some View {
        MessageComposer(
            placeholder: "输入消息", inputLabel: "输入消息", sendLabel: "发送",
            draft: .constant(""), attachments: .constant([]), focused: $focused, destination: "example.test",
            disabled: false, audioBusy: false, snapshot: .make(messages: []),
            modelSelector: ModelControlView(base: "", defaultModel: "very-long-model-name-for-compact-windows", modelOverride: .constant(""), effort: .constant("auto")),
            shortcuts: .defaults, onText: { _ in }, onSend: {}, onMemory: {}
        )
    }
}
