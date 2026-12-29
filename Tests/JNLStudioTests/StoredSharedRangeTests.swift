import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite("Previously shared negatives")
@MainActor
struct StoredSharedRangeTests {
    /// 0.37.1, three clear edges and one crop. Keep both the old wire
    /// format and the saved anchors independent of today's estimator.
    private let storedRange = """
    {"setups":[{
        "key":{"camera":"Camera","knowsAperture":false,"knowsISO":true,"isBlackAndWhite":false},
        "base":{"red":0.75,"green":0.5,"blue":0.25},"ratio":{"red":0.9999999999999999,"green":1,"blue":1},
        "level":1,"frames":4,"revision":"extendedHighlights",
        "exposure":{"camera":"Camera","colour":{"red":1.5,"green":1,"blue":0.5},
                    "perUnit":{"red":0.75,"green":0.5,"blue":0.25}}
    }]}
    """

    private func signal(_ gain: Double) -> RGBValue {
        RGBValue(red: 0.75 * gain, green: 0.5 * gain, blue: 0.25 * gain)
    }

    private func scan(_ gain: Double, border: Bool) -> DensityStatistics {
        let dark = signal(0.875 * gain)
        return DensityStatistics(
            filmBaseLinear: border ? signal(gain) : dark, maximumDensityLinear: signal(gain * 0.1),
            apertureSampleCount: 1_000, filmBaseSampleCount: border ? 100 : 0,
            filmBaseSource: border ? .filmBorder : .frameHighlight, apertureHighlightLinear: dark, shadowLinear: dark,
            scanSession: DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, isoSpeed: 100),
            rawDecodeRevision: .extendedHighlights, rollBaseRevision: 1)
    }

    /// Render the same ramp through the CPU reference on each snapshot.
    private func pixels(_ asset: FilmAsset) throws -> RGBA8Image {
        let analysis = try #require(asset.filmAnalysis)
        let edit = asset.adjustments
        let profile = DensityDevelopmentProfile(analysis: analysis, calibration: edit.densityCalibration)
        #expect(profile.isValid && profile.usesManualBase && profile.usesManualMaximumDensity)
        let ramp = [0.875, 0.64, 0.3, 0.12].flatMap { level -> [UInt8] in
            let value = signal(0.75 * level)
            return [value.red, value.green, value.blue].map { UInt8((ColorScience.encodeSRGB($0) * 255).rounded()) } + [255]
        }
        let image = try RGBA8Image(width: 4, height: 1, pixels: ramp)
        let settings = NegativeDevelopmentSettings(
            gammaScale: edit.gamma, preserveSprockets: false, neutralWhiteBalance: edit.neutralWhiteBalance,
            conversionMethod: edit.resolvedNegativeConversionMethod, densityCalibration: edit.densityCalibration,
            paperResponse: edit.paperResponse)
        return try NegativeDeveloper.develop(image, analysis: analysis, settings: settings)
    }

    @Test("Opening, rating, exporting and adding a crop keep the previous roll's saved density anchors")
    func existingRange() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let range = try JSONDecoder().decode(SharedDensityRange.self, from: Data(storedRange.utf8))
        let assets = try [0.25, 0.5, 1.0, 0.75].enumerated().map { index, gain -> FilmAsset in
            let url = root.appendingPathComponent("\(index).png")
            try Data([UInt8(index)]).write(to: url)
            var analysis = FilmAnalysis.fallback
            analysis.rawDecodeRevision = .extendedHighlights
            analysis.densityStatistics = scan(gain, border: index < 3)
            var photo = FilmAsset(url: url, isConverted: true, filmAnalysis: analysis)
            photo.adjustments.negativeConversionMethod = .densityV1
            func anchor(_ value: RGBValue) -> DensityReference {
                var sample = DensityReference(linearRGB: value, sourceAssetID: photo.id)
                sample.isRollWhite = true
                return sample
            }
            photo.adjustments.densityCalibration = DensityCalibration(
                filmBase: anchor(signal(gain)), maximumDensity: anchor(signal(0.1 * gain)))
            return photo
        }
        var roll = FilmRoll(name: "Test", assets: assets)
        roll.sharedRange = range
        try JSONEncoder().encode([roll]).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let store = library.store, crop = assets[3], before = try pixels(crop)
        await store.startup?.value
        #expect(store.rolls.first?.sharedRange == range)
        await store.selectAsset(crop.id)
        await store.awaitPreview()
        #expect(try pixels(library.asset) == before)
        store.setRating(4)
        #expect(library.asset.rating == 4)
        store.enqueueExports([library.asset], recipe: .standardJPEG, folder: root.appendingPathComponent("prints"))
        await store.exportQueueTask?.value
        let job = try #require(store.exportJobs.first)
        #expect(job.status == .completed && job.rollDensityReference == nil)
        #expect(job.asset.adjustments.densityCalibration == crop.adjustments.densityCalibration)
        #expect(try pixels(job.asset) == before)

        let next = root.appendingPathComponent("next.png")
        try Data([4]).write(to: next)
        await library.engine.record(developed: scan(0.625, border: false), forFile: next.lastPathComponent)
        await store.importURLs([next], into: roll.id)
        store.convertImport()
        await store.batchTask?.value
        await store.awaitPreview()
        let saved = try library.saved()
        let arrival = try #require(saved.first { $0.url == next })
        let reference = try #require(arrival.adjustments.densityCalibration?.filmBase)
        #expect(reference.isRollWhite == true && reference.linearRGB == signal(0.625))
        #expect(store.rolls.first?.sharedRange == range)
        for original in assets {
            let current = try #require(saved.first { $0.id == original.id })
            #expect(current.adjustments == original.adjustments)
            if current.id == crop.id { #expect(try pixels(current) == before) }
        }

        await store.selectAsset(crop.id)
        store.clearDensityCalibration()
        #expect(store.sharedRangeRole(of: library.asset) == .alone)
        library.history.undo()
        #expect(store.sharedRangeRole(of: library.asset) == .shared)
        #expect(try pixels(library.asset) == before)
        store.perform(.redo)
        #expect(store.sharedRangeRole(of: library.asset) == .alone)
        await store.awaitPreview()
    }
}
