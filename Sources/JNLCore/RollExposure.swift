import Foundation

/// Independent of the picture. A border gives both the colour and the
/// strength of the clear film. Transferring that strength to a crop needs
/// a second check against the camera's recorded exposures.
struct RollExposure: Codable, Hashable, Sendable {
    let colour: RGBValue
    let camera: String?
    let aperture: Double?
    let perUnit: RGBValue?

    private static let tolerance = log(1.04)

    static func median(_ values: [RGBValue]) -> RGBValue {
        RGBValue(red: LinearDensityAnalyzer.median(values.map(\.red)),
                 green: LinearDensityAnalyzer.median(values.map(\.green)),
                 blue: LinearDensityAnalyzer.median(values.map(\.blue)))
    }

    private static func light(_ session: DensityScanSession?) -> Double? {
        guard let session, session.camera != nil, let time = session.exposureTimeSeconds,
              let iso = session.isoSpeed, time > 0, iso > 0 else { return nil }
        // Same units and order of operations as the existing shared range.
        // An unrecorded aperture must be unrecorded throughout.
        let value = time * iso / pow(session.apertureFNumber ?? 1, 2)
        return value.isFinite && value > 0 ? value : nil
    }

    init?(_ borders: [DensityStatistics]) {
        guard let first = borders.first, borders.count >= SharedDensityRange.minimumFrames,
              borders.allSatisfy({ $0.filmBaseSource == .filmBorder && $0.filmBaseLinear.isFinitePositive
                  && $0.scanSession?.camera == first.scanSession?.camera
                  && $0.scanSession?.apertureFNumber == first.scanSession?.apertureFNumber }) else { return nil }
        let ratios = borders.map { $0.filmBaseLinear.scaled(by: 1 / $0.filmBaseLinear.green) }
        let middle = Self.median(ratios)
        guard ratios.allSatisfy({ LinearDensityAnalyzer.agrees($0, middle, tolerance: Self.tolerance) }) else { return nil }
        colour = middle
        camera = first.scanSession?.camera
        aperture = first.scanSession?.apertureFNumber

        // At one exposure the response to a change is unknown. A clipped
        // channel, a varying lamp or an ISO tag unrelated to linear gain also
        // disqualifies the fit. Never discard contradictory measurements.
        let lights = borders.compactMap { Self.light($0.scanSession) }
        guard lights.count == borders.count, let low = lights.min(), let high = lights.max(),
              high > low * 1.08 else { perUnit = nil; return }
        let signals = zip(borders, lights).map { $0.filmBaseLinear.scaled(by: 1 / $1) }
        let unit = Self.median(signals)
        perUnit = signals.allSatisfy { LinearDensityAnalyzer.agrees($0, unit, tolerance: Self.tolerance) } ? unit : nil
    }

    func predictedBase(_ session: DensityScanSession?) -> RGBValue? {
        guard let perUnit, session?.camera == camera, session?.apertureFNumber == aperture,
              let light = Self.light(session) else { return nil }
        let base = perUnit.scaled(by: light)
        return base.isFinitePositive ? base : nil
    }

    func measuredBase(_ statistics: DensityStatistics) -> RGBValue? {
        guard statistics.scanSession?.camera == camera, statistics.scanSession?.apertureFNumber == aperture else { return nil }
        let signal = statistics.filmBaseLinear
        let base = predictedBase(statistics.scanSession) ?? colour.scaled(by: signal.green)
        return LinearDensityAnalyzer.agrees(signal, base, tolerance: Self.tolerance) ? base : nil
    }
}
