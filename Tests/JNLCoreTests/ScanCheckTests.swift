import Foundation
import Testing
@testable import JNLCore

struct ScanCheckTests {
    private static let width = 1_200, height = 800

    /// Patches of film with sharp edges, seen through a lens that spreads
    /// every point over `blur` pixels. `light` is what the sensor gets from
    /// clear film.
    private func scan(light: RGBValue, blur: Int = 0, seed: Int = 1, hole: Bool = false, smooth: Bool = false) throws -> ScanMap {
        let w = Self.width, h = Self.height
        var density = [Double](repeating: 0, count: w * h)
        for y in 0..<h {
            for x in 0..<w {
                let cell = (x / 11 * 7919 + y / 13 * 104_729) * seed % 97
                density[y * w + x] = smooth ? 0.3 + Double(x) / Double(w) : cell < 30 ? 0 : Double(cell) / 97
            }
        }
        for _ in 0..<2 where blur > 0 {
            for step in [1, w] {
                let before = density
                for i in (blur * w + blur)..<(w * h - blur * w - blur) {
                    density[i] = (-blur...blur).reduce(0) { $0 + before[i + $1 * step] } / Double(2 * blur + 1)
                }
            }
        }
        var pixels = [Float]()
        pixels.reserveCapacity(w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let clear = hole && x < 330 && y < 260, through = clear ? 9 : pow(10, -density[y * w + x])
                pixels += [light.red, light.green, light.blue].map { Float((clear ? 1 : $0) * through) } + [1]
            }
        }
        return try #require(ScanMap(width: w, height: h, rgba: pixels))
    }
    private let orange = RGBValue(red: 0.7, green: 0.4, blue: 0.25)

    @Test func theFilmBaseMayNotClipAndBareLightMay() throws {
        let good = ScanCheck(try scan(light: orange), frame: .wholeFrame, base: orange)
        #expect(good.clipped == 0 && !good.isUnderexposed)
        // A hole clips in every colour and is not film.
        let hole = ScanCheck(try scan(light: orange, hole: true), frame: .wholeFrame, base: orange)
        #expect(hole.clipped < 0.01)
        let red = RGBValue(red: 1.6, green: 0.9, blue: 0.5), bright = try scan(light: red)
        #expect(ScanCheck(bright, frame: .wholeFrame, base: nil).clipped > 0.2)
        #expect(ScanCheck(bright, frame: .wholeFrame, base: nil, isPositive: true).clipped == 0)
        // Grey film that clips looks like light, unless its base was measured.
        let white = RGBValue(red: 1.4, green: 1.4, blue: 1.4), grey = try scan(light: white)
        #expect(ScanCheck(grey, frame: .wholeFrame, base: nil).clipped == 0)
        #expect(ScanCheck(grey, frame: .wholeFrame, base: RGBValue(red: 1, green: 1, blue: 1)).clipped > 0.2)
    }

    @Test func extendedLinearCameraValuesBelowSensorLimitAreNotClipped() throws {
        // Camera white balance and the colour matrix may lift an unclipped raw
        // channel above 1.0. A value around 1.41 is still below the sensor
        // limit and must not produce a camera-scan overexposure warning.
        let width = 1_200, height = 800
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = 1.41
            pixels[index + 1] = 0.80
            pixels[index + 2] = 0.70
        }
        let limits = RGBValue(red: 1.8, green: 1.05, blue: 1.8)
        let map = try #require(ScanMap(width: width, height: height, rgba: pixels, clippingMode: .sensor, clippingLimits: limits))
        #expect(ScanCheck(map, frame: .wholeFrame, base: nil).clipped == 0)

        var clipped = pixels
        for index in stride(from: 0, to: clipped.count, by: 4) { clipped[index] = 1.9 }
        let clippedMap = try #require(ScanMap(width: width, height: height, rgba: clipped, clippingMode: .sensor, clippingLimits: limits))
        #expect(ScanCheck(clippedMap, frame: .wholeFrame, base: nil).clipped > 0.2)
    }

    @Test func clippingUsesPerChannelSensorCeilingsAndKeepsDisplayFiles() throws {
        let width = 1_200, height = 800
        func map(red: Float, green: Float, blue: Float, mode: ScanClippingMode = .sensor) throws -> ScanMap {
            var pixels = [Float](repeating: 1, count: width * height * 4)
            for index in stride(from: 0, to: pixels.count, by: 4) {
                pixels[index] = red
                pixels[index + 1] = green
                pixels[index + 2] = blue
            }
            return try #require(ScanMap(width: width, height: height, rgba: pixels, clippingMode: mode,
                                        clippingLimits: RGBValue(red: 1.8, green: 1.05, blue: 1.8)))
        }
        #expect(ScanCheck(try map(red: 1.4, green: 0.57, blue: 0.4), frame: .wholeFrame, base: nil).clipped == 0)
        #expect(ScanCheck(try map(red: 1.4, green: 1.1, blue: 0.4), frame: .wholeFrame, base: nil).clipped > 0.2)
        #expect(ScanCheck(try map(red: 1, green: 1, blue: 1, mode: .display), frame: .wholeFrame, base: RGBValue(red: 1, green: 1, blue: 1)).clipped > 0.2)
        #expect(ScanCheck(try map(red: 2, green: 2, blue: 2, mode: .unavailable), frame: .wholeFrame, base: nil).clipped == 0)
    }

    @Test func rawClippingMaskIgnoresRedAloneButCountsGreen() throws {
        let width = 1_200, height = 800
        let pixels = [Float](repeating: 0.5, count: width * height * 4)
        let redOnly = [UInt8](repeating: 1, count: width * height)
        let redMap = try #require(ScanMap(width: width, height: height, rgba: pixels, clippingMode: .sensor, clippingMask: redOnly))
        #expect(ScanCheck(redMap, frame: .wholeFrame, base: nil).clipped == 0)
        let green = [UInt8](repeating: 2, count: width * height)
        let greenMap = try #require(ScanMap(width: width, height: height, rgba: pixels, clippingMode: .sensor, clippingMask: green))
        #expect(ScanCheck(greenMap, frame: .wholeFrame, base: nil).clipped > 0.2)
    }

    @Test func aDarkFilmBaseIsUnderexposed() throws {
        let dark = RGBValue(red: 0.06, green: 0.04, blue: 0.02), map = try scan(light: dark)
        #expect(ScanCheck(map, frame: .wholeFrame, base: dark).isUnderexposed)
        // Dense negatives are dark as well: without the base nobody knows.
        #expect(!ScanCheck(map, frame: .wholeFrame, base: nil).isUnderexposed)
        #expect(!ScanCheck(map, frame: .wholeFrame, base: dark, isPositive: true).isUnderexposed)
    }

    @Test func onePhotoOutOfFocusStandsOutFromItsRoll() throws {
        var checks: [Int: ScanCheck] = [:]
        for seed in 1...5 { checks[seed] = ScanCheck(try scan(light: orange, seed: seed), frame: .wholeFrame, base: orange) }
        checks[6] = ScanCheck(try scan(light: orange, blur: 2, seed: 6), frame: .wholeFrame, base: orange)
        #expect(ScanCheck.warnings(checks) == [6: [.soft]])
        // Five photos are no roll yet.
        checks[1] = nil
        #expect(ScanCheck.warnings(checks).isEmpty)
        // A picture without detail is neither sharp nor soft.
        #expect(ScanCheck(try scan(light: orange, smooth: true), frame: .wholeFrame, base: orange).sharpness == nil)
        #expect(ScanCheck(try scan(light: orange), frame: NormalizedRect(x: 0, y: 0, width: 0.01, height: 0.01), base: nil).sharpness == nil)
    }

    @Test func exposureDoesNotChangeTheSharpness() throws {
        let one = try #require(ScanCheck(try scan(light: orange), frame: .wholeFrame, base: orange).sharpness)
        let dark = RGBValue(red: 0.35, green: 0.2, blue: 0.125)
        let other = try #require(ScanCheck(try scan(light: dark), frame: .wholeFrame, base: dark).sharpness)
        #expect(abs(one - other) < 0.02 * one)
    }
}
