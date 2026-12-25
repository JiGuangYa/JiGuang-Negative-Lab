import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct MoveRollTests {
    private func names(_ roll: FilmRoll) -> [String] { roll.assets.map(\.filename).sorted() }

    @Test func aSelectionMovesToANewRollAndBackInOneStep() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        let source = store.rolls[0].id
        store.rolls[0].filmStock = "Kodak Gold 200"
        store.rolls[0].ratedISO = 200
        store.rolls[0].rollNotes = "两卷混在一起"
        await store.selectAsset(store.filteredAssets[1].id)
        await store.selectAsset(store.filteredAssets[2].id, mode: .toggle)
        let before = store.rolls
        #expect(store.perform(.moveToRoll))
        let draft = try #require(store.moveDraft)
        #expect(draft.count == 2 && draft.companions == 0 && draft.targets.isEmpty && draft.rollID == nil)
        #expect(draft.first == "B.png" && draft.last == "C.png" && draft.name == "测试 2" && draft.warnings.isEmpty)
        store.updateMove(to: nil, name: "  京都 ")
        await store.applyMove()
        #expect(store.moveDraft == nil && store.rolls.count == 2)
        #expect(names(store.rolls[0]) == ["A.png", "D.png"] && names(store.rolls[1]) == ["B.png", "C.png"])
        let new = store.rolls[1]
        #expect(new.name == "京都" && new.filmStock == "Kodak Gold 200" && new.ratedISO == 200 && new.rollNotes == nil)
        #expect(new.sourceFolder?.standardizedFileURL.path == library.root.standardizedFileURL.path)
        // Culling goes on in the same roll, with the next photo that stays.
        #expect(store.selectedRollID == source && store.selectedAsset?.filename == "D.png")
        for name in ["A.png", "B.png"] {
            #expect(FileManager.default.fileExists(atPath: library.root.appendingPathComponent(name).path))
        }
        #expect(try library.saved().count == 4)
        library.undo()
        #expect(store.rolls == before && store.selectedAssetIDs.count == 2)
        store.perform(.redo)
        #expect(names(store.rolls[1]) == ["B.png", "C.png"])
    }

    @Test func copiesAndStripFramesTravelWithTheirFamily() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            let strip = assets[1]
            for index in 1...2 {
                assets.append(FilmAsset(url: strip.url, filename: "B-0\(index).png", isConverted: true,
                                        sourceCrop: NormalizedRect(x: 0, y: 0, width: 0.5, height: 1),
                                        sourceAssetID: strip.id, sourceFrameIndex: index))
            }
        }
        defer { library.close() }
        let store = library.store
        let frame = try #require(store.filteredAssets.first { $0.sourceFrameIndex == 2 })
        await store.selectAsset(frame.id)
        #expect(store.perform(.virtualCopy))
        try await library.settle()
        await store.selectAsset(frame.id)
        #expect(store.perform(.moveToRoll, source: .photo(frame.id)))
        #expect(store.moveDraft?.count == 1 && store.moveDraft?.companions == 3)
        store.closeMove()
        #expect(store.moveDraft == nil && store.rolls.count == 1)
        // Splitting inside a strip never tears it apart.
        #expect(store.perform(.splitRoll, source: .photo(frame.id)))
        #expect(store.moveDraft?.isSplit == true && store.moveDraft?.count == 5)
        await store.applyMove()
        #expect(store.rolls.map(\.assets.count) == [1, 5])
        #expect(store.copyFamily(of: frame).count == 2)
    }

    @Test func splittingFollowsTheGridAndIgnoresTheFilter() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"]) { assets in
            assets[1].rating = 5
            assets[2].trashedAt = .now
        }
        defer { library.close() }
        let store = library.store
        let first = store.filteredAssets[0].id, second = store.filteredAssets[1].id
        // Nothing would stay.
        #expect(!store.canPerform(.splitRoll, source: .photo(first)) && store.canPerform(.splitRoll, source: .photo(second)))
        store.libraryFilter.minimumRating = 5
        #expect(store.perform(.splitRoll, source: .photo(second)))
        #expect(store.moveDraft?.count == 2 && store.moveDraft?.companions == 1)
        store.closeMove()
        store.libraryFilter.minimumRating = 0
        store.sortOrder = .filenameDescending
        #expect(!store.canPerform(.splitRoll, source: .photo(store.filteredAssets[0].id)))
        #expect(store.perform(.splitRoll, source: .photo(second)))
        #expect(store.moveDraft?.count == 2 && store.moveDraft?.first == "B.png")
        await store.applyMove()
        #expect(names(store.rolls[0]) == ["C.png", "D.png"] || names(store.rolls[0]) == ["D.png"])
    }

    @Test func anEmptiedRollStaysAndTheTargetOpens() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let other = FilmRoll(name: "另一卷")
        store.rolls.insert(other, at: 0)
        store.selectAllVisible()
        store.beginMove()
        #expect(store.moveDraft?.targets == [other.id])
        store.updateMove(to: UUID())
        #expect(store.moveDraft?.rollID == nil)
        store.updateMove(to: other.id)
        await store.applyMove()
        #expect(store.rolls.map(\.assets.count) == [2, 0] && store.selectedRollID == other.id)
        #expect(store.selectedAsset?.filename == "A.png")
        _ = store.flushPendingSave()
        let again = try await DarkroomLibrary(root: library.root)
        #expect(again.store.rolls.map(\.name) == ["另一卷", "测试"])
        again.platform.defaults.removePersistentDomain(forName: again.platform.suite)
    }

    @Test func rollSettingsThatChangeTheLookAreAnnounced() async throws {
        let library = try await DarkroomLibrary(["A.NEF", "B.png"]) { assets in
            assets[0].rawSourceOrientation = .sensor
            assets[0].rawEXIFOrientation = 6
            assets[0].adjustments.rotationQuarterTurns = 1
        }
        defer { library.close() }
        let store = library.store
        var other = FilmRoll(name: "另一卷", rawOrientationPolicy: .ignore)
        other.flatFieldProfile = try await library.engine.makeFlatFieldProfile(from: library.root.appendingPathComponent("B.png"))
        store.rolls.append(other)
        let raw = try #require(store.filteredAssets.first)
        await store.selectAsset(raw.id)
        store.beginMove()
        #expect(store.moveDraft?.warnings.isEmpty == true)
        store.updateMove(to: other.id)
        #expect(store.moveDraft?.warnings == [MoveWarning(kind: .flatField, count: 1), MoveWarning(kind: .orientation, count: 1)])
        await store.applyMove()
        let moved = try #require(store.asset(withID: raw.id))
        #expect(store.rolls[1].assets.map(\.id) == [raw.id] && moved.adjustments.rotationQuarterTurns == nil)
        library.undo()
        #expect(store.rolls[0].assets.first { $0.id == raw.id }?.adjustments.rotationQuarterTurns == 1)
    }

    @Test func aFlatFieldThatDoesNotFitKeepsThePhotosWhereTheyAre() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        let reference = library.root.appendingPathComponent("flat.png")
        await library.engine.record(ImageMetadata(pixelWidth: 640, pixelHeight: 480), for: reference)
        var other = FilmRoll(name: "另一卷")
        other.flatFieldProfile = try await library.engine.makeFlatFieldProfile(from: reference)
        store.rolls.append(other)
        store.beginMove()
        store.updateMove(to: other.id)
        await store.applyMove()
        #expect(store.alert != nil && store.moveDraft?.isMoving == false)
        #expect(store.rolls.map(\.assets.count) == [2, 0] && !library.history.canUndo)
    }

    @Test func aBorderlessFrameLosesTheFilmBaseOfItsRoll() async throws {
        func analysis(_ source: DensityFilmBaseSource) -> FilmAnalysis {
            var value = FilmAnalysis.fallback
            value.densityStatistics = DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.8, green: 0.5, blue: 0.3), maximumDensityLinear: RGBValue(red: 0.02, green: 0.012, blue: 0.008),
                apertureSampleCount: 1_000, filmBaseSampleCount: source == .filmBorder ? 1_000 : 0, filmBaseSource: source)
            value.densityStatistics?.apertureHighlightLinear = RGBValue(red: 0.4, green: 0.25, blue: 0.15)
            value.densityStatistics?.maximumDensityBaseLinear = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
            return value
        }
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "E.png"]) { assets in
            for index in assets.indices { assets[index].filmAnalysis = analysis(index == 0 ? .frameHighlight : .filmBorder) }
        }
        defer { library.close() }
        let store = library.store
        let frame = try #require(store.rolls[0].assets.first)
        try #require(store.renderedRollDensityReference(for: frame) != nil)
        await store.selectAsset(frame.id)
        store.beginMove()
        #expect(store.moveDraft?.warnings == [MoveWarning(kind: .filmBase, count: 1)])
        store.closeMove()
        // The other way round, the frame that stays is the one that changes.
        for asset in store.filteredAssets where asset.id != frame.id { await store.selectAsset(asset.id, mode: .toggle) }
        await store.selectAsset(frame.id, mode: .toggle)
        store.beginMove()
        #expect(store.moveDraft?.count == 4 && store.moveDraft?.warnings == [MoveWarning(kind: .filmBase, count: 1)])
    }

    @Test func nothingMovesOutOfTheTrashOrDuringABatch() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[0].trashedAt = .now }
        defer { library.close() }
        let store = library.store
        await store.selectSection(.trash)
        #expect(!store.canPerform(.moveToRoll) && !store.canPerform(.splitRoll))
        store.beginMove()
        #expect(store.moveDraft == nil)
    }

    @Test func relinkingAFewGuestsKeepsTheFolderOfTheRoll() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store
        let elsewhere = library.root.appendingPathComponent("guests", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: library.root.appendingPathComponent("C.png"), to: elsewhere.appendingPathComponent("C.png"))
        await store.relinkRoll(store.rolls[0].id, to: elsewhere)
        #expect(store.rolls[0].assets.last?.url.deletingLastPathComponent().lastPathComponent == "guests")
        #expect(store.rolls[0].sourceFolder?.standardizedFileURL.path == library.root.standardizedFileURL.path)
    }
}
