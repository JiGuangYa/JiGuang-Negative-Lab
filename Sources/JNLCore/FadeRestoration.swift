import Foundation

/// Old slides and negatives lose their dyes unevenly: every layer keeps only a
/// share of its density and may gain a stain. What was grey then has a cast
/// that changes with its lightness. The near-neutral tones of the picture show
/// both, and one exponent and one end point per channel take them back.
///
/// The least faded layer is the measure. How much all three lost together
/// cannot be seen, so the contrast as a whole stays with the photographer.
public struct FadeRestoration: Codable, Hashable, Sendable {
    /// The share of its density each layer has left, compared with the best one.
    public var survival: RGBValue
    /// The light that becomes white in each channel, from 0 to 1 or slightly more.
    public var white: RGBValue

    /// Below this share a layer is almost gone, and pulling it back further
    /// would only show grain and noise.
    public static let limit = 0.4
    /// Smaller differences between the layers are the light of the scene.
    static let slight = 0.05
    static let bins = 10
    /// How far from grey a tone may be, as a natural logarithm.
    static let tolerance = 0.1

    public init(survival: RGBValue, white: RGBValue) {
        self.survival = survival
        self.white = white
    }

    /// Whether a layer reached the limit.
    public var isNearlyLost: Bool { min(survival.red, survival.green, survival.blue) <= Self.limit + 1e-9 }

    /// nil when the picture shows no grey from dark to light.
    public init?(_ picture: PrintRaster) {
        let samples = Self.samples(picture)
        guard samples.count >= 400 else { return nil }
        let lights = samples.map(Self.light).sorted()
        let low = lights[lights.count / 100], high = lights[lights.count - 1 - lights.count / 100]
        guard high - low >= 1.5 else { return nil }
        func bin(_ light: Double) -> Int { min(Self.bins - 1, max(0, Int((light - low) / (high - low) * Double(Self.bins)))) }
        let places = samples.map { bin(Self.light($0)) }
        var counts = [Double](repeating: 0, count: Self.bins)
        for place in places { counts[place] += 1 }

        // Every tone range counts alike, however much of the picture it fills.
        func shares(_ axis: Axis, _ tolerance: Double) -> [Double] {
            var found = [Double](repeating: 0, count: Self.bins)
            for (sample, place) in zip(samples, places) {
                let distance = axis.distance(sample) / tolerance
                if distance < 1 { found[place] += 1 - distance * distance }
            }
            return zip(found, counts).map { $1 < 8 ? 0 : $0 / $1 }
        }
        func score(_ axis: Axis) -> Double {
            shares(axis, 1.5 * Self.tolerance).reduce(0) { $0 + min($1, 0.5).squareRoot() } * (1 - 0.35 * axis.deviation(low, high))
        }

        // Lines through one dark and one light tone; the best one is refined.
        let dark = samples.indices.filter { (1...3).contains(places[$0]) }, light = samples.indices.filter { places[$0] >= Self.bins - 3 }
        guard !dark.isEmpty, !light.isEmpty else { return nil }
        var best = Axis.neutral, most = score(best), random = UInt64(0x9E37_79B9_7F4A_7C15)
        func next(_ count: Int) -> Int {
            random ^= random << 13; random ^= random >> 7; random ^= random << 17
            return Int(random % UInt64(count))
        }
        for _ in 0..<700 {
            guard let axis = Axis(samples[dark[next(dark.count)]], samples[light[next(light.count)]]), axis.isPlausible else { continue }
            let value = score(axis)
            if value > most { (best, most) = (axis, value) }
        }
        for step in 0..<6 {
            let tolerance = Self.tolerance * (step < 2 ? 1.6 : 1)
            guard let axis = Axis(samples, weights: zip(samples, places).map { sample, place in
                let distance = best.distance(sample) / tolerance
                return distance < 1 ? pow(1 - distance * distance, 2) / max(8, counts[place]) : 0
            }), axis.isPlausible else { break }
            best = axis
        }

        let seen = shares(best, 1.5 * Self.tolerance)
        guard seen.count(where: { $0 >= 0.06 }) >= 6, seen.reduce(0, +) / Double(Self.bins) >= 0.1 else { return nil }
        self.init(best)
    }

    private init(_ axis: Axis) {
        let (slope, offset) = (axis.slope, axis.offset), top = slope.max(), lead = slope.x == top ? 0 : slope.y == top ? 1 : 2
        let kept = slope / top
        // Grey is where the best layer has it: solve for the light it calls white.
        let white = offset - slope * (offset[lead] / top)
        func clamped(_ value: Double) -> Double { min(1, max(Self.limit, value)) }
        self.init(survival: RGBValue(red: clamped(kept.x), green: clamped(kept.y), blue: clamped(kept.z)),
                  white: RGBValue(red: exp(white.x), green: exp(white.y), blue: exp(white.z)))
    }

    /// Whether the layers are equally strong. A cast that is left is the same
    /// in all tones then: the light of the scene, or a picture full of one
    /// colour. That is a matter for the white balance.
    public var isEven: Bool { min(survival.red, survival.green, survival.blue) > 1 - Self.slight }

    /// One for a whole roll: a frame with an unusual colour does not move it.
    public init?(median frames: [FadeRestoration]) {
        guard !frames.isEmpty else { return nil }
        func middle(_ value: KeyPath<RGBValue, Double>, _ part: (FadeRestoration) -> RGBValue) -> Double {
            let sorted = frames.map { part($0)[keyPath: value] }.sorted(), half = sorted.count / 2
            return sorted.count % 2 == 1 ? sorted[half] : (sorted[half - 1] + sorted[half]) / 2
        }
        self.init(survival: RGBValue(red: middle(\.red) { $0.survival }, green: middle(\.green) { $0.survival }, blue: middle(\.blue) { $0.survival }),
                  white: RGBValue(red: middle(\.red) { $0.white }, green: middle(\.green) { $0.white }, blue: middle(\.blue) { $0.white }))
    }

    // MARK: Curves

    /// Replaces the channel curves. The master curve stays.
    public func applied(to curve: ToneCurve, strength: Double = 1) -> ToneCurve {
        ToneCurve(master: curve.master, red: Self.points(survival.red, white.red, strength),
                  green: Self.points(survival.green, white.green, strength), blue: Self.points(survival.blue, white.blue, strength))
    }

    private static func points(_ survival: Double, _ white: Double, _ strength: Double) -> [CurvePoint] {
        let strength = min(1, max(0, strength)), power = 1 + (1 / survival - 1) * strength, scale = pow(white, strength)
        guard abs(power - 1) > 0.004 || abs(scale - 1) > 0.004 else { return ToneCurve.line }
        func value(_ x: Double) -> Double { min(1, ColorScience.encodeSRGB(pow(ColorScience.decodeSRGB(x) / scale, power))) }
        // Points go where the curve through them is furthest off.
        let end = min(1, ColorScience.encodeSRGB(min(1, scale)))
        var points = [CurvePoint(0, 0), CurvePoint(1, value(1))]
        if end < 1 - ToneCurve.minimumGap { points.insert(CurvePoint(end, 1), at: 1) }
        let inputs = (1..<100).map { Double($0) / 100 }
        while points.count < ToneCurve.maximumPoints {
            let drawn = ToneCurve.values(points, at: inputs)
            let worst = zip(inputs, drawn).filter { x, _ in points.allSatisfy { abs($0.x - x) >= ToneCurve.minimumGap } }
                .max { abs($0.1 - value($0.0)) < abs($1.1 - value($1.0)) }
            guard let worst, abs(worst.1 - value(worst.0)) > 0.002 else { break }
            points.append(CurvePoint(worst.0, value(worst.0)))
            points.sort { $0.x < $1.x }
        }
        return points
    }

    // MARK: Measuring

    /// Where grey lies: every channel as a line over the mean of the three,
    /// all in natural logarithms of light.
    private struct Axis {
        var slope: SIMD3<Double>, offset: SIMD3<Double>
        static let neutral = Axis(slope: .one, offset: .zero)

        init(slope: SIMD3<Double>, offset: SIMD3<Double>) {
            self.slope = slope
            self.offset = offset
        }

        init?(_ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            let from = light(a), to = light(b)
            guard to - from > 0.5 else { return nil }
            slope = (b - a) / (to - from)
            offset = a - slope * from
        }

        init?(_ samples: [SIMD3<Double>], weights: [Double]) {
            var sum = 0.0, lights = 0.0, squares = 0.0, colors = SIMD3<Double>.zero, products = SIMD3<Double>.zero
            for (sample, weight) in zip(samples, weights) where weight > 0 {
                let light = light(sample)
                sum += weight; lights += weight * light; squares += weight * light * light
                colors += weight * sample; products += weight * light * sample
            }
            let spread = sum * squares - lights * lights
            guard sum > 0, spread > 1e-9 else { return nil }
            slope = (sum * products - lights * colors) / spread
            offset = (colors - slope * lights) / sum
        }

        /// The furthest a channel is from grey, as it would be after restoring.
        func distance(_ sample: SIMD3<Double>) -> Double {
            let rest = (sample - offset) / slope, mean = light(rest), off = rest - mean
            return max(abs(off.x), abs(off.y), abs(off.z))
        }

        var isPlausible: Bool { slope.min() > 0.2 * slope.max() && slope.min() > 0.25 && abs(offset.x) < 2 && abs(offset.y) < 2 && abs(offset.z) < 2 }

        /// The cast at both ends, 1 for one stop and more.
        func deviation(_ low: Double, _ high: Double) -> Double {
            func cast(_ light: Double) -> Double { let color = slope * light + offset - light; return color.max() - color.min() }
            return min(1, (cast(low) * 0.3 + cast(high) * 0.7) / 0.7)
        }
    }

    private static func light(_ sample: SIMD3<Double>) -> Double { (sample.x + sample.y + sample.z) / 3 }

    /// Up to 6000 tones, small averages against grain. Tones at an end of the
    /// scale have lost their colour.
    private static func samples(_ picture: PrintRaster) -> [SIMD3<Double>] {
        let step = max(2, Int((Double(picture.width * picture.height) / 6000).squareRoot()))
        let table = (0...255).map { ColorScience.decodeSRGB(Double($0) / 255) }
        let size = max(1, step / 2)
        var samples: [SIMD3<Double>] = []
        for y in stride(from: 0, to: picture.height - size, by: step) {
            for x in stride(from: 0, to: picture.width - size, by: step) {
                var sum = SIMD3<Double>.zero, isClipped = false
                for row in y..<(y + size) {
                    for column in x..<(x + size) {
                        let i = (row * picture.width + column) * 4
                        let (r, g, b) = (picture.rgba[i], picture.rgba[i + 1], picture.rgba[i + 2])
                        if min(r, g, b) < 6 || max(r, g, b) > 251 { isClipped = true }
                        sum += SIMD3(table[Int(r)], table[Int(g)], table[Int(b)])
                    }
                }
                guard !isClipped else { continue }
                sum /= Double(size * size)
                samples.append(SIMD3(log(sum.x), log(sum.y), log(sum.z)))
            }
        }
        return samples
    }
}
