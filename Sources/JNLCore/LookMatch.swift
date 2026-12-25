import Foundation

/// Makes one photo as light and as warm as another by its own exposure,
/// temperature and tint: compares small renders and corrects step by step.
public struct LookMatch: Sendable {
    /// What a finished picture looks like as a whole, in CIELAB.
    public struct Look: Hashable, Sendable {
        /// The median.
        public var lightness: Double
        /// Where the tones that are grey, or almost, lie. nil without enough
        /// of them, as in a picture full of leaves.
        public var grey: Grey?

        public struct Grey: Hashable, Sendable {
            public var a: Double
            public var b: Double

            public init(a: Double, b: Double) {
                self.a = a
                self.b = b
            }
        }

        public init(lightness: Double, grey: Grey?) {
            self.lightness = lightness
            self.grey = grey
        }

        /// How far from the greys looked for a tone still counts as one, and
        /// the share of the picture they need.
        /// Dark tones have little colour in any case, so they have to be closer.
        static let greyRadius = 20.0, greyRadiusPerLightness = 0.4, greyShare = 0.04
        /// Further from the greys looked for it is something coloured, like the sky.
        static let greyReach = 18.0

        /// `near` is what the greys of the other picture look like.
        /// Tones at either end say nothing about colour and are left out.
        public init?(_ raster: PrintRaster, near: Grey = Grey(a: 0, b: 0)) {
            let insetX = raster.width / 25, insetY = raster.height / 25
            var lightness: [Double] = [], colours: [(colour: Grey, radius: Double)] = []
            let decoded = Self.decoded
            raster.rgba.withUnsafeBufferPointer { pixels in
                for y in insetY..<(raster.height - insetY) {
                    for x in insetX..<(raster.width - insetX) {
                        let i = (y * raster.width + x) * 4
                        let r = Int(pixels[i]), g = Int(pixels[i + 1]), b = Int(pixels[i + 2])
                        let lab = ColorScience.lab(fromLinearSRGB: RGBValue(red: decoded[r], green: decoded[g], blue: decoded[b]))
                        lightness.append(lab.l)
                        if min(r, g, b) > 8, max(r, g, b) < 250 {
                            colours.append((Grey(a: lab.a, b: lab.b), min(Self.greyRadius, lab.l * Self.greyRadiusPerLightness)))
                        }
                    }
                }
            }
            guard lightness.count >= 64 else { return nil }
            var centre = near, weight = 0.0
            // Moves to where most of the greys are, past a few coloured things.
            for _ in 0..<12 {
                var a = 0.0, b = 0.0
                weight = 0
                for (colour, radius) in colours {
                    let da = colour.a - centre.a, db = colour.b - centre.b
                    let share = 1 - (da * da + db * db) / (radius * radius)
                    guard share > 0 else { continue }
                    a += colour.a * share
                    b += colour.b * share
                    weight += share
                }
                guard weight > 0 else { break }
                let next = Grey(a: a / weight, b: b / weight)
                let isSettled = abs(next.a - centre.a) + abs(next.b - centre.b) < 0.05
                centre = next
                if isSettled { break }
            }
            self.init(lightness: LinearDensityAnalyzer.median(lightness),
                      grey: weight >= Double(lightness.count) * Self.greyShare
                          && hypot(centre.a - near.a, centre.b - near.b) <= Self.greyReach ? centre : nil)
        }

        private static let decoded = (0...255).map { ColorScience.decodeSRGB(Double($0) / 255) }
    }

    public struct Values: Codable, Hashable, Sendable {
        public var exposure: Double
        public var temperature: Double
        public var tint: Double

        public init(exposure: Double, temperature: Double, tint: Double) {
            self.exposure = exposure
            self.temperature = temperature
            self.tint = tint
        }

        public init(_ adjustments: FilmAdjustments) {
            self.init(exposure: adjustments.exposure, temperature: adjustments.temperature, tint: adjustments.tint)
        }

        public func apply(to adjustments: inout FilmAdjustments) {
            adjustments.exposure = exposure
            adjustments.temperature = temperature
            adjustments.tint = tint
        }

        /// Part of the way from `start`, for the chosen sides of the look.
        public func from(_ start: Values, brightness: Bool, colour: Bool, strength: Double) -> Values {
            func part(_ from: Double, _ to: Double, _ isOn: Bool, _ digits: Double) -> Double {
                isOn && to != from ? ((from + (to - from) * min(1, max(0, strength))) * digits).rounded() / digits : from
            }
            return Values(exposure: part(start.exposure, exposure, brightness, 100),
                          temperature: part(start.temperature, temperature, colour, 1),
                          tint: part(start.tint, tint, colour, 1))
        }
    }

    /// No photo is taken further than this from where it was.
    public static let exposureLimit = 1.0, temperatureLimit = 1_000.0, tintLimit = 30.0
    /// Renders of a photo before the best one is taken.
    public static let passes = 5
    /// Differences nobody sees.
    static let closeEnough = 0.6

    public let target: Look
    /// Whether the greys of both pictures could be compared.
    public let matchesColour: Bool
    public private(set) var best: Values
    /// False if the greys hardly came closer: then they were not the same
    /// kind of thing, and the colour is better left alone.
    public var isColourReliable: Bool {
        guard matchesColour, let first, let nearest else { return true }
        let before = hypot(first[1], first[2])
        return before < 2 || hypot(nearest.error[1], nearest.error[2]) < before * 0.8
    }
    private var first: [Double]?
    private let bounds: [ClosedRange<Double>]
    /// Lightness, a and b for one step of 1 EV, 1000 K and 100 tint, measured
    /// on the renderer: a higher temperature value makes the picture bluer, a
    /// higher tint greener.
    private var response = [[14.0, 0, 0], [0, 0, -5], [1, -19, 12]]
    /// What a picture can answer. Its greys are never measured exactly, and a
    /// step taken from a wrong answer would lead anywhere.
    private static let answers = [[6.0...30, -6...6, -6...6], [-3.0...3, -3...3, -12 ... -2.5], [-5.0...5, -36 ... -9, 0...25]]
    private var last: (values: [Double], error: [Double])?
    private var nearest: (values: [Double], error: [Double])?
    private var error = Double.infinity
    private var renders = 0

    private static let units = [1.0, 1_000, 100]

    /// `measured` is the picture with the settings `start`.
    public init(from start: Values, measured: Look, to target: Look, brightness: Bool = true, colour: Bool = true) {
        self.target = target
        matchesColour = colour && target.grey != nil && measured.grey != nil
        best = start
        func range(_ value: Double, _ limit: Double, _ slider: Double, _ isOn: Bool) -> ClosedRange<Double> {
            guard isOn else { return value...value }
            let value = min(slider, max(-slider, value))
            return max(-slider, value - limit)...min(slider, value + limit)
        }
        bounds = [range(start.exposure, Self.exposureLimit, 2, brightness),
                  range(start.temperature, Self.temperatureLimit, 2_000, matchesColour),
                  range(start.tint, Self.tintLimit, 100, matchesColour)]
    }

    /// Takes in how the picture looks with `values` and returns what to try
    /// next, or nil once it cannot get closer.
    public mutating func next(after values: Values, _ look: Look) -> Values? {
        renders += 1
        let now = zip([values.exposure, values.temperature, values.tint], Self.units).map { $0 / $1 }
        var difference = [target.lightness - look.lightness, 0, 0]
        if matchesColour, let wanted = target.grey, let grey = look.grey {
            difference[1] = wanted.a - grey.a
            difference[2] = wanted.b - grey.b
        }
        if bounds[0].lowerBound == bounds[0].upperBound { difference[0] = 0 }
        if first == nil { first = difference }
        let size = difference.reduce(0) { $0 + $1 * $1 }.squareRoot()
        if size < error {
            error = size
            best = values
            nearest = (now, difference)
        }
        guard size > Self.closeEnough, renders < Self.passes, let nearest else { return nil }
        if let last {
            // What the last step did says how this picture responds.
            let step = zip(now, last.values).map { $0 - $1 }, length = step.reduce(0) { $0 + $1 * $1 }
            if length > 1e-8 {
                let moved = zip(last.error, difference).map { $0 - $1 }
                for row in 0..<3 {
                    let expected = (0..<3).reduce(0) { $0 + response[$1][row] * step[$1] }
                    for column in 0..<3 {
                        let answer = response[column][row] + (moved[row] - expected) * step[column] / length, range = Self.answers[column][row]
                        response[column][row] = min(range.upperBound, max(range.lowerBound, answer))
                    }
                }
            }
        }
        last = (now, difference)
        guard let step = Self.solve(response, nearest.error, free: bounds.map { $0.lowerBound < $0.upperBound }) else { return nil }
        // On from the best one, more carefully if the last step went wrong.
        let share = size > error ? 0.5 : 1
        let next = (0..<3).map { min(bounds[$0].upperBound, max(bounds[$0].lowerBound, (nearest.values[$0] + step[$0] * share) * Self.units[$0])) }
        let result = Values(exposure: next[0], temperature: next[1], tint: next[2])
        return result == values ? nil : result
    }

    /// The step that takes the difference away, as well as it can be done
    /// with the free settings.
    private static func solve(_ response: [[Double]], _ difference: [Double], free: [Bool]) -> [Double]? {
        let columns = (0..<3).filter { free[$0] }
        guard !columns.isEmpty else { return nil }
        // Normal equations; a touch of damping keeps odd pictures from running away.
        var a = columns.map { i in columns.map { j in (0..<3).reduce(i == j ? 0.5 : 0) { $0 + response[i][$1] * response[j][$1] } } }
        var b = columns.map { i in (0..<3).reduce(0) { $0 + response[i][$1] * difference[$1] } }
        for i in columns.indices {
            for row in columns.indices where row > i {
                let factor = a[row][i] / a[i][i]
                for k in columns.indices { a[row][k] -= factor * a[i][k] }
                b[row] -= factor * b[i]
            }
        }
        var x = Array(repeating: 0.0, count: columns.count)
        for i in columns.indices.reversed() {
            x[i] = (b[i] - columns.indices.filter { $0 > i }.reduce(0) { $0 + a[i][$1] * x[$1] }) / a[i][i]
        }
        guard x.allSatisfy(\.isFinite) else { return nil }
        var result = [0.0, 0, 0]
        for (index, column) in columns.enumerated() { result[column] = x[index] }
        return result
    }
}
