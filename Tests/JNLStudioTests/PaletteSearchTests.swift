import Foundation
import JNLCore
import Testing
@testable import JNLStudio

struct PaletteRankTests {
    /// The same table stands in ui/tests/palette.test.ts.
    @Test(arguments: [
        ("export", "Export current photo", 0), ("contact", "Export contact sheet", 1), ("port", "Export current photo", 2),
        ("ecs", "Export contact sheet", 4), ("xcs", "Export contact sheet", nil), ("sheet export", "Export contact sheet", 3),
        ("去色罩", "去色罩", 0), ("色罩", "批量去色罩", 2), ("批罩", "批量去色罩", 4), ("罩批", "批量去色罩", nil),
        ("胶片", "Gold 胶片", 1), ("CAFE", "Café", 0), ("ＫＯＤＡＫ", "Kodak Gold", 0), ("", "Anything", 0), ("e", "Reset", 2),
    ] as [(String, String, Int?)])
    func namesAreRanked(text: String, name: String, rank: Int?) {
        #expect(PaletteSearch.rank(text, in: name) == rank, "\(text) in \(name)")
    }

    @Test func detailsComeAfterTheName() {
        #expect(PaletteSearch.rank("portra 2024", in: "Kyoto", details: ["Kodak Portra 400", "2024-04-02"]) == PaletteSearch.details)
        #expect(PaletteSearch.rank("portra 2023", in: "Kyoto", details: ["Kodak Portra 400", "2024-04-02"]) == nil)
    }
}

@Suite(.serialized) @MainActor
struct PaletteTests {
    private func library() async throws -> (DarkroomLibrary, FilmRoll) {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        let url = library.root.appendingPathComponent("K.png")
        try Data("fixture K".utf8).write(to: url)
        var photo = FilmAsset(url: url, isConverted: true)
        photo.record = FrameRecord()
        photo.record?.exposedAt = "2024-04-02"
        var processing = ProcessingRecord()
        processing.sleeve = "K-014"
        let roll = FilmRoll(name: "Kyoto spring", filmStock: "Kodak Portra 400", processing: processing, assets: [photo])
        library.store.rolls.append(roll)
        return (library, roll)
    }

    private func places(_ store: LibraryStore, _ text: String) -> [PalettePlace] {
        store.paletteRows(matching: text).compactMap { if case .place(let place) = $0.content { place } else { nil } }
    }

    @Test func aRollIsFoundByNameFilmSleeveAndYear() async throws {
        let (library, roll) = try await library()
        defer { library.close() }
        let store = library.store
        for text in ["kyoto", "portra 400", "K-014", "2024"] {
            let found = places(store, text).first { $0.target == .roll }
            #expect(found?.id == roll.id.uuidString, "\(text)")
            #expect(found?.detail.contains("Kodak Portra 400 · 2024-04-02 · 1") == true)
        }
        // The name on the first row, although commands match as well.
        guard case .place(let first)? = store.paletteRows(matching: "Kyoto").first?.content else { Issue.record("no place"); return }
        #expect(first.id == roll.id.uuidString)
    }

    @Test func openingGoesToTheLastPhotoAndIsRemembered() async throws {
        let (library, roll) = try await library()
        defer { library.close() }
        let store = library.store
        let start = store.rolls[0], last = start.assets[1].id
        await store.selectAsset(last)
        await store.openPlace(.roll, id: roll.id.uuidString)
        #expect(store.selectedRollID == roll.id)
        #expect(places(store, "").map(\.id) == [start.id.uuidString])
        await store.openPlace(.roll, id: start.id.uuidString)
        #expect(store.selectedAssetID == last)
        #expect(places(store, "").map(\.id) == [roll.id.uuidString])
        // A roll that was removed is neither found nor opened.
        store.rolls[1].removedAt = .now
        #expect(places(store, "").isEmpty && places(store, "kyoto").isEmpty)
        await store.openPlace(.roll, id: roll.id.uuidString)
        #expect(store.selectedRollID == start.id)
    }

    @Test func aPresetAppliesToTheSelectionInOneStep() async throws {
        let (library, _) = try await library()
        defer { library.close() }
        let store = library.store
        let preset = try #require(store.builtInDevelopmentPresets.last), before = library.asset.adjustments
        let row = try #require(places(store, preset.name).first { $0.target == .preset })
        #expect(row.refusal == nil)
        // Presets are listed once, not among the commands as well.
        #expect(!store.paletteRows(matching: preset.name).contains {
            if case .command(let action) = $0.content, case .applyPreset = action.command { true } else { false }
        })
        await store.openPlace(.preset, id: row.id)
        #expect(library.asset.adjustments != before)
        library.undo()
        #expect(library.asset.adjustments == before)

        store.selectedAssetIDs = []
        store.selectedAssetID = nil
        #expect(places(store, preset.name).first { $0.target == .preset }?.refusal?.first?.key == "studio.selectFirst")
        await store.openPlace(.preset, id: row.id)
        #expect(store.allAssets.allSatisfy { $0.adjustments == before || $0.id != store.rolls[0].assets[0].id })
        #expect(store.statusNotice.parts.first?.key == "studio.selectFirst")
    }

    @Test func aFilmIsWrittenOnTheRollInView() async throws {
        let (library, _) = try await library()
        defer { library.close() }
        let store = library.store
        let film = try #require(places(store, "Portra 160").first { $0.target == .stock })
        #expect(film.detail.contains(store.rolls[0].name))
        // It changes the roll, so the rolls shot on it come first.
        #expect(store.paletteRows(matching: "portra").last?.group == .stocks)
        await store.openPlace(.stock, id: film.id)
        #expect(store.rolls[0].filmStock == film.id)
        library.undo()
        #expect(store.rolls[0].filmStock.isEmpty)
    }

    @Test func recentCommandsKeepTwentyNamesAndNoDeletion() async throws {
        let (library, _) = try await library()
        defer { library.close() }
        let store = library.store
        for index in 0..<30 { store.rememberCommand("gone.\(index)") }
        #expect(store.recentCommands.count == 20)
        for command in [StudioCommand.trash, .convert, .rotateLeft, .rotateLeft] { store.rememberCommand(command.id) }
        let recent = store.paletteRows(matching: "").filter { $0.group == .recentCommands }
        #expect(recent.map(\.id) == ["recentCommands rotateLeft", "recentCommands convert"])
    }

    @Test func fiveHundredRollsAnswerAtOnce() async throws {
        let (library, _) = try await library()
        defer { library.close() }
        let store = library.store
        store.rolls += (0..<500).map { index in
            FilmRoll(name: "Roll \(index)", filmStock: "Kodak Gold 200", assets: (0..<24).map {
                FilmAsset(url: library.root.appendingPathComponent("\(index)-\($0).png"))
            })
        }
        _ = places(store, "roll")
        let clock = ContinuousClock(), start = clock.now
        let found = places(store, "roll 49")
        let time = clock.now - start
        #expect(found.first?.title == "Roll 49")
        #expect(time < .milliseconds(400), "\(time)")
    }
}
