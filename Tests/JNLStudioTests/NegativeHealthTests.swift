import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct NegativeHealthStoreTests {
    /// Neutral base, as of black-and-white film, and a scene from `thin` to `dense`.
    private static func scan(_ thin: Double = 0.1, _ dense: Double = 1.3, border: Bool = true, measured: Bool = true) -> DensityStatistics {
        func light(_ density: Double) -> RGBValue {
            let value = 0.5 * pow(10, -density)
            return RGBValue(red: value, green: value, blue: value)
        }
        return DensityStatistics(
            filmBaseLinear: light(border ? 0 : thin), maximumDensityLinear: light(dense), apertureSampleCount: 1_000,
            filmBaseSampleCount: border ? 200 : 0, filmBaseSource: border ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: light(thin),
            greenDensities: measured ? (0..<21).map { (step: Int) -> Int in
                let density: Double = 0.30103 + thin + (dense - thin) * Double(step) / 20
                return Int((density * 1000).rounded())
            } : nil)
    }

    private func library(_ scans: [DensityStatistics?], stock: String = "") async throws -> DarkroomLibrary {
        // An analysis and its statistics name the decoder that made both.
        func analysis(_ scan: DensityStatistics) -> FilmAnalysis {
            var analysis = FilmAnalysis.fallback
            analysis.densityStatistics = scan
            analysis.rawDecodeRevision = .extendedHighlights
            analysis.densityStatistics?.rawDecodeRevision = .extendedHighlights
            return analysis
        }
        let library = try await DarkroomLibrary(scans.indices.map { "F\($0 + 1).png" }) { assets in
            for (index, scan) in scans.enumerated() {
                assets[index].isConverted = true
                assets[index].adjustments.negativeConversionMethod = .densityV1
                assets[index].filmAnalysis = scan.map(analysis)
            }
        }
        for (index, scan) in scans.enumerated() {
            guard let scan else { continue }
            await library.engine.record(developed: scan, forFile: "F\(index + 1).png")
            // A picture may have been made, and measured, before that.
            library.store.mutateAsset(library.store.rolls[0].assets[index].id) { $0.filmAnalysis = analysis(scan) }
        }
        if !stock.isEmpty { library.store.rolls[0].filmStock = stock }
        return library
    }

    @Test func readsTheNegativeAndSaysWhatIsMissing() async throws {
        let library = try await library([Self.scan(), Self.scan(border: false), Self.scan(measured: false), Self.scan(0, 0.4)])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        let before = store.rolls
        await store.selectAsset(ids[0])
        try await library.settle()
        let report = try #require(store.negativeReport)
        #expect(report.status == .ready && report.health?.verdict == .normal && report.summary.parts.first?.key == "negative.normal")
        #expect(report.roll == nil && report.unmeasured == 0)
        let lines = store.negativeReportLines.map(\.text)
        #expect(lines.count == 4 && lines[0].hasPrefix("F1.png") && lines[2].contains("0.10") && lines[2].contains("1.20"))
        // The base of the other frames serves one without a border.
        await store.selectAsset(ids[1])
        try await library.settle()
        #expect(store.negativeReport?.status == .ready)
        await store.selectAsset(ids[3])
        try await library.settle()
        #expect(store.negativeReport?.health?.verdict == .thin)
        #expect(store.rolls[0].assets[0] == before[0].assets[0])
        // Slides and undeveloped negatives have no section.
        store.mutateSelectedAsset { $0.isSlide = true }
        #expect(store.negativeReport == nil && !store.canPerform(.negativeHealth) && store.refusal(of: .negativeHealth) != nil)
    }

    @Test func aFrameWithoutABaseHasNoVerdict() async throws {
        let library = try await library([Self.scan(border: false)])
        defer { library.close() }
        let store = library.store
        let report = try #require(store.negativeReport)
        #expect(report.status == .needsBase && report.health == nil && store.negativeReportLines.isEmpty)
        // A sampled base is enough.
        store.mutateSelectedAsset {
            $0.adjustments.densityCalibration = DensityCalibration(filmBase: DensityReference(
                linearRGB: RGBValue(red: 0.5, green: 0.5, blue: 0.5), point: NormalizedPoint(x: 0.5, y: 0.02), sourceFlatFieldRevision: nil))
        }
        #expect(store.negativeReport?.status == .ready)
    }

    @Test func measuresOldAnalysesWithoutTouchingTheLibrary() async throws {
        let library = try await library([Self.scan(measured: false)] + Array(repeating: Self.scan(0.2, 0.7, measured: false), count: 6), stock: "Ilford HP5 Plus")
        defer { library.close() }
        let store = library.store
        for index in 1...7 { await library.engine.record(Self.scan(0.2, 0.7), forFile: "F\(index).png") }
        await store.selectAsset(store.rolls[0].assets[0].id)
        try await library.settle()
        let before = store.rolls
        #expect(store.negativeReport?.status == .needsMeasuring && store.negativeReport?.unmeasured == 6)
        store.measureNegative()
        #expect(store.negativeReport?.pending == 1)
        for _ in 0..<400 where store.negativeReport?.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.negativeReport?.status == .ready && store.negativeReport?.roll == nil && store.negativeReport?.unmeasured == 6)
        store.measureNegative(roll: true)
        #expect(store.negativeReport?.pending == 6)
        for _ in 0..<400 where store.negativeReport?.pending != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.negativeReport?.unmeasured == 0 && store.negativeReport?.roll?.parts.first?.key == "negative.roll.softContrast")
        #expect(store.rolls == before && !library.history.canUndo)
        store.measureNegative(roll: true)
        #expect(store.negativeReport?.pending == nil, "nothing is left to measure")
    }

    @Test func theSectionStaysOpenAcrossLaunches() async throws {
        let library = try await library([Self.scan()])
        defer { library.close() }
        #expect(library.store.isOn(.negativeHealth) == false)
        library.store.perform(.negativeHealth)
        #expect(library.store.isOn(.negativeHealth) == true)
        #expect(library.platform.defaults.bool(forKey: "JNLShowsNegativeHealth"))
    }
}
