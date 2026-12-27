import Foundation
import JNLCore

public extension Renderer {
    /// Matte-only roll edge compositor. Coverage is filtered at output
    /// resolution and tinted with the target photo's border tone. It never
    /// samples edge-source colour or texture.
    static func compositeFilmEdge(
        picture: LinearImage,
        geometry: FilmEdgeGeometry,
        matte: FilmEdgeMatte?,
        borderTone: NegativeBorderTone
    ) throws -> LinearImage {
        guard picture.width == geometry.pictureSize.width, picture.height == geometry.pictureSize.height else {
            throw RenderError.invalidImage
        }
        func pictureSample(_ point: NormalizedPoint) -> SIMD4<Float> {
            let x = point.x * Double(picture.width) - 0.5
            let y = point.y * Double(picture.height) - 0.5
            return bilinear(x, y) { ix, iy in
                let px = min(picture.width - 1, max(0, ix))
                let py = min(picture.height - 1, max(0, iy))
                return picture.pixels[(picture.height - 1 - py) * picture.width + px]
            }
        }
        let border = borderTone.linearBorderColor
        let paper = borderTone.linearPaperColor
        let borderPixel = SIMD4<Float>(Float(border.red), Float(border.green), Float(border.blue), 1)
        let paperPixel = SIMD4<Float>(Float(paper.red), Float(paper.green), Float(paper.blue), 1)
        // Rasterize all contours once at the destination size. The mask
        // builder walks only each contour's transformed bounding box.
        let coverageMask = matte?.coverageMask(
            outputSize: geometry.outputSize,
            orientation: geometry.edgeOrientation,
            featherPixels: matte.map {
                1.5 * max(
                    Double($0.size.width) / Double(geometry.outputSize.width),
                    Double($0.size.height) / Double(geometry.outputSize.height)
                )
            } ?? 1.5
        ) ?? []
        var output = [SIMD4<Float>]()
        output.reserveCapacity(geometry.outputSize.width * geometry.outputSize.height)
        for y in 0..<geometry.outputSize.height {
            for x in 0..<geometry.outputSize.width {
                switch geometry.source(forOutputPixelX: x, yTopFirst: y) {
                case .picture(let point): output.append(pictureSample(point))
                case .edge:
                    let t = coverageMask.isEmpty ? 0 : coverageMask[y * geometry.outputSize.width + x]
                    output.append(borderPixel + (paperPixel - borderPixel) * t)
                }
            }
        }
        return try LinearImage(width: geometry.outputSize.width, height: geometry.outputSize.height, pixels: output)
    }
}
