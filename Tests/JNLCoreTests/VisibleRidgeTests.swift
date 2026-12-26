import Foundation
import JNLCore
import Testing

struct VisibleRidgeTests {
    private let width = 240, height = 180
    private func negative() -> [Float] {
        (0..<(width * height)).map { i in
            let grain = Double((i * 103 + (i / width) * 23) % 131) / 131 - 0.5
            return Float(0.5 + 0.016 * grain + 0.03 * sin(Double(i % width) / 41))
        }
    }

    private func lines(_ plane: [Float], sensitivity: Double = 0.5,
                       polarity: DustDetectionPolarity = .dark, bounds: PixelRect? = nil, rgb: HealRaster? = nil) -> [DustDefect] {
        DustDetector.detect(plane: plane, width: width, height: height,
                            options: .init(channel: .visible, polarity: polarity, sensitivity: sensitivity, searchBounds: bounds), rgb: rgb)
            .filter { $0.path.count > 1 }
    }

    @Test func curvedHairFollowsWeakSectionsAndStaysPending() throws {
        var plane = negative()
        func y(_ x: Int) -> Int { 72 + Int(12 * sin(Double(x) / 26)) }
        for x in 28...205 {
            let row = y(x)
            let scale: Float = (88...125).contains(x) ? 0.93 : 0.42
            for j in row...row + 1 { plane[j * width + x] *= scale }
        }
        let found = lines(plane)
        #expect(found.count == 1)
        let hair = try #require(found.first)
        let spot = try #require(DustDetector.healSpots(for: [hair], imageWidth: width, imageHeight: height, origin: .automatic).first)
        #expect(spot.needsReview && !spot.isEnabled)
        let stroke = spot.pixelSpot(imageWidth: width, imageHeight: height)
        for x in stride(from: 28, through: 205, by: 3) {
            #expect(stroke.distance(to: PixelPoint(x: Double(x) + 0.5, y: Double(y(x)) + 1)) < hair.radius)
        }
        #expect(lines(plane, bounds: .init(minX: 0, minY: 100, maxX: width, maxY: height)).isEmpty)
    }

    @Test func transportScratchesInBothDirectionsAndPolarities() throws {
        for vertical in [true, false] {
            for scale: Float in [0.6, 1.35] {
                var plane = negative()
                for k in 0..<(vertical ? height : width) {
                    for v in 65...67 { plane[vertical ? k * width + v : v * width + k] *= scale }
                }
                let scratch = try #require(lines(plane, polarity: scale > 1 ? .light : .dark).first)
                #expect(scratch.path.count >= 45)
                #expect(scratch.path.allSatisfy { abs((vertical ? $0.x : $0.y) - 66.5) <= 0.5 })
                #expect(scratch.radius > 1.5 && scratch.radius < 4)
            }
        }
    }

    @Test func sensitivityCannotTurnGrainOrColouredDetailIntoAFibre() {
        var plane = negative()
        for x in 18..<215 { plane[60 * width + x] *= 0.92 }
        #expect(lines(plane, sensitivity: 0).isEmpty)
        #expect(!lines(plane, sensitivity: 1).isEmpty)
        var pixels = [Float](repeating: 0.5, count: width * height * 4)
        for x in 18..<215 { pixels[(60 * width + x) * 4] = 0.38 }
        #expect(lines(plane, sensitivity: 1, rgb: HealRaster(width: width, height: height, pixels: pixels)).isEmpty)
        let grain = (0..<(width * height)).map { Float(0.45 + 0.05 * sin(Double($0 * 71))) }
        #expect(lines(grain, sensitivity: 1).isEmpty)
    }

    @Test func horizonWiresAndForkedBranchesAreNotScratches() {
        var plane = negative()
        // One-sided horizon; a thin taut cable, then a sagging wire that
        // runs through the image. Their brightness alone is not evidence.
        for x in 0..<width {
            for y in 131..<height { plane[y * width + x] *= 0.3 }
            plane[(14 + x / 9) * width + x] *= 0.36
            plane[(48 + Int(8 * sin(Double(x) / 80))) * width + x] *= 0.4
        }
        #expect(lines(plane, sensitivity: 1).isEmpty)
        var branches = negative()
        for x in 30..<190 {
            let y = 60 + x / 3
            for i in 0..<3 { branches[(y + i) * width + x] *= 0.4 }
            if x > 90 { branches[(90 - (x - 90) / 2) * width + x] *= 0.4 }
        }
        #expect(lines(branches, sensitivity: 1).isEmpty)
    }
}
