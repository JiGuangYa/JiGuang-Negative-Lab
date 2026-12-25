import Foundation
import JNLCore
import Testing
@testable import JNLStudio

private typealias Row = StudioMenu.Item

private func flattened(_ sections: [[Row]]) -> [Row] {
    sections.joined().flatMap { row -> [Row] in
        if case .submenu(_, let inner) = row { return [row] + flattened(inner) }
        return [row]
    }
}

@Test func menusStayShortEnoughToReadAtAGlance() {
    #expect(StudioMenu.all.map(\.id) == StudioMenu.Title.allCases)
    for menu in StudioMenu.all {
        #expect(menu.sections.allSatisfy { (1...5).contains($0.count) }, "\(menu.id) has a group that is too long")
        #expect(menu.sections.joined().count <= 16, "\(menu.id) is too long")
        for case .submenu(let family, let inner) in menu.sections.joined() {
            let rows = inner.joined()
            #expect(rows.count >= 1 && rows.count <= 10, "\(family) is too long")
            // One level. A second one is where people lose their way.
            #expect(!rows.contains { if case .submenu = $0 { true } else { false } }, "\(family) opens another submenu")
        }
    }
}

/// Windows has one key, Alt, for both Option and Control.
@Test func noKeyMeansTwoThingsOnEitherPlatform() {
    for windows in [false, true] {
        var taken: [String: String] = [:]
        for spec in ShortcutSpec.menu where spec.hasKey {
            var held = spec.modifiers
            if windows, held.contains(.control) {
                held.remove(.control)
                held.insert(.option)
            }
            let chord = "\(held.rawValue)+\(spec.key)"
            #expect(taken[chord] == nil, "\(spec.command.id) and \(taken[chord] ?? "") share a key")
            taken[chord] = spec.command.id
        }
    }
}

@Test func everyCommandHasOnePlace() {
    let rows = StudioMenu.all.flatMap { flattened($0.sections) }
    #expect(Set(rows).count == rows.count)
    let commands = rows.compactMap { row -> StudioCommand? in if case .command(let command) = row { command } else { nil } }
    // macOS reads the keys from the menu: a command that is missing here has
    // no key there.
    for spec in ShortcutSpec.menu {
        #expect(commands.contains(spec.command), "\(spec.command.id) has a key but no place in the menus")
    }
    let families = rows.compactMap { row -> StudioMenu.Family? in if case .submenu(let family, _) = row { family } else { nil } }
    #expect(Set(families) == Set(StudioMenu.Family.allCases) && families.count == StudioMenu.Family.allCases.count)
}

@Test func menuTitlesExistInBothLanguages() throws {
    let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("../../Support/Localization").standardizedFileURL
    let titles = StudioMenu.Title.allCases.map(\.rawValue) + StudioMenu.Family.allCases.map(\.rawValue)
    for language in ["zh-Hans", "en"] {
        let table = try String(contentsOf: folder.appendingPathComponent("\(language).lproj/Localizable.strings"), encoding: .utf8)
        for title in titles { #expect(table.contains("\"windows.menu.\(title)\" = "), "\(language) lacks \(title)") }
        // The fallback in the code says the same as the Chinese table.
        guard language == "zh-Hans" else { continue }
        for title in StudioMenu.Title.allCases { #expect(table.contains("\"windows.menu.\(title.rawValue)\" = \"\(title.title)\";")) }
        for family in StudioMenu.Family.allCases { #expect(table.contains("\"windows.menu.\(family.rawValue)\" = \"\(family.title)\";")) }
    }
}

@MainActor
@Test func menuListsFollowThePhotoAndTheLibrary() async throws {
    let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].rating = 3 }
    defer { library.close() }
    let store = library.store

    func rows(_ family: StudioMenu.Family) -> [[Row]] {
        for case .submenu(family, let inner) in StudioMenu.all.flatMap({ $0.sections.joined() }) { return store.rows(inner) }
        return []
    }
    #expect(rows(.rating) == [StudioOptions.ratings.map { .command(.rate($0)) }])
    #expect(store.isOn(.rate(3)) == true && store.isOn(.rate(2)) == false)
    // Without custom presets and snapshots there is no empty group.
    #expect(rows(.presets).count == 4 && rows(.snapshots) == [[.command(.saveSnapshot)]])

    store.saveSnapshot(named: "晴天")
    let snapshot = try #require(store.selectedSnapshots.first)
    #expect(rows(.snapshots).last == [.command(.applySnapshot(snapshot.id))])
    #expect(store.isOn(.applySnapshot(snapshot.id)) == true)
    #expect(store.isOn(.convert) == nil)

    // The roll menu works on the roll of the photo in view.
    let roll = try #require(store.rollInView)
    #expect(roll.id == store.rolls.first?.id)
    #expect(store.canPerform(.renameRoll, source: .roll(roll.id)))
    #expect(store.isOn(.rawPolicy(.camera), source: .roll(roll.id)) == true)
    for command in [StudioCommand.importRoll, .tether, .renameRoll, .exportRoll] {
        #expect(!store.canPerform(command, source: .roll(UUID())), "\(command.id) runs without a roll")
    }
}

@MainActor
@Test func paletteExpandsMenusAndOnlyOffersAvailableActions() async throws {
    let library = try await DarkroomLibrary()
    defer { library.close() }
    let store = library.store
    let actions = store.menuActions(matching: "")
    #expect(actions.allSatisfy { store.canPerform($0.command, source: $0.source) })
    #expect(!actions.contains { $0.command == .palette || $0.command == .checkUpdates })
    #expect(actions.first { $0.command == .rate(4) }?.shortcut?.key == "4")
    #expect(actions.first { $0.command == .search }?.shortcut?.key == "f")
    #expect(store.menuActions(matching: StudioMenu.Family.rating.title).contains { $0.command == .rate(4) })
    #expect(actions.contains { $0.command == .renameRoll && $0.source == .roll(store.rolls[0].id) })
    store.saveSnapshot(named: "Palette test")
    #expect(store.menuActions(matching: "Palette test").contains { $0.command == .applySnapshot(store.selectedSnapshots[0].id) })
    #expect(store.perform(.palette) && store.showsCommandPalette)
}
