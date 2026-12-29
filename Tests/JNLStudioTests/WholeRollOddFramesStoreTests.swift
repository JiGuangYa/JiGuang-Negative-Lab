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

    /// Seed the Dmax provenance just as a completed analysis does. An
    /// incomplete fixture starts a thumbnail remeasurement while the test
    /// engine is still being prepared.
    private func measuredLibrary(_ scans: [DensityStatistics]) async throws -> DarkroomLibrary {
        let analyses = scans.map { stats -> FilmAnalysis in
            var analysis = FilmAnalysis.fallback
            analysis.densityStatistics = stats
            return analysis
        }
        let measured = scans.map { stats -> DensityStatistics in
            var value = stats
            if stats.filmBaseSource == .frameHighlight {
                let ref = RollDensityReference.make(from: analyses, flatFieldRevision: nil, scanSession: stats.scanSession)
                value.maximumDensityBaseLinear = ref?.base(for: stats, flatFieldRevision: nil)
            }
            return value
        }
        return try await library(measured)
    }

    @Test("Fresh scans share the measured colour, only verified crops join the range")
    func changingExposureSharesOnlyVerifiedFrames() async throws {
        let gains = [0.35, 0.51, 0.69, 0.76, 0.58, 0.42, 0.62]
        let scans = gains.enumerated().map { index, gain -> DensityStatistics in
            var stats = Self.scan(index, scanGain: gain, border: index < 4, shadow: index == 6 ? 0.5 : 1.05)
            stats.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100,
                                                   apertureFNumber: 8, isoSpeed: index == 5 ? nil : 100)
            return stats
        }
        let library = try await measuredLibrary(scans)
        defer { library.close() }
        let store = library.store, frames = store.rolls[0].assets
        let ref = try #require(store.renderedRollDensityReference(for: frames[4]))
        #expect(abs(ref.filmBaseLinear.green - 0.55 * gains[4]) < 1e-12)
        let source = try #require(PreviewSourceIdentity(frames[4]))
        let rendered = PreviewRenderFingerprint(source: source, render: store.thumbnailFingerprint(for: frames[4]))
        #expect(rendered.rollBase == ref.filmBaseLinear)
        for frame in frames.suffix(2) { #expect(store.renderedRollDensityReference(for: frame) == nil) }
        store.showConsistency()
        let notes = store.consistencyNotes.compactMap { $0.parts.first?.key }
        #expect(notes.contains("consistency.baseExposure") && notes.contains("consistency.baseShadows"))
        store.endConsistency()
        store.toggleSharedRange()
        let assets = store.rolls[0].assets
        #expect(assets[4].adjustments.densityCalibration?.filmBase?.linearRGB == ref.filmBaseLinear)
        #expect(assets[4].adjustments.densityCalibration?.maximumDensity?.isRollWhite == true)
        #expect(assets[5].adjustments.densityCalibration == nil)
        #expect(assets[6].adjustments.densityCalibration?.filmBase?.isRollWhite == true)
        library.history.undo()
        #expect(store.rolls[0].sharedRange == nil && store.rolls[0].assets == frames)
    }

    @Test("Choosing the range includes verified crops even in shadow, and switching it off restores automatic development")
    func explicitRangeMatchesTheMeasuredBorder() async throws {
        let gains = [0.35, 0.51, 0.69, 0.76, 0.58, 0.42, 0.62]
        let scans = gains.enumerated().map { index, gain -> DensityStatistics in
            var stats = Self.scan(0, scanGain: gain, border: index < 4, shadow: 0.42)
            stats.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            stats.apertureHighlightLinear = stats.shadowLinear
            if index != 6 {
                let iso = index.isMultiple(of: 2) ? 100.0 : 200.0
                stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / iso,
                                                       apertureFNumber: 8, isoSpeed: iso)
            }
            return stats
        }
        let library = try await library(scans)
        defer { library.close() }
        let store = library.store
        let ids = Set(store.rolls[0].assets.map(\.id))
        _ = store.takeRollWhites(for: ids)
        store.balanceAutomatically(ids)
        let before = store.rolls[0].assets
        #expect(before[0].adjustments.densityCalibration?.isHeadroomAutomatic == true)
        #expect(before.suffix(3).allSatisfy { store.renderedRollDensityReference(for: $0) == nil })
        store.toggleSharedRange()
        let assets = store.rolls[0].assets
        #expect(store.sharedRangeSummary(of: store.rolls[0]) == SharedRangeSummary(isOn: true, shared: 6, alone: 1))
        #expect(assets[6].adjustments == before[6].adjustments)
        store.showConsistency()
        let notes = store.consistencyNotes.compactMap { $0.parts.first }
        #expect(notes.first { $0.key == "consistency.baseExposure" }?.arguments == ["7"])
        #expect(notes.allSatisfy { $0.key != "consistency.baseShadows" })
        store.endConsistency()

        // The same samples in linear scan space, seen through four real
        // borders and two tight crops at different shutter speeds and ISOs.
        func picture(_ index: Int) throws -> [ColorScience.Lab] {
            let photo = assets[index], settings = photo.adjustments
            let analysis = try #require(photo.filmAnalysis)
            let profile = store.densityProfile(of: photo, settings.densityCalibration, analysis)
            #expect(settings.densityCalibration?.filmBase?.isRollWhite == true)
            #expect(settings.densityCalibration?.maximumDensity?.isRollWhite == true)
            return ColorChecker.referenceLinear.map { patch in
                let signal = RGBValue(red: 0.82 * pow(10, -0.42 - 0.78 * patch.red),
                                      green: 0.55 * pow(10, -0.42 - 0.78 * patch.green),
                                      blue: 0.36 * pow(10, -0.42 - 0.78 * patch.blue))
                let d = profile.normalizedDensity(forLinearRGB: signal.scaled(by: gains[index]))
                let balance = settings.neutralWhiteBalance?.effectiveGains
                func paper(_ channel: Double, _ gain: Double?) -> Double {
                    let value = DensityDevelopmentProfile.paperCurve(channel, grade: settings.gamma)
                    return ColorScience.decodeSRGB(min(1, ColorScience.encodeSRGB(value) * (gain ?? 1)))
                }
                return ColorScience.lab(fromLinearSRGB: RGBValue(red: paper(d.red, balance?.red),
                    green: paper(d.green, balance?.green), blue: paper(d.blue, balance?.blue)))
            }
        }
        let reference = try picture(0)
        for index in 1..<6 {
            let errors = zip(try picture(index), reference).map { ColorScience.deltaE2000($0, $1) }
            #expect(try #require(errors.max()) < 0.5)
        }
        store.toggleSharedRange()
        #expect(store.rolls[0].sharedRange == nil)
        #expect(store.rolls[0].assets.map(\.adjustments) == before.map(\.adjustments))
    }

    @Test("Rounded third-stop shutters and flare on matched copies")
    func roundedShuttersAndFlare() async throws {
        let base = RGBValue(red: 0.82, green: 0.55, blue: 0.36)
        let chart = ColorChecker.referenceLinear.map { patch in
            RGBValue(red: base.red * pow(10, -0.42 - 0.78 * patch.red),
                     green: base.green * pow(10, -0.42 - 0.78 * patch.green),
                     blue: base.blue * pow(10, -0.42 - 0.78 * patch.blue))
        }
        let mean = RGBValue(red: chart.map(\.red).reduce(0, +), green: chart.map(\.green).reduce(0, +),
                            blue: chart.map(\.blue).reduce(0, +)).scaled(by: 1 / Double(chart.count))
        // Ten triplets, each with a measured copy, a crop, and another
        // measured copy. The flare term ramps from 0 to 8% over the roll.
        for stepped in [false, true] {
            var signals = [[RGBValue]](), scans = [DensityStatistics]()
            for index in 0..<30 {
                let order = stepped ? (index % 3) * 10 + index / 3 : index
                let gain = (0.15 + 0.33 * Double(order) / 29) / base.green
                let iso = index.isMultiple(of: 2) ? 200.0 : 100.0
                let shutter = pow(2.0, (3 * log2(gain / iso)).rounded() / 3)
                let flare = mean.scaled(by: 0.08 * Double(index) / 29)
                func signal(_ rgb: RGBValue) -> RGBValue {
                    RGBValue(red: rgb.red + flare.red, green: rgb.green + flare.green,
                             blue: rgb.blue + flare.blue).scaled(by: gain)
                }
                signals.append(chart.map(signal))
                let border = index % 3 != 1
                let shadow = signal(base.scaled(by: pow(10, -0.42)))
                let session = DensityScanSession(camera: "Camera", exposureTimeSeconds: shutter, isoSpeed: iso)
                scans.append(DensityStatistics(
                    filmBaseLinear: border ? signal(base) : shadow,
                    maximumDensityLinear: signal(base.scaled(by: pow(10, -1.2))),
                    apertureSampleCount: 1000, filmBaseSampleCount: border ? 100 : 0,
                    filmBaseSource: border ? .filmBorder : .frameHighlight,
                    apertureHighlightLinear: shadow, shadowLinear: shadow, scanSession: session,
                    rollBaseRevision: DensityStatistics.currentRollBaseRevision))
            }
            let library = try await measuredLibrary(scans)
            defer { library.close() }
            let store = library.store
            store.toggleSharedRange()
            let photos = store.rolls[0].assets
            // The ramp has 13/20 agreeing exposures, the jumps only 11/20.
            #expect(store.sharedRangeSummary(of: store.rolls[0]).shared == (stepped ? 20 : 30))
            func picture(_ index: Int) throws -> [ColorScience.Lab] {
                let photo = photos[index], calibration = photo.adjustments.densityCalibration
                let analysis = try #require(photo.filmAnalysis)
                let profile = store.densityProfile(of: photo, calibration, analysis)
                #expect(calibration?.filmBase?.isRollWhite == true)
                if index % 3 != 1 { #expect(profile.baseLinear.green == scans[index].filmBaseLinear.green) }
                func paper(_ value: Double) -> Double {
                    DensityDevelopmentProfile.paperCurve(value, grade: photo.adjustments.gamma)
                }
                return signals[index].map { rgb in
                    let d = profile.normalizedDensity(forLinearRGB: rgb)
                    return ColorScience.lab(fromLinearSRGB: RGBValue(red: paper(d.red), green: paper(d.green), blue: paper(d.blue)))
                }
            }
            var bordered = [Double](), crops = [Double]()
            for start in stride(from: 0, to: 30, by: 3) {
                let reference = try picture(start)
                bordered += zip(reference, try picture(start + 2)).map { ColorScience.deltaE2000($0, $1) }
                if !stepped {
                    crops += zip(reference, try picture(start + 1)).map { ColorScience.deltaE2000($0, $1) }
                } else {
                    #expect(photos[start + 1].adjustments.densityCalibration?.filmBase == nil)
                }
            }
            #expect(try #require(bordered.max()) < 0.5)
            func summary(_ values: [Double]) -> [Double] {
                let sorted = values.sorted()
                return [values.reduce(0, +) / Double(values.count), sorted[Int(ceil(0.95 * Double(values.count))) - 1], sorted.last!]
            }
            let expected = stepped ? [0.134867, 0.206789, 0.306298] : [0.131845, 0.207353, 0.305580]
            for (value, target) in zip(summary(bordered), expected) { #expect(abs(value - target) < 0.00001) }
            if !stepped {
                for (value, target) in zip(summary(crops), [1.412827, 2.581967, 2.637526]) { #expect(abs(value - target) < 0.00001) }
            }
        }
    }

    @Test("Roll white uses the verified base, and skips an untagged crop")
    func rollWhiteFollowsTheBase() async throws {
        let gains = [0.35, 0.51, 0.69, 0.76, 0.58, 0.42]
        let scans = gains.enumerated().map { index, gain -> DensityStatistics in
            var stats = Self.scan(0, scanGain: gain, border: index < 4, shadow: 1.05)
            stats.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            if index != 5 {
                stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, isoSpeed: 100)
            }
            if index >= 4 { stats.maximumDensityLinear.blue *= 0.5 }
            return stats
        }
        let library = try await measuredLibrary(scans)
        defer { library.close() }
        let store = library.store, frames = store.rolls[0].assets
        let base = try #require(store.renderedRollDensityReference(for: frames[4])?.filmBaseLinear)
        let changes = store.rollAnchors(of: store.rolls[0])
        let white = try #require(changes[frames[4].id]?.maximumDensity?.linearRGB)
        let range = DensityDevelopmentProfile.rawDensity(base: base, signal: white)
        #expect(abs(range.red - range.blue) < 1e-12 && abs(range.green - range.blue) < 1e-12)
        #expect(changes[frames[5].id] == nil)
    }

    @Test("Other film, slides and mixed light do not establish a copy exposure")
    func incompatibleBorders() async throws {
        let gains = [0.35, 0.51, 0.69, 0.76, 0.58]
        let scans = gains.enumerated().map { index, gain -> DensityStatistics in
            var stats = Self.scan(0, scanGain: gain, border: index < 4, shadow: 1.05)
            stats.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, isoSpeed: 100)
            return stats
        }
        let mixed = try await library(scans, blackAndWhite: [2], slides: [3])
        defer { mixed.close() }
        let crop = mixed.store.rolls[0].assets[4]
        #expect(mixed.store.renderedRollDensityReference(for: crop) == nil)
        mixed.store.toggleSharedRange()
        #expect(mixed.store.rolls[0].sharedRange == nil)

        var different = scans
        different[1].filmBaseLinear.blue *= 1.5
        different[2].filmBaseLinear.blue *= 0.6
        let other = try await library(different)
        defer { other.close() }
        let store = other.store
        #expect(store.renderedRollDensityReference(for: store.rolls[0].assets[4]) == nil)
        store.toggleSharedRange()
        #expect(store.rolls[0].sharedRange == nil)
        store.showConsistency()
        #expect(store.consistencyNotes.contains { $0.parts.first?.key == "consistency.baseSetup" })
        store.endConsistency()
    }

    @Test("A dissimilar decoder cannot validate or invalidate a measured series")
    func measuredRevisionSubset() throws {
        var photos = [0.4, 0.5, 0.6, 0.7].enumerated().map { index, gain -> FilmAsset in
            let revision: RawDecodeRevision = index == 0 ? .legacy : .extendedHighlights
            var analysis = FilmAnalysis.fallback
            analysis.rawDecodeRevision = revision
            var stats = Self.scan(0, scanGain: gain)
            stats.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            stats.rawDecodeRevision = revision
            stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, isoSpeed: 100)
            analysis.densityStatistics = stats
            return FilmAsset(url: URL(fileURLWithPath: "F\(index).png"), isConverted: true, filmAnalysis: analysis)
        }
        let target = DensityScanSession(camera: "Camera", exposureTimeSeconds: 0.0055, isoSpeed: 100)
        for engine in [RawDecodeEngine.coreImage, .portable] {
            let ref = LibraryStore.makeRollDensityReference(in: FilmRoll(name: "R", assets: photos),
                revision: nil, session: target, rawDecodeRevision: .extendedHighlights, decoder: engine)
            #expect(ref?.contributingFrameCount == 3 && ref?.exposureVerified == true)
        }
        photos.removeLast()
        let missing = LibraryStore.makeRollDensityReference(in: FilmRoll(name: "R", assets: photos),
            revision: nil, session: target, rawDecodeRevision: .extendedHighlights, decoder: .portable)
        #expect(missing == nil)
    }

    @Test("Opening a pre-update library keeps its anchors until explicit reanalysis")
    func legacyExposureLibrary() async throws {
        let gains = [0.35, 0.51, 0.69, 0.76, 0.58, 0.42]
        let scans = gains.enumerated().map { index, gain -> DensityStatistics in
            var stats = Self.scan(index, scanGain: gain, border: index < 4, shadow: 1.05)
            stats.rawDecodeRevision = .extendedHighlights
            stats.scanSession = DensityScanSession(camera: "Camera", exposureTimeSeconds: gain / 100, apertureFNumber: 8, isoSpeed: 100)
            return stats
        }
        let library = try await DarkroomLibrary(scans.indices.map { "F\($0).png" }) { assets in
            for index in assets.indices {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = scans[index]
                analysis.rawDecodeRevision = .extendedHighlights
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.negativeConversionMethod = .densityV1
            }
        }
        defer { library.close() }
        let store = library.store, assets = store.rolls[0].assets
        let data = try Data(contentsOf: library.root.appendingPathComponent("library.json"))
        #expect(!String(decoding: data, as: UTF8.self).contains("rollBaseRevision"))
        for frame in assets.suffix(2) {
            #expect(store.renderedRollDensityReference(for: frame) == nil)
            var fresh = try #require(frame.filmAnalysis?.densityStatistics)
            fresh.rollBaseRevision = DensityStatistics.currentRollBaseRevision
            await library.engine.record(developed: fresh, forFile: frame.filename)
        }
        #expect(assets.map { $0.filmAnalysis?.densityStatistics } == scans.map(Optional.some))
        store.measureAgain([assets[4].id, assets[5].id])
        await store.awaitBatch()
        let saved = try library.saved()
        for frame in saved.suffix(2) {
            #expect(frame.filmAnalysis?.densityStatistics?.rollBaseRevision == DensityStatistics.currentRollBaseRevision)
            #expect(store.renderedRollDensityReference(for: frame) != nil)
        }
        #expect(saved.prefix(4).map(\.filmAnalysis) == assets.prefix(4).map(\.filmAnalysis))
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
