import Foundation

/// Clockwise from red in OKLab. The last interval wraps back to red.
public enum MixerHue: String, CaseIterable, Sendable {
    case red, orange, yellow, green, aqua, blue, purple, magenta

    public static let centers: [Double] = [29, 55, 105, 142, 195, 264, 300, 335]
}

public struct MixerBand: Codable, Hashable, Sendable {
    public var hue: Double
    public var saturation: Double
    public var luminance: Double
    public static let limits = -1.0...1.0

    public init(hue: Double = 0, saturation: Double = 0, luminance: Double = 0) {
        self.hue = hue
        self.saturation = saturation
        self.luminance = luminance
    }

    public var normalized: Self {
        func limit(_ x: Double) -> Double { x.isFinite ? min(1, max(-1, x)) : 0 }
        return MixerBand(hue: limit(hue), saturation: limit(saturation), luminance: limit(luminance))
    }
}

public extension FilmAdjustments {
    var mixerBands: [MixerBand] {
        let bands = colorMixer ?? []
        return MixerHue.allCases.indices.map { bands.indices.contains($0) ? bands[$0].normalized : MixerBand() }
    }

    var activeMixer: [MixerBand]? {
        guard colorMixer != nil else { return nil }
        let bands = mixerBands
        return bands.contains { $0 != MixerBand() } ? bands : nil
    }
}
