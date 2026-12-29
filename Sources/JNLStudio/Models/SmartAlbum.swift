import Foundation
import JNLCore

package enum SmartAlbumField: String, CaseIterable, Codable, Sendable, Identifiable {
    case rating, colorLabel, favorite, state, stock, camera, lens, iso, roll, date, place, note, keyword, filename, imported
    case sleeve, developed, developer, push, lab

    package var id: String { rawValue }

    package var comparisons: [SmartAlbumComparison] {
        switch self {
        case .rating, .iso, .push: [.atLeast, .equals, .atMost]
        case .colorLabel, .favorite, .state: [.equals, .differs]
        case .stock, .camera, .lens, .roll, .place, .note, .keyword, .sleeve, .developer, .lab: [.contains, .excludes, .equals, .differs, .isEmpty, .isFilled]
        case .filename: [.contains, .excludes]
        case .date, .developed: [.equals, .since, .until, .isEmpty, .isFilled]
        case .imported: [.within, .equals, .since, .until]
        }
    }

    /// Fixed choices. Everything else is typed.
    package var choices: [String] {
        switch self {
        case .rating: (0...5).map(String.init)
        case .colorLabel: FilmColorLabel.allCases.map { String($0.rawValue) }
        case .state: SmartAlbumState.allCases.map(\.rawValue)
        case .push: ProcessingRecord.pushes
        default: []
        }
    }

    package var isDay: Bool { self == .date || self == .developed || self == .imported }
    package var isText: Bool { comparisons.contains(.contains) }

    package var title: String {
        let fallback = switch self {
        case .rating: L10n.text("评分")
        case .colorLabel: L10n.text("色标")
        case .favorite: L10n.text("收藏")
        case .state: L10n.text("状态")
        case .stock: L10n.text("胶片型号")
        case .camera: L10n.text("机身")
        case .lens: L10n.text("镜头")
        case .iso: L10n.text("设定感光度")
        case .roll: L10n.text("胶卷名称")
        case .date: L10n.text("拍摄日期")
        case .place: L10n.text("地点")
        case .note: L10n.text("备注")
        case .keyword: L10n.text("关键词")
        case .filename: L10n.text("文件名")
        case .imported: L10n.text("导入日期")
        case .sleeve: L10n.text("底片编号")
        case .developed: L10n.text("冲洗日期")
        case .developer: L10n.text("显影液与稀释")
        case .push: L10n.text("迫冲")
        case .lab: L10n.text("冲洗店")
        }
        return L10n.catalogueTitle("album.field." + rawValue, fallback: fallback)
    }
}

package enum SmartAlbumState: String, CaseIterable, Codable, Sendable {
    case converted, edited, monochrome, offline
    case unexported, exported, outdated
    case locked

    package var title: String {
        let fallback = switch self {
        case .converted: L10n.text("已去色罩")
        case .edited: L10n.text("已编辑")
        case .monochrome: L10n.text("黑白")
        case .offline: L10n.text("原片离线")
        case .unexported: ExportState.never.title
        case .exported: ExportState.current.title
        case .outdated: ExportState.changed.title
        case .locked: L10n.text("已锁定")
        }
        return L10n.catalogueTitle("album.state." + rawValue, fallback: fallback)
    }
}

package enum SmartAlbumComparison: String, CaseIterable, Codable, Sendable {
    case equals, differs, atLeast, atMost, contains, excludes, isEmpty, isFilled, since, until, within

    package func title(for field: SmartAlbumField) -> String {
        let key = field.isDay ? (self == .equals ? "on" : rawValue) : rawValue
        let fallback = switch key {
        case "on": L10n.text("在")
        case "equals": L10n.text("是")
        case "differs": L10n.text("不是")
        case "atLeast": L10n.text("至少")
        case "atMost": L10n.text("至多")
        case "contains": L10n.text("包含")
        case "excludes": L10n.text("不包含")
        case "isEmpty": L10n.text("未填写")
        case "isFilled": L10n.text("已填写")
        case "since": L10n.text("不早于")
        case "until": L10n.text("不晚于")
        default: L10n.text("最近")
        }
        return L10n.catalogueTitle("album.is." + key, fallback: fallback)
    }
}

package struct SmartAlbumRule: Codable, Equatable, Hashable, Identifiable, Sendable {
    package var id: UUID
    package var field: SmartAlbumField
    package var comparison: SmartAlbumComparison
    package var value: String

    package static let valueLimit = 120

    package init(_ field: SmartAlbumField, _ comparison: SmartAlbumComparison? = nil, _ value: String? = nil) {
        id = UUID()
        self.field = field
        self.comparison = comparison ?? field.comparisons[0]
        self.value = value ?? Self.startingValue(for: field)
    }

    private static func startingValue(for field: SmartAlbumField) -> String {
        switch field {
        case .rating: "4"
        case .colorLabel: "1"
        case .state: SmartAlbumState.converted.rawValue
        case .iso: "400"
        case .push: "+1"
        case .date, .developed: String(day(of: .now).prefix(4))
        case .imported: "30"
        default: ""
        }
    }

    package var needsValue: Bool { field != .favorite && comparison != .isEmpty && comparison != .isFilled }

    /// The rule after its field or comparison was changed in the editor.
    /// Only a text that was typed keeps its meaning under another field.
    package func adapted(from old: SmartAlbumRule?) -> SmartAlbumRule {
        var rule = self
        rule.value = String(rule.value.prefix(Self.valueLimit))
        if let old, old.field != field, !(old.field.isText && field.isText) { rule.value = Self.startingValue(for: field) }
        if !field.comparisons.contains(comparison) { rule.comparison = field.comparisons[0] }
        // Days and dates are written differently.
        if field == .imported, let old, old.field == field, (old.comparison == .within) != (rule.comparison == .within) {
            rule.value = rule.comparison == .within ? "30" : String(Self.day(of: .now).prefix(4))
        }
        if !field.choices.isEmpty, !field.choices.contains(rule.value) { rule.value = Self.startingValue(for: field) }
        return rule
    }

    /// An unfinished rule takes no part yet, so the album does not empty
    /// while its next condition is being typed.
    package var isComplete: Bool {
        guard field.comparisons.contains(comparison) else { return false }
        guard needsValue else { return true }
        switch field {
        case .rating, .colorLabel, .state, .push: return field.choices.contains(value)
        case .iso: return number != nil
        case .date, .developed: return partialDate != nil
        case .imported: return comparison == .within ? number != nil : partialDate != nil
        default: return !text.isEmpty
        }
    }

    /// The rule that finds every other photo, as far as there is one.
    var opposite: SmartAlbumRule? {
        func rule(_ comparison: SmartAlbumComparison, _ value: String) -> SmartAlbumRule? {
            let rule = SmartAlbumRule(field, comparison, value)
            return rule.isComplete ? rule : nil
        }
        func next(_ step: Int) -> String {
            if field == .push { return ProcessingRecord.pushThirds(value).map { ProcessingRecord.push(thirds: $0 + step) } ?? "" }
            return Int(value).map { String($0 + step) } ?? ""
        }
        return switch comparison {
        case .contains: rule(.excludes, value)
        case .excludes: rule(.contains, value)
        case .equals where field.comparisons.contains(.differs): rule(.differs, value)
        case .differs: rule(.equals, value)
        case .atLeast: rule(.atMost, next(-1))
        case .atMost: rule(.atLeast, next(1))
        case .isEmpty: rule(.isFilled, value)
        case .isFilled: rule(.isEmpty, value)
        // No stars at all, or all five.
        case .equals where field == .rating && value == "0": rule(.atLeast, "1")
        case .equals where field == .rating && value == "5": rule(.atMost, "4")
        default: nil
        }
    }

    // MARK: Values

    fileprivate var text: String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    fileprivate var number: Int? { Int(text).flatMap { (1...1_000_000).contains($0) ? $0 : nil } }

    /// "2026", "2026-10" or "2026-10-03". A day begins with its month.
    package var partialDate: String? {
        let groups = text.split { !($0.isASCII && $0.isNumber) }
        if groups.count == 1, groups[0].count == 4, let year = Int(groups[0]), year >= 1_826 { return String(groups[0]) }
        if groups.count == 2, groups[0].count == 4, let month = Int(groups[1]), (1...12).contains(month) {
            return groups[0] + (month < 10 ? "-0" : "-") + String(month)
        }
        var record = FrameRecord()
        return record.set(.date, text) ? record.exposedAt.map { String($0.prefix(10)) } : nil
    }

    static func day(of date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        func two(_ value: Int?) -> String { String((value ?? 0) + 100).suffix(2).description }
        return "\(parts.year ?? 0)-\(two(parts.month))-\(two(parts.day))"
    }

    /// The rule in words, for the name an album gets by itself.
    package var summary: String {
        let words = comparison.title(for: field)
        guard needsValue else {
            if field == .favorite { return comparison == .equals ? field.title : words + field.title }
            return field.title + words
        }
        switch field {
        case .rating:
            let stars = value == "0" ? "0" : String(repeating: "★", count: Int(value) ?? 0)
            return comparison == .equals ? stars : (comparison == .atLeast ? "≥ " : "≤ ") + stars
        case .iso: return "ISO " + (comparison == .equals ? "" : comparison == .atLeast ? "≥ " : "≤ ") + text
        case .push: return field.title + (comparison == .equals ? " " : comparison == .atLeast ? " ≥ " : " ≤ ") + value
        case .colorLabel:
            let label = Int(value).flatMap(FilmColorLabel.init(rawValue:)) ?? .none
            return comparison == .equals ? label.title : words + label.title
        case .state:
            let state = SmartAlbumState(rawValue: value)?.title ?? value
            return comparison == .equals ? state : words + state
        default: return comparison == .contains || comparison == .equals ? text : words + text
        }
    }
}

package struct SmartAlbum: Codable, Equatable, Identifiable, Sendable {
    package var id: UUID
    package var name: String
    /// Every rule has to hold, otherwise one is enough.
    package var matchesAll: Bool
    package var rules: [SmartAlbumRule]

    package static let nameLimit = 80
    package static let ruleLimit = 12
    package static let countLimit = 100

    package init(id: UUID = UUID(), name: String = "", matchesAll: Bool = true, rules: [SmartAlbumRule]) {
        self.id = id
        self.name = name
        self.matchesAll = matchesAll
        self.rules = rules
    }

    package var suggestedName: String {
        rules.filter(\.isComplete).prefix(3).map(\.summary)
            .joined(separator: matchesAll ? " · " : " / ")
    }

    /// Tests the photos of one roll. What is known about the roll is compared
    /// once, not for every photo.
    package func matcher(in roll: FilmRoll, isMissing: @escaping (FilmAsset) -> Bool,
                         exportState: @escaping (FilmAsset) -> ExportState = { $0.lastExport == nil ? .never : .current }) -> (FilmAsset) -> Bool {
        let rules = rules.filter(\.isComplete)
        guard !rules.isEmpty else { return { _ in false } }
        let settled = rules.compactMap { $0.answer(for: roll) }
        let open = rules.filter { $0.answer(for: roll) == nil }
        if matchesAll {
            guard settled.allSatisfy({ $0 }) else { return { _ in false } }
            return { asset in open.allSatisfy { $0.matches(asset, in: roll, isMissing: isMissing, exportState: exportState) } }
        }
        guard !settled.contains(true) else { return { _ in true } }
        return { asset in open.contains { $0.matches(asset, in: roll, isMissing: isMissing, exportState: exportState) } }
    }
}

private extension SmartAlbumRule {
    /// Nil if the answer depends on the photo.
    func answer(for roll: FilmRoll) -> Bool? {
        switch field {
        case .stock: compares(roll.filmStock)
        case .camera: compares(roll.filmCamera)
        case .roll: compares(roll.name)
        case .iso: compares(roll.ratedISO)
        case .sleeve: compares(roll.processing?.sleeve)
        case .developer: compares(roll.processing?.developer)
        case .lab: compares(roll.processing?.lab)
        case .developed: compares(day: roll.processing?.date)
        case .push: compares(roll.processing?.push.flatMap(ProcessingRecord.pushThirds), ProcessingRecord.pushThirds(value))
        default: nil
        }
    }

    func matches(_ asset: FilmAsset, in roll: FilmRoll, isMissing: (FilmAsset) -> Bool,
                 exportState: (FilmAsset) -> ExportState) -> Bool {
        switch field {
        case .rating: return compares(asset.rating)
        case .colorLabel:
            return (FilmColorLabel(storedValue: asset.colorLabel).rawValue == Int(value)) == (comparison == .equals)
        case .favorite: return asset.isFavorite == (comparison == .equals)
        case .state:
            let holds = switch SmartAlbumState(rawValue: value) {
            case .converted: asset.isDeveloped
            case .edited: asset.isEdited
            case .monochrome: asset.isDeveloped && asset.adjustments.monochrome != nil
            case .offline: isMissing(asset)
            case .unexported: exportState(asset) == .never
            case .exported: exportState(asset) == .current
            case .outdated: exportState(asset) == .changed
            case .locked: asset.isLocked == true
            case nil: false
            }
            return holds == (comparison == .equals)
        case .lens: return compares(asset.record?.lens ?? roll.filmLens)
        case .place: return compares(asset.record?.place ?? asset.record?.trackPlace)
        case .keyword: return compares((asset.keywords ?? []).joined(separator: "\n"))
        case .note:
            // Notes are kept for the frame and for the whole roll.
            return compares([asset.record?.note, roll.rollNotes].compactMap { $0 }.joined(separator: "\n"))
        case .filename: return compares(asset.filename)
        case .date: return compares(day: asset.record?.exposedAt.map { String($0.prefix(10)) })
        case .imported:
            if comparison == .within {
                return asset.importedAt >= Date.now.addingTimeInterval(-Double(number ?? 0) * 86_400)
            }
            return compares(day: Self.day(of: asset.importedAt))
        case .stock, .camera, .roll, .iso, .sleeve, .developed, .developer, .push, .lab: return answer(for: roll) ?? false
        }
    }

    func compares(_ found: Int?) -> Bool { compares(found, Int(text)) }

    func compares(_ found: Int?, _ wanted: Int?) -> Bool {
        guard let found, let wanted else { return false }
        return switch comparison {
        case .atLeast: found >= wanted
        case .atMost: found <= wanted
        default: found == wanted
        }
    }

    func compares(_ found: String?) -> Bool {
        let found = found?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch comparison {
        case .isEmpty: return found.isEmpty
        case .isFilled: return !found.isEmpty
        case .contains: return found.localizedCaseInsensitiveContains(text)
        case .excludes: return !found.localizedCaseInsensitiveContains(text)
        default:
            let same = found.compare(text, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
            return same == (comparison == .equals)
        }
    }

    func compares(day found: String?) -> Bool {
        switch comparison {
        case .isEmpty: return found == nil
        case .isFilled: return found != nil
        default: break
        }
        guard let found, let wanted = partialDate else { return false }
        return switch comparison {
        case .since: found >= wanted
        // The whole month or year still belongs to it.
        case .until: found.prefix(wanted.count) <= wanted
        default: found.hasPrefix(wanted)
        }
    }
}

package struct SmartAlbumDocument: Codable {
    package static let currentSchemaVersion = 1
    package var schemaVersion = currentSchemaVersion
    package var albums: [SmartAlbum]

    package init(albums: [SmartAlbum]) { self.albums = albums }

    private enum CodingKeys: CodingKey { case schemaVersion, albums }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        albums = try values.decode([StoredAlbum].self, forKey: .albums).map(\.album)
    }

    package func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(schemaVersion, forKey: .schemaVersion)
        try values.encode(albums.map(StoredAlbum.init), forKey: .albums)
    }
}

/// Versions before 0.31 cannot read the whole file if it names a field they do
/// not know. They get a condition they treat as unfinished instead.
private struct StoredAlbum: Codable {
    struct Rule: Codable {
        var id: UUID
        var field: SmartAlbumField
        var comparison: SmartAlbumComparison
        var value: String
        var rollField: String?
    }

    var id: UUID
    var name: String
    var matchesAll: Bool
    var rules: [Rule]

    init(_ album: SmartAlbum) {
        id = album.id
        name = album.name
        matchesAll = album.matchesAll
        rules = album.rules.map { rule in
            let isKnown = ![.sleeve, .developed, .developer, .push, .lab, .keyword].contains(rule.field)
            let standIn: SmartAlbumField = [.equals, .differs].contains(rule.comparison) ? .filename : .favorite
            return Rule(id: rule.id, field: isKnown ? rule.field : standIn, comparison: rule.comparison, value: rule.value,
                        rollField: isKnown ? nil : rule.field.rawValue)
        }
    }

    var album: SmartAlbum {
        SmartAlbum(id: id, name: name, matchesAll: matchesAll, rules: rules.map { stored in
            var rule = SmartAlbumRule(stored.rollField.flatMap(SmartAlbumField.init) ?? stored.field, stored.comparison, stored.value)
            rule.id = stored.id
            return rule
        })
    }
}

/// The album in the editor. Nothing is stored before it is saved.
package struct SmartAlbumDraft: Equatable, Sendable {
    package var album: SmartAlbum
    package var isNew: Bool
    /// Parts of the search that no rule finds in just the same way.
    package var leftOut: [String] = []
}
