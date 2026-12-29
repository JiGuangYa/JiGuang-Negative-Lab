import Foundation
import JNLCore

/// Values are never parsed as format strings. For a catalog value (e.g. a
/// built-in preset name), the corresponding argument key replaces that value.
package struct StudioPhrase: Codable, Equatable, Sendable {
    package let key: String
    package let arguments: [String]
    package let argumentKeys: [String: String]?
}

/// Keep the native wording for SwiftUI and AppKit. Only the structured parts
/// cross the bridge, so each host can format them in its own language.
/// Where the notice of finished work leads.
package enum ExportNotice: String, Codable, Sendable {
    case reveal, queue, failures, undo, convertRoll, convertAll, reanalyze, blackAndWhite, unlock, locked

    package var title: String {
        switch self {
        case .reveal: L10n.catalogueTitle("export.notice.reveal", fallback: "显示文件")
        case .queue: L10n.catalogueTitle("export.notice.queue", fallback: "查看原因")
        case .failures: L10n.catalogueTitle("export.notice.failures", fallback: "查看")
        case .undo: L10n.catalogueTitle("export.notice.undo", fallback: "撤销")
        case .convertRoll: L10n.catalogueTitle("export.notice.convertRoll", fallback: "去色罩整卷")
        case .convertAll: L10n.catalogueTitle("export.notice.convertAll", fallback: "全部去色罩")
        case .reanalyze: L10n.catalogueTitle("export.notice.reanalyze", fallback: "重新分析")
        case .blackAndWhite: L10n.catalogueTitle("export.notice.blackAndWhite", fallback: "按黑白处理")
        case .unlock: L10n.catalogueTitle("export.notice.unlock", fallback: "解锁")
        case .locked: L10n.catalogueTitle("export.notice.locked", fallback: "选中它们")
        }
    }
}

package struct StudioMessage: Equatable, Sendable {
    package let text: String
    package let parts: [StudioPhrase]

    private init(text: String, parts: [StudioPhrase]) {
        self.text = text
        self.parts = parts
    }

    package init(_ key: String, _ format: String, _ values: Any..., keys: [String: String]? = nil) {
        var arguments = values.map { String(describing: $0) }
        let segments = format.components(separatedBy: "%@")
        precondition(segments.count == arguments.count + 1)
        let shown = arguments.indices.map { keys?[String($0)] == nil ? arguments[$0] : L10n.text(arguments[$0]) }
        let sentence = Self.sentence(key, shown)
        if let localized = L10n.message(sentence.key) {
            text = InterfaceText.fill(localized, with: sentence.values)
        } else {
            text = segments[0] + zip(shown, segments.dropFirst()).map(+).joined()
        }
        for i in arguments.indices where keys?[String(i)] != nil { arguments[i] = "" }
        parts = [StudioPhrase(key: key, arguments: arguments, argumentKeys: keys)]
    }

    /// English has its own sentences for one photo and one preset, the same
    /// ones as `studioText` in ui/src/i18n.ts.
    static func sentence(_ key: String, _ values: [String], language: String? = Bundle.main.preferredLocalizations.first)
        -> (key: String, values: [String]) {
        guard language == "en", let first = values.first else { return (key, values) }
        if key == "studio.removeLUTText", values.count == 2 {
            switch (first == "1", values[1]) {
            case (true, "0"): return ("studio.oneFrameOnly", [])
            case (true, "1"): return ("studio.oneLut", [])
            case (true, _): return ("studio.oneLutFrame", [values[1]])
            case (false, "1"): return ("studio.oneLutPreset", [first])
            default: return (key, values)
            }
        }
        let singular = ["studio.emptyText": "studio.oneTrash", "studio.removeRollText": "studio.oneRoll",
                        "studio.infrared": "studio.oneRepair", "studio.visible": "studio.oneProposal"]
        guard first == "1", let one = singular[key] else { return (key, values) }
        return (one, [])
    }

    package static let empty = StudioMessage(text: "", parts: [])

    /// Says what is going on, not what has been done.
    var isTransient: Bool {
        text.hasSuffix("…") || parts.first.map { ["studio.ready", "studio.preparing", "studio.previewLoading"].contains($0.key) } == true
    }

    static func literal(_ value: String) -> StudioMessage {
        StudioMessage("studio.literal", "%@", value)
    }

    static func history(_ undo: Bool, _ action: EditAction) -> StudioMessage {
        Self(native: L10n.text(undo ? "已撤销：" : "已重做："), key: undo ? "studio.undone" : "studio.redone") + action.message
    }

    /// Only source literals become translation keys. Values (including a
    /// photographer's album name) are always separate from the format.
    fileprivate static func source(_ source: String, _ arguments: [String], keys: [String: String]?) -> Self {
        let values = arguments.indices.map { keys?[String($0)] == nil ? arguments[$0] : "" }
        return Self(text: InterfaceText.fill(L10n.text(source), with: arguments),
                    parts: [.init(key: "source." + source, arguments: values, argumentKeys: keys)])
    }

    init(native: String, key: String) {
        self.init(text: native, parts: [StudioPhrase(key: key, arguments: [], argumentKeys: nil)])
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(text: lhs.text + rhs.text, parts: lhs.parts + rhs.parts)
    }

    static func += (lhs: inout Self, rhs: Self) { lhs = lhs + rhs }

    static func failure(_ error: Error) -> Self {
        if let failure = error as? StudioMessageError { return failure.notice }
        return .literal(error.localizedDescription)
    }
}

/// One title for the native manager, the history list and the portable
/// host. The literal form uses the same Source table as the Mac app.
package struct EditAction: ExpressibleByStringLiteral, Sendable {
    package let message: StudioMessage

    package init(stringLiteral value: String) {
        message = .source(value, [], keys: nil)
    }

    init(_ title: EditTitle, value: String? = nil, valueKey: String? = nil, subject: String? = nil) {
        let label = StudioMessage.source(title.rawValue, value.map { [$0] } ?? [], keys: valueKey.map { ["0": $0] })
        message = subject.map { label + .literal(" · " + $0) } ?? label
    }

    package init(_ key: String, fallback: String, subject: String? = nil) {
        let title = StudioMessage(native: L10n.message(key) ?? fallback, key: key)
        message = subject.map { title + .literal(" · " + $0) } ?? title
    }
}

package protocol StudioMessageError: LocalizedError {
    var notice: StudioMessage { get }
}

extension CubeLUT.ParseError: StudioMessageError {
    package var notice: StudioMessage {
        switch self {
        case .invalidText: StudioMessage("studio.lutText", "LUT 文件不是有效的 UTF-8 文本。")
        case .unsupportedOneDimensional: StudioMessage("studio.lutDimension", "JNL 当前支持 3D .cube LUT，不支持 1D LUT。")
        case .missingSize: StudioMessage("studio.lutSize", "LUT 缺少 LUT_3D_SIZE。")
        case let .invalidSize(size): StudioMessage("studio.lutGrid", "LUT 网格尺寸 %@ 无效；支持 2 到 65。", size)
        case .invalidDomain: StudioMessage("studio.lutDomain", "LUT 的 DOMAIN_MIN / DOMAIN_MAX 无效。")
        case let .invalidSample(line): StudioMessage("studio.lutSample", "LUT 含有无效采样：%@", line)
        case let .sampleCount(expected, actual):
            StudioMessage("studio.lutSamples", "LUT 应包含 %@ 个采样，实际为 %@ 个。", expected, actual)
        }
    }
}
