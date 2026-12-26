import Foundation
import Testing
@testable import JNLCore

struct CastViewTests {
    private func render(_ pixels: [[UInt8]]) -> (pixels: [UInt8], reading: CastReading) {
        let bytes = pixels.flatMap { $0 }
        return bytes.withUnsafeBytes { CastView.render(rgba: $0, width: pixels.count, height: 1, rowBytes: bytes.count) }
    }

    private func luma(_ red: UInt8, _ green: UInt8, _ blue: UInt8) -> Double {
        0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)
    }

    @Test func aNeutralRampStaysAsItIs() {
        let ramp = (0...255).map { [UInt8($0), UInt8($0), UInt8($0), 255] }
        let result = render(ramp)
        #expect(result.pixels == ramp.flatMap { $0 })
        for cast in [result.reading.shadows, result.reading.midtones, result.reading.highlights] {
            #expect(cast?.amount == 0 && cast?.hue == nil)
        }
    }

    @Test func aFaintCastGrowsFourTimesAndKeepsItsLightness() {
        let shown = CastView.boost(red: 125, green: 130, blue: 125)
        #expect((19...21).contains(Int(shown.green) - Int(shown.red)) && shown.red == shown.blue)
        for red in stride(from: 0, through: 255, by: 15) {
            for green in stride(from: 0, through: 255, by: 15) {
                for blue in stride(from: 0, through: 255, by: 15) {
                    let (r, g, b) = (UInt8(red), UInt8(green), UInt8(blue))
                    let result = CastView.boost(red: r, green: g, blue: b)
                    #expect(abs(luma(result.red, result.green, result.blue) - luma(r, g, b)) < 1)
                    // The order of the channels, and so the hue, never turns.
                    if r > g { #expect(result.red >= result.green) }
                    if b > g { #expect(result.blue >= result.green) }
                }
            }
        }
    }

    @Test func coloursOfTheSubjectTurnGrey() {
        let shown = CastView.boost(red: 200, green: 90, blue: 60)
        #expect(shown.red == shown.green && shown.green == shown.blue)
        // At the edge of the range the gain gives way, not the hue.
        let light = CastView.boost(red: 255, green: 250, blue: 245)
        #expect(light.red == 255 && light.red > light.green && light.green > light.blue)
    }

    @Test func theReadingNamesEachPartOfTheTones() {
        func patch(_ r: UInt8, _ g: UInt8, _ b: UInt8, _ count: Int = 40) -> [[UInt8]] { .init(repeating: [r, g, b, 255], count: count) }
        let reading = render(patch(50, 56, 50) + patch(128, 128, 128) + patch(228, 218, 226) + patch(220, 40, 30)).reading
        #expect(reading.shadows?.hue == .green && (reading.shadows?.amount ?? 0) >= 3)
        #expect(reading.midtones?.amount == 0 && reading.highlights?.hue == .magenta)
        #expect(render(patch(136, 126, 126)).reading.midtones?.hue == .red)
        #expect(render(patch(130, 128, 116)).reading.midtones?.hue == .yellow)
        #expect(render(patch(126, 126, 136)).reading.midtones?.hue == .blue)
        #expect(render(patch(118, 130, 130)).reading.midtones?.hue == .cyan)
        // Nothing grey, borders, transparent parts and wrong sizes.
        #expect(!render(patch(220, 40, 30, 99) + patch(128, 128, 128, 1)).reading.hasGray)
        #expect(!render(patch(0, 0, 0) + patch(255, 255, 255)).reading.hasGray)
        let clear = render([[10, 20, 30, 0]])
        #expect(clear.pixels == [0, 0, 0, 0] && !clear.reading.hasGray)
        let short = [UInt8](repeating: 9, count: 8).withUnsafeBytes { CastView.render(rgba: $0, width: 4, height: 4, rowBytes: 16) }
        #expect(short.pixels.isEmpty)
        let huge = [UInt8]().withUnsafeBytes { CastView.render(rgba: $0, width: Int.max, height: 1, rowBytes: 0) }
        #expect(huge.pixels.isEmpty)
    }
}
