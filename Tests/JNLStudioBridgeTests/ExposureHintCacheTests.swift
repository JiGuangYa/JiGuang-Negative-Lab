import Foundation
import JNLCore
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@Suite(.serialized)
@MainActor
struct ExposureHintCacheTests {
    private func statistics(_ base: Double, shutter: Double = 1 / 80, iso: Double = 100) -> DensityStatistics {
        let session = DensityScanSession(camera: "Cache camera", exposureTimeSeconds: shutter,
                                         apertureFNumber: 8, isoSpeed: iso)
        return DensityStatistics(
            filmBaseLinear: RGBValue(red: base, green: base, blue: base),
            maximumDensityLinear: RGBValue(red: base * 0.08, green: base * 0.08, blue: base * 0.08),
            apertureSampleCount: 100, filmBaseSampleCount: 100, filmBaseSource: .filmBorder,
            apertureHighlightLinear: RGBValue(red: base * 0.2, green: base * 0.2, blue: base * 0.2),
            scanSession: session)
    }

    private func makeAssets(_ count: Int, in root: URL) -> [FilmAsset] {
        (0..<count).map { index in
            let url = root.appendingPathComponent("F\(index + 1).png")
            var asset = FilmAsset(url: url, isConverted: true, filmAnalysis: .fallback)
            asset.filmAnalysis?.densityStatistics = statistics(index < count / 2 ? 1 : 0.5)
            return asset
        }
    }

    private func hintText(_ session: Session, _ roll: FilmRoll) -> String? {
        session.bridge.snapshot().rollExposureHints?[roll.id.uuidString]
    }

    /// A hint made afresh, whatever was kept.
    private func freshText(_ session: Session, _ roll: FilmRoll) -> String? {
        session.bridge.store.exposureHints.removeAll()
        session.bridge.store.recheckExposureHints()
        return hintText(session, roll)
    }

    @Test("Every change that matters for the exposure hint reaches the snapshot, in the language of the app")
    func followsPhotosAndLanguage() throws {
        let session = try Session()
        defer { session.cleanup() }
        let store = session.bridge.store
        let assets = makeAssets(8, in: session.root), roll = FilmRoll(name: "Cache", assets: assets)
        let other = FilmRoll(name: "Other", assets: makeAssets(6, in: session.root))
        store.rolls = [roll, other]
        store.selectedRollID = roll.id
        store.selectedAssetID = assets[0].id
        let first = try #require(hintText(session, roll))

        func check(changes: Bool, _ what: Comment, _ edit: () -> Void) {
            let before = hintText(session, roll)
            edit()
            let after = hintText(session, roll)
            #expect((after != before) == changes, what)
            #expect(after == freshText(session, roll), what)
        }
        check(changes: false, "slider") { store.mutateAsset(assets[0].id) { $0.adjustments.exposure = 1 } }
        check(changes: true, "analysis") { store.mutateAsset(assets[0].id) { $0.filmAnalysis?.densityStatistics = statistics(0.25) } }
        check(changes: true, "trash") { store.mutateAsset(assets[0].id) { $0.trashedAt = .now } }
        check(changes: true, "restored") { store.mutateAsset(assets[0].id) { $0.trashedAt = nil } }
        // The shot of a panorama does not count, unless that is in the trash.
        let panorama = other.assets[0].id
        check(changes: true, "stitched") { store.mutateAsset(assets[0].id) { $0.stitchedInto = panorama } }
        check(changes: true, "panorama in the trash") { store.mutateAsset(panorama) { $0.trashedAt = .now } }
        check(changes: true, "panorama restored") { store.mutateAsset(panorama) { $0.trashedAt = nil } }
        check(changes: true, "panorama deleted") { store.rolls[1].assets.removeFirst() }
        check(changes: true, "written directly") { store.rolls[0].assets[0].filmAnalysis?.densityStatistics = statistics(1) }
        check(changes: false, "copy") { store.createVirtualCopies() }
        #expect(hintText(session, roll) == first)

        session.platform.defaults.set("en", forKey: "JNLLanguage")
        // The tests have no tables, so only that it is worded again.
        _ = session.bridge.snapshot()
        #expect(session.bridge.exposureHints?.language == "en")
        session.platform.defaults.removeObject(forKey: "JNLLanguage")

        #expect(store.exposureHints[other.id] != nil)
        store.rolls[1].removedAt = .now
        #expect(hintText(session, other) == nil && store.exposureHints[other.id] == nil)
        for asset in store.rolls[0].assets { store.mutateAsset(asset.id) { $0.isSlide = true } }
        #expect(hintText(session, roll) == nil)
    }

    @Test("Only a roll whose photos changed is compared again")
    func comparesOnlyWhatChanged() throws {
        let session = try Session()
        defer { session.cleanup() }
        let store = session.bridge.store
        store.rolls = (0..<20).map { FilmRoll(name: "R\($0)", assets: makeAssets(36, in: session.root)) }
        _ = session.bridge.snapshot()
        #expect(store.exposureHintsChecked.count == 20 && store.exposureHints.count == 20)
        let revision = store.exposureHintRevision, id = store.rolls[3].assets[5].id
        store.mutateAsset(id) { $0.adjustments.exposure += 0.1 }
        #expect(store.exposureHintRevision == revision && store.exposureHintsChecked.count == 20)
        store.mutateAsset(id) { $0.filmAnalysis?.densityStatistics = statistics(0.3) }
        #expect(store.exposureHintsChecked == Set(store.rolls.map(\.id)).subtracting([store.rolls[3].id]))
        _ = session.bridge.snapshot()
        #expect(store.exposureHintsChecked.count == 20)
    }

    @Test("Undo restores hint text after trash and reanalysis")
    func undoRestoresVisibleHint() async throws {
        let session = try Session()
        defer { session.cleanup() }
        let store = session.bridge.store
        let assets = makeAssets(6, in: session.root)
        for asset in assets { try Data("scan".utf8).write(to: asset.url) }
        let roll = FilmRoll(name: "Undo", assets: assets)
        store.rolls = [roll]
        store.selectedRollID = roll.id
        store.selectedAssetID = assets[0].id
        let before = try #require(hintText(session, roll))

        store.moveSelectionToTrash()
        _ = hintText(session, roll)
        store.perform(.undo)
        #expect(hintText(session, roll) == before)

        store.reanalyzeSelectedFilm()
        for _ in 0..<200 where store.isRendering { try await Task.sleep(for: .milliseconds(5)) }
        store.perform(.undo)
        #expect(hintText(session, roll) == before)
    }

}
