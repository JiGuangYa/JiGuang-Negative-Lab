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
        func coverage(_ point: NormalizedPoint) -> Double {
            guard let matte, matte.isValid else { return 0 }
            if !matte.holes.isEmpty {
                let sourcePerOutput = max(
                    Double(matte.size.width) / Double(geometry.outputSize.width),
                    Double(matte.size.height) / Double(geometry.outputSize.height)
                )
                let feather = 1.5 * sourcePerOutput
                return matte.coverage(at: point, feather: feather)
            }
            let x = point.x * Double(matte.size.width) - 0.5
            let y = point.y * Double(matte.size.height) - 0.5
            let ix = Int(floor(x)), iy = Int(floor(y))
            let fx = x - Double(ix), fy = y - Double(iy)
            func sample(_ x: Int, _ y: Int) -> Double { matte.coverage(x: x, y: y) }
            let a = sample(ix, iy) * (1 - fx) + sample(ix + 1, iy) * fx
            let b = sample(ix, iy + 1) * (1 - fx) + sample(ix + 1, iy + 1) * fx
            return min(1, max(0, a * (1 - fy) + b * fy))
        }
        let border = borderTone.linearBorderColor
        let paper = borderTone.linearPaperColor
        let borderPixel = SIMD4<Float>(Float(border.red), Float(border.green), Float(border.blue), 1)
        let paperPixel = SIMD4<Float>(Float(paper.red), Float(paper.green), Float(paper.blue), 1)
        var output = [SIMD4<Float>]()
        output.reserveCapacity(geometry.outputSize.width * geometry.outputSize.height)
        for y in 0..<geometry.outputSize.height {
            for x in 0..<geometry.outputSize.width {
                switch geometry.source(forOutputPixelX: x, yTopFirst: y) {
                case .picture(let point): output.append(pictureSample(point))
                case .edge(let point):
                    let t = Float(coverage(point))
                    output.append(borderPixel + (paperPixel - borderPixel) * t)
                }
            }
        }
        return try LinearImage(width: geometry.outputSize.width, height: geometry.outputSize.height, pixels: output)
    }
}
