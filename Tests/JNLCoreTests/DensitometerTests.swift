import Foundation
import JNLCore
import Testing

@Suite("Densitometer")
struct DensitometerTests {
    private func gray(_ value: Double) -> RGBValue { RGBValue(red: value, green: value, blue: value) }

    @Test func zonesAreTenthsOfTheLightnessScale() {
        #expect(ToneZone.names.count == ToneZone.count && ToneZone.limits.count == ToneZone.count - 1)
        #expect(ToneZone.limits == ToneZone.limits.sorted())
        // The 18 % card is zone V, paper white X and black 0.
        #expect(ToneZone.index(luminance: 0.18) == 5)
        #expect(ToneZone.index(luminance: 1) == 10)
        #expect(ToneZone.index(luminance: 0) == 0)
        #expect(abs(ToneZone.lightness(luminance: 0.18) - 49.5) < 0.1)
        for lightness in stride(from: 0.0, through: 100, by: 4) {
            let there = ToneZone.luminance(lightness: lightness)
            #expect(abs(ToneZone.lightness(luminance: there) - lightness) < 1e-9)
        }
        let card = DensityReading(color: gray(118.0 / 255))
        #expect(card.zone == 5 && card.red == 118 && card.density == nil && card.meanDensity == nil)
    }

    @Test func theWholePictureIsCountedByZone() throws {
        // Three quarters black, one quarter white.
        var bytes = [UInt8]()
        for pixel in 0..<64 {
            let value: UInt8 = pixel % 4 == 3 ? 255 : 0
            bytes += [value, value, value, 255]
        }
        let picture = try #require(PrintRaster(width: 8, height: 8, rgba: bytes))
        let shares = ToneZone.shares(of: picture)
        #expect(shares[0] == 0.75 && shares[10] == 0.25)
        let layer = ToneZone.overlay(10, of: picture)
        #expect(layer.count == bytes.count)
        #expect(layer[3] == 0 && layer[15] == ToneZone.tintOpacity)
        // Associated alpha: no channel is brighter than its coverage.
        #expect(layer[12...14].allSatisfy { $0 <= ToneZone.tintOpacity })
        // The tint covers exactly what the readings call by that zone.
        for value in 0...255 {
            let byte = UInt8(value)
            let pixel = try #require(PrintRaster(width: 1, height: 1, rgba: [byte, byte, byte, 255]))
            let zone = DensityReading(color: gray(Double(value) / 255)).zone
            #expect(ToneZone.overlay(zone, of: pixel)[3] > 0)
        }
    }

    @Test func densityIsMeasuredFromTheBase() {
        let base = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
        #expect(DensityReading.density(base: base, light: base) == gray(0))
        let tenth = RGBValue(red: 0.08, green: 0.05, blue: 0.03)
        let density = DensityReading.density(base: base, light: tenth)
        #expect(abs(density.red - 1) < 1e-12 && abs(density.blue - 1) < 1e-12)
        #expect(DensityReading(color: gray(0.5), density: density).meanDensity.map { abs($0 - 1) < 1e-12 } == true)
        // A hole in the film lets more light through than the base.
        #expect(DensityReading.density(base: base, light: gray(1)).blue < 0)
        #expect(DensityReading.density(base: base, light: gray(0)).red.isFinite)
        #expect(DensityReading.label(density: 1.236) == "1.24")
        #expect(DensityReading.label(density: -0.001) == "0.00")
        #expect(DensityReading.label(density: -0.2) == "-0.20")
    }

    @Test func aSpotAveragesItsSurroundings() throws {
        // Light falls from the bottom of the frame to its top.
        var rgba = [Float]()
        for row in 0..<10 { for _ in 0..<6 { rgba += [Float(row) / 10, 0.5, 0.25, 1] } }
        let map = try #require(ScanMap(width: 6, height: 10, rgba: rgba))
        let bottom = try #require(map.light(at: NormalizedPoint(x: 0.5, y: 0.05)))
        let top = try #require(map.light(at: NormalizedPoint(x: 0.5, y: 0.95)))
        #expect(abs(bottom.red - 0.85) < 1e-6 && abs(top.red - 0.05) < 1e-6 && abs(top.green - 0.5) < 1e-6)
        #expect(map.light(at: NormalizedPoint(x: 1, y: 1)) != nil)
        #expect(map.light(at: NormalizedPoint(x: 1.01, y: 0.5)) == nil)
        #expect(ScanMap(width: 6, height: 9, rgba: rgba) == nil)
        #expect(ScanMap(width: Int.max, height: 1, rgba: []) == nil)

        var bytes = [UInt8]()
        for y in 0..<400 { for _ in 0..<600 { bytes += [y < 200 ? 200 : 100, 0, 0, 255] } }
        let picture = try #require(PrintRaster(width: 600, height: 400, rgba: bytes))
        let upper = DensityReading.color(of: picture, at: NormalizedPoint(x: 0.5, y: 0.2))
        #expect(abs(upper.red - 200.0 / 255) < 1e-9)
        #expect(DensityReading.color(of: picture, at: NormalizedPoint(x: 1, y: 1)).red < upper.red)
    }
}
