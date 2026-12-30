import Foundation
import JNLCore

extension ExportRecipe {
    var renderBitDepth: ExportBitDepth {
        resolvedAVIFBitDepth == 10 ? .sixteen : bitDepth
    }
}

extension FrameArtwork {
    /// Part of the sheet, without the picture.
    func pixels(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ recipe: ExportRecipe) throws -> RenderedPixels {
        try pixels(x, y, width, height, recipe.colorSpace, recipe.renderBitDepth)
    }

    func pixels(
        _ x: Int, _ y: Int, _ width: Int, _ height: Int, _ space: ExportColorSpace, _ depth: ExportBitDepth
    ) throws -> RenderedPixels {
        guard width > 0, height > 0 else {
            return RenderedPixels(width: 0, height: height, colorSpace: space, bitDepth: depth, data: Data())
        }
        let plain = Curve.decode(RGB(paper))
        let texts = patches.filter {
            $0.x < x + width && $0.x + $0.width > x && $0.y < y + height && $0.y + $0.height > y
        }
        return try Renderer.encode(width, height, space, depth) { column, row in
            guard !texts.isEmpty, texts.contains(where: { $0.contains(x + column, y + row) }) else { return plain }
            return Curve.decode(RGB(color(x + column, y + row)))
        }
    }

    /// The whole sheet around an already rendered picture, for previews.
    func around(_ picture: RenderedPixels) throws -> RenderedPixels {
        let right = layout.pictureX + layout.pictureWidth
        let below = layout.pictureY + layout.pictureHeight
        func part(_ x: Int, _ y: Int, _ width: Int, _ height: Int) throws -> RenderedPixels {
            try pixels(x, y, width, height, picture.colorSpace, picture.bitDepth)
        }
        let middle = picture.padded(by: try part(0, layout.pictureY, layout.pictureX, picture.height),
                                    try part(right, layout.pictureY, layout.width - right, picture.height))
        let data = try part(0, 0, layout.width, layout.pictureY).data + middle.data
            + part(0, below, layout.width, layout.height - below).data
        return RenderedPixels(width: layout.width, height: layout.height, colorSpace: picture.colorSpace,
                              bitDepth: picture.bitDepth, data: data)
    }
}

extension RenderedPixels {
    func padded(by left: RenderedPixels, _ right: RenderedPixels) -> RenderedPixels {
        var bytes = Data()
        let total = left.width + width + right.width
        bytes.reserveCapacity(total * height * bitDepth.rawValue / 2)
        func row(_ part: RenderedPixels, _ y: Int) {
            guard part.width > 0 else { return }
            let start = part.data.startIndex + y * part.rowBytes
            bytes.append(part.data[start..<start + part.rowBytes])
        }
        for y in 0..<height {
            row(left, y)
            row(self, y)
            row(right, y)
        }
        return RenderedPixels(width: total, height: height, colorSpace: colorSpace, bitDepth: bitDepth, data: bytes)
    }
}

public extension RenderedPixels {
    init(_ raster: PrintRaster) {
        self.init(width: raster.width, height: raster.height, colorSpace: .sRGB, bitDepth: .eight, data: Data(raster.rgba))
    }

    /// An 8-bit preview in sRGB for a composed page. Transparent borders turn
    /// black, as their colours are premultiplied.
    func raster() throws -> PrintRaster {
        guard bitDepth == .eight else { throw RenderError.invalidSettings }
        let source = [UInt8](data), space = colorSpace, columns = width
        let linear = (0...255).map { RGBColor.decode(Float($0) / 255, space: space) }
        let pixels = space == .sRGB ? source : try [UInt8](Renderer.encode(width, height, .sRGB, .eight) { x, y in
            let i = (y * columns + x) * 4
            return RGBColor.linearSRGB(
                RGB(linear[Int(source[i])], linear[Int(source[i + 1])], linear[Int(source[i + 2])]), from: space)
        }.data)
        guard let raster = PrintRaster(width: width, height: height, rgba: pixels) else { throw RenderError.invalidImage }
        return raster
    }

    /// This picture on its gallery sheet.
    func framed(_ frame: ExportFrame, lines: [FrameCaptionLine], text: (any TextRasterizer)?) throws -> RenderedPixels {
        try FrameArtwork(picture: width, height, frame: frame, lines: lines, text: text).around(self)
    }
}

public extension RenderedPixels {
    /// A JPEG already developed and decoded with its embedded profile.
    /// Only convert it to the bridge's display space; no render or resize.
    init(exportProof tile: LinearImage) throws {
        self = try Renderer.encode(tile.width, tile.height, .displayP3, .eight) { x, y in
            let p = tile.pixels[y * tile.width + x]
            return SIMD3(p.x, p.y, p.z)
        }
    }
}
