import Foundation

/// Classification shared by the CPU and GPU renderers for the bare light
/// through a perforation.  A hole can inherit a different ceiling in each
/// channel after flat-field and colour correction, so neutrality is not a
/// reliable signal.  The clear-film reference is measured before those
/// corrections and is the physical upper bound for the picture.
public enum FilmHole {
    /// A small amount of headroom keeps sensor noise and interpolation at the
    /// clear-film boundary from turning a holder or an edge print into paper.
    public static let minimumExcess = 1.12

    /// Whether `sample` is appreciably brighter than the clear film in at
    /// least two channels and in luminance.  Requiring two channels preserves
    /// coloured edge prints while allowing one channel to be clipped together
    /// with the clear film's channel ceiling.
    public static func isIlluminated(_ sample: RGBValue, above clearFilm: RGBValue) -> Bool {
        let s = [sample.red, sample.green, sample.blue]
        let c = [clearFilm.red, clearFilm.green, clearFilm.blue]
        guard s.allSatisfy({ $0.isFinite && $0 >= 0 }),
              c.allSatisfy({ $0.isFinite && $0 > 0 }) else { return false }

        // A channel that already clips on clear film carries no useful
        // exposure information.  Judge every unclipped channel instead.  This
        // keeps orange base and edge print out while allowing the red channel
        // of a bright scan to share its ceiling with the hole.
        let sampleLuma = sample.red * 0.2126 + sample.green * 0.7152 + sample.blue * 0.0722
        let clearLuma = clearFilm.red * 0.2126 + clearFilm.green * 0.7152 + clearFilm.blue * 0.0722
        let encodedLuma = Self.encode(sample.red) * 0.2126
            + Self.encode(sample.green) * 0.7152
            + Self.encode(sample.blue) * 0.0722
        // Keep the established absolute light floor.  Relative headroom
        // alone would turn dim stray light beside a film edge into paper.
        guard encodedLuma > 0.90 else { return false }
        let unclipped = zip(s, c).filter { $0.1 < 0.75 }
        guard min(sample.red, sample.green, sample.blue) >= 0.60 else { return false }
        if unclipped.isEmpty {
            // A neutral base can itself be close to the sensor ceiling.  In
            // that case luminance is the only remaining evidence.
            return sampleLuma >= clearLuma * 1.05
        }
        return unclipped.allSatisfy({ $0.0 >= $0.1 * minimumExcess })
            && sampleLuma >= clearLuma * minimumExcess
    }

    private static func encode(_ value: Double) -> Double {
        let value = max(0, value)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
}
