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
    let select: (MenuAction) -> Void

    var body: some View {
        let actions = store.menuActions(matching: query, updatesEnabled: updater.canCheck,
                                        inspector: inspector, filmstrip: filmstrip)
        let first = max(0, min(index - 6, actions.count - 7))
        VStack(spacing: 6) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(L10n.catalogueTitle("command.palette", fallback: "命令面板"), text: $query)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onSubmit { if actions.indices.contains(index) { select(actions[index]) } }
                    .onKeyPress(.downArrow) {
                        index = max(0, min(actions.count - 1, index + 1))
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
            if actions.isEmpty {
                Text(L10n.catalogueTitle("windows.noCommands", fallback: "未找到匹配的命令"))
                    .foregroundStyle(.secondary).padding()
            }
            ForEach(first..<min(actions.count, first + 7), id: \.self) { i in
                let action = actions[i]
                Button { select(action) } label: {
                    HStack {
                        Text(action.title)
                        Spacer()
                        Text(action.path).foregroundStyle(.secondary)
                        if let shortcut = action.shortcut {
                            Text(shortcut.display).monospaced().frame(minWidth: 46, alignment: .trailing)
                        }
                    }
                    .lineLimit(1)
                    .padding(8)
                    .background(.selection.opacity(i == index ? 0.35 : 0), in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .frame(width: 540, height: 362)
        .onAppear { focused = true }
        .onExitCommand { store.showsCommandPalette = false }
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
