import Foundation
import Testing
@testable import JNLCore

/// Different scenes with the same specks, as scans of one roll have them.
@Suite("Fixed dust")
struct FixedDustTests {
    static let width = 360, height = 240
    /// Column, row from the top, radius and density.
    static let specks: [(x: Double, y: Double, radius: Double, depth: Double)] = [(80, 60, 3, 0.12), (250, 150, 4, 0.07), (180, 200, 3, 0.2)]

    static func scan(_ scene: Int, light: Double = 0.5, specks: [(x: Double, y: Double, radius: Double, depth: Double)] = specks,
                     busy: Double = 1) -> ScanMap {
        var random = SystemRandomNumberGenerator.Seeded(UInt64(scene + 1))
        let waves = (0..<6).map { _ in (random.unit() * 0.12 - 0.06, random.unit() * 0.12 - 0.06, random.unit() * 6.28, 0.03 + random.unit() * 0.12) }
        let own = (0..<5).map { _ in (20 + random.unit() * 320, 20 + random.unit() * 200, 2 + random.unit() * 2, 0.25) }
        var rgba: [Float] = []
        for y in 0..<height {
            for x in 0..<width {
                let px = Double(x) + 0.5, py = Double(y) + 0.5
                var density = 0.7 + waves.reduce(0) { $0 + $1.3 * sin(($1.0 * px + $1.1 * py) * busy + $1.2) } + (random.unit() - 0.5) * 0.02
                if x < 14 || y < 12 || x >= width - 14 || y >= height - 12 { density = 0.1 }
                for speck in specks { density += speck.depth * max(0, min(1, speck.radius + 0.5 - hypot(px - speck.x, py - speck.y))) }
                for speck in own { density += speck.3 * max(0, min(1, speck.2 + 0.5 - hypot(px - speck.0, py - speck.1))) }
                let value = Float(light * pow(10, -density))
                rgba += [value, value, value, 1]
            }
        }
        return ScanMap(width: width, height: height, rgba: rgba)!
    }

    static let area = NormalizedRect(x: 14.0 / 360, y: 12.0 / 240, width: 332.0 / 360, height: 216.0 / 240)
    static func trace(_ scene: Int, light: Double = 0.5) -> FixedDustTrace { FixedDustTrace(scan(scene, light: light), area: area) }

    @Test("Specks at the same place are found, dust on the film is not")
    func findsWhatLiesStill() throws {
        for count in [4, 7, 12] {
            let traces = (0..<count).map { Self.trace($0, light: 0.3 + 0.05 * Double($0)) }
            let dust = try #require(FixedDust(traces))
            #expect(dust.defects.count == 3, "\(count): \(dust.defects)")
            for speck in Self.specks {
                let near = dust.defects.first { hypot($0.path[0].x - speck.x, $0.path[0].y - (Double(Self.height) - speck.y)) < 1.5 }
                let found = try #require(near)
                #expect(found.radius > speck.radius && found.radius < speck.radius * 3 + 2)
            }
        }
    }

    @Test("Repairs sit on the speck, with a source beside it, and are applied")
    func repairs() throws {
        let traces = (0..<8).map { Self.trace($0) }
        let dust = try #require(FixedDust(traces)), repairs = dust.repairs(in: traces[0], area: Self.area)
        #expect(repairs.count >= 2)
        for spot in repairs.values {
            #expect(spot.isEnabled && !spot.needsReview && spot.origin == .automatic && spot.source != spot.anchor)
            #expect(Self.specks.contains { hypot(spot.anchor.x * 360 - $0.x, (1 - spot.anchor.y) * 240 - $0.y) < 1.5 })
        }
        // A scan made after the sensor was cleaned needs none.
        #expect(dust.repairs(in: FixedDustTrace(Self.scan(30, specks: []), area: Self.area)).isEmpty)
    }

    @Test("Clean scans give nothing, few or equal scenes no answer")
    func staysSilent() throws {
        let clean = (0..<9).map { FixedDustTrace(Self.scan($0, specks: []), area: Self.area) }
        #expect(try #require(FixedDust(clean)).defects.isEmpty)
        // Details of the size of dust, all over every picture.
        for count in [4, 9] {
            let busy = (0..<count).map { FixedDustTrace(Self.scan($0, specks: [], busy: 3), area: Self.area) }
            #expect(try #require(FixedDust(busy)).defects.isEmpty)
        }
        #expect(FixedDust([]) == nil)
        #expect(FixedDust((0..<3).map { Self.trace($0) }) == nil)
        // A bracketed series is one scene, however often it was scanned.
        #expect(FixedDust([Self.trace(0), Self.trace(1), Self.trace(2)] + (1...5).map { Self.trace(0, light: 0.1 * Double($0)) }) == nil)
        // Another size cannot be compared.
        #expect(FixedDust((0..<3).map { Self.trace($0) } + [FixedDustTrace(ScanMap(width: 20, height: 10, rgba: .init(repeating: 0.5, count: 800))!)]) == nil)
    }

    @Test("Even surfaces are told apart from equal ones, and nothing lies outside of the picture")
    func evenSurfaces() throws {
        func flat(_ scene: Int) -> FixedDustTrace {
            var random = SystemRandomNumberGenerator.Seeded(UInt64(scene + 90)), rgba: [Float] = []
            for y in 0..<Self.height {
                for x in 0..<Self.width {
                    let onSpeck = hypot(Double(x) - 100, Double(y) - 100) < 3, onBorder = hypot(Double(x) - 5, Double(y) - 5) < 3
                    let value = Float(0.2 * pow(10, -(onSpeck || onBorder ? 0.1 : 0) - (random.unit() - 0.5) * 0.02))
                    rgba += [value, value, value, 1]
                }
            }
            return FixedDustTrace(ScanMap(width: Self.width, height: Self.height, rgba: rgba)!, area: Self.area)
        }
        #expect(try #require(FixedDust((0..<6).map(flat))).defects.count == 1)
    }
}

extension SystemRandomNumberGenerator {
    /// The same numbers on every machine.
    struct Seeded {
        private var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 | 1 }
        mutating func unit() -> Double {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Double(state >> 11) / Double(1 << 53)
        }
    }
}
