import SwiftUI
import AppKit

enum StudioTheme {
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.65, green: 0.79, blue: 0.58) : Color(red: 0.25, green: 0.47, blue: 0.32)
    }
}
struct StudioBackdrop: View {
    var background: BackgroundPref = BackgroundPref()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            if !opaque {
                RadialGradient(colors: [StudioTheme.accent(scheme).opacity(scheme == .dark ? 0.13 : 0.10), .clear],
                               center: .top, startRadius: 0, endRadius: 460)
                ArtworkLayer(pref: background)
            }
        }.ignoresSafeArea()
    }
}
struct VirtualChatMark: View {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.studioTone) private var tone
    @Environment(\.colorScheme) private var scheme
    @AppStorage(MarkPreference.key) private var storedStyle = MarkPreference.fallback.rawValue
    let size: CGFloat
    private let previewStyle: MarkStyle?
    @AppStorage("studio.customMark.revision") private var revision=""
    private let customPreview:Data?
    init(size: CGFloat, style: MarkStyle? = nil, customPreview:Data? = nil) {
        self.customPreview=customPreview
        self.size = size; self.previewStyle = style
    }
    private var cachedData:Data? { _ = revision; return CustomMarkStore.current.image }
    private var selected: MarkStyle { previewStyle ?? MarkPreference.resolve(storedStyle) }
    var body: some View {
        ZStack {
            Circle().fill(tone.isCustom ? tone.accent(scheme):(opaque ? Color(red:0.33,green:0.52,blue:0.36):Color(red:0.39,green:0.60,blue:0.42)))
            if !opaque {
                Circle().fill(LinearGradient(colors: tone.isCustom ? [tone.rgb.readable(dark:false).color,tone.rgb.readable(dark:false).mixed(with:StudioRGB(0,0,0),amount:0.12).color]:[Color(red:0.84,green:0.90,blue:0.65),Color(red:0.28,green:0.51,blue:0.36)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                Circle().strokeBorder(.white.opacity(0.40), lineWidth: 1)
            }
            if selected == .custom, let data = customPreview ?? cachedData, let image=NSImage(data:data) {
                Image(nsImage:image).resizable().scaledToFit().frame(width:size,height:size).clipShape(Circle())
            } else {
            Image(systemName: selected.availableSymbol)
                .font(.system(size: size * selected.glyphScale, weight: .medium)).foregroundStyle(.white)
                .rotationEffect(.degrees(selected.rotation))
            }
        }.frame(width: size, height: size).accessibilityHidden(true)
    }
}
struct StudioActionStyle: ViewModifier {
    let prominent: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent { content.buttonStyle(.glassProminent).buttonBorderShape(.capsule) }
            else { content.buttonStyle(.glass).buttonBorderShape(.capsule) }
        } else {
            if prominent { content.buttonStyle(.borderedProminent).buttonBorderShape(.capsule) }
            else { content.buttonStyle(.bordered).buttonBorderShape(.capsule) }
        }
    }
}
struct StudioFloatingSurface: ViewModifier {
    @Environment(\.studioTone) private var tone
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26.0, *), !opaque {
            content.background(tone.isCustom ? tone.accent(scheme).opacity(0.07):Color.clear,in:RoundedRectangle(cornerRadius:22)).glassEffect(.regular, in: .rect(cornerRadius: 22))
        } else {
            content.background(tone.surface(scheme,.composer), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(.primary.opacity(0.12)))
        }
    }
}
struct StudioContentPanel: ViewModifier {
    @Environment(\.studioTone) private var tone
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content.background(tone.surface(scheme,.card), in: RoundedRectangle(cornerRadius: 21, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 21).strokeBorder(.primary.opacity(0.08)))
    }
}

// Tooltips on normal content controls are anchored above the control, not the pointer.
// Native toolbar and sidebar retain macOS's own help tags because they live outside this surface.
private struct StudioTipAnchor {
    let text: String
    let bounds: Anchor<CGRect>
}
private struct StudioTipKey: PreferenceKey {
    static var defaultValue: StudioTipAnchor? { nil }
    static func reduce(value: inout StudioTipAnchor?, nextValue: () -> StudioTipAnchor?) {
        if let next = nextValue() { value = next }
    }
}
private struct StudioTipModifier: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var visible = false
    func body(content: Content) -> some View {
        content
            .accessibilityHint(Text(text))
            .onHover { inside in
                hovering = inside
                if !inside { visible = false }
            }
            .task(id: hovering) {
                guard hovering else { return }
                do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
                if hovering && !Task.isCancelled { visible = true }
            }
            .onDisappear { hovering = false; visible = false }
            .anchorPreference(key: StudioTipKey.self, value: .bounds) { anchor in
                visible && hovering ? StudioTipAnchor(text: text, bounds: anchor) : nil
            }
    }
}
extension View {
    func studioTip(_ text: String) -> some View { modifier(StudioTipModifier(text: text)) }
}
struct StudioTooltipHost: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        content.overlayPreferenceValue(StudioTipKey.self) { tip in
            GeometryReader { geometry in
                if let tip {
                    let bounds = geometry[tip.bounds]
                    let measured = (tip.text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width
                    let width = min(max(48, measured + 26), min(304, max(48, geometry.size.width - 16)))
                    let left = min(max(8, bounds.midX - width / 2), max(8, geometry.size.width - width - 8))
                    let above = bounds.minY >= 42
                    Text(tip.text)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.primary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .frame(width: width)
                        .fixedSize(horizontal: false, vertical: true)
                        .background {
                            RoundedRectangle(cornerRadius: 7).fill(opaque ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.regularMaterial))
                        }
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(.primary.opacity(0.14), lineWidth: 0.5))
                        .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
                        .frame(height: above ? max(0, bounds.minY - 7) : nil, alignment: .bottom)
                        .offset(x: left, y: above ? 0 : bounds.maxY + 7)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

// Quiet rounded actions share the same macOS-style visual grammar as the
// glass prominent actions. Standard system menus and switches stay native.
struct StudioQuietButtonStyle: ButtonStyle {
    var compact = true
    func makeBody(configuration:Configuration)->some View {
        StudioQuietButtonBody(configuration:configuration,compact:compact)
    }
    private struct StudioQuietButtonBody:View {
        let configuration:ButtonStyle.Configuration
        let compact:Bool
        @Environment(\.isEnabled) private var enabled
        @Environment(\.studioTone) private var tone
        @Environment(\.colorScheme) private var scheme
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered=false
        var body:some View {
            configuration.label
                .padding(.horizontal,compact ? 8 : 12)
                .padding(.vertical,compact ? 5 : 8)
                .frame(minHeight:compact ? 28 : 34)
                .background((tone.isCustom ? tone.accent(scheme):Color.primary).opacity(configuration.isPressed ? 0.16 : (hovered && enabled ? 0.095 : (tone.isCustom ? 0.055:0.045))),in:Capsule())
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.06),lineWidth:0.5))
                .opacity(enabled ? 1:0.45)
                .contentShape(Capsule())
                .onHover {hovered=$0}
                .animation(reduceMotion ? nil : .easeInOut(duration:0.16),value:hovered)
        }
    }
}
