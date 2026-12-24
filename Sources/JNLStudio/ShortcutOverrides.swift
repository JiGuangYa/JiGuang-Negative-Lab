import Foundation

package struct ShortcutBinding: Codable, Equatable, Sendable {
    package let key: String
    package let modifiers: Int

    package init(key: String, modifiers: Int) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    // Option and Control share Alt on Windows.
    var windowsModifiers: Int { (modifiers & 3) | (modifiers & 12 != 0 ? 4 : 0) }
}

package extension ShortcutSpec {
    /// Leave native editing, navigation and tool gestures with the system.
    var slot: String? {
        switch scope {
        case .menu where !command.comesWithMac && command != .finishEditing: break
        case .workspace, .lightbox:
            guard key.count == 1, key != "\\" else { return nil }
        default: return nil
        }
        return "\(scope).\(command.id).\(key)"
    }

    var binding: ShortcutBinding { .init(key: key, modifiers: modifiers.rawValue) }

    func resolved(_ overrides: [String: ShortcutBinding]) -> Self {
        guard let slot, let binding = overrides[slot] else { return self }
        return Self(command, binding.key, Modifiers(rawValue: binding.modifiers), scope: scope)
    }

    func accepts(_ value: ShortcutBinding) -> Bool {
        guard value.key.count == 1, let c = value.key.first, c.isASCII, c.isLowercase || c.isNumber else { return false }
        // No bare Alt (menu access), system switching, clipboard or quit keys.
        if scope != .menu { return value.modifiers == 0 }
        guard [1, 3, 5, 7, 9, 11].contains(value.modifiers) else { return false }
        if value.modifiers == 1 && "qwhmxcvz".contains(c) { return false }
        // Shifted digits vary by layout and include macOS screen capture.
        if value.modifiers & 2 != 0 && c.isNumber { return false }
        if value.modifiers == 3 && "qz".contains(c) { return false }
        if value.windowsModifiers == 5 && "dhmfq".contains(c) { return false }
        return true
    }
}

package extension LibraryStore {
    private static let shortcutKey = "JNLShortcutOverrides"
    var menuShortcuts: [ShortcutSpec] { ShortcutSpec.menu.map { $0.resolved(shortcutOverrides) } }
    var workspaceShortcuts: [ShortcutSpec] { ShortcutSpec.workspace.map { $0.resolved(shortcutOverrides) } }

    internal func restoreShortcuts() {
        guard let data = platform.defaults.data(forKey: Self.shortcutKey),
              let saved = try? JSONDecoder().decode([String: ShortcutBinding].self, from: data) else { return }
        for (slot, value) in saved { setShortcut(slot, binding: value, saving: false) }
        shortcutIssue = nil
    }

    func resetShortcuts() {
        shortcutIssue = nil
        shortcutOverrides = [:]
        platform.defaults.removeObject(forKey: Self.shortcutKey)
    }

    func setShortcut(_ slot: String, binding: ShortcutBinding?, saving: Bool = true) {
        let specs = ShortcutSpec.menu + ShortcutSpec.workspace
        guard let original = specs.first(where: { $0.slot == slot }) else { return }
        shortcutIssue = nil
        if let binding, binding != original.binding {
            // Keep defaults available for individual resets.
            let taken = specs.first { other in
                guard other.slot != slot else { return false }
                return [other.binding, other.resolved(shortcutOverrides).binding].contains {
                    $0.key == binding.key && $0.windowsModifiers == binding.windowsModifiers
                }
            }
            let redoAlias: StudioCommand? = binding == ShortcutBinding(key: "y", modifiers: 1) ? .redo : nil
            if let conflict = taken?.command ?? redoAlias {
                shortcutIssue = StudioMessage("shortcut.taken", "此快捷键已用于“%@”。", title(for: conflict),
                                              keys: ["0": conflict.titleKey])
                return
            }
            guard original.accepts(binding) else {
                shortcutIssue = StudioMessage("shortcut.reserved", "此按键不可用。菜单命令请用组合键，浏览请用单键。")
                return
            }
            shortcutOverrides[slot] = binding
        } else {
            shortcutOverrides[slot] = nil
        }
        if saving { platform.defaults.set(try? JSONEncoder().encode(shortcutOverrides), forKey: Self.shortcutKey) }
    }
}
