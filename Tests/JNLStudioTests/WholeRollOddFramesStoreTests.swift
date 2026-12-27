import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
@Suite("Whole-roll odd frames through LibraryStore", .serialized)
struct WholeRollOddFramesStoreTests {
    private static func signal(_ base: RGBValue, _ scale: Double, _ density: Double) -> RGBValue {
        let value = RGBValue(red: base.red * pow(10, -density), green: base.green * pow(10, -density), blue: base.blue * pow(10, -density))
        return value.scaled(by: scale)
    }

    private static func scan(_ index: Int, scanGain: Double = 1, border: Bool = true,
                             shadow: Double = 0, maximum: Double = 1.2,
                             blackAndWhite: Bool = false) -> DensityStatistics {
        let base = RGBValue(red: 0.82, green: 0.55, blue: 0.36)
        let filmBase = signal(base, scanGain, 0)
        let dense = signal(base, scanGain, maximum + Double(index % 4) * 0.02)
        let ownCast = 0.1 + Double(index) * 0.035
        let middle = RGBValue(
            red: signal(base, scanGain, 0.45 * maximum).red,
            green: signal(base, scanGain, 0.50 * maximum).green,
            blue: signal(base, scanGain, (0.5 + ownCast) * maximum).blue
        )
        let shadowSignal = signal(base, scanGain, shadow)
        return DensityStatistics(
            filmBaseLinear: border ? filmBase : shadowSignal,
            maximumDensityLinear: dense,
            apertureSampleCount: 1_000,
            filmBaseSampleCount: border ? 200 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: border ? nil : shadowSignal,
            shadowLinear: shadowSignal,
            middleLinear: blackAndWhite ? RGBValue(red: middle.green, green: middle.green, blue: middle.green) : middle
        )
    }

    private func library(_ scans: [DensityStatistics], converted: Bool = true, blackAndWhite: Set<Int> = [], slides: Set<Int> = []) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(scans.indices.map { "F\($0 + 1).png" }) { assets in
            for index in assets.indices {
                assets[index].isConverted = converted
                assets[index].isSlide = slides.contains(index)
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = scans[index]
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.negativeConversionMethod = .densityV1
                if blackAndWhite.contains(index) {
                    assets[index].isBlackAndWhite = true
                    assets[index].adjustments.monochrome = MonochromeSettings()
                }
            }
        }
        for (index, scan) in scans.enumerated() {
            await library.engine.record(developed: scan, forFile: "F\(index + 1).png")
        }
        return library
    }

    private func finish(_ store: LibraryStore) async throws {
        store.startBatchConversion()
        for _ in 0..<2_000 where store.isBatchRunning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!store.isBatchRunning)
    }

    @Test("Store automatic balance applies cast and headroom per frame")
    func automaticBalanceAndHeadroom() async throws {
        let scans = (0..<8).map { index in
            Self.scan(index, shadow: index == 6 ? 0.25 : 0)
        }
        let library = try await library(scans, converted: false)
        defer { library.close() }
        let store = library.store
        try await finish(store)
        let assets = store.rolls[0].assets
        #expect(assets.allSatisfy { $0.adjustments.neutralWhiteBalance?.isAutomatic == true })
        #expect(assets[6].adjustments.densityCalibration?.isHeadroomAutomatic == true)
        #expect(assets[6].adjustments.densityCalibration?.whiteHeadroom != nil)
    }

    @Test("Store rejects a shared range when scanner exposure changes frame by frame")
    func scannerExposureVariationRejectsSharedRange() async throws {
        let gains = [1.0, 1.04, 0.82, 1.7, 0.68, 1.3, 0.55, 1.1]
        let scans = gains.enumerated().map { index, gain in Self.scan(index, scanGain: gain) }
        let library = try await library(scans)
        defer { library.close() }
        let store = library.store
        store.toggleSharedRange()
        #expect(store.rolls[0].sharedRange == nil)
        #expect(store.statusNotice.parts.first?.key == "studio.sharedRangeFew")
        let selected = store.rolls[0].assets[0]
        #expect(store.renderedRollDensityReference(for: selected) == nil)
    }

    @Test("Store shares a stable base with borderless frames")
    func stableBaseReachesBorderlessFrames() async throws {
        let scans = (0..<6).map { index in Self.scan(index, border: index < 4) }
        let library = try await library(scans)
        defer { library.close() }
        let store = library.store
        #expect(store.canPerform(.sharedRange))
        store.toggleSharedRange()
        #expect(store.rolls[0].sharedRange != nil)
        #expect(store.rolls[0].assets[4].adjustments.densityCalibration?.filmBase?.isRollWhite == true)
        #expect(store.rolls[0].assets[5].adjustments.densityCalibration?.filmBase?.isRollWhite == true)
    }

    @Test("Store keeps black-and-white and slides out of colour roll balance")
    func mixedFilmKinds() async throws {
        let scans = (0..<6).map { Self.scan($0) }
        let library = try await library(scans, blackAndWhite: [1], slides: [2])
        defer { library.close() }
        let store = library.store
        let ids = store.rolls[0].assets.map(\.id)
        await store.selectAsset(ids[0])
        for id in ids.dropFirst() { await store.selectAsset(id, mode: .toggle) }
        #expect(store.perform(.autoBalance))
        #expect(store.rolls[0].assets[1].adjustments.neutralWhiteBalance == nil)
        #expect(store.rolls[0].assets[2].adjustments.neutralWhiteBalance == nil)
        #expect(store.rolls[0].assets[0].adjustments.neutralWhiteBalance?.isAutomatic == true)
    }
}

private extension RGBValue {
    func scaled(by factor: Double) -> RGBValue {
        RGBValue(red: red * factor, green: green * factor, blue: blue * factor)
    }
}
