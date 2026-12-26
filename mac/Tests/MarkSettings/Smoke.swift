import Foundation
import AppKit
import SwiftUI

@main
struct MarkSmoke {
    @MainActor static func main() throws {
        let suite = "org.virtualchat.app.mark-test-" + UUID().uuidString
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("isolated defaults") }
        defer { defaults.removePersistentDomain(forName: suite) }
        precondition(MarkPreference.current(defaults: defaults) == .leaf)
        defaults.set("invalid-future-style", forKey: MarkPreference.key)
        precondition(MarkPreference.current(defaults: defaults) == .leaf)
        precondition(MarkPreference.resolve(nil) == .leaf)
        precondition(Set(MarkStyle.allCases.map(\.rawValue)).count == MarkStyle.allCases.count)
        var snapshots = Set<Data>()
        for style in MarkStyle.allCases {
            precondition(NSImage(systemSymbolName: style.symbol, accessibilityDescription: nil) != nil,
                         "Missing SF Symbol: " + style.symbol)
            MarkPreference.save(style, defaults: defaults)
            precondition(MarkPreference.current(defaults: defaults) == style)
            precondition(MarkPreference.current(defaults: UserDefaults(suiteName: suite)!) == style)
            let mark = VirtualChatMark(size: 42, style: style)
            let renderer = ImageRenderer(content: mark.environment(\.colorScheme, .light))
            renderer.scale = 2
            let image = renderer.nsImage
            precondition(image?.size == NSSize(width: 42, height: 42))
            guard let data = image?.tiffRepresentation else { fatalError("empty mark") }
            precondition(snapshots.insert(data).inserted, "Duplicate preview: " + style.title)
            let darkRenderer = ImageRenderer(content: mark.environment(\.colorScheme, .dark))
            precondition(darkRenderer.nsImage?.tiffRepresentation?.isEmpty == false)
        }
        MarkPreference.save(.leaf, defaults: defaults)
        precondition(MarkPreference.current(defaults: defaults) == .leaf)
        print("PASS: \(MarkStyle.allCases.count) symbols, distinct rendered previews, dark/light environment, malformed fallback, persistent selection/reset")
    }
}
