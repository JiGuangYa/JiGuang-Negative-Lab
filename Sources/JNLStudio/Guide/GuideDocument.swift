import Foundation

/// A chapter of the manual, read from the small part of Markdown that
/// `docs/guide` uses. Everything else, HTML included, stays plain text, so
/// nothing in it can run or load anything.
package struct GuideChapter: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let title: String
    package let sections: [GuideSection]
}

package struct GuideSection: Codable, Equatable, Identifiable, Sendable {
    /// Unique within the manual; the same in every language.
    package let id: String
    package let title: String
    package let blocks: [GuideBlock]
}

package struct GuideBlock: Codable, Equatable, Sendable {
    package enum Kind: String, Codable, Sendable { case paragraph, bullets, numbers, table }
    package let kind: Kind
    /// One row for each item. Only tables have several cells, and their first
    /// row is the heading.
    package let rows: [[[GuideRun]]]
}

package struct GuideRun: Codable, Equatable, Sendable {
    package enum Style: String, Codable, Sendable { case strong, code }
    package let text: String
    package let style: Style?
    /// What `GuideTarget` reads. Other addresses are dropped.
    package let link: String?

    package init(_ text: String, style: Style? = nil, link: String? = nil) {
        self.text = text
        self.style = style
        self.link = link
    }
}

package enum GuideParser {
    /// `<!-- topic: dust -->` names the section whose heading comes next.
    package static func chapter(_ id: String, _ markdown: String) -> GuideChapter {
        var title = "", heading = "", topic = id, next: String?
        var sections: [GuideSection] = [], blocks: [GuideBlock] = [], lines: [String] = []

        func flush() {
            if let block = block(lines) { blocks.append(block) }
            lines = []
        }
        func close() {
            flush()
            guard !heading.isEmpty else { return }
            sections.append(GuideSection(id: topic, title: heading, blocks: blocks))
            blocks = []
        }
        for raw in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("<!--"), line.hasSuffix("-->") {
                flush()
                let note = line.dropFirst(4).dropLast(3).trimmingCharacters(in: .whitespaces)
                if note.hasPrefix("topic: ") { next = String(note.dropFirst(7)) }
            } else if line.hasPrefix("# ") || line.hasPrefix("## ") {
                close()
                let isChapter = line.hasPrefix("# ")
                heading = String(line.dropFirst(isChapter ? 2 : 3))
                if isChapter { title = heading }
                topic = next ?? (isChapter ? id : id + "-\(sections.count)")
                next = nil
            } else if line.isEmpty {
                flush()
            } else {
                // A list may stand right under the sentence that introduces it.
                if let last = lines.last, kind(of: last) != kind(of: line) { flush() }
                lines.append(line)
            }
        }
        close()
        return GuideChapter(id: id, title: title, sections: sections)
    }

    private static func kind(of line: String) -> GuideBlock.Kind {
        if line.hasPrefix("|") { return .table }
        if line.hasPrefix("- ") { return .bullets }
        return number(of: line) == nil ? .paragraph : .numbers
    }

    private static func number(of line: String) -> Int? {
        guard let dot = line.range(of: ". ") else { return nil }
        let digits = line[..<dot.lowerBound]
        guard !digits.isEmpty, digits.count <= 2, digits.allSatisfy(\.isNumber) else { return nil }
        return line.distance(from: line.startIndex, to: dot.upperBound)
    }

    private static func block(_ lines: [String]) -> GuideBlock? {
        guard let first = lines.first else { return nil }
        let kind = kind(of: first)
        switch kind {
        case .paragraph:
            return GuideBlock(kind: kind, rows: [[runs(lines.joined(separator: " "))]])
        case .bullets:
            return GuideBlock(kind: kind, rows: lines.map { [runs(String($0.dropFirst(2)))] })
        case .numbers:
            return GuideBlock(kind: kind, rows: lines.map { [runs(String($0.dropFirst(number(of: $0) ?? 0)))] })
        case .table:
            let rows = lines.map(cells).filter { row in !row.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } } }
            return GuideBlock(kind: kind, rows: rows.map { $0.map(runs) })
        }
    }

    /// `\|` is a bar inside a cell, which the shortcut table needs for `\`.
    private static func cells(_ line: String) -> [String] {
        var cells = [""], escaped = false
        for character in line.dropFirst() {
            if escaped {
                if character != "|" { cells[cells.count - 1].append("\\") }
                cells[cells.count - 1].append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if character == "|" {
                cells.append("")
            } else {
                cells[cells.count - 1].append(character)
            }
        }
        if escaped { cells[cells.count - 1].append("\\") }
        if cells.last?.allSatisfy(\.isWhitespace) == true { cells.removeLast() }
        return cells.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    package static func runs(_ text: String) -> [GuideRun] {
        var runs: [GuideRun] = [], plain = "", rest = Substring(text)
        func flush() {
            if !plain.isEmpty { runs.append(GuideRun(plain)) }
            plain = ""
        }
        while let character = rest.first {
            if character == "`", let end = rest.dropFirst().firstIndex(of: "`") {
                flush()
                runs.append(GuideRun(String(rest[rest.index(after: rest.startIndex)..<end]), style: .code))
                rest = rest[rest.index(after: end)...]
            } else if rest.hasPrefix("**"), let end = rest.dropFirst(2).range(of: "**") {
                flush()
                runs.append(GuideRun(String(rest.dropFirst(2)[..<end.lowerBound]), style: .strong))
                rest = rest[end.upperBound...]
            } else if character == "[", let middle = rest.range(of: "]("),
                      let end = rest[middle.upperBound...].firstIndex(of: ")") {
                flush()
                let label = String(rest[rest.index(after: rest.startIndex)..<middle.lowerBound])
                let target = GuideTarget(String(rest[middle.upperBound..<end]))
                runs.append(GuideRun(label, link: target?.link))
                rest = rest[rest.index(after: end)...]
            } else {
                plain.append(character)
                rest = rest.dropFirst()
            }
        }
        flush()
        return runs
    }
}

/// Where a link in the manual leads.
package enum GuideTarget: Equatable, Sendable {
    /// A chapter, or a section by its topic.
    case topic(String)
    case command(String)
    case panel(GuidePanel)
    case settings

    /// `app:command/convert`, `app:panel/dust`, `app:settings` and
    /// `10-dust.en.md`, the file of a chapter.
    package init?(_ link: String) {
        if link == "app:settings" { self = .settings; return }
        if link.hasPrefix("app:command/") { self = .command(String(link.dropFirst(12))); return }
        if link.hasPrefix("app:panel/") {
            guard let panel = GuidePanel(rawValue: String(link.dropFirst(10))) else { return nil }
            self = .panel(panel)
            return
        }
        if link.hasPrefix("topic:") { self = .topic(String(link.dropFirst(6))); return }
        let file = link.split(separator: "/").last.map(String.init) ?? link
        guard !link.contains(":"), file.hasSuffix(".md"), let id = file.split(separator: ".").first else { return nil }
        self = .topic(String(id))
    }

    package var link: String {
        switch self {
        case .topic(let id): "topic:" + id
        case .command(let id): "app:command/" + id
        case .panel(let panel): "app:panel/" + panel.rawValue
        case .settings: "app:settings"
        }
    }
}

/// A group of the inspector the manual can bring into view.
package enum GuidePanel: String, Codable, CaseIterable, Sendable {
    case conversion, stock, preset, snapshots, tone, whiteBalance, curve
    case mixer, grading, lut, monochrome, skin
    case local, dust
    case aperture, geometry, crop, sprockets, flatField
    case marks, words, record

    package var tab: InspectorTab {
        switch self {
        case .conversion, .stock, .preset, .snapshots, .tone, .whiteBalance, .curve: .develop
        case .mixer, .grading, .lut, .monochrome, .skin: .color
        case .local, .dust: .local
        case .aperture, .geometry, .crop, .sprockets, .flatField: .frame
        case .marks, .words, .record: .info
        }
    }

    /// The group that may be folded.
    package var section: String? {
        switch self {
        case .tone, .whiteBalance, .curve, .mixer, .grading, .lut, .monochrome, .local, .dust: rawValue
        default: nil
        }
    }

    /// What the question mark beside the group opens.
    package var topic: String? {
        switch self {
        case .conversion: "base"
        case .whiteBalance: "grey"
        case .monochrome: "grades"
        case .local: "burning"
        case .dust: "dust"
        case .aperture: "frame"
        case .geometry: "straighten"
        case .flatField: "flat-field"
        default: nil
        }
    }
}
