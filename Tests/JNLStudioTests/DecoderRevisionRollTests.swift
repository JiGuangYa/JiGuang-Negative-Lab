import Foundation
import Testing
import JNLCore
@testable import JNLStudio

@MainActor
struct DecoderRevisionRollTests {
    private func photo(_ n: Int, _ source: DensityFilmBaseSource, _ revision: RawDecodeRevision?) -> FilmAsset {
        let base = source == .filmBorder
            ? RGBValue(red: 0.8, green: 0.3, blue: 0.2)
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
}
