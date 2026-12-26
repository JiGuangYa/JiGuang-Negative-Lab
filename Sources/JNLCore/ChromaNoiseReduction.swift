import Foundation

/// A small, edge-aware chroma-only denoiser shared by the CPU renderer and
/// the macOS kernel. Luminance stays exactly at the centre pixel, so grain and
/// fine detail keep their contrast while colour speckle in thin tones settles.
public enum ChromaNoiseReducer {
    /// Chroma or luminance changes larger than this are treated as a picture
    /// edge. The threshold is in the renderer's linear working space.
    public static let edgeThreshold = 0.12

    public static func apply(center: RGBValue, neighbours: [RGBValue], strength: Double) -> RGBValue {
        let amount = min(1, max(0, strength.isFinite ? strength : 0))
        guard amount > 0, !neighbours.isEmpty else { return center }
        func luma(_ c: RGBValue) -> Double { 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue }
        let centreLuma = luma(center)
        let centreChroma = [center.red - centreLuma, center.green - centreLuma, center.blue - centreLuma]
        var average = [Double](repeating: 0, count: 3)
        var totalWeight = 0.0
        for neighbour in neighbours {
            let value = luma(neighbour)
            let chroma = [neighbour.red - value, neighbour.green - value, neighbour.blue - value]
            let edge = max(abs(value - centreLuma), zip(chroma, centreChroma).map { abs($0 - $1) }.max() ?? 0)
            let weight = max(0, 1 - edge / edgeThreshold)
            average[0] += chroma[0] * weight
            average[1] += chroma[1] * weight
            average[2] += chroma[2] * weight
            totalWeight += weight
        }
        guard totalWeight > 0 else { return center }
        for index in average.indices { average[index] /= totalWeight }
        let mix = 0.72 * amount
        return RGBValue(
            red: centreLuma + centreChroma[0] * (1 - mix) + average[0] * mix,
            green: centreLuma + centreChroma[1] * (1 - mix) + average[1] * mix,
            blue: centreLuma + centreChroma[2] * (1 - mix) + average[2] * mix
        )
    }
}
