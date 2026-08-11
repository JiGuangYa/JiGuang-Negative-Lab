import Foundation
import JNLCore
import Testing

@Suite("JNLCore long film-strip segmentation")
struct FilmStripAnalyzerTests {
    @Test("Horizontal strip finds four frames in reading order")
    func horizontalStripFindsFourFrames() throws {
        let expected = [
            NormalizedRect(x: 0.025, y: 0, width: 0.215, height: 1),
            NormalizedRect(x: 0.265, y: 0, width: 0.215, height: 1),
            NormalizedRect(x: 0.505, y: 0, width: 0.215, height: 1),
            NormalizedRect(x: 0.745, y: 0, width: 0.215, height: 1)
        ]
        let image = try syntheticStrip(width: 800, height: 220, frames: expected)
        let result = FilmStripAnalyzer.analyze(image)

        #expect(result.axis == .horizontal)
        #expect(result.hasUsableFrames)
        #expect(result.frames.count == 4)
        #expect(result.confidence >= 0.45)
        for (actual, expected) in zip(result.frames.map(\.crop), expected) {
            #expect(abs(actual.x - expected.x) < 0.045)
            #expect(abs(actual.maxX - expected.maxX) < 0.045)
            #expect(actual.height == 1)
        }
        #expect(result.frames.map(\.index) == [1, 2, 3, 4])
    }

    @Test("Vertical top-first strip returns bottom-left rectangles top to bottom")
    func verticalStripNormalizesCoordinates() throws {
        let expected = [
            NormalizedRect(x: 0, y: 0.69, width: 1, height: 0.275),
            NormalizedRect(x: 0, y: 0.37, width: 1, height: 0.275),
            NormalizedRect(x: 0, y: 0.05, width: 1, height: 0.275)
        ]
        let image = try syntheticStrip(width: 230, height: 720, frames: expected)
        let result = FilmStripAnalyzer.analyze(image)

        #expect(result.axis == .vertical)
        #expect(result.frames.count == 3)
        guard result.frames.count == 3 else { return }
        #expect(result.frames.map(\.index) == [1, 2, 3])
        #expect(result.frames[0].crop.y > result.frames[1].crop.y)
        #expect(result.frames[1].crop.y > result.frames[2].crop.y)
        for (actual, expected) in zip(result.frames.map(\.crop), expected) {
            #expect(abs(actual.y - expected.y) < 0.045)
            #expect(abs(actual.maxY - expected.maxY) < 0.045)
        }

        let bottomFirst = FilmStripAnalyzer.analyze(
            rgba8: image.pixels,
            width: image.width,
            height: image.height,
            transferFunction: .sRGB,
            rowOrder: .bottomToTop
        )
        #expect(bottomFirst.frames.count == 3)
        let flippedTopFirst = result.frames
            .map { $0.crop.verticallyFlipped() }
            .sorted { $0.y < $1.y }
        let bottomFirstCrops = bottomFirst.frames.map(\.crop).sorted { $0.y < $1.y }
        for (actual, expected) in zip(bottomFirstCrops, flippedTopFirst) {
            #expect(abs(actual.y - expected.y) < 0.025)
            #expect(abs(actual.maxY - expected.maxY) < 0.025)
        }
    }

    @Test("Flat and ordinary images safely produce no split")
    func unsuitableImagesProduceNoSplit() throws {
        let flat = try RGBA8Image(
            width: 500,
            height: 140,
            pixels: opaquePixels(width: 500, height: 140, value: 112)
        )
        #expect(!FilmStripAnalyzer.analyze(flat).hasUsableFrames)

        let ordinary = try syntheticStrip(
            width: 300,
            height: 240,
            frames: [NormalizedRect(x: 0.05, y: 0.05, width: 0.9, height: 0.9)]
        )
        #expect(!FilmStripAnalyzer.analyze(ordinary).hasUsableFrames)
    }

    @Test("Manual equal layout clamps inputs and preserves visual ordering")
    func manualEqualLayoutIsSafe() {
        let horizontal = FilmStripLayout.equalFrames(
            axis: .horizontal,
            count: 4,
            leadingInset: 0.03,
            trailingInset: 0.04,
            crossInset: 0.02,
            gap: 0.015
        )
        #expect(horizontal.count == 4)
        #expect(horizontal[0].crop.x < horizontal[3].crop.x)
        #expect(horizontal.allSatisfy { $0.crop.y == 0.02 && $0.crop.height == 0.96 })
        #expect(horizontal[3].crop.maxX <= 0.96 + 0.000_001)

        let vertical = FilmStripLayout.equalFrames(
            axis: .vertical,
            count: 40,
            leadingInset: -2,
            trailingInset: 4,
            crossInset: 3,
            gap: 2
        )
        #expect(vertical.count == 24)
        #expect(vertical.first!.crop.y > vertical.last!.crop.y)
        #expect(vertical.allSatisfy { $0.crop.width >= 0.099 && $0.crop.height >= 0.009 })
    }

    @Test("Segmentation survives JSON persistence")
    func segmentationJSONRoundTrip() throws {
        let original = FilmStripSegmentation(
            axis: .horizontal,
            frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 5),
            confidence: 0.73
        )
        let decoded = try JSONDecoder().decode(
            FilmStripSegmentation.self,
            from: JSONEncoder().encode(original)
        )
        #expect(decoded == original)
    }

    private func syntheticStrip(
        width: Int,
        height: Int,
        frames: [NormalizedRect]
    ) throws -> RGBA8Image {
        var pixels = opaquePixels(width: width, height: height, value: 198)
        for (frameIndex, imageRect) in frames.enumerated() {
            let memoryRect = imageRect.verticallyFlipped()
            let minX = max(0, Int(memoryRect.x * Double(width)))
            let maxX = min(width, Int(memoryRect.maxX * Double(width)))
            let minY = max(0, Int(memoryRect.y * Double(height)))
            let maxY = min(height, Int(memoryRect.maxY * Double(height)))
            for y in minY..<maxY {
                for x in minX..<maxX {
                    let offset = (y * width + x) * 4
                    let texture = (x * 7 + y * 11 + frameIndex * 29) % 91
                    pixels[offset] = UInt8(45 + texture)
                    pixels[offset + 1] = UInt8(32 + (texture * 3) % 103)
                    pixels[offset + 2] = UInt8(52 + (texture * 5) % 87)
                }
            }
        }
        return try RGBA8Image(width: width, height: height, pixels: pixels)
    }

    private func opaquePixels(width: Int, height: Int, value: UInt8) -> [UInt8] {
        var pixels = [UInt8](repeating: value, count: width * height * 4)
        for offset in stride(from: 3, to: pixels.count, by: 4) { pixels[offset] = 255 }
        return pixels
    }
}
