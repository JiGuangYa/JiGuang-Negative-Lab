import Foundation
import JNLCore

extension FrameArtwork {
    /// Part of the sheet, without the picture.
    func pixels(_ x: Int, _ y: Int, _ width: Int, _ height: Int, _ recipe: ExportRecipe) throws -> RenderedPixels {
        try pixels(x, y, width, height, recipe.colorSpace, recipe.bitDepth)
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
    /// This picture on its gallery sheet.
    func framed(_ frame: ExportFrame, lines: [FrameCaptionLine], text: (any TextRasterizer)?) throws -> RenderedPixels {
        try FrameArtwork(picture: width, height, frame: frame, lines: lines, text: text).around(self)
    }
}
