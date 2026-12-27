import Foundation
import JNLCore

private extension FilmEdgeOrientation {
    func outputSize(for source: RenderSize) -> RenderSize {
        quarterTurns % 2 == 0 ? source : RenderSize(width: source.height, height: source.width)
    }
}

/// The prototype uses the shared `JNLCore.FilmEdgeOrientation`. Coordinates
/// remain bottom-left normalized coordinates.

public enum FilmEdgeCompositeSource: Equatable, Sendable {
    case edge(x: Double, y: Double)
    case picture(x: Double, y: Double)

    public var isPicture: Bool {
        if case .picture = self { return true }
        return false
    }
}

/// Compatibility geometry for the stage-one raster experiment. Production
/// roll edges use `JNLCore.FilmEdgeGeometry` and its cached two-tone matte.
///
/// `opening` is measured in the edge frame's bottom-left pixel coordinates.
/// The output keeps the edge source's full extent and turns it as a whole.
/// Every pixel centre in the opening is sourced from the close picture, so the
/// opening has no light gap or synthetic seam. This compatibility type still
/// samples an explicit raster and is kept only for the original prototype
/// tests. It is not the roll-edge production path.
public struct FilmEdgeCompositeGeometry: Equatable, Sendable {
    public let edgeSize: RenderSize
    public let pictureSize: RenderSize
    public let opening: RenderRect
    public let edgeOrientation: FilmEdgeOrientation
    public let pictureOrientation: FilmEdgeOrientation
    public let outputSize: RenderSize
    /// Center crop in the oriented picture when its aspect does not equal the
    /// opening. Computing this after orientation avoids stretching odd turns.
    public let pictureCrop: RenderRect

    public init(
        edgeSize: RenderSize,
        opening: RenderRect,
        pictureSize: RenderSize,
        edgeOrientation: FilmEdgeOrientation = .init(),
        pictureOrientation: FilmEdgeOrientation = .init()
    ) throws {
        guard edgeSize.width > 0, edgeSize.height > 0, pictureSize.width > 0, pictureSize.height > 0,
            opening.width > 0, opening.height > 0,
            opening.x >= 0, opening.y >= 0,
            opening.maxX <= Double(edgeSize.width), opening.maxY <= Double(edgeSize.height),
            opening.x.rounded() == opening.x, opening.y.rounded() == opening.y,
            opening.width.rounded() == opening.width, opening.height.rounded() == opening.height
        else { throw RenderError.invalidRegion }
        self.edgeSize = edgeSize
        self.pictureSize = pictureSize
        self.opening = opening
        self.edgeOrientation = edgeOrientation
        self.pictureOrientation = pictureOrientation
        outputSize = edgeOrientation.outputSize(for: edgeSize)
        let edgeAspect = opening.width / opening.height
        let rawAspect = Double(pictureSize.width) / Double(pictureSize.height)
        let pictureAspect = pictureOrientation.quarterTurns % 2 == 0 ? rawAspect : 1 / rawAspect
        if pictureAspect > edgeAspect {
            let visible = edgeAspect / pictureAspect
            pictureCrop = RenderRect(x: (1 - visible) / 2, y: 0, width: visible, height: 1)
        } else {
            let visible = pictureAspect / edgeAspect
            pictureCrop = RenderRect(x: 0, y: (1 - visible) / 2, width: 1, height: visible)
        }
    }

    /// Source coordinates for a top-first output pixel centre.
    public func source(forOutputPixelX x: Int, yTopFirst y: Int) -> FilmEdgeCompositeSource {
        let yBottom = outputSize.height - 1 - y
        let outputUnit = (
            x: (Double(x) + 0.5) / Double(outputSize.width),
            y: (Double(yBottom) + 0.5) / Double(outputSize.height)
        )
        let edgeUnit = edgeOrientation.sourcePoint(for: outputUnit)
        let edgePoint = (
            x: edgeUnit.x * Double(edgeSize.width) - 0.5,
            y: edgeUnit.y * Double(edgeSize.height) - 0.5
        )
        guard edgePoint.x + 0.5 >= opening.x, edgePoint.x + 0.5 < opening.maxX,
              edgePoint.y + 0.5 >= opening.y, edgePoint.y + 0.5 < opening.maxY else {
            return .edge(x: edgePoint.x, y: edgePoint.y)
        }
        let within = (
            x: (edgePoint.x + 0.5 - opening.x) / opening.width,
            y: (edgePoint.y + 0.5 - opening.y) / opening.height
        )
        let cropped = (
            x: pictureCrop.x + within.x * pictureCrop.width,
            y: pictureCrop.y + within.y * pictureCrop.height
        )
        let pictureUnit = pictureOrientation.sourcePoint(for: cropped)
        return .picture(
            x: pictureUnit.x * Double(pictureSize.width) - 0.5,
            y: pictureUnit.y * Double(pictureSize.height) - 0.5
        )
    }

    /// Whether a top-first output pixel is in the exact picture opening.
    public func isOpeningPixel(_ x: Int, yTopFirst y: Int) -> Bool {
        source(forOutputPixelX: x, yTopFirst: y).isPicture
    }
}

public extension Renderer {
    /// Stage-one nearest-neighbour compositor. It exists to exercise the
    /// shared geometry before the production render pipeline gains a second
    /// source. The production path will use the same geometry and a filtered
    /// sampler in stage two.
    static func compositeFilmEdge(
        edge: LinearImage, picture: LinearImage, geometry: FilmEdgeCompositeGeometry
    ) throws -> LinearImage {
        guard edge.width == geometry.edgeSize.width, edge.height == geometry.edgeSize.height,
            picture.width == geometry.pictureSize.width, picture.height == geometry.pictureSize.height
        else { throw RenderError.invalidImage }
        func sample(_ image: LinearImage, x: Double, y: Double) -> SIMD4<Float> {
            let ix = min(image.width - 1, max(0, Int(x.rounded())))
            let iy = min(image.height - 1, max(0, Int(y.rounded())))
            // LinearImage pixels are top-first, while geometry points are bottom-first.
            return image.pixels[(image.height - 1 - iy) * image.width + ix]
        }
        var output = [SIMD4<Float>]()
        output.reserveCapacity(geometry.outputSize.width * geometry.outputSize.height)
        for y in 0..<geometry.outputSize.height {
            for x in 0..<geometry.outputSize.width {
                switch geometry.source(forOutputPixelX: x, yTopFirst: y) {
                case .edge(let sx, let sy): output.append(sample(edge, x: sx, y: sy))
                case .picture(let sx, let sy): output.append(sample(picture, x: sx, y: sy))
                }
            }
        }
        return try LinearImage(width: geometry.outputSize.width, height: geometry.outputSize.height, pixels: output)
    }

    /// Matte-only compositor used by the stage-two portable path. The matte
    /// is filtered at output resolution and tinted with the target photo's
    /// border tone. It never samples edge-source colour or texture.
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
