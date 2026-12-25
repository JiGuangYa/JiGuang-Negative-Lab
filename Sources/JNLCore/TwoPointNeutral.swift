import Foundation

/// Two places that should be grey, one dark and one light, and the channel
/// curves that make them so. One white balance moves both ends of the scale
/// together; old or home-developed film has a cast that changes with the
/// light. The result is an ordinary tone curve.
public struct TwoPointNeutral: Hashable, Sendable {
    /// The colour of a place in the picture that the curves receive.
    public struct Patch: Hashable, Sendable {
        /// Display values from 0 to 1.
        public let color: RGBValue

        public init(_ color: RGBValue) { self.color = color }

        public var lightness: Double { ToneZone.lightness(luminance: ToneZone.luminance(color)) }

        /// Distance from grey in Lab units.
        public var chroma: Double {
            let lab = ColorScience.lab(fromLinearSRGB: color.decodedSRGB)
            return hypot(lab.a, lab.b)
        }

        /// A channel at its end has lost its value.
        public var isClipped: Bool {
            [color.red, color.green, color.blue].contains { !$0.isFinite || $0 <= Self.edge || $0 >= 1 - Self.edge }
        }

        /// Also what the points of a curve keep from its ends.
        private static let edge = 0.021

        /// The mean around a point without its darkest and lightest fifth,
        /// so that dust and scratches do not count.
        public static func measured(in picture: PrintRaster, at point: NormalizedPoint) -> Patch {
            let radius = max(1, Int((Double(min(picture.width, picture.height)) * 0.01).rounded()))
            let column = min(picture.width - 1, max(0, Int(point.x * Double(picture.width))))
            let row = min(picture.height - 1, max(0, Int(point.y * Double(picture.height))))
            var colors: [(light: Double, color: SIMD3<Double>)] = []
            for y in max(0, row - radius)...min(picture.height - 1, row + radius) {
                for x in max(0, column - radius)...min(picture.width - 1, column + radius) {
                    let color = picture.color(x, y)
                    colors.append((0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue,
                                   SIMD3(color.red, color.green, color.blue)))
                }
            }
            colors.sort { $0.light < $1.light }
            let cut = colors.count / 5
            let kept = colors[cut..<(colors.count - cut)]
            let mean = kept.reduce(SIMD3<Double>.zero) { $0 + $1.color } / Double(kept.count)
            return Patch(RGBValue(red: mean.x, green: mean.y, blue: mean.z))
        }
    }

    public enum Cast: String, CaseIterable, Codable, Sendable {
        case red, yellow, green, cyan, blue, magenta

        init(_ color: RGBValue) {
            let values = [color.red, color.green, color.blue], low = values.min()!, high = values.max()!, range = max(high - low, 1e-9)
            let sixth = if high == color.red { (color.green - color.blue) / range }
                else if high == color.green { 2 + (color.blue - color.red) / range }
                else { 4 + (color.red - color.green) / range }
            self = Self.allCases[(Int(sixth.rounded()) + 6) % 6]
        }
    }

    /// One of the two places, before and after.
    public struct Reading: Hashable, Sendable {
        public let cast: Cast
        public let before: Double
        public let after: Double
    }

    public enum Refusal: String, Error, Codable, Sendable {
        /// `tooClose` in lightness, `tooFar` from grey.
        case clipped, tooClose, tooFar
    }

    /// Below this a small error in one place would tilt the whole scale.
    public static let minimumDistance = 15.0
    /// The furthest a display value may move.
    public static let maximumChange = 0.25

    public let red: [CurvePoint]
    public let green: [CurvePoint]
    public let blue: [CurvePoint]
    public let dark: Reading
    public let light: Reading

    /// The two places in any order.
    public init(_ first: Patch, _ second: Patch) throws(Refusal) {
        let (dark, light) = first.lightness <= second.lightness ? (first, second) : (second, first)
        guard !dark.isClipped, !light.isClipped else { throw .clipped }
        guard light.lightness - dark.lightness >= Self.minimumDistance else { throw .tooClose }
        // Grey of the same light, so that the picture does not get brighter.
        let greys = [dark, light].map { ColorScience.encodeSRGB(ToneZone.luminance($0.color)) }
        func curve(_ channel: KeyPath<RGBValue, Double>) throws(Refusal) -> [CurvePoint] {
            let from = [dark.color[keyPath: channel], light.color[keyPath: channel]]
            guard from[1] - from[0] >= ToneCurve.minimumGap, zip(from, greys).allSatisfy({ abs($0 - $1) <= Self.maximumChange })
            else { throw .tooFar }
            return [CurvePoint(0, 0), CurvePoint(from[0], greys[0]), CurvePoint(from[1], greys[1]), CurvePoint(1, 1)]
        }
        red = try curve(\.red)
        green = try curve(\.green)
        blue = try curve(\.blue)
        let curves = (red, green, blue)
        func reading(_ patch: Patch) -> Reading {
            let color = patch.color
            let after = Patch(RGBValue(
                red: ToneCurve.values(curves.0, at: [color.red])[0], green: ToneCurve.values(curves.1, at: [color.green])[0],
                blue: ToneCurve.values(curves.2, at: [color.blue])[0]
            ))
            return Reading(cast: Cast(color), before: patch.chroma, after: after.chroma)
        }
        self.dark = reading(dark)
        self.light = reading(light)
    }

    /// Replaces the channel curves. The master curve stays.
    public func applied(to curve: ToneCurve) -> ToneCurve {
        ToneCurve(master: curve.master, red: red, green: green, blue: blue)
    }
}
