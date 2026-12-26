import Foundation
import Testing
@testable import JNLStudio

@MainActor
struct ShortcutOverrideTests {
    @Test func overridesReachMenuAndWorkspaceAndSurviveRestart() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let menu = try #require(ShortcutSpec.menu.first { $0.command == .palette }?.slot)
        let workspace = try #require(ShortcutSpec.workspace.first { $0.command == .rate(4) }?.slot)
        store.setShortcut(menu, binding: .init(key: "u", modifiers: 1))
        store.setShortcut(workspace, binding: .init(key: "u", modifiers: 0))
        #expect(store.menuShortcuts.first { $0.command == .palette }?.key == "u")
        #expect(store.menuActions(matching: "").first { $0.command == .rate(4) }?.shortcut?.key == "u")
        #expect(store.routeShortcut("u"))
        #expect(store.selectedAsset?.rating == 4)
        #expect(!store.routeShortcut("4"))
        store.shortcutOverrides = [:]
        store.restoreShortcuts()
        #expect(store.shortcutOverrides.count == 2)
        store.setShortcut(workspace, binding: nil)
        #expect(store.routeShortcut("4"))
        store.resetShortcuts()
        store.restoreShortcuts()
        #expect(store.shortcutOverrides.isEmpty)
    }

    /// V was free before a later version gave it to a new command.
    @Test func aChosenKeyWinsOverANewDefault() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let mine = try #require(ShortcutSpec.workspace.first { $0.command == .rate(4) }?.slot)
        let new = try #require(ShortcutSpec.workspace.first { $0.command == .reuse }?.slot)
        library.platform.defaults.set(try JSONEncoder().encode([mine: ShortcutBinding(key: "v", modifiers: 0)]),
                                      forKey: "JNLShortcutOverrides")
        store.restoreShortcuts()
        #expect(store.routeShortcut("v") && store.selectedAsset?.rating == 4)
        #expect(store.workspaceShortcuts.first { $0.command == .reuse }?.hasKey == false)
        // The menu key of the new command is not affected.
        #expect(store.menuShortcuts.first { $0.command == .reuse }?.key == "v")
        store.setShortcut(new, binding: nil)
        #expect(store.shortcutIssue?.parts.first?.key == "shortcut.taken")
        store.setShortcut(new, binding: .init(key: "u", modifiers: 0))
        #expect(store.shortcutIssue == nil && store.workspaceShortcuts.first { $0.command == .reuse }?.key == "u")
        store.setShortcut(mine, binding: nil)
        store.setShortcut(new, binding: nil)
        #expect(store.shortcutOverrides.isEmpty && store.workspaceShortcuts.first { $0.command == .reuse }?.key == "v")
    }

    @Test func refusesConflictsAndSystemKeys() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let slot = try #require(ShortcutSpec.menu.first { $0.command == .palette }?.slot)
        store.setShortcut(slot, binding: .init(key: "f", modifiers: 1))
        #expect(store.shortcutIssue?.text.contains(store.title(for: .search)) == true)
        store.setShortcut(slot, binding: .init(key: "m", modifiers: 5))
        #expect(store.shortcutIssue?.parts.first?.key == "shortcut.taken")
        store.setShortcut(slot, binding: .init(key: "y", modifiers: 1))
        #expect(store.shortcutIssue?.text.contains(store.title(for: .redo)) == true)
        for binding in [ShortcutBinding(key: "q", modifiers: 1), .init(key: "f", modifiers: 4),
                        .init(key: "3", modifiers: 3), .init(key: "h", modifiers: 5), .init(key: " ", modifiers: 0)] {
            store.setShortcut(slot, binding: binding)
            #expect(store.shortcutIssue != nil && store.shortcutOverrides.isEmpty)
        }
    }
}
