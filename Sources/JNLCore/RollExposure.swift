import Foundation

/// Independent of the picture. A border gives both the colour and the
/// strength of the clear film. Transferring that strength to a crop needs
/// a second check against the camera's recorded exposures.
struct RollExposure: Codable, Hashable, Sendable {
    let colour: RGBValue
    let camera: String?
    let aperture: Double?
    let perUnit: RGBValue?

    private static let tolerance = SharedDensityRange.tolerance

    static func hasQuorum(_ agreeing: Int, of total: Int) -> Bool {
        agreeing >= SharedDensityRange.minimumFrames && Double(agreeing) >= Double(total) * 0.6
    }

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

    static func varies(_ borders: [DensityStatistics]) -> Bool {
        let settings = borders.compactMap { light($0.scanSession) }
        guard let first = settings.first, hasQuorum(settings.count, of: borders.count) else { return false }
        return settings.contains { $0 != first }
    }

    init?(_ borders: [DensityStatistics]) {
        guard let first = borders.first, borders.count >= SharedDensityRange.minimumFrames,
              borders.allSatisfy({ $0.filmBaseSource == .filmBorder && $0.filmBaseLinear.isFinitePositive
                  && $0.scanSession?.camera == first.scanSession?.camera
                  && $0.scanSession?.apertureFNumber == first.scanSession?.apertureFNumber }) else { return nil }
        // Colour and exposure are independent votes. Flare or a rounded
        // shutter may spoil the scale of a perfectly good colour sample.
        let ratios = borders.map { stats in
            let value = stats.filmBaseLinear
            return RGBValue(red: value.red / value.green, green: 1, blue: value.blue / value.green)
        }
        let middle = Self.median(ratios)
        let matching = ratios.filter { LinearDensityAnalyzer.agrees($0, middle, tolerance: Self.tolerance) }
        guard Self.hasQuorum(matching.count, of: borders.count) else { return nil }
        colour = Self.median(matching)
        camera = first.scanSession?.camera
        aperture = first.scanSession?.apertureFNumber

        // Only the measured green channel sets brightness. A missing tag
        // casts no vote, but that border still counts in the denominator.
        let samples = borders.compactMap { stats -> (light: Double, green: Double)? in
            guard let light = Self.light(stats.scanSession) else { return nil }
            let green = stats.filmBaseLinear.green / light
            return green.isFinite && green > 0 ? (light, green) : nil
        }
        let unit = LinearDensityAnalyzer.median(samples.map(\.green))
        let agreeing = samples.filter { abs(log($0.green / unit)) <= Self.tolerance }
        guard Self.hasQuorum(agreeing.count, of: borders.count),
              let firstLight = agreeing.first?.light, agreeing.contains(where: { $0.light != firstLight }) else {
            perUnit = nil
            return
        }
        perUnit = colour.scaled(by: LinearDensityAnalyzer.median(agreeing.map(\.green)))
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
        // A visible border already includes the actual shutter and flare.
        let base = colour.scaled(by: signal.green)
        return LinearDensityAnalyzer.agrees(signal, base, tolerance: Self.tolerance) ? base : nil
    }
}
