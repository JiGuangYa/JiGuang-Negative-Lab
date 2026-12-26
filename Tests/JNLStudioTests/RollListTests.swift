import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct RollListTests {
    private func roll(_ name: String, _ stock: String = "", shot: String? = nil, imported: String = "2026-05-01T08:00:00Z") throws -> FilmRoll {
        let day = try Date(imported, strategy: .iso8601)
        var asset = FilmAsset(url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).tif"), importedAt: day)
        if let shot {
            var record = FrameRecord()
            record.set(.date, shot)
            asset.record = record
        }
        var roll = FilmRoll(name: name, filmStock: stock, assets: [asset])
        roll.createdAt = day
        return roll
    }

    @Test func yearsComeNewestFirstAndRollsWithoutAFilmLast() throws {
        let rolls = [try roll("A", "Portra 400", shot: "2024-03-02"), try roll("B"), try roll("C", " portra 400 ", shot: "2025-01-01"),
                     try roll("D", "Ektar 100", shot: "2024-12-31")]
        let years = RollList(rolls, grouping: .year)
        #expect(years.groups.map(\.title) == ["2026", "2025", "2024"])
        #expect(years.groups.map(\.rolls) == [[rolls[1].id], [rolls[2].id], [rolls[0].id, rolls[3].id]])
        let films = RollList(rolls, grouping: .stock)
        #expect(films.groups.map(\.title) == ["Ektar 100", "Portra 400", ""])
        #expect(films.groups.map(\.count) == [1, 2, 1])
        let all = RollList(rolls)
        #expect(all.groups.count == 1 && all.groups[0].rolls == rolls.map(\.id))
        #expect(RollList([]).groups.isEmpty)
    }

    @Test func everyWordOfTheFilterIsWrittenOnTheRoll() throws {
        var first = try roll("Café", "Portra 400", shot: "2024-03-02")
        first.filmCamera = "Leica M6"
        first.rollNotes = "with Ana"
        let second = try roll("Alps", "Portra 160", shot: "2025-03-02")
        func found(_ text: String) -> [UUID] { RollList([first, second], filter: text).groups.flatMap(\.rolls) }
        #expect(found("cafe") == [first.id])
        #expect(found("ＰＯＲＴＲＡ") == [first.id, second.id])
        #expect(found("portra 2025") == [second.id])
        #expect(found("leica ana") == [first.id])
        #expect(found("portra ilford") == [])
        #expect(found("  \n") == [first.id, second.id])
    }

    @Test func theOpenRollNeverLeavesTheList() throws {
        let rolls = [try roll("A", "Portra 400"), try roll("B", "Ektar 100"), try roll("C", "Ektar 100")]
        var list = RollList(rolls, filter: "ektar", open: rolls[0].id)
        #expect(list.other == rolls[0].id && list.first == rolls[1].id)
        list = RollList(rolls, filter: "nothing", open: rolls[0].id)
        #expect(list.other == rolls[0].id && list.groups.isEmpty && list.first == nil)
        #expect(RollList(rolls, filter: "portra", open: rolls[0].id).other == nil)
        // Folding hides the others only.
        let folded: Set = ["stock.ektar 100"]
        list = RollList(rolls, grouping: .stock, folded: folded, open: rolls[2].id)
        #expect(list.groups[0].isFolded && list.groups[0].count == 2 && list.groups[0].rolls == [rolls[2].id])
        #expect(RollList(rolls, grouping: .stock, folded: folded).groups[0].rolls.isEmpty)
        // What was found is not behind a folded heading.
        #expect(!RollList(rolls, filter: "b", grouping: .stock, folded: folded).groups[0].isFolded)
    }

    @Test func theSidebarFollowsTheLibraryAndKeepsItsGroups() async throws {
        let root = try temporaryFolder()
        var rolls = [try roll("First", "Portra 400"), try roll("Second", "Ektar 100"), try roll("Third", "Ektar 100")]
        for i in rolls.indices {
            let url = root.appendingPathComponent("\(i).tif")
            try Data("fixture".utf8).write(to: url)
            rolls[i].assets[0].url = url
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let store = library.store
        await store.selectRoll(rolls[0].id)
        #expect(store.rollList.groups.map(\.rolls) == [rolls.map(\.id)])
        #expect(store.perform(.filterRolls) && store.wantsRollFilter)
        store.filterRolls("ektar")
        #expect(store.rollList.other == rolls[0].id && store.selectedRollID == rolls[0].id)
        store.openFirstRollFound()
        for _ in 0..<200 where store.selectedRollID != rolls[1].id { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.selectedRollID == rolls[1].id)
        #expect(store.rollList.other == nil)
        store.filterRolls("")

        #expect(store.perform(.groupRolls(.stock)) && store.isOn(.groupRolls(.stock)) == true && store.isOn(.groupRolls(.none)) == false)
        store.toggleRollGroup("stock.ektar 100")
        store.toggleRollGroup("stock.unknown")
        #expect(store.foldedRollGroups == ["stock.ektar 100"])
        #expect(store.rollList.groups[0].rolls == [rolls[1].id])
        #expect(store.platform.defaults.string(forKey: LibraryStore.rollGroupingDefaultsKey) == "stock")
        // Another grouping has headings of its own.
        store.rollGrouping = .year
        store.toggleRollGroup("year.2026")
        #expect(store.foldedRollGroups == ["stock.ektar 100", "year.2026"])

        // With one roll left there is nothing to filter, and nothing stays hidden.
        store.filterRolls("nothing")
        store.rolls.removeFirst(2)
        #expect(!store.canPerform(.filterRolls) && store.refusal(of: .filterRolls) != nil)
        #expect(store.rollList.groups.flatMap(\.rolls) == [rolls[2].id])
    }
}
