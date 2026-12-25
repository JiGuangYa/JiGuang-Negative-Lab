import Foundation
import JNLCore
import Testing

struct RetakeFinderTests {
    private func sample(retake: Bool = false, flipX: Bool = false, flipY: Bool = false,
                        changed: Bool = false) throws -> RetakeFinder.Sample {
        let w = 480, h = 360
        func light(_ x: Int, _ y: Int) -> Float {
            let u = Double(x), v = Double(y)
            let subject = changed && (210..<260).contains(x) && (125..<225).contains(y)
            let broad = sin(u / 19 + cos(v / 32)) + cos(v / 11 - sin(u / 20))
            let texture = sin((u + v) / 4) + cos((u - v) / 7)
            return subject ? 0.06 : Float(0.35 + 0.08 * broad + 0.04 * texture)
        }
        var pixels = [Float]()
        var seed: UInt32 = 3
        for y in 0..<h {
            for x in 0..<w {
                let u = (flipX ? w - 1 - x : x) + (retake ? 8 : 0)
                let v = (flipY ? h - 1 - y : y) - (retake ? 6 : 0)
                var value = light(u, v)
                if retake {
                    seed = 1664525 &* seed &+ 1013904223
                    let sides = light(u - 2, v) + light(u + 2, v) + light(u, v - 2) + light(u, v + 2)
                    value = (value * 4 + sides) * 1.25 / 8 + 0.001 * Float(seed) / Float(UInt32.max)
                }
                pixels += [value, value, value, 1]
            }
        }
        let map = try #require(ScanMap(width: w, height: h, rgba: pixels))
        return try #require(RetakeFinder.Sample(map))
    }

    @Test func exposureNoiseBlurShiftAndFlips() throws {
        let a = try sample()
        for flip in [(false, false), (true, false), (true, true)] {
            let b = try sample(retake: true, flipX: flip.0, flipY: flip.1)
            let match = try #require(RetakeFinder.match(a, b))
            #expect(match.first > match.second)
        }
    }

    @Test func rejectsChangedSubjectAndEmptyFilm() throws {
        let a = try sample(), b = try sample(changed: true)
        #expect(RetakeFinder.match(a, b) == nil)
        let blank = try #require(ScanMap(width: 300, height: 200, rgba: Array(repeating: 0.5, count: 300 * 200 * 4)))
        #expect(RetakeFinder.Sample(blank) == nil)
    }
}
