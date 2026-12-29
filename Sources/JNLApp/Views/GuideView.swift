import AppKit
import JNLStudio
import SwiftUI

/// The manual: chapters on the left, one of them on the right. Everything is
/// drawn from the parsed text, so it needs no network and runs nothing.
// jnl-feature: shell.guide
struct GuideView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    /// The section one stands in: a chapter begins with its own.
    @SceneStorage("JNLGuideTopic") private var topic = "00-start-here"
    @State private var query = ""
    @State private var jump = 0
    /// Why the link just used shows nothing
    @State private var notice: String?

    private let chapters = Guide.chapters(Guide.language)

    var body: some View {
        let matches = Guide.search(query, in: chapters)
        let place = Guide.place(of: topic, in: chapters)
            ?? (topic == "00-start-here" ? Guide.place(of: "00-start-here", in: chapters) : nil)
        NavigationSplitView {
            // jnl-feature: guide.chapters
            List(selection: Binding(get: { query.isEmpty ? place?.chapter.id : topic }, set: { if let id = $0 { open(id) } })) {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    ForEach(chapters) { Text($0.title).tag($0.id) }
                } else {
                    // jnl-feature: guide.search
                    Section(L10n.catalogueTitle("windows.guide.results", fallback: "搜索结果")) {
                        ForEach(matches) { match in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.section.title)
                                Text(match.excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                            .tag(match.section.id)
                        }
                    }
                }
            }
            .overlay {
                if !query.trimmingCharacters(in: .whitespaces).isEmpty, matches.isEmpty {
                    ContentUnavailableView(L10n.catalogueTitle("windows.guide.none", fallback: "没有找到"), systemImage: "magnifyingglass",
                                           description: Text(L10n.catalogueTitle("windows.guide.noneHint", fallback: "换一个词再试试，或者看看“照片不对劲”。")))
                }
            }
            .sidebarText()
            .navigationSplitViewColumnWidth(min: CGFloat(200).withText, ideal: CGFloat(230).withText, max: CGFloat(320).withText)
        } detail: {
            if let place {
                page(place.chapter, at: place.section.id)
                    .safeAreaInset(edge: .bottom) {
                        if let notice {
                            Label(notice, systemImage: "info.circle")
                                .padding(EdgeInsets(top: 9, leading: 14, bottom: 9, trailing: 14))
                                .glassEffect(.regular, in: .capsule)
                                .padding(12)
                        }
                    }
            } else {
                ContentUnavailableView(
                    L10n.catalogueTitle("windows.guide.missing", fallback: "找不到这一章"),
                    systemImage: "book.closed",
                    description: Text(L10n.catalogueTitle("windows.guide.missingHint", fallback: "请选择左侧的章节。"))
                )
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: Text(L10n.catalogueTitle("windows.guide.search", fallback: "搜索手册")))
        .navigationTitle(place?.chapter.title ?? "")
        .environment(\.openURL, OpenURLAction { url in
            if let target = GuideTarget(url.absoluteString.removingPercentEncoding ?? "") { follow(target) }
            return .handled
        })
        .onChange(of: store.guideRequest, initial: true) {
            guard let wanted = store.guideTopic else { return }
            store.guideTopic = nil
            query = ""
            open(wanted)
        }
        .textControlSize(.regular)
    }

    private func open(_ id: String) {
        notice = nil
        topic = id
        jump += 1
    }

    // jnl-feature: guide.show
    private func follow(_ target: GuideTarget) {
        notice = nil
        switch target {
        case .topic(let id): open(id)
        case .settings: openSettings()
        case .command("shortcuts"): openWindow(id: "shortcuts")
        // What the link means lies under an open sheet, whose settings stay.
        case _ where NSApp.windows.contains { $0.attachedSheet != nil }:
            say(L10n.catalogueTitle("windows.guide.sheetFirst", fallback: "先关闭打开的对话框，再点一次"))
        case .command:
            store.showFromGuide(target)
            // The main window, which says why, may be covered by this one.
            if !store.showsCommandPalette { say(store.statusNotice.text) }
        case .panel: store.showFromGuide(target)
        }
    }

    private func say(_ text: String) {
        notice = text
        AccessibilityNotification.Announcement(text).post()
    }

    private func page(_ chapter: GuideChapter, at section: String) -> some View {
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // jnl-feature: automation.cli
                    ForEach(chapter.sections) { part in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(part.title)
                                .font(part.id == chapter.sections.first?.id ? .title.bold() : .title3.weight(.semibold))
                                .accessibilityAddTraits(.isHeader)
                            ForEach(part.blocks.indices, id: \.self) { GuideBlockView(block: part.blocks[$0]) }
                        }
                        .id(part.id)
                    }
                }
                .frame(maxWidth: CGFloat(620).withText, alignment: .leading)
                .padding(28)
                .frame(maxWidth: .infinity)
            }
            .task(id: jump) {
                // A chapter that was just chosen has to be laid out first.
                try? await Task.sleep(for: .milliseconds(60))
                if !Task.isCancelled { reader.scrollTo(section, anchor: .top) }
            }
            .id(chapter.id)
        }
    }
}

private struct GuideBlockView: View {
    let block: GuideBlock

    var body: some View {
        switch block.kind {
        case .paragraph: text(block.rows[0][0])
        case .bullets, .numbers:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(block.rows.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(block.kind == .numbers ? "\(index + 1)." : "•")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .frame(minWidth: CGFloat(16).withText, alignment: .trailing)
                            .accessibilityHidden(block.kind == .bullets)
                        text(block.rows[index][0])
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        case .table:
            // The keys of the other platform would only be in the way.
            let columns = block.rows[0].indices.filter { block.rows[0][$0].map(\.text).joined() != "Windows" }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 24, verticalSpacing: 7) {
                ForEach(block.rows.indices, id: \.self) { row in
                    GridRow {
                        ForEach(columns.filter { block.rows[row].indices.contains($0) }, id: \.self) { column in
                            text(block.rows[row][column]).fontWeight(row == 0 ? .semibold : nil)
                        }
                    }
                    if row < block.rows.count - 1 { Divider() }
                }
            }
            .padding(14)
            .jnlPanel()
        }
    }

    private func text(_ runs: [GuideRun]) -> some View {
        Text(runs.reduce(into: AttributedString()) { $0 += attributed($1) })
            .font(.body)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }

    private func attributed(_ run: GuideRun) -> AttributedString {
        var text = AttributedString(run.text)
        switch run.style {
        case .strong: text.inlinePresentationIntent = .stronglyEmphasized
        case .code: text.inlinePresentationIntent = .code
        case nil: break
        }
        if let link = run.link { text.link = URL(string: link) }
        return text
    }
}

/// The question mark beside a group of controls or in a sheet.
// jnl-feature: guide.help
struct GuideButton: View {
    @Environment(LibraryStore.self) private var store
    let topic: String

    init(_ topic: String) { self.topic = topic }

    var body: some View {
        let title = L10n.catalogueTitle("windows.guide.help", fallback: "在手册中查看")
        Button { store.openGuide(topic) } label: {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // One may read about what cannot be used now.
        .environment(\.isEnabled, true)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The main window follows the links of the manual.
struct GuideLinks: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let window: NSWindow?
    @Binding var inspector: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: store.guideRequest) { openWindow(id: "guide") }
            .onChange(of: store.guideReveal) { _, reveal in
                guard reveal != nil else { return }
                inspector = true
                window?.makeKeyAndOrderFront(nil)
            }
            .onChange(of: store.showsCommandPalette) { _, shown in
                if shown, !store.paletteText.isEmpty { window?.makeKeyAndOrderFront(nil) }
            }
    }
}

extension View {
    /// Lets the manual scroll to a group of the inspector and marks it briefly.
    func guidePanel(_ panel: GuidePanel, _ revealed: GuideReveal?) -> some View {
        modifier(GuidePanelMark(isWanted: revealed?.panel == panel, request: revealed)).id(panel)
    }
}

private struct GuidePanelMark: ViewModifier {
    let isWanted: Bool
    let request: GuideReveal?
    @State private var isMarked = false

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(AppTheme.selectedFill)
                    .padding(-7)
                    .opacity(isMarked ? 1 : 0)
            }
            .task(id: isWanted ? request : nil) {
                guard isWanted else { return isMarked = false }
                isMarked = true
                try? await Task.sleep(for: .seconds(1.6))
                withAnimation(.easeOut(duration: 0.5)) { isMarked = false }
            }
    }
}
