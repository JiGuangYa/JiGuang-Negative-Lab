import Foundation
import JNLCore
import Testing
@testable import JNLRender

/// The matcher against the exposure and white balance of the real renderer.
@Suite struct LookMatchTests {
    typealias Paint = (Double, Double, Double)
    static let street: [Paint] = [(0.02, 0.02, 0.021), (0.05, 0.05, 0.05), (0.12, 0.12, 0.118), (0.2, 0.2, 0.2), (0.35, 0.34, 0.33), (0.6, 0.6, 0.6),
                                  (0.3, 0.1, 0.07), (0.06, 0.12, 0.04), (0.08, 0.14, 0.3)]
    static let leaves: [Paint] = [(0.05, 0.14, 0.02), (0.1, 0.24, 0.03), (0.03, 0.09, 0.01), (0.2, 0.36, 0.05), (0.42, 0.5, 0.06)]

    static func picture(_ scene: [Paint], _ values: LookMatch.Values, cast: Paint = (1, 1, 1)) -> PrintRaster {
        var adjustments = FilmAdjustments.neutral
        values.apply(to: &adjustments)
        let tone = GlobalTone(adjustments), width = 90, height = 60
        var rgba: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let paint = scene[(x / 6 + y / 6 * 7) % scene.count], shade = Float(0.7 + 0.3 * Double((x * 7 + y * 13) % 11) / 10)
                let colour = tone.apply(RGB(Float(paint.0 * cast.0), Float(paint.1 * cast.1), Float(paint.2 * cast.2)) * shade)
                for value in [colour.x, colour.y, colour.z] { rgba.append(UInt8(255 * min(1, ColorScience.encodeSRGB(max(0, Double(value)))) + 0.5)) }
                rgba.append(255)
            }
        }
        return PrintRaster(width: width, height: height, rgba: rgba)!
    }

    static func solve(_ scene: [Paint], cast: Paint, exposure: Double = 0, to target: LookMatch.Look, brightness: Bool = true, colour: Bool = true)
        throws -> (match: LookMatch, look: LookMatch.Look, renders: Int) {
        let start = LookMatch.Values(exposure: exposure, temperature: 0, tint: 0)
        var look = try #require(LookMatch.Look(picture(scene, start, cast: cast), near: target.grey ?? .init(a: 0, b: 0)))
        var match = LookMatch(from: start, measured: look, to: target, brightness: brightness, colour: colour), values = start, renders = 1
        while let next = match.next(after: values, look) {
            values = next
            look = try #require(LookMatch.Look(picture(scene, values, cast: cast), near: target.grey ?? .init(a: 0, b: 0)))
            renders += 1
        }
        return (match, try #require(LookMatch.Look(picture(scene, match.best, cast: cast), near: target.grey ?? .init(a: 0, b: 0))), renders)
    }

    static let zero = LookMatch.Values(exposure: 0, temperature: 0, tint: 0)

    @Test func aDifferenceInLightIsTakenAway() throws {
        let target = try #require(LookMatch.Look(Self.picture(Self.street, Self.zero)))
        for cast: Paint in [(0.6, 0.6, 0.6), (1.5, 1.5, 1.5), (0.95, 1, 1.08), (1.06, 1, 0.92), (1.03, 0.96, 1.03), (0.62, 0.64, 0.69)] {
            let result = try Self.solve(Self.street, cast: cast, to: target)
            func distance(_ look: LookMatch.Look) throws -> (light: Double, colour: Double) {
                let grey = try #require(look.grey), wanted = try #require(target.grey)
                return (abs(look.lightness - target.lightness), hypot(grey.a - wanted.a, grey.b - wanted.b))
            }
            let after = try distance(result.look)
            #expect(result.match.matchesColour && result.renders <= LookMatch.passes)
            #expect(after.light < 1.2, "\(cast)")
            #expect(after.colour < 1.2, "\(cast)")
        }
    }

    @Test func theSameLightAsksForNothing() throws {
        let target = try #require(LookMatch.Look(Self.picture(Self.street, Self.zero)))
        let result = try Self.solve(Self.street, cast: (1, 1, 1), to: target)
        #expect(result.match.best == Self.zero && result.renders == 1)
    }

    @Test func leavesAreNotTurnedGrey() throws {
        let target = try #require(LookMatch.Look(Self.picture(Self.street, Self.zero)))
        #expect(LookMatch.Look(Self.picture(Self.leaves, Self.zero))?.grey == nil)
        let result = try Self.solve(Self.leaves, cast: (0.4, 0.4, 0.4), to: target)
        #expect(!result.match.matchesColour)
        #expect(result.match.best.temperature == 0 && result.match.best.tint == 0)
        #expect(result.match.best.exposure > 0.2 && abs(result.look.lightness - target.lightness) < 1.2)
    }

    @Test func eachSideCanBeLeftAlone() throws {
        let target = try #require(LookMatch.Look(Self.picture(Self.street, Self.zero))), cast: Paint = (0.62, 0.64, 0.69)
        let light = try Self.solve(Self.street, cast: cast, to: target, colour: false).match.best
        #expect(light.exposure > 0.3 && light.temperature == 0 && light.tint == 0)
        let colour = try Self.solve(Self.street, cast: cast, exposure: 0.1, to: target, brightness: false).match.best
        #expect(colour.exposure == 0.1 && colour.temperature != 0)
    }

    @Test func noPhotoIsTakenFurtherThanTheLimits() throws {
        let target = try #require(LookMatch.Look(Self.picture(Self.street, Self.zero)))
        let best = try Self.solve(Self.street, cast: (0.1, 0.12, 0.16), exposure: 0.5, to: target).match.best
        #expect(best.exposure <= 1.5 && abs(best.temperature) <= LookMatch.temperatureLimit && abs(best.tint) <= LookMatch.tintLimit)
    }

    @Test func strengthGoesPartOfTheWay() {
        let start = LookMatch.Values(exposure: 0.2, temperature: 100, tint: -4), end = LookMatch.Values(exposure: 0.8, temperature: -300, tint: 6)
        #expect(end.from(start, brightness: true, colour: true, strength: 1) == end)
        #expect(end.from(start, brightness: true, colour: true, strength: 0) == start)
        #expect(end.from(start, brightness: true, colour: true, strength: 0.5) == .init(exposure: 0.5, temperature: -100, tint: 1))
        #expect(end.from(start, brightness: false, colour: true, strength: 1) == .init(exposure: 0.2, temperature: -300, tint: 6))
    }

    /// A blue thing taken for the greys does not come closer.
    @Test func whatDoesNotComeCloserIsNotTrusted() {
        var match = LookMatch(from: Self.zero, measured: .init(lightness: 40, grey: .init(a: 0, b: -12)), to: .init(lightness: 50, grey: .init(a: 0, b: 0)))
        #expect(match.isColourReliable)
        var values = Self.zero, light = 40.0
        while let next = match.next(after: values, .init(lightness: light, grey: .init(a: 0, b: -12))) {
            light += (next.exposure - values.exposure) * 14
            values = next
        }
        #expect(!match.isColourReliable)
    }
}
