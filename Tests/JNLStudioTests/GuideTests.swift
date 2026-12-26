import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct GuideTests {
    private func links(_ chapters: [GuideChapter]) -> [(run: GuideRun, target: GuideTarget, chapter: String)] {
        chapters.flatMap { chapter in
            chapter.sections.flatMap(\.blocks).flatMap(\.rows).joined().joined().compactMap { run in
                run.link.flatMap(GuideTarget.init).map { (run, $0, chapter.id) }
            }
        }
    }

    private func titles(_ language: String) throws -> String {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Support/Localization").standardizedFileURL
        return try String(contentsOf: folder.appendingPathComponent("\(language).lproj/Localizable.strings"), encoding: .utf8)
    }

    private func localizedValues(_ language: String) throws -> Set<String> {
        try titles(language).split(whereSeparator: \.isNewline).compactMap { line in
            guard let start = line.range(of: " = \""), line.hasSuffix("\";") else { return nil }
            return String(line[start.upperBound..<line.index(line.endIndex, offsetBy: -2)])
        }.reduce(into: Set<String>()) { $0.insert($1) }
    }

    private func quoted(_ text: String) -> [String] {
        let expression = try! NSRegularExpression(pattern: #"“([^”]+)”|"([^"\n]+)""#)
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return expression.matches(in: text, range: range).compactMap { match in
            for index in 1...2 where match.range(at: index).location != NSNotFound {
                return (text as NSString).substring(with: match.range(at: index))
            }
            return nil
        }
    }

    @Test func markdownBecomesBlocksAndNothingElse() {
        let chapter = GuideParser.chapter("x", """
        # Title
        One **bold** line
        goes on.
        - a `Q`
        - [b](app:panel/dust) <script>alert(1)</script>

        <!-- topic: keys -->
        ## Keys
        1. first
        2. [web](https://example.com/a.md) and [file](javascript:alert)
        <!-- table: x -->
        | A | B |
        | --- | --- |
        | `\\` | \\| [ |
        <!-- end -->
        """)
        #expect(chapter.title == "Title" && chapter.sections.map(\.id) == ["x", "keys"])
        let first = chapter.sections[0].blocks
        #expect(first.map(\.kind) == [.paragraph, .bullets])
        #expect(first[0].rows == [[[GuideRun("One "), GuideRun("bold", style: .strong), GuideRun(" line goes on.")]]])
        // HTML stays text.
        #expect(first[1].rows[1][0] == [GuideRun("b", link: "app:panel/dust"), GuideRun(" <script>alert(1)</script>")])
        let second = chapter.sections[1].blocks
        #expect(second.map(\.kind) == [.numbers, .table])
        #expect(second[0].rows[1][0].allSatisfy { $0.link == nil })
        #expect(second[1].rows.count == 2 && second[1].rows[1] == [[GuideRun("\\", style: .code)], [GuideRun("| [")]])
        #expect(GuideParser.chapter("empty", "").sections.isEmpty)
        #expect(GuideParser.runs("[open ** `").map(\.text).joined() == "[open ** `")
    }

    @Test func bothLanguagesHaveTheSameChapters() {
        #expect(Guide.chinese.count == 20 && Guide.chinese.map(\.id) == Guide.english.map(\.id))
        for (chinese, english) in zip(Guide.chinese, Guide.english) {
            #expect(!chinese.title.isEmpty && !english.title.isEmpty)
            #expect(chinese.sections.map(\.id) == english.sections.map(\.id), "\(chinese.id)")
            #expect(chinese.sections.dropFirst().allSatisfy { !$0.blocks.isEmpty })
        }
        let topics = Guide.chinese.flatMap(\.sections).map(\.id)
        #expect(Set(topics).count == topics.count)
    }

    /// A link says the name of what it shows, as the menus do.
    @Test func quotedControlsAreLocalizationValues() throws {
        // These are example album names, not controls. Every other quoted
        // name in the chapters must be a visible string from its catalogue.
        let examples = Set(["Kyoto", "To print", "Place/Kyoto", "京都", "准备放大", "地点/京都"])
        for (language, chapters) in [("zh-Hans", Guide.chinese), ("en", Guide.english)] {
            let values = try localizedValues(language)
            let names = chapters.flatMap { chapter in chapter.sections.flatMap { section in
                section.blocks.flatMap { block in block.rows.flatMap { row in row.compactMap { cell in cell.map(\.text).joined() } } }
            } }.flatMap(quoted).filter { !examples.contains($0) }
            #expect(Set(names).subtracting(values).isEmpty, "\(language): \(Set(names).subtracting(values))")
        }
    }

    @Test func languageFallbacksArePredictable() {
        #expect(Guide.language(for: "zh-Hant") == "zh-Hans")
        #expect(Guide.language(for: "en-GB") == "en")
        #expect(Guide.language(for: "fr") == "en")
        #expect(Guide.language(for: nil) == "en")
    }

    @Test func linksLeadSomewhereAndUseTheNamesOfTheInterface() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let commands = Dictionary(library.store.commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func ids(_ items: [StudioMenu.Item]) -> [String] {
            items.flatMap { item -> [String] in
                switch item {
                case .command(let command), .roll(let command): [command.id]
                case .submenu(_, let sections): ids(Array(sections.joined()))
                case .choices: []
                }
            }
        }
        let inMenus = Set(StudioMenu.all.flatMap { ids(Array($0.sections.joined())) })
        for (language, chapters) in [("zh-Hans", Guide.chinese), ("en", Guide.english)] {
            let table = try titles(language)
            for link in links(chapters) {
                switch link.target {
                case .topic(let topic):
                    #expect(Guide.place(of: topic, in: chapters) != nil, "\(link.chapter): \(topic)")
                case .command(let id):
                    let command = try #require(commands[id], "\(link.chapter): \(id)")
                    #expect(inMenus.contains(id), "\(link.chapter): \(id)")
                    let entry = "\"\(command.titleKey)\" = \"\(link.run.text)"
                    #expect(table.contains(entry + "\";") || table.contains(entry + "…\";"), "\(language) \(link.chapter): \(link.run.text)")
                case .panel, .settings: break
                }
            }
        }
        // Every group of the inspector the manual can show is mentioned.
        #expect(links(Guide.chinese).map(\.target).filter { if case .panel = $0 { true } else { false } }.count > 15)
        #expect(links(Guide.chinese).map(\.target.link).sorted() == links(Guide.english).map(\.target.link).sorted())
        for panel in GuidePanel.allCases {
            if let topic = panel.topic { #expect(Guide.place(of: topic, in: Guide.chinese) != nil, "\(panel)") }
        }
        for topic in ["export", "contact-sheet", "tether", "strips", "fixed-dust", "match"] {
            #expect(Guide.place(of: topic, in: Guide.english)?.section.id == topic)
        }
    }

    /// `node scripts/generate-bridge.mjs` writes both; its check runs with the
    /// others. This finds a table that was changed by hand.
    @Test func tablesComeFromTheSharedLists() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let table = try titles("en")
        let tables = Guide.tables(library.store, language: "en") { key in
            guard let start = table.range(of: "\"\(key)\" = \""), let end = table[start.upperBound...].range(of: "\";") else { return key }
            return table[start.upperBound..<end.lowerBound].replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
        }
        for chapter in GuideText.english {
            let text = chapter.text.replacingOccurrences(of: "\r\n", with: "\n")
            #expect(try Guide.filled(text, with: tables) == text, "\(chapter.id)")
        }
        #expect(throws: (any Error).self) { try Guide.filled("<!-- table: nothing -->\n<!-- end -->", with: tables) }
    }

    @Test func searchFindsTitlesFirstAndNeedsEveryWord() {
        let found = Guide.search("褪色", in: Guide.chinese)
        #expect(found.first?.section.id == "faded" && found.count > 1)
        #expect(found.allSatisfy { !$0.excerpt.isEmpty })
        #expect(Guide.search("BANDING flicker", in: Guide.english).isEmpty)
        #expect(Guide.search(" Flickering  LIGHT ", in: Guide.english).contains { $0.section.id == "bands" })
        #expect(Guide.search("  ", in: Guide.english).isEmpty && Guide.search("zzzz", in: Guide.english).isEmpty)
    }

    @Test func linksShowWithoutChangingAnything() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, before = store.rolls
        let request = store.guideRequest
        #expect(store.perform(.guide) && store.guideRequest == request + 1 && store.guideTopic == nil)
        store.openGuide("dust")
        #expect(store.guideTopic == "dust")

        store.foldedSections = [.dust, .tone]
        store.routeShortcut("h")
        store.showFromGuide(.panel(.dust))
        let first = try #require(store.guideReveal)
        #expect(first.panel == .dust && first.panel.tab == .local && store.foldedSections == [.tone] && !store.isPhotoOnly)
        // The same group again is a new request.
        store.showFromGuide(.panel(.dust))
        #expect(store.guideReveal != first)

        store.showFromGuide(.command("exportSelection"))
        #expect(store.showsCommandPalette && store.paletteText == store.title(for: .exportSelection))
        #expect(store.paletteRows(matching: store.paletteText).contains { row in
            if case .command(let action) = row.content { action.command == .exportSelection } else { false }
        })
        store.showsCommandPalette = false
        #expect(store.paletteText.isEmpty)

        // What cannot run now says why and opens nothing.
        #expect(!store.canPerform(.undo))
        store.showFromGuide(.command("undo"))
        #expect(!store.showsCommandPalette && !store.statusNotice.text.isEmpty)
        store.showFromGuide(.command("palette"))
        #expect(store.showsCommandPalette && store.paletteText.isEmpty)
        #expect(store.rolls == before)
    }
}
