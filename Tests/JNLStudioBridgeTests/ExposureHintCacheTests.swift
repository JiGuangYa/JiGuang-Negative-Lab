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

    private func cacheFingerprint(_ session: Session, _ roll: FilmRoll) -> Int? {
        _ = session.bridge.snapshot()
        return session.bridge.store.exposureHintCache[roll.id]?.fingerprint
    }

    @Test("Exposure hint cache fingerprints every analysis-relevant change")
    func invalidatesForPhotoChangesAndLanguage() throws {
        let session = try Session()
        defer { session.cleanup() }
        let store = session.bridge.store
        let assets = makeAssets(6, in: session.root)
        let roll = FilmRoll(name: "Cache", assets: assets)
        store.rolls = [roll]
        store.selectedRollID = roll.id
        store.selectedAssetID = assets[0].id

        let first = try #require(cacheFingerprint(session, roll))
        let firstText = try #require(hintText(session, roll))
        #expect(store.exposureHintCache.count == 1)
        #expect(cacheFingerprint(session, roll) == first)

        let photo = assets[0]
        store.mutateAsset(photo.id) { $0.filmAnalysis?.densityStatistics = statistics(0.25) }
        let changedAnalysis = try #require(cacheFingerprint(session, roll))
        #expect(changedAnalysis != first)
        #expect(try #require(hintText(session, roll)) != firstText)

        store.mutateAsset(photo.id) { $0.isBlackAndWhite = true }
        let changedKind = try #require(cacheFingerprint(session, roll))
        #expect(changedKind != changedAnalysis)

        store.createVirtualCopies()
        let changedCopy = try #require(cacheFingerprint(session, roll))
        #expect(store.rolls[0].assets.map(\.isVirtualCopy).contains(true))
        #expect(changedCopy == changedKind)
        #expect(hintText(session, roll) != nil)

        let copy = try #require(store.rolls[0].assets.first { $0.isVirtualCopy })
        store.mutateAsset(copy.id) { $0.trashedAt = Date(timeIntervalSinceReferenceDate: 1) }
        let trashed = try #require(cacheFingerprint(session, roll))
        #expect(trashed != changedCopy)
        store.mutateAsset(copy.id) { $0.trashedAt = nil }
        let restored = try #require(cacheFingerprint(session, roll))
        #expect(restored != trashed)

        store.mutateAsset(copy.id) { $0.stitchedFrom = [UUID()] }
        let stitched = try #require(cacheFingerprint(session, roll))
        #expect(stitched != restored)

        let second = FilmRoll(name: "Removed", assets: makeAssets(6, in: session.root))
        store.rolls.append(second)
        _ = cacheFingerprint(session, second)
        #expect(store.exposureHintCache[second.id] != nil)
        if let index = store.rolls.firstIndex(where: { $0.id == second.id }) { store.rolls[index].removedAt = Date.now }
        #expect(store.rolls.first { $0.id == second.id }?.removedAt != nil)
        _ = session.bridge.snapshot()
        #expect(store.exposureHintCache[second.id] == nil)

        let slideIDs = store.rolls[0].assets.map(\.id)
        for id in slideIDs { store.mutateAsset(id) { $0.isSlide = true } }
        #expect(hintText(session, roll) == nil)
        let beforeLanguage = try #require(store.exposureHintCache[roll.id]?.fingerprint)
        session.platform.defaults.set("en", forKey: "JNLLanguage")
        let english = session.bridge.snapshot()
        #expect(english.preferences.language == .english)
        #expect(store.exposureHintCache[roll.id]?.fingerprint == beforeLanguage)
        session.platform.defaults.set("zh-Hans", forKey: "JNLLanguage")
        let chinese = session.bridge.snapshot()
        #expect(chinese.preferences.language == .simplifiedChinese)
        #expect(store.exposureHintCache[roll.id]?.fingerprint == beforeLanguage)
    }
    @Test("Bridge snapshots reuse cached exposure analyses")
    func snapshotCachePerformance() throws {
        let session = try Session()
        defer { session.cleanup() }
        let store = session.bridge.store
        for (rollCount, photoCount) in [(100, 36), (300, 36), (3, 1_000)] {
            store.rolls = (0..<rollCount).map { index in
                FilmRoll(name: "R\(index)", assets: makeAssets(photoCount, in: session.root))
            }
            store.exposureHintCache.removeAll()
            let clock = ContinuousClock()
            let firstStart = clock.now
            _ = session.bridge.snapshot()
            let first = firstStart.duration(to: clock.now)
            let nextStart = clock.now
            _ = session.bridge.snapshot()
            let next = nextStart.duration(to: clock.now)
            let firstRoll = try #require(store.rolls.first)
            let sliderPhoto = try #require(firstRoll.assets.first)
            store.mutateAsset(sliderPhoto.id) { $0.adjustments.exposure += 0.1 }
            let sliderStart = clock.now
            _ = session.bridge.snapshot()
            let slider = sliderStart.duration(to: clock.now)
            let revisions = Set(store.exposureHintCache.values.map(\.fingerprint))
            print("exposure hint cache \(rollCount)x\(photoCount): first=\(first), next=\(next), slider=\(slider), cache=\(store.exposureHintCache.count), revisions=\(revisions.count)")
            #expect(store.exposureHintCache.count == rollCount)
            #expect(revisions.count == 1)
        }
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
