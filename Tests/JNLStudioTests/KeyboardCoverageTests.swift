import Foundation
import Testing
@testable import JNLStudio

/// A shortcut is optional. A route through a menu, tool or keyboard-operable
/// control is not. Include a live snapshot in addition to the empty catalog.
@MainActor
@Test func keyboardRoutesCoverTheLiveCatalogue() async throws {
    let library = try await DarkroomLibrary()
    defer { library.close() }
    let store = library.store
    store.saveSnapshot(named: "Keyboard")
    let snapshot = try #require(store.selectedSnapshots.first)
    var rows = Set<StudioCommand>()
    func visit(_ sections: [[StudioMenu.Item]]) {
        for row in store.rows(sections).joined() {
            switch row {
            case .command(let action), .roll(let action): rows.insert(action)
            case .submenu(_, let nested): visit(nested)
            case .choices: Issue.record("Menu choices were not expanded")
            }
        }
    }
    for menu in StudioMenu.all { visit(menu.sections) }
    #expect(rows.contains(.applySnapshot(snapshot.id)))
    let keys = Set((ShortcutSpec.menu + ShortcutSpec.workspace).filter(\.hasKey).map(\.command))
    for command in store.commands where !rows.contains(command) && !keys.contains(command) {
        switch command {
        case .cancelShare: break // Cancel on the share progress panel
        case .clearFilter, .relinkPhoto: break // Filter menu and offline preview
        case .chooseStock, .applyLook: break // Develop and Color pickers
        case .applyTemplate, .importTemplates, .exportTemplate, .deleteTemplate: break // Split sheet
        case .compareSnapshot, .updateSnapshot, .renameSnapshot, .deleteSnapshot: break // Snapshot row and More
        default: Issue.record("No keyboard route for \(command.id)")
        }
    }
}
