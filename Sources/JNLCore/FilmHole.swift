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

        // Clear C-41 film is strongly orange.  A hole can be coloured by
        // unequal sensor ceilings, but it is still much less extreme than the
        // orange base.  This loose bound rejects the base and edge print
        // without requiring the old near-neutral test.
        let sampleMaximum = max(sample.red, sample.green, sample.blue)
        let clearMaximum = max(clearFilm.red, max(clearFilm.green, clearFilm.blue))
        guard sampleMaximum > 0,
              clearMaximum > 0,
              min(sample.red, sample.green, sample.blue) / sampleMaximum >= 0.5,
              min(sample.red, sample.green, sample.blue) / sampleMaximum
                  >= min(clearFilm.red, clearFilm.green, clearFilm.blue) / clearMaximum + 0.08 else { return false }

        let brighterChannels = zip(s, c).reduce(into: 0) { count, pair in
            if pair.0 >= pair.1 * minimumExcess { count += 1 }
        }
        guard brighterChannels >= 2 else { return false }
        let sampleLuma = sample.red * 0.2126 + sample.green * 0.7152 + sample.blue * 0.0722
        let clearLuma = clearFilm.red * 0.2126 + clearFilm.green * 0.7152 + clearFilm.blue * 0.0722
        return sampleLuma >= clearLuma * minimumExcess
    }
}
