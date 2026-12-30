import Foundation
import JNLCore

/// The manual inside the app. Both platforms show the chapters `docs/guide`
/// holds; `scripts/generate-bridge.mjs` copies them into `GuideText.swift`.
package enum Guide {
    package static let languages = ["zh-Hans", "en", "zh-Hant", "ja"]

    package static var language: String {
        InterfaceLanguage(identifier: Bundle.main.preferredLocalizations.first ?? "")?.rawValue ?? "en"
    }

    /// The complete manual used for chapters without their own translation.
    package static func language(for preferred: String?) -> String {
        guard let preferred else { return "en" }
        if preferred.hasPrefix("zh") { return "zh-Hans" }
        return "en"
    }

    package static let chinese = GuideText.chinese.map { GuideParser.chapter($0.id, $0.text) }
    package static let english = GuideText.english.map { GuideParser.chapter($0.id, $0.text) }

    private static let traditional = localized(GuideText.traditional, over: chinese)
    private static let japanese = localized(GuideText.japanese, over: english)

    private static func localized(_ translations: [GuideText.Chapter], over base: [GuideChapter]) -> [GuideChapter] {
        base.map { chapter in
            guard let source = translations.first(where: { $0.id == chapter.id }) else { return chapter }
            return GuideParser.chapter(source.id, source.text)
        }
    }

    package static func chapters(_ language: String) -> [GuideChapter] {
        switch language {
        case "zh-Hant": traditional
        case "ja": japanese
        default: Self.language(for: language) == "en" ? english : chinese
        }
    }

    /// Where a chapter or a topic stands.
    package static func place(of topic: String, in chapters: [GuideChapter]) -> (chapter: GuideChapter, section: GuideSection)? {
        for chapter in chapters {
            if chapter.id == topic, let first = chapter.sections.first { return (chapter, first) }
            if let section = chapter.sections.first(where: { $0.id == topic }) { return (chapter, section) }
        }
        return nil
    }

    // MARK: Search

    package struct Match: Equatable, Identifiable, Sendable {
        package let chapter: String
        package let section: GuideSection
        /// The part of the text around the first word found there.
        package let excerpt: String
        package var id: String { section.id }
    }

    /// Sections that hold every word, those with one in the title first. The
    /// web interface searches in the same way, in `manual.ts`.
    package static func search(_ query: String, in chapters: [GuideChapter]) -> [Match] {
        let words = folded(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var titled: [Match] = [], others: [Match] = []
        for chapter in chapters {
            for section in chapter.sections {
                let title = folded(chapter.title + " " + section.title), lines = section.blocks.flatMap(plain)
                let text = folded(lines.joined(separator: " "))
                guard words.allSatisfy({ title.contains($0) || text.contains($0) }) else { continue }
                let line = lines.first { line in words.contains { folded(line).contains($0) } } ?? lines.first ?? ""
                let match = Match(chapter: chapter.title, section: section, excerpt: line)
                if words.contains(where: { folded(section.title).contains($0) }) { titled.append(match) } else { others.append(match) }
            }
        }
        return titled + others
    }

    /// One line for each item or row.
    private static func plain(_ block: GuideBlock) -> [String] {
        block.rows.map { row in row.map { $0.map(\.text).joined() }.joined(separator: " · ") }
    }

    private static func folded(_ text: String) -> String { String(PaletteSearch.folded(text)) }

    // MARK: Tables

    /// The tables of the manual, written from the same lists the interface is
    /// made of. The generator puts them into the Markdown.
    @MainActor
    package static func tables(_ store: LibraryStore, language: String, title: (String) -> String) -> [String: String] {
        let isEnglish = language == "en"
        func say(_ chinese: String, _ english: String) -> String { isEnglish ? english : chinese }
        func table(_ rows: [[String]]) -> String {
            var lines = rows.map { "| " + $0.joined(separator: " | ") + " |" }
            lines.insert("|" + String(repeating: " --- |", count: rows[0].count), at: 1)
            return lines.joined(separator: "\n")
        }
        func keys(_ specs: [ShortcutSpec]) -> String {
            var rows: [[String]] = [[say("操作", "Action"), "macOS", "Windows"]]
            for spec in specs where spec.hasKey {
                var name = title(spec.speedEdit.map { "inspector.\($0.rawValue)" } ?? spec.command.titleKey)
                switch spec.command {
                case .rate(let rating): name += " \(rating)"
                case .label(let label): name += say("：", ": ") + title("windows.label\(label.rawValue)")
                default: break
                }
                let isRange = spec.scope == .workspace && spec.modifiers == [.shift]
                if isRange { name += say("（扩展选择）", " (extend the selection)") }
                rows.append([name, code(spec.display), code(windows(spec))])
            }
            return table(rows)
        }
        let ranges = say("至", "to"), edges = ExportRecipe.longEdgeRange
        var limits: [[String]] = [[say("项目", "Item"), say("限制", "Limit")]]
        limits.append([say("每张照片的除尘点", "Dust spots on a photo"), String(HealSpot.maximumCount)])
        limits.append([say("每张照片的局部蒙版", "Local masks on a photo"), String(RadialLocalAdjustment.maximumCount)])
        limits.append([say("一个蒙版的组成部分", "Parts of one mask"), String(MaskComponent.limit)])
        limits.append([say("每张照片的显影快照", "Snapshots of a photo"), String(DevelopmentSnapshot.maximumCount)])
        limits.append([say("一条色调曲线的节点", "Points on a tone curve"), String(ToneCurve.maximumPoints)])
        limits.append([say("密度计取样点", "Densitometer spots"), String(LibraryStore.maximumDensitometerSpots)])
        limits.append([say("智能相簿的条件", "Rules of a smart album"), String(SmartAlbum.ruleLimit)])
        limits.append([say("一条底片分出的画格", "Frames cut from one strip"),
                       "\(StudioOptions.stripCounts.first ?? 0) \(ranges) \(StudioOptions.stripCounts.last ?? 0)"])
        limits.append([say("导出长边（像素）", "Long edge of an export (pixels)"), "\(edges.lowerBound) \(ranges) \(edges.upperBound)"])
        let export: [[String]] = [
            [say("选项", "Option"), say("可选", "Choices")],
            [say("格式", "Format"), StudioOptions.formats.map { $0.rawValue.uppercased() }.joined(separator: ", ")],
            [say("位深", "Bit depth"), StudioOptions.bitDepths.map { String($0.rawValue) }.joined(separator: ", ")],
            [say("色彩空间", "Colour space"), StudioOptions.colorSpaces.map { title("windows." + $0.rawValue) }.joined(separator: ", ")],
            [say("冲印分辨率（dpi）", "Print resolution (dpi)"), StudioOptions.printResolutions.map { "\($0)" }.joined(separator: ", ")],
        ]
        let browsing = ShortcutSpec.workspace.filter { $0.scope == .workspace }
        return [
            "menu-keys": keys(ShortcutSpec.menu), "browse-keys": keys(browsing),
            "hold-keys": keys(ShortcutSpec.speedEdit),
            "tool-keys": keys(ShortcutSpec.workspace.filter { $0.scope == .crop || $0.scope == .heal }),
            "printer-keys": keys(ShortcutSpec.workspace.filter { $0.scope == .printer }),
            "lightbox-keys": keys(ShortcutSpec.workspace.filter { $0.scope == .lightbox }),
            "limits": table(limits), "export": table(export),
        ]
    }

    private static func code(_ key: String) -> String { "`" + key + "`" }

    private static func windows(_ spec: ShortcutSpec) -> String {
        let names = ["left": "←", "right": "→", "up": "↑", "down": "↓", "escape": "Esc", "return": "Enter", "delete": "Delete",
                     "home": "Home", "end": "End", "pageup": "Page Up", "pagedown": "Page Down"]
        var parts: [String] = []
        if spec.modifiers.contains(.command) { parts.append("Ctrl") }
        // As in the web interface: macOS has one modifier more.
        if spec.modifiers.contains(.option) || spec.modifiers.contains(.control) { parts.append("Alt") }
        if spec.modifiers.contains(.shift) { parts.append("Shift") }
        parts.append(names[spec.key] ?? spec.key.uppercased())
        return parts.joined(separator: "+")
    }

    /// Fills everything between `<!-- table: name -->` and `<!-- end -->`.
    package static func filled(_ markdown: String, with tables: [String: String]) throws -> String {
        var result = "", rest = Substring(markdown)
        while let start = rest.range(of: "<!-- table: ") {
            guard let mark = rest[start.upperBound...].range(of: " -->"),
                  let end = rest[mark.upperBound...].range(of: "<!-- end -->"),
                  let table = tables[String(rest[start.upperBound..<mark.lowerBound])] else {
                throw CocoaError(.formatting)
            }
            result += rest[..<mark.upperBound] + "\n" + table + "\n<!-- end -->"
            rest = rest[end.upperBound...]
        }
        return result + rest
    }
}

/// The inspector group the manual asked for. The inspector takes it, opened
/// for it if need be. The identifier tells two requests for one group apart.
package struct GuideReveal: Equatable, Sendable {
    package let panel: GuidePanel
    let id = UUID()
}

package extension LibraryStore {
    /// Opens the manual, at a topic or where it was left.
    func openGuide(_ topic: String? = nil) {
        guideTopic = topic
        guideRequest += 1
    }

    /// Brings what a link of the manual means into view. It changes no photo:
    /// a command is looked up in the palette, where Return runs it.
    func showFromGuide(_ target: GuideTarget) {
        switch target {
        case .topic(let topic): openGuide(topic)
        case .settings: break // Host UI
        case .panel(let panel):
            closeForGuide()
            if let name = panel.section, let section = DevelopmentSection(rawValue: name) { foldedSections.remove(section) }
            guideReveal = GuideReveal(panel: panel)
        case .command(let id):
            closeForGuide()
            if id == StudioCommand.palette.id {
                showsCommandPalette = true
            } else if let row = menuActions(matching: "").first(where: { $0.command.id == id }) {
                paletteText = row.title
                showsCommandPalette = true
            } else if let command = commands.first(where: { $0.id == id }) {
                statusNotice = refusal(of: command) ?? StudioMessage("studio.guideUnavailable", "“%@”现在还不能使用", title(for: command))
            }
        }
    }

    private func closeForGuide() {
        if lightbox != nil { closeLightbox() }
        endPhotoOnly()
    }
}
