import Foundation
import Testing
@testable import JNLCore

@Suite("Faded dyes")
struct FadeRestorationTests {
    private struct Random {
        var state: UInt64
        mutating func next() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state % 100_000) / 100_000
        }
    }

    /// Patches from dark to light, `grey` of them without colour, on film that
    /// kept `survival` of its dyes and lets `white` through where it is clear.
    static func slide(grey: Double, survival: RGBValue = one, white: RGBValue = one, colour: SIMD3<Double>? = nil, seed: UInt64 = 7) -> PrintRaster {
        var random = Random(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1), bytes: [UInt8] = []
        let columns = 15, rows = 10, cell = 16
        let patches = (0..<columns * rows).map { index -> SIMD3<Double> in
            let light = 0.9 * exp(-4.2 * random.next())
            // Every tone range has its share of grey.
            guard Double(index % 20) >= 20 * grey else { return SIMD3(repeating: light) }
            let hue = colour ?? SIMD3(random.next(), random.next(), random.next()), mean = (hue.x + hue.y + hue.z) / 3
            return SIMD3(light * exp(1.6 * (hue.x - mean)), light * exp(1.6 * (hue.y - mean)), light * exp(1.6 * (hue.z - mean)))
        }
        for y in 0..<rows * cell {
            for x in 0..<columns * cell {
                let light = patches[y / cell * columns + x / cell] * exp(-0.5 * Double(x % cell) / Double(cell) + 0.08 * (random.next() - 0.5))
                bytes += Self.faded(light, survival, white).map { UInt8((255 * min(1, $0)).rounded()) } + [255]
            }
        }
        return PrintRaster(width: columns * cell, height: rows * cell, rgba: bytes)!
    }

    static let one = RGBValue(red: 1, green: 1, blue: 1)

    private static func faded(_ light: SIMD3<Double>, _ survival: RGBValue, _ white: RGBValue) -> [Double] {
        [(light.x, survival.red, white.red), (light.y, survival.green, white.green), (light.z, survival.blue, white.blue)]
            .map { ColorScience.encodeSRGB(pow(min(1, $0.0), $0.1) * $0.2) }
    }

    /// How far greys from dark to light are from grey, of 255.
    static func cast(_ curve: ToneCurve, _ survival: RGBValue, _ white: RGBValue) -> Double {
        [0.03, 0.08, 0.18, 0.4, 0.7].map { light -> Double in
            let color = faded(SIMD3(repeating: light), survival, white)
            let after = [ToneCurve.values(curve.red, at: [color[0]])[0], ToneCurve.values(curve.green, at: [color[1]])[0],
                         ToneCurve.values(curve.blue, at: [color[2]])[0]]
            return 255 * (after.max()! - after.min()!)
        }.max()!
    }

    @Test("Greys come back from dark to light", arguments: [
        (RGBValue(red: 0.95, green: 0.8, blue: 0.65), RGBValue(red: 1, green: 0.95, blue: 0.85)),
        (RGBValue(red: 0.6, green: 1, blue: 0.8), RGBValue(red: 1, green: 0.95, blue: 0.9)),
        (RGBValue(red: 1, green: 0.9, blue: 0.45), RGBValue(red: 1, green: 1, blue: 0.9)),
    ])
    func restoresGreys(survival: RGBValue, white: RGBValue) throws {
        for grey in [0.5, 0.15] {
            let fade = try #require(FadeRestoration(Self.slide(grey: grey, survival: survival, white: white)))
            #expect(!fade.isEven && !fade.isNearlyLost)
            let before = Self.cast(ToneCurve(), survival, white), after = Self.cast(fade.applied(to: ToneCurve()), survival, white)
            #expect(before > 25 && after < 6, "\(before) → \(after)")
        }
    }

    @Test("Film that did not fade is left alone")
    func leavesFreshFilmAlone() throws {
        #expect(try #require(FadeRestoration(Self.slide(grey: 0.3))).isEven)
        // A cast of the light is the same in all tones.
        let lamp = try #require(FadeRestoration(Self.slide(grey: 0.3, white: RGBValue(red: 1, green: 0.85, blue: 0.7))))
        #expect(lamp.isEven)
        // So is a picture full of one colour.
        if let leaves = FadeRestoration(Self.slide(grey: 0.1, colour: SIMD3(1, 0.3, 0.2))) { #expect(leaves.isEven) }
    }

    @Test("Without greys or without depth nothing is claimed")
    func refusesWithoutGreys() {
        #expect(FadeRestoration(Self.slide(grey: 0)) == nil)
        #expect(FadeRestoration(PrintRaster(width: 200, height: 200, color: RGBValue(red: 0.5, green: 0.5, blue: 0.5))) == nil)
        #expect(FadeRestoration(PrintRaster(width: 4, height: 4, color: Self.one)) == nil)
    }

    @Test("A layer that is almost gone has a limit")
    func limitsLostLayers() throws {
        let survival = RGBValue(red: 0.3, green: 0.95, blue: 0.8)
        let fade = try #require(FadeRestoration(Self.slide(grey: 0.4, survival: survival)))
        #expect(fade.isNearlyLost && fade.survival.red == FadeRestoration.limit)
        #expect(Self.cast(fade.applied(to: ToneCurve()), survival, Self.one) < Self.cast(ToneCurve(), survival, Self.one) / 2)
    }

    @Test("Strength goes from nothing to all, and the master curve stays")
    func strength() {
        let fade = FadeRestoration(survival: RGBValue(red: 1, green: 0.8, blue: 0.5), white: RGBValue(red: 1, green: 0.95, blue: 0.9))
        let master = ToneCurve(master: CurveStyle.soft.points)
        #expect(fade.applied(to: master, strength: 0) == master)
        let half = fade.applied(to: master, strength: 0.5), full = fade.applied(to: master)
        #expect(full.master == master.master && full.red == ToneCurve.line)
        let values = [half, full].map { ToneCurve.values($0.blue, at: [0.4])[0] }
        #expect(values[1] < values[0] && values[0] < 0.4)
        for curve in [half, full] {
            #expect(curve == curve.normalized && curve.blue.count <= ToneCurve.maximumPoints)
            #expect(zip(curve.blue, curve.blue.dropFirst()).allSatisfy { $0.y <= $1.y })
        }
    }

    @Test("A roll takes the middle of its frames")
    func median() throws {
        let frames = [0.5, 0.6, 0.9].map { FadeRestoration(survival: RGBValue(red: 1, green: 1, blue: $0), white: Self.one) }
        #expect(try #require(FadeRestoration(median: frames)).survival.blue == 0.6)
        #expect(FadeRestoration(median: []) == nil)
    }
}
