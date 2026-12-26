import Foundation
import SwiftUI

/// Independent presentation preference: never changes input, voice recognition,
/// tool requests, personas, archived conversations, or the OS language.
enum AppLanguage: String, CaseIterable, Identifiable {
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case english = "en"
    case japanese = "ja"
    case french = "fr"
    case korean = "ko"
    case german = "de"

    static let preferenceKey = "studio.interfaceLanguage.v1"
    var id: String { rawValue }
    var locale: Locale { Locale(identifier: rawValue) }
    var displayName: String {
        switch self {
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .english: return "English"
        case .japanese: return "日本語"
        case .french: return "Français"
        case .korean: return "한국어"
        case .german: return "Deutsch"
        }
    }
    static func resolve(_ value: String) -> Self {
        let normalized = value.replacingOccurrences(of: "_", with: "-").lowercased()
        if normalized.hasPrefix("zh-hant") || normalized.hasPrefix("zh-tw") || normalized.hasPrefix("zh-hk") || normalized.hasPrefix("zh-mo") { return .traditionalChinese }
        if normalized.hasPrefix("zh") { return .simplifiedChinese }
        if normalized.hasPrefix("en") { return .english }
        if normalized.hasPrefix("ja") { return .japanese }
        if normalized.hasPrefix("fr") { return .french }
        if normalized.hasPrefix("ko") { return .korean }
        if normalized.hasPrefix("de") { return .german }
        return .simplifiedChinese
    }
    static var current: Self { resolve(UserDefaults.standard.string(forKey: preferenceKey) ?? Self.simplifiedChinese.rawValue) }
    static func localized(_ key: String, locale: Locale = AppLanguage.current.locale, bundle: Bundle = .main) -> String {
        let language = resolve(locale.identifier)
        guard let path = bundle.path(forResource: language.rawValue, ofType: "lproj"), let selected = Bundle(path: path) else { return key }
        return selected.localizedString(forKey: key, value: key, table: "Localizable")
    }
}

/// Useful for controls whose titles originate in an app-owned enum/string.
/// Never use for user-authored text or data coming from an API.
struct AppLanguageLabel: View {
    let key: String
    @Environment(\.locale) private var locale
    var body: some View { Text(verbatim: AppLanguage.localized(key, locale: locale)) }
}
