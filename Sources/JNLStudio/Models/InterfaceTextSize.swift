import Foundation

/// How large the text of the interface is. Pictures, what is written on
/// exported sheets, and the icons keep their size.
package enum InterfaceTextSize: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, large, larger

    package static let defaultsKey = "JNLTextSize"

    package static func current(in defaults: UserDefaults = AppDefaults.store) -> InterfaceTextSize {
        defaults.string(forKey: defaultsKey).flatMap(InterfaceTextSize.init(rawValue:)) ?? .standard
    }

    package var id: String { rawValue }

    package var scale: Double {
        switch self {
        case .standard: 1
        case .large: 1.15
        case .larger: 1.3
        }
    }

    package var title: String {
        switch self {
        case .standard: L10n.catalogueTitle("windows.text.standard", fallback: "标准")
        case .large: L10n.catalogueTitle("windows.text.large", fallback: "大")
        case .larger: L10n.catalogueTitle("windows.text.larger", fallback: "更大")
        }
    }
}
