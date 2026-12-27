import Foundation
import Testing
import JNLCore
@testable import JNLStudio

@MainActor
struct DecoderRevisionRollTests {
    private func photo(
        _ n: Int, _ source: DensityFilmBaseSource, _ revision: RawDecodeRevision?, red: Double = 0.8
    ) -> FilmAsset {
        let base = source == .filmBorder
            ? RGBValue(red: red, green: 0.3, blue: 0.2)
            : RGBValue(red: 0.5, green: 0.2, blue: 0.1)
        var analysis = FilmAnalysis.fallback
        analysis.rawDecodeRevision = revision
        analysis.densityStatistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: RGBValue(red: 0.02, green: 0.01, blue: 0.006),
            apertureSampleCount: 1_000,
            filmBaseSampleCount: 500,
            filmBaseSource: source,
            apertureHighlightLinear: RGBValue(red: 0.5, green: 0.2, blue: 0.1),
            rawDecodeRevision: revision
        )
        var asset = FilmAsset(
            url: URL(fileURLWithPath: "/tmp/none/\(n).nef"),
            isConverted: true,
            filmAnalysis: analysis
        )
        asset.adjustments.negativeConversionMethod = .densityV1
        return asset
    }

    @Test func addingExtendedPhotoDoesNotRemoveLegacyRollBase() throws {
        let oldBordered = (1...4).map { photo($0, .filmBorder, nil) }
        let oldBorderless = photo(9, .frameHighlight, nil)
        func reference(_ assets: [FilmAsset]) -> RollDensityReference? {
            LibraryStore.makeRollDensityReference(
                in: FilmRoll(name: "R", assets: assets), revision: nil, session: nil,
                rawDecodeRevision: .legacy
            )
        }
        let before = try #require(reference(oldBordered + [oldBorderless]))
        #expect(LibraryStore.renderedReference(before, for: oldBorderless) != nil)
        let mixed = reference(oldBordered + [oldBorderless, photo(10, .filmBorder, .extendedHighlights)])
        #expect(mixed != nil)
        #expect(LibraryStore.renderedReference(mixed, for: oldBorderless) != nil)
    }

    @Test func newBorderlessPhotoGetsMatchingBaseBeforeAnalysis() throws {
        let fresh = (1...4).map { photo($0, .filmBorder, .extendedHighlights) }
        let reference = try #require(LibraryStore.makeRollDensityReference(
            in: FilmRoll(name: "R", assets: fresh), revision: nil, session: nil,
            rawDecodeRevision: .extendedHighlights
        ))
        var new = FilmAsset(url: URL(fileURLWithPath: "/tmp/none/new.nef"), isConverted: true)
        new.adjustments.negativeConversionMethod = .densityV1
        #expect(LibraryStore.renderedReference(reference, for: new) != nil)
    }

    @Test func rollPackageRoundTripKeepsDecodeRevision() throws {
        var asset = photo(1, .filmBorder, .extendedHighlights)
        let roll = FilmRoll(name: "R", assets: [asset])
        let data = try JSONEncoder().encode(roll)
        let decoded = try JSONDecoder().decode(FilmRoll.self, from: data)
        #expect(decoded.assets.first?.filmAnalysis?.rawDecodeRevision == .extendedHighlights)
        asset.filmAnalysis?.rawDecodeRevision = nil
        let legacy = try JSONDecoder().decode(
            FilmRoll.self,
            from: JSONEncoder().encode(FilmRoll(name: "R", assets: [asset]))
        )
        #expect(legacy.assets.first?.filmAnalysis?.rawDecodeRevision == nil)
    }

    private func reference(
        _ assets: [FilmAsset], _ revision: RawDecodeRevision, _ decoder: RawDecodeEngine = .coreImage
    ) -> RollDensityReference? {
        LibraryStore.makeRollDensityReference(
            in: FilmRoll(name: "R", assets: assets), revision: nil, session: nil,
            rawDecodeRevision: revision, decoder: decoder
        )
    }

    /// Half a roll was developed before the update, the rest is scanned after it.
    @Test func anUnclippedOldBaseServesNewPhotosOnly() throws {
        let old = (1...4).map { photo($0, .filmBorder, nil) }
        var new = photo(9, .frameHighlight, .extendedHighlights)
        let base = try #require(reference(old, .extendedHighlights))
        #expect(LibraryStore.renderedReference(base, for: new, decoder: .coreImage) == base)
        new.filmAnalysis = nil
        #expect(LibraryStore.renderedReference(base, for: new, decoder: .coreImage) == base)
        // Clipped by the old decoder: too dark in red, so no base is better.
        #expect(reference((1...4).map { photo($0, .filmBorder, nil, red: 1.05) }, .extendedHighlights) == nil)
        // A developed photo never takes a base of the new decoder.
        let fresh = (1...4).map { photo($0, .filmBorder, .extendedHighlights) }
        #expect(reference(fresh, .legacy) == nil)
        let extended = try #require(reference(fresh, .extendedHighlights))
        #expect(LibraryStore.renderedReference(extended, for: photo(9, .frameHighlight, nil), decoder: .coreImage) == nil)
    }

    @Test func aForcedAnalysisIsMeasuredAgainstTheNewBase() throws {
        let base = try #require(reference((1...4).map { photo($0, .filmBorder, .extendedHighlights) }, .extendedHighlights))
        let old = photo(9, .frameHighlight, nil)
        #expect(LibraryStore.renderedReference(base, for: old, rawDecodeRevision: .extendedHighlights, decoder: .coreImage) == base)
        // Pasted settings and a moved frame clear the statistics only.
        var cleared = photo(10, .frameHighlight, .extendedHighlights)
        cleared.filmAnalysis?.densityStatistics = nil
        #expect(LibraryStore.renderedReference(base, for: cleared, decoder: .coreImage) == base)
    }

    @Test func thePortableDecoderKnowsOneRevision() throws {
        let clipped = (1...4).map { photo($0, .filmBorder, nil, red: 1.4) }
        let old = try #require(reference(clipped, .extendedHighlights, .portable))
        #expect(LibraryStore.renderedReference(old, for: photo(9, .frameHighlight, .extendedHighlights), decoder: .portable) == old)
        let new = try #require(reference((1...4).map { photo($0, .filmBorder, .extendedHighlights) }, .legacy, .portable))
        #expect(LibraryStore.renderedReference(new, for: photo(9, .frameHighlight, nil), decoder: .portable) == new)
        #expect(reference(clipped + [photo(5, .filmBorder, .extendedHighlights, red: 1.4)], .legacy, .portable)?.contributingFrameCount == 5)
    }
}
