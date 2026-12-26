import JNLStudio
import SwiftUI

// jnl-feature: shell.palette
struct CommandPalette: View {
    @Environment(LibraryStore.self) private var store
    @Environment(UpdateController.self) private var updater
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool
    let inspector: Bool
    let filmstrip: Bool
    let select: (PaletteRow) -> Void

    var body: some View {
        let rows = store.paletteRows(matching: query, updatesEnabled: updater.canCheck,
                                     inspector: inspector, filmstrip: filmstrip)
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.catalogueTitle("command.palette", fallback: "命令面板"), text: $query,
                          prompt: Text(L10n.catalogueTitle("windows.palette.prompt", fallback: "命令、胶卷、相簿、预设")))
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onSubmit { if rows.indices.contains(index) { choose(rows[index]) } }
                    .onKeyPress(.downArrow) {
                        index = max(0, min(rows.count - 1, index + 1))
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        index = max(0, index - 1)
                        return .handled
                    }
            }
            .font(.title3)
            .padding(8)
            Divider()
            if rows.isEmpty {
                Text(L10n.catalogueTitle("windows.palette.none", fallback: "没有找到"))
                    .foregroundStyle(.secondary).padding()
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                                // jnl-feature: shell.palette-places
                                if i == 0 || rows[i - 1].group != row.group {
                                    Text(row.group.title)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 8)
                                        .padding(.top, i == 0 ? 2 : 10)
                                        .accessibilityAddTraits(.isHeader)
                                }
                                rowButton(row, isCurrent: i == index)
                            }
                        }
                    }
                    .onChange(of: index) { _, index in
                        // The first row brings the title of its group along.
                        if rows.indices.contains(index) { proxy.scrollTo(rows[index].id, anchor: index == 0 ? .bottom : nil) }
                    }
                }
            }
        }
        .padding()
        .frame(width: CGFloat(580).withText, height: 440)
        .onAppear { focused = true }
        .onExitCommand { store.showsCommandPalette = false }
    }

    private func refusal(of row: PaletteRow) -> String? {
        guard case .place(let place) = row.content else { return nil }
        return store.refusal(of: place.target)?.text
    }

    private func choose(_ row: PaletteRow) {
        if refusal(of: row) == nil { select(row) }
    }

    private func rowButton(_ row: PaletteRow, isCurrent: Bool) -> some View {
        let refusal = refusal(of: row)
        return Button { choose(row) } label: {
            HStack {
                Image(systemName: symbol(of: row)).foregroundStyle(.secondary).frame(width: 20)
                switch row.content {
                case .command(let action):
                    Text(action.title)
                    Spacer()
                    Text(action.path).foregroundStyle(.secondary)
                    if let shortcut = action.shortcut {
                        Text(shortcut.display).monospaced().frame(minWidth: CGFloat(46).withText, alignment: .trailing)
                    }
                case .place(let place):
                    Text(place.title).layoutPriority(1)
                    Spacer()
                    Text(refusal ?? place.detail).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .padding(8)
            .background(.selection.opacity(isCurrent ? 0.35 : 0), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            if case .place(let place) = row.content, place.target == .keyword {
                Button("重命名关键词") { store.renameKeywordWithPrompt(place.title) }
                    .keyboardShortcut("r")
                Button("删除关键词", role: .destructive) { store.deleteKeyword(place.title) }
            }
        }
        .disabled(refusal != nil)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func symbol(of row: PaletteRow) -> String {
        guard case .place(let place) = row.content else { return "command" }
        return switch place.target {
        case .roll: "film.stack"
        case .album: LibrarySection.smartAlbum.symbol
        case .preset: "slider.horizontal.3"
        case .stock: "film"
        case .keyword: "tag"
        }
    }
}

extension ShortcutSpec {
    var display: String {
        guard hasKey else { return L10n.catalogueTitle("shortcut.none", fallback: "未设置") }
        var value = ""
        if modifiers.contains(.control) { value += "⌃" }
        if modifiers.contains(.option) { value += "⌥" }
        if modifiers.contains(.shift) { value += "⇧" }
        if modifiers.contains(.command) { value += "⌘" }
        let glyphs = ["left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "delete": "⌫", "escape": "⎋"]
        return value + (glyphs[key] ?? key.uppercased())
    }
}
