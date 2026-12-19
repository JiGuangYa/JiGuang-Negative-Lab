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

    @Test("Arbitrary horizontal edges clamp against neighbouring frames")
    func horizontalEdgeEditingIsSafe() {
        let original = FilmStripLayout.equalFrames(
            axis: .horizontal,
            count: 3,
            leadingInset: 0.03,
            trailingInset: 0.03,
            gap: 0.02
        )
        let widened = FilmStripLayout.movingEdge(
            in: original,
            axis: .horizontal,
            frameNumber: 2,
            edge: .left,
            to: 0.10,
            minimumGap: 0.01
        )
        #expect(widened[1].crop.x >= widened[0].crop.maxX + 0.01 - 0.000_001)

        let narrowed = FilmStripLayout.movingEdge(
            in: widened,
            axis: .horizontal,
            frameNumber: 2,
            edge: .right,
            to: widened[1].crop.x,
            minimumExtent: 0.04
        )
        #expect(abs(narrowed[1].crop.width - 0.04) < 0.000_001)
        #expect(FilmStripLayout.isUsable(narrowed, axis: .horizontal))
    }

    @Test("Vertical edge editing preserves top-to-bottom reading order")
    func verticalEdgeEditingIsSafe() {
        let original = FilmStripLayout.equalFrames(axis: .vertical, count: 3, gap: 0.02)
        let edited = FilmStripLayout.movingEdge(
            in: original,
            axis: .vertical,
            frameNumber: 2,
            edge: .top,
            to: 0.99,
            minimumGap: 0.01
        )
        #expect(edited[1].crop.maxY <= edited[0].crop.y - 0.01 + 0.000_001)
        #expect(edited.map(\.index) == [1, 2, 3])
        #expect(FilmStripLayout.isUsable(edited, axis: .vertical))
    }

    @Test("Overlapping arbitrary frames are rejected")
    func overlappingFramesAreRejected() {
        let frames = [
            FilmStripFrame(index: 1, crop: NormalizedRect(x: 0.05, y: 0, width: 0.50, height: 1)),
            FilmStripFrame(index: 2, crop: NormalizedRect(x: 0.45, y: 0, width: 0.50, height: 1))
        ]
        #expect(!FilmStripLayout.isUsable(frames, axis: .horizontal))
    }

    @Test("Built-in and custom template documents survive JSON persistence")
    func templateDocumentJSONRoundTrip() throws {
        #expect(FilmStripTemplateCatalog.builtIn.count == 3)
        #expect(FilmStripTemplateCatalog.builtIn.allSatisfy { $0.hasUsableLayout })

        let custom = FilmStripTemplate(
            name: "我的四格",
            summary: "实验室固定机位",
            axis: .horizontal,
            frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 4)
        )
        let original = FilmStripTemplateDocument(templates: [custom])
        let decoded = try JSONDecoder().decode(
            FilmStripTemplateDocument.self,
            from: JSONEncoder().encode(original)
        )
        #expect(decoded == original)
        #expect(decoded.templates.first?.frames.map(\.index) == [1, 2, 3, 4])
    }

    @Test("A half-turn carries frame numbers through edge edits and another save", arguments: FilmStripAxis.allCases)
    func rawTemplateNumbering(axis: FilmStripAxis) throws {
        let frames = FilmStripLayout.equalFrames(
            axis: axis, count: 3, leadingInset: 0.0625, trailingInset: 0.125, crossInset: 0.125, gap: 0.03125
        )
        let original = FilmStripTemplate(name: "长条", axis: axis, frames: frames, rawCoordinates: .sensorRotated180)
        #expect(original.frames(for: .sensorRotated180) == frames)
        #expect(original.frames(for: nil) == frames)
        let mapped = original.frames(for: .sensor)
        #expect(mapped.map(\.index) == [1, 2, 3])
        #expect(mapped[0].crop.x == 1 - frames[0].crop.maxX)
        #expect(mapped[0].crop.y == 1 - frames[0].crop.maxY)
        let edited = FilmStripLayout.movingEdge(
            in: mapped, axis: axis, frameNumber: 1, edge: axis == .horizontal ? .left : .top,
            to: axis == .horizontal ? 0 : 1, minimumGap: 0.015625
        )
        #expect(edited[0] != mapped[0])
        #expect(edited.dropFirst() == mapped.dropFirst())
        #expect(FilmStripLayout.isUsable(edited, axis: axis))
        let saved = FilmStripTemplate(name: "重存", axis: axis, frames: edited, rawCoordinates: .sensor)
        let read = try JSONDecoder().decode(FilmStripTemplate.self, from: JSONEncoder().encode(saved))
        #expect(read.frames(for: .sensor) == edited)
        let restored = read.frames(for: .sensorRotated180)
        #expect(restored.dropFirst() == frames.dropFirst())
        #expect(restored.first?.index == 1)
    }

    @Test("Legacy, unknown and malformed template axes stay usable in one catalog")
    func unknownTemplateCoordinates() throws {
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        let old = FilmStripTemplate(name: "旧模板", axis: .horizontal, frames: frames)
        let data = try JSONEncoder().encode(old)
        var entry = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(entry["rawCoordinates"] == nil)
        var entries = [entry]
        for value: Any in ["future", 42, NSNull(), "sensor"] {
            entry["rawCoordinates"] = value
            entries.append(entry)
        }
        let json = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "templates": entries])
        let decoded = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: json)
        #expect(decoded.templates.count == 5)
        #expect(decoded.templates.last?.rawCoordinates == .sensor)
        for template in decoded.templates.dropLast() {
            #expect(template.rawCoordinates == nil)
            #expect(template.frames(for: .sensor) == frames)
            #expect(template.frames(for: .sensorRotated180) == frames)
        }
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
