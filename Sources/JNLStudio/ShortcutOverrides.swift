import Foundation

package struct ShortcutBinding: Codable, Equatable, Sendable {
    package let key: String
    package let modifiers: Int

    package init(key: String, modifiers: Int) {
        self.key = key.lowercased()
        self.modifiers = modifiers
    }

    func isSameKey(as other: Self) -> Bool { key == other.key && windowsModifiers == other.windowsModifiers }

    // Option and Control share Alt on Windows.
    var windowsModifiers: Int { (modifiers & 3) | (modifiers & 12 != 0 ? 4 : 0) }
}

package extension ShortcutBinding {
    /// A command without a key of its own.
    static let none = Self(key: "", modifiers: 0)
}

package extension ShortcutSpec {
    var hasKey: Bool { !key.isEmpty }

    /// Leave native editing, navigation and tool gestures with the system.
    var slot: String? {
        switch scope {
        case .speedEdit:
            return speedEdit.map { "speedEdit.\($0.rawValue)" }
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
        return Self(command, binding.key, Modifiers(rawValue: binding.modifiers), scope: scope, speedEdit: speedEdit)
    }

    func accepts(_ value: ShortcutBinding) -> Bool {
        guard value.key.count == 1, let c = value.key.first, c.isASCII, c.isLowercase || c.isNumber else { return false }
        // No bare Alt (menu access), system switching, clipboard or quit keys.
        if scope == .speedEdit {
            // A speed-edit binding must retain a modified chord so a tap keeps
            // its existing meaning in the workspace.
            return value.modifiers != 0
        }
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
    var speedEditShortcuts: [ShortcutSpec] { ShortcutSpec.speedEdit.map { $0.resolved(shortcutOverrides) } }

    package func speedEditControl(for key: String, modifiers: ShortcutSpec.Modifiers) -> SpeedEditControl? {
        speedEditShortcuts.first { $0.key == key && $0.modifiers == modifiers }?.speedEdit
    }

    internal func restoreShortcuts() {
        guard let data = platform.defaults.data(forKey: Self.shortcutKey),
              let saved = try? JSONDecoder().decode([String: ShortcutBinding].self, from: data) else { return }
        let specs = ShortcutSpec.menu + ShortcutSpec.workspace + ShortcutSpec.speedEdit
        for (slot, value) in saved.sorted(by: { $0.key < $1.key }) {
            guard specs.contains(where: { $0.slot == slot && $0.accepts(value) }),
                  !shortcutOverrides.values.contains(where: { $0.isSameKey(as: value) }) else { continue }
            shortcutOverrides[slot] = value
        }
        releaseTakenKeys()
    }

    /// A key someone chose stays theirs when a new version gives it to a new
    /// command, which then starts without one.
    private func releaseTakenKeys() {
        shortcutOverrides = shortcutOverrides.filter { !$0.value.key.isEmpty }
        for spec in ShortcutSpec.menu + ShortcutSpec.workspace + ShortcutSpec.speedEdit where spec.hasKey {
            guard let slot = spec.slot, shortcutOverrides[slot] == nil,
                  shortcutOverrides.values.contains(where: { $0.isSameKey(as: spec.binding) }) else { continue }
            shortcutOverrides[slot] = ShortcutBinding.none
        }
    }

    func resetShortcuts() {
        shortcutIssue = nil
        shortcutOverrides = [:]
        platform.defaults.removeObject(forKey: Self.shortcutKey)
    }

    func setShortcut(_ slot: String, binding: ShortcutBinding?) {
        // The printer keys are a mode of their own and take nothing away.
        let specs = ShortcutSpec.menu + ShortcutSpec.workspace.filter { $0.scope != .printer } + ShortcutSpec.speedEdit
        guard let original = specs.first(where: { $0.slot == slot }) else { return }
        shortcutIssue = nil
        if let binding, binding != original.binding || !original.hasKey {
            // Keep defaults available for individual resets.
            let taken = specs.first { other in
                guard other.slot != slot else { return false }
                return [other.binding, other.resolved(shortcutOverrides).binding].contains {
                    $0.isSameKey(as: binding)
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
            let taken = specs.first {
                $0.slot != slot && original.hasKey && $0.slot.flatMap { shortcutOverrides[$0] }?.isSameKey(as: original.binding) == true
            }
            if let command = taken?.command {
                shortcutIssue = StudioMessage("shortcut.taken", "此快捷键已用于“%@”。", title(for: command), keys: ["0": command.titleKey])
                return
            }
            shortcutOverrides[slot] = nil
        }
        releaseTakenKeys()
        platform.defaults.set(try? JSONEncoder().encode(shortcutOverrides), forKey: Self.shortcutKey)
    }
}
