import Foundation

/// A small, edge-aware chroma-only denoiser shared by the CPU renderer and
/// the macOS kernel. Luminance stays exactly at the centre pixel, so grain and
/// fine detail keep their contrast while colour speckle in thin tones settles.
public enum ChromaNoiseReducer {
    public static func apply(center: RGBValue, neighbours: [RGBValue], strength: Double) -> RGBValue {
        let amount = min(1, max(0, strength.isFinite ? strength : 0))
        guard amount > 0, !neighbours.isEmpty else { return center }
        func luma(_ c: RGBValue) -> Double { 0.2126 * c.red + 0.7152 * c.green + 0.0722 * c.blue }
        let centreLuma = luma(center)
        let centreChroma = [center.red - centreLuma, center.green - centreLuma, center.blue - centreLuma]
        var average = [Double](repeating: 0, count: 3)
        for neighbour in neighbours {
            let value = luma(neighbour)
            average[0] += neighbour.red - value
            average[1] += neighbour.green - value
            average[2] += neighbour.blue - value
        }
        let divisor = Double(neighbours.count)
        for index in average.indices { average[index] /= divisor }
        let mix = 0.72 * amount
        return RGBValue(
            red: centreLuma + centreChroma[0] * (1 - mix) + average[0] * mix,
            green: centreLuma + centreChroma[1] * (1 - mix) + average[1] * mix,
            blue: centreLuma + centreChroma[2] * (1 - mix) + average[2] * mix
        )
    }
}
