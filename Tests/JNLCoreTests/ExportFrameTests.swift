import Foundation
import JNLCore
import Testing

/// Every glyph is a solid box, half as wide as it is tall.
struct BoxText: TextRasterizer {
    func mask(_ text: String, size: Double, emphasized: Bool) -> TextMask? {
        let height = max(1, Int(size.rounded())), width = max(1, Int(Double(text.count) * size / 2))
        return TextMask(width: width, height: height, ascent: height,
                        coverage: [UInt8](repeating: emphasized ? 255 : 128, count: width * height))
    }
}

@Suite("JNLCore gallery margins")
struct ExportFrameTests {
    @Test("Every sheet contains the picture and its caption")
    func layoutsContainThePicture() {
        for shape in FrameShape.allCases {
            for (width, height) in [(6000, 4000), (4000, 6000), (4000, 4000), (9000, 3000), (640, 425)] {
                for lines in 0...2 {
                    for margin in [0.02, 0.08, 0.3] {
                        let layout = ExportFrameLayout(
                            picture: width, height, frame: ExportFrame(shape: shape, margin: margin), lines: lines)
                        #expect(layout.pictureX >= 0 && layout.pictureX + width <= layout.width)
                        #expect(layout.pictureY >= 0 && layout.pictureY + height <= layout.height)
                        #expect(abs(layout.width - width - 2 * layout.pictureX) <= 1)
                        #expect(layout.baselines.count == lines)
                        if let first = layout.baselines.first, let last = layout.baselines.last {
                            #expect(first - layout.fontSize * 0.7 > Double(layout.pictureY + height))
                            #expect(last + layout.fontSize * 0.25 < Double(layout.height))
                        }
                    }
                }
            }
        }
    }

    @Test("Social formats keep their exact proportions")
    func proportions() {
        let square = ExportFrameLayout(picture: 3000, 2000, frame: ExportFrame(shape: .square), lines: 2)
        #expect(square.width == square.height)
        let upright = ExportFrameLayout(picture: 3000, 2000, frame: ExportFrame(shape: .portrait), lines: 0)
        #expect(abs(Double(upright.width) / Double(upright.height) - 0.8) < 0.001)
        #expect(abs(upright.pictureY - (upright.height - 2000 - upright.pictureY)) <= 1)
        let instant = ExportFrameLayout(picture: 3000, 3000, frame: ExportFrame(shape: .instant), lines: 0)
        #expect(instant.height - 3000 - instant.pictureY > 2 * instant.pictureY)
        let even = ExportFrameLayout(picture: 3000, 2000, frame: ExportFrame(shape: .border, margin: 0.1), lines: 0)
        #expect(even.width == 3400 && even.height == 2400 && even.pictureX == 200 && even.pictureY == 200)
    }

    @Test("The size limit applies to the finished sheet")
    func sizeLimit() {
        for shape in FrameShape.allCases {
            for limit in [1080, 2048, 3001] {
                for (width, height) in [(6000.0, 4000.0), (4000, 6000), (5123, 5011)] {
                    let recipe = ExportRecipe(maxLongEdge: limit, frame: ExportFrame(shape: shape))
                    let scale = recipe.downscaleFactor(width: width, height: height, captionLines: 2)
                    let layout = ExportFrameLayout(
                        picture: Int((width * scale).rounded()), Int((height * scale).rounded()),
                        frame: recipe.frame!, lines: 2, longEdge: limit)
                    #expect(max(layout.width, layout.height) == limit)
                }
            }
        }
        // A small picture is never enlarged to reach the limit.
        #expect(ExportRecipe(maxLongEdge: 6000, frame: ExportFrame()).downscaleFactor(width: 1200, height: 800) == 1)
    }

    @Test("Captions leave out what the roll does not know")
    func captions() {
        let frame = ExportFrame()
        #expect(frame.lines([:]).isEmpty)
        #expect(frame.lines([.stock: "Kodak Portra 400", .camera: " ", .number: "7"]) == [
            FrameCaptionLine(text: "Kodak Portra 400", isTitle: true), FrameCaptionLine(text: "№ 7", isTitle: false)
        ])
        let details = ExportFrame(caption: [.camera, .lens]).lines([.stock: "X", .camera: "Leica M6", .lens: "50mm"])
        #expect(details == [FrameCaptionLine(text: "Leica M6   ·   50mm", isTitle: false)])
        // Long names shrink to the width of the sheet.
        let sheet = FrameArtwork(picture: 600, 400, frame: frame, lines: [
            FrameCaptionLine(text: String(repeating: "W", count: 400), isTitle: true)
        ], text: BoxText())
        let patch = sheet.patches[0]
        #expect(patch.x >= 0 && patch.x + patch.width <= sheet.layout.width && patch.width > 400)
    }

    @Test("Older recipes have no margin and unsafe ones are repaired")
    func compatibility() throws {
        let legacy = Data(#"{"format":"jpeg","bitDepth":8,"colorSpace":"sRGB","jpegQuality":0.9,"filenameSuffix":"-JNL"}"#.utf8)
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: legacy).frame == nil)
        let repaired = ExportRecipe(frame: ExportFrame(margin: .nan, caption: [.number, .stock, .stock])).normalized.frame
        #expect(repaired == ExportFrame(caption: [.stock, .number]))
        // Quick presets change the encoding only.
        let archival = ExportRecipe(frame: ExportFrame(matte: .charcoal)).adoptingEncoding(of: .archivalTIFF)
        #expect(archival.frame?.matte == .charcoal && archival.format == .tiff)
        // Captions stay readable on every board.
        for matte in FrameMatte.allCases {
            #expect(abs(matte.ink.average - matte.paper.average) > 0.7)
            #expect(abs(matte.secondaryInk.average - matte.paper.average) > 0.42)
        }
    }
}
