import JNLStudio
import SwiftUI

/// The offline guide is bundled from docs/guide at build time. It uses
/// Foundation's Markdown parser, which produces attributed text and does not
/// execute links, scripts or remote content.
// jnl-feature: shell.help
struct GuideView: View {
    @Environment(LibraryStore.self) private var store
    @State private var query = ""
    @State private var selectedID = GuideContent.chinese.first?.id

    private var chapters: [GuideChapter] {
        Locale.current.language.languageCode?.identifier == "en" ? GuideContent.english : GuideContent.chinese
    }

    private var filtered: [GuideChapter] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return chapters }
        return chapters.filter { $0.title.localizedCaseInsensitiveContains(text) || $0.body.localizedCaseInsensitiveContains(text) }
    }

    private var selected: GuideChapter? {
        filtered.first { $0.id == selectedID } ?? filtered.first
    }

    var body: some View {
        HStack(spacing: 0) {
            List(filtered, selection: $selectedID) { chapter in
                Text(chapter.title)
                    .tag(chapter.id)
                    .accessibilityLabel(chapter.title)
            }
            .listStyle(.sidebar)
            .frame(minWidth: 210, idealWidth: 250, maxWidth: 300)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let selected {
                        Text(markdown: selected.body)
                            .textSelection(.enabled)
                        if let command = command(for: selected.id) {
                            Button(L10n.catalogueTitle("windows.guide.show", fallback: "在应用中显示")) {
                                store.perform(command, source: .menu)
                            }
                            .buttonStyle(.borderedProminent)
                            .help(L10n.catalogueTitle("windows.guide.showHelp", fallback: "打开本章提到的面板或工具"))
                        }
                    } else {
                        ContentUnavailableView(
                            L10n.catalogueTitle("windows.guide.noResults", fallback: "没有找到章节"),
                            systemImage: "book.closed",
                            description: Text(L10n.catalogueTitle("windows.guide.noResultsDetail", fallback: "换一个词再试一次"))
                        )
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(28)
            }
        }
        .searchable(text: $query, placement: .toolbar,
                    prompt: Text(L10n.catalogueTitle("windows.guide.search", fallback: "搜索章节")))
        .onAppear {
            if selectedID == nil { selectedID = chapters.first?.id }
        }
        .onChange(of: query) { _, _ in
            if selected == nil { selectedID = filtered.first?.id }
        }
    }

    private func command(for id: String) -> StudioCommand? {
        switch id {
        case "03-import": .importPhotos
        case "04-frame-crop": .fitFrame
        case "05-negative": .convert
        case "06-colour-balance": .neutralBalance
        case "07-printing-tools": .testStrip
        case "08-black-and-white": .treatAsBlackAndWhite
        case "09-slides": .treatAsSlide
        case "10-dust": .heal
        case "14-export-recipes": .exportSelection
        case "15-contact-sheets": .contactSheet
        case "16-tethering": .tether
        case "17-backup-moving": .settings
        case "18-keyboard": .shortcuts
        default: nil
        }
    }
}

private extension Text {
    init(markdown: String) {
        if let attributed = try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .full)) {
            self.init(attributed)
        } else {
            self.init(markdown)
        }
    }
}
