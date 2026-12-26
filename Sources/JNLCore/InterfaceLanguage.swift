import Foundation

/// The languages of the interface. Every one has a complete table in
/// Support/Localization; `system` follows the operating system.
public enum InterfaceLanguage: String, Codable, CaseIterable, Sendable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"
    case traditionalChinese = "zh-Hant"
    case japanese = "ja"

    /// Its own name, so that everybody finds their language again.
    /// The system choice is worded by the interface instead.
    public var nativeName: String? {
        switch self {
        case .system: nil
        case .simplifiedChinese: "简体中文"
        case .english: "English"
        case .traditionalChinese: "繁體中文"
        case .japanese: "日本語"
        }
    }

    /// The table for a language identifier such as `zh-TW` or `ja-JP`.
    public init?(identifier: String) {
        let parts = identifier.replacingOccurrences(of: "_", with: "-").lowercased().split(separator: "-")
        switch parts.first {
        case "en": self = .english
        case "ja": self = .japanese
        case "zh":
            let traditional = parts.contains("hant")
                || (!parts.contains("hans") && !["tw", "hk", "mo"].filter { parts.contains(Substring($0)) }.isEmpty)
            self = traditional ? .traditionalChinese : .simplifiedChinese
        default: return nil
        }
    }
}
