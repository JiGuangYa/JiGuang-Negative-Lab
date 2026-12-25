import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
private func waitUntil(_ condition: () -> Bool) async throws {
    for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
    #expect(condition())
}

/// Black-and-white negatives as the third kind of film.
@Suite(.serialized)
@MainActor
struct BlackAndWhiteFilmTests {
    @Test func aPhotoKeepsItsTonesAndGetsItsColourBack() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setExposure(0.7)
        let before = library.asset
        #expect(store.isOn(.treatAsNegative) == true && store.canPerform(.treatAsBlackAndWhite) && !store.canPerform(.treatAsNegative))
        store.perform(.treatAsBlackAndWhite)
        #expect(library.asset.filmKind == .blackAndWhite && library.asset.isConverted)
        #expect(library.asset.adjustments.activeMonochrome == MonochromeSettings())
        #expect(library.asset.adjustments.exposure == 0.7 && library.asset.filmAnalysis == before.filmAnalysis)
        #expect(store.isOn(.treatAsBlackAndWhite) == true && !store.canPerform(.treatAsBlackAndWhite))
        #expect(store.statusNotice.parts.first?.key == "studio.blackAndWhiteOne")
        library.undo()
        #expect(library.asset == before)
        store.perform(.treatAsBlackAndWhite)
        store.perform(.treatAsNegative)
        #expect(library.asset == before)
    }

    @Test func toningIsKeptPerKindOfFilmAlsoByWayOfASlide() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.setMonochromeFilter(.red)
        let colour = library.asset.adjustments.monochrome
        #expect(colour?.isEnabled == false)
        store.perform(.treatAsBlackAndWhite)
        store.setMonochromeToning(.selenium)
        let toned = library.asset.adjustments.monochrome
        #expect(toned?.isEnabled == true && toned?.toning == .selenium)
        store.perform(.treatAsSlide)
        #expect(library.asset.filmKind == .slide && library.asset.isBlackAndWhite == nil && library.asset.adjustments.monochrome == nil)
        store.perform(.treatAsNegative)
        #expect(library.asset.filmKind == .negative && library.asset.adjustments.monochrome == colour)
        store.perform(.treatAsBlackAndWhite)
        #expect(library.asset.adjustments.monochrome == toned)
    }

    @Test func aRollPassesItOnToLaterPhotosAndTheBatch() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { assets in
            for index in assets.indices { assets[index].isConverted = false }
        }
        defer { library.close() }
        let store = library.store, roll = store.rolls[0].id
        store.perform(.treatAsBlackAndWhite, source: .roll(roll))
        #expect(store.rolls[0].kind == .blackAndWhite && store.isOn(.treatAsBlackAndWhite, source: .roll(roll)) == true)
        store.startBatchConversion()
        try await waitUntil { !store.isBatchRunning }
        try await library.settle()
        #expect(store.rolls[0].assets.allSatisfy { $0.isConverted && $0.adjustments.activeMonochrome != nil })
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.neutralWhiteBalance == nil })
        var later = store.rolls[0]
        later.appendImportedSources([FilmAsset(url: URL(fileURLWithPath: "/scan/new.tif"))])
        let new = try #require(later.assets.last)
        #expect(new.filmKind == .blackAndWhite && !new.isEdited && !new.isConverted && new.adjustments == new.startingAdjustments)
        #expect(try JSONDecoder().decode(FilmRoll.self, from: JSONEncoder().encode(later)) == later)
    }

    @Test func aColourPresetAndAResetLeaveItBlackAndWhite() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.perform(.treatAsBlackAndWhite)
        let preset = try #require(store.allDevelopmentPresets.first { $0.adjustments.contrast != 0 && $0.adjustments.monochrome == nil })
        store.perform(.applyPreset(preset.id))
        #expect(library.asset.adjustments.activeMonochrome != nil && library.asset.adjustments.contrast == preset.adjustments.contrast)
        #expect(store.activeDevelopmentPresetID == preset.id)
        store.setPresetAmount(50)
        #expect(library.asset.adjustments.activeMonochrome != nil)
        store.perform(.reset)
        #expect(library.asset.filmKind == .blackAndWhite && library.asset.adjustments.monochrome == MonochromeSettings())
        #expect(!library.asset.isEdited)
        // Switched off by hand, it stays off.
        store.setMonochrome(false)
        #expect(library.asset.adjustments.activeMonochrome == nil && library.asset.filmKind == .blackAndWhite)
    }

    @Test func aSnapshotBringsItsKindOfFilmBack() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.perform(.treatAsBlackAndWhite)
        library.platform.answers = ["黑白"]
        store.perform(.saveSnapshot)
        let id = try #require(library.asset.snapshots?.first?.id)
        store.perform(.treatAsNegative)
        store.applySnapshot(id)
        #expect(library.asset.filmKind == .blackAndWhite && library.asset.adjustments.activeMonochrome != nil)
        store.perform(.treatAsNegative)
        #expect(library.asset.adjustments.monochrome == nil)
    }

    @Test func aBlackAndWhiteFilmOffersItAndNeverDoesItAlone() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, roll = store.rolls[0].id
        let film = try #require(store.filmStockProfiles.first { $0.family == .blackAndWhiteNegative })
        let colourFilm = try #require(store.filmStockProfiles.first { $0.family == .colorNegative && $0.name != store.rolls[0].filmStock })
        store.setFilmStock(film.name, for: roll)
        #expect(library.asset.filmKind == .negative && store.rolls[0].kind == .negative)
        #expect(store.exportNotice == .blackAndWhite)
        store.followExportNotice()
        #expect(store.rolls[0].kind == .blackAndWhite && library.asset.filmKind == .blackAndWhite)
        store.setFilmStock(colourFilm.name, for: roll)
        #expect(store.exportNotice == nil && library.asset.filmKind == .blackAndWhite)
        store.setFilmStock(film.name, for: roll)
        #expect(store.exportNotice == nil, "it is one already")
    }

    @Test func colourCommandsLeaveItOutAndSaySo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.perform(.treatAsBlackAndWhite)
        #expect(!store.canPerform(.autoBalance) && store.refusal(of: .autoBalance)?.parts.first?.key == "studio.balanceBlackAndWhite")
        #expect(store.canPerform(.rollHeadroom))
        #expect(!store.canPerform(.autoBalance, source: .photo(library.asset.id)))
        store.perform(.selectAll)
        #expect(store.canPerform(.autoBalance))
        #expect(store.skippedBlackAndWhite(of: store.balanceablePhotos).parts.first?.arguments == ["1"])
        store.perform(.treatAsBlackAndWhite, source: .roll(store.rolls[0].id))
        #expect(!store.canTakeRollWhites())
    }

    @Test func oldLibrariesStayAsTheyAre() throws {
        let photo = FilmAsset(url: URL(fileURLWithPath: "/scan/a.tif"), isConverted: true)
        let text = String(decoding: try JSONEncoder().encode(FilmRoll(name: "Gold", assets: [photo])), as: UTF8.self)
        #expect(!text.contains("isBlackAndWhite") && !text.contains("otherMonochrome"))
    }
}
