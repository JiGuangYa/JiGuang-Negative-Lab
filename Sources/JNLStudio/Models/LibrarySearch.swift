import Foundation
import JNLCore

package struct LibrarySearch {
    package static let fields: [String: SmartAlbumField] = [
        "rating": .rating, "评分": .rating, "星级": .rating,
        "label": .colorLabel, "色标": .colorLabel, "标签": .colorLabel,
        "is": .state, "状态": .state, "是": .state,
        "stock": .stock, "胶片": .stock, "胶片型号": .stock,
        "camera": .camera, "机身": .camera, "相机": .camera,
        "lens": .lens, "镜头": .lens, "iso": .iso, "感光度": .iso,
        "roll": .roll, "胶卷": .roll, "date": .date, "日期": .date, "拍摄日期": .date,
        "place": .place, "地点": .place, "note": .note, "备注": .note,
        "keyword": .keyword, "关键词": .keyword,
        "filename": .filename, "文件名": .filename, "imported": .imported, "导入日期": .imported,
        "sleeve": .sleeve, "底片编号": .sleeve, "developed": .developed, "冲洗日期": .developed,
        "developer": .developer, "显影液": .developer, "push": .push, "迫冲": .push, "lab": .lab, "冲洗店": .lab
    ]

    package static func suggestions(_ query: String) -> [String] {
        let prefix = String(query.reversed().prefix { !$0.isWhitespace }.reversed())
        let word = prefix.dropFirst(prefix.first == "-" ? 1 : 0)
        guard !word.isEmpty, query.filter({ $0 == "\"" }).count.isMultiple(of: 2) else { return [] }
        return fields.keys.filter { $0.hasPrefix(word.lowercased()) }.sorted().map {
            query.dropLast(word.count) + $0 + ":"
        }
    }

    /// With the words as they were typed.
    private(set) var rules: [(rule: SmartAlbumRule, excluded: Bool, text: String)] = []
    private(set) var phrases: [String] = []

    init(phrase: String) { phrases = [phrase] }

    init(_ query: String) {
        var quoted = false, token = "", plain: [String] = []
        for c in query + " " {
            if c == "\"" { quoted.toggle() }
            if c.isWhitespace && !quoted {
                guard !token.isEmpty else { continue }
                let excluded = token.first == "-"
                let body = token.dropFirst(excluded ? 1 : 0)
                if let rule = Self.rule(body), rule.isComplete {
                    rules.append((rule, excluded, token))
                } else if token.first == "\"", token.last == "\"", token.count > 2 {
                    phrases.append(String(token.dropFirst().dropLast()))
                } else {
                    plain.append(token)
                }
                token = ""
            } else {
                token.append(c)
            }
        }
        if quoted { plain.append(String(token.dropLast())) }
        if rules.isEmpty && phrases.isEmpty && !query.isEmpty { phrases = [query] }
        else if !plain.isEmpty { phrases.append(plain.joined(separator: " ")) }
    }

    private static func rule(_ token: Substring) -> SmartAlbumRule? {
        guard let colon = token.firstIndex(where: { $0 == ":" || $0 == "：" }),
              let field = fields[token[..<colon].lowercased()] else { return nil }
        var value = String(token[token.index(after: colon)...]).lowercased()
        if value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        guard !value.isEmpty else { return nil }
        switch field {
        case .rating, .iso:
            let op = value.prefix { "><=".contains($0) }
            guard let number = Int(value.dropFirst(op.count)), (0...1_000_000).contains(number) else { return nil }
            switch op {
            case ">", ">=": return .init(field, .atLeast, String(number + (op == ">" ? 1 : 0)))
            case "<", "<=": return .init(field, .atMost, String(number - (op == "<" ? 1 : 0)))
            case "", "=": return .init(field, .equals, String(number))
            default: return nil
            }
        case .push:
            let op = value.prefix { "><=".contains($0) }
            guard var thirds = ProcessingRecord.pushThirds(String(value.dropFirst(op.count))) else { return nil }
            if op == ">" { thirds += 1 }
            if op == "<" { thirds -= 1 }
            let comparisons: [Substring: SmartAlbumComparison] = ["": .equals, "=": .equals, ">": .atLeast, ">=": .atLeast, "<": .atMost, "<=": .atMost]
            guard let comparison = comparisons[op], ProcessingRecord.pushRange.contains(thirds) else { return nil }
            return .init(field, comparison, ProcessingRecord.push(thirds: thirds))
        case .state:
            if ["favorite", "收藏", "已收藏"].contains(value) { return .init(.favorite, .equals) }
            // "Exported" in a search means any export; what changed since is
            // a separate word.
            if ["exported", "已导出"].contains(value) { return .init(.state, .differs, SmartAlbumState.unexported.rawValue) }
            let states = ["已去色罩": "converted", "已编辑": "edited", "黑白": "monochrome", "离线": "offline",
                          "未导出": "unexported", "导出后未改": "exported", "up-to-date": "exported",
                          "导出后改过": "outdated", "changed": "outdated",
                          "锁定": "locked", "已锁定": "locked"]
            return .init(.state, .equals, states[value] ?? value)
        case .colorLabel:
            let label = FilmColorLabel.allCases.first {
                [String(describing: $0), $0.title, String($0.title.prefix(1))].contains(value)
            }
            return .init(field, .equals, label.map { String($0.rawValue) } ?? value)
        case .date, .developed, .imported:
            guard value.last?.isNumber == true || value.last == "日" else { return nil }
            return .init(field, .equals, value)
        default: return .init(field, .contains, value)
        }
    }

    func matcher(in roll: FilmRoll, isMissing: @escaping (FilmAsset) -> Bool,
                 exportState: @escaping (FilmAsset) -> ExportState = { $0.lastExport == nil ? .never : .current }) -> (FilmAsset) -> Bool {
        let tests = rules.map { rule, excluded, _ in
            let matches = SmartAlbum(rules: [rule]).matcher(in: roll, isMissing: isMissing, exportState: exportState)
            return { (asset: FilmAsset) in matches(asset) != excluded }
        }
        let remaining = phrases.filter { phrase in
            ![roll.name, roll.filmStock, roll.filmCamera, roll.filmLens, roll.rollNotes, roll.ratedISO.map { "ISO \($0)" },
              roll.processing?.sleeve, roll.processing?.developer, roll.processing?.process, roll.processing?.lab]
                .contains { $0?.localizedCaseInsensitiveContains(phrase) == true }
        }
        return { asset in
            tests.allSatisfy { $0(asset) } && remaining.allSatisfy { phrase in
                [asset.filename, asset.title, asset.caption, asset.record?.lens, asset.record?.text(.place), asset.record?.note, asset.record?.exposedAt,
                 asset.keywords?.joined(separator: " ")]
                    .contains { $0?.localizedCaseInsensitiveContains(phrase) == true }
            }
        }
    }
}
