import Foundation
import JNLCore
import Testing

struct VisibleSpeckTests {
    private let width = 288, height = 192

    private func sky(_ seed: UInt64) -> [Float] {
        var random = SystemRandomNumberGenerator.Seeded(seed)
        return (0..<(width * height)).map { i in
            let grade = 0.25 + 0.14 * Double(i % width) / Double(width)
            return Float(grade * (1 + 0.008 * (random.unit() - 0.5)))
        }
    }

    private func detect(_ plane: [Float], _ polarity: DustDetectionPolarity, _ sensitivity: Double,
                        bounds: PixelRect? = nil) -> [DustDefect] {
        let rgb: [Float] = plane.flatMap { [$0 * 1.5, $0 * 0.9, $0 * 0.6, 1] }
        return DustDetector.detect(
            plane: plane, width: width, height: height,
            options: .init(channel: .visible, polarity: polarity, sensitivity: sensitivity, searchBounds: bounds),
            rgb: HealRaster(width: width, height: height, pixels: rgb)
        )
    }

    @Test("Low-contrast specks on a smooth gradient, with both signs and a bounded search")
    func clearSky() {
        let points = [PixelPoint(x: 49.3, y: 53.7), .init(x: 121.6, y: 128.8), .init(x: 224.1, y: 80.5)]
        for polarity in [DustDetectionPolarity.dark, .light] {
            var plane = sky(12)
            #expect(detect(plane, polarity, 1).isEmpty)
            let sign = polarity == .dark ? -1.0 : 1.0
            for (index, p) in points.enumerated() {
                let contrast = [0.072, 0.09, 0.47][index]
                for y in (Int(p.y) - 4)...(Int(p.y) + 4) {
                    for x in (Int(p.x) - 4)...(Int(p.x) + 4) {
                        let r = hypot(Double(x) + 0.5 - p.x, Double(y) + 0.5 - p.y)
                        plane[y * width + x] *= Float(1 + sign * contrast * min(1, max(0, 2.65 - r)))
                    }
                }
            }
            for level in [0.0, 0.5, 1.0] {
                let defects = detect(plane, polarity, level)
                #expect(defects.count == points.count, "\(polarity), sensitivity \(level)")
                for point in points {
                    #expect(defects.count {
                        $0.path.count == 1 && hypot($0.path[0].x - point.x, $0.path[0].y - point.y) <= 3
                    } == 1, "\(polarity), sensitivity \(level), \(point)")
                }
            }
            let bounds = PixelRect(minX: 85, minY: 16, maxX: 196, maxY: 168)
            let inset = detect(plane, polarity, 0, bounds: bounds)
            #expect(inset.count == 1 && abs((inset.first?.path.first?.x ?? 0) - points[1].x) <= 3)
        }
    }

    @Test("Repeated specular highlights of the same polarity as dust should not fill the proposal list")
    func pointLights() {
        for (polarity, stretch) in [(DustDetectionPolarity.dark, 1.0), (.light, 1.72)] {
            var plane = sky(921)
            var random = SystemRandomNumberGenerator.Seeded(219)
            let sign = polarity == .dark ? -1.0 : 1.0
            for _ in 0..<64 {
                let cx = 8 + Double(width - 16) * random.unit(), cy = 8 + Double(height - 16) * random.unit()
                let sigma = 0.68 + 0.48 * random.unit(), peak = 0.23 + 0.4 * random.unit()
                for y in (Int(cy) - 7)...(Int(cy) + 7) {
                    for x in (Int(cx) - 7)...(Int(cx) + 7) {
                        let r = hypot((Double(x) + 0.5 - cx) / stretch, Double(y) + 0.5 - cy) / sigma
                        plane[y * width + x] *= Float(1 + sign * peak * exp(-0.5 * r * r))
                    }
                }
            }
            for level in [0.0, 0.5, 1.0] {
                #expect(detect(plane, polarity, level).count <= 1, "\(polarity), sensitivity \(level)")
            }
        }
    }

    @Test("A patch of point lights leaves an isolated pinprick and a nearby opaque speck detectable")
    func mixedDetail() {
        var plane = sky(123)
        for y in stride(from: 36, through: 132, by: 16) {
            for x in stride(from: 212, through: 260, by: 16) {
                plane[y * width + x] *= 0.35
            }
        }
        plane[80 * width + 29] *= 0.63
        for y in 154...158 {
            for x in 232...236 where (x - 234) * (x - 234) + (y - 156) * (y - 156) <= 4 {
                plane[y * width + x] *= 0.54
            }
        }
        for level in [0.0, 0.5, 1.0] {
            let detected = detect(plane, .dark, level)
            #expect(detected.count == 2)
            #expect(detected.contains { $0.path == [PixelPoint(x: 29.5, y: 80.5)] })
            #expect(detected.contains { $0.path == [PixelPoint(x: 234.5, y: 156.5)] })
        }
    }

    @Test("The soft rim of a resolved speck does not make it a point light at higher sensitivity")
    func softEdgeInTexture() {
        var plane = sky(47)
        for x in stride(from: 24, through: 168, by: 16) {
            plane[100 * width + x] *= 0.48
        }
        // A 1.9 px radius and a 1.4 px penumbra, with a flat central disc.
        for y in 49...55 {
            for x in 101...107 {
                let distance = hypot(Double(x - 104), Double(y - 52))
                let coverage = min(1, max(0, 0.5 + (1.9 - distance) / 1.4))
                plane[y * width + x] *= Float(1 - 0.55 * coverage)
            }
        }
        for level in [0.0, 0.5, 1.0] {
            let defects = detect(plane, .dark, level)
            #expect(defects.count == 1 && defects.first?.path == [PixelPoint(x: 104.5, y: 52.5)])
        }
    }
}
