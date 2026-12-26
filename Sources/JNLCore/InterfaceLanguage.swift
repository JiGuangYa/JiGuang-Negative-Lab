import Foundation

/// The language used by the app's interface.
///
/// `system` follows the host language and the other values are stable locale
/// identifiers shared by the Swift and web interfaces. Keeping this enum in
/// JNLCore lets the bridge carry the setting without making the macOS UI a
/// dependency of the shared modules.
public enum InterfaceLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"

    public var localeIdentifier: String? {
        switch self {
        case .system: nil
        case .simplifiedChinese: "zh-Hans"
        case .english: "en"
        case .traditionalChinese: "zh-Hant"
        case .japanese: "ja"
        }
    }

    /// Native names remain readable even before a localized bundle is loaded.
    public var nativeName: String {
        switch self {
        case .system: "System language"
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        case .traditionalChinese: "繁體中文"
        case .japanese: "日本語"
        }
    }
}
