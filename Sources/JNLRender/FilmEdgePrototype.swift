import Foundation
import JNLCore

/// A quarter-turn and a horizontal mirror in the displayed image.
/// Coordinates in this prototype are bottom-left normalized coordinates.
public struct FilmEdgeOrientation: Equatable, Hashable, Sendable {
    public let quarterTurns: Int
    public let horizontallyMirrored: Bool

    public init(quarterTurns: Int = 0, horizontallyMirrored: Bool = false) {
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
        self.horizontallyMirrored = horizontallyMirrored
    }

    public func outputSize(for source: RenderSize) -> RenderSize {
        quarterTurns % 2 == 0
            ? source
            : RenderSize(width: source.height, height: source.width)
    }

    /// Maps a source point to an output point, both normalized from bottom left.
    public func outputPoint(for sourcePoint: (x: Double, y: Double)) -> (x: Double, y: Double) {
        var p: (x: Double, y: Double)
        switch quarterTurns {
        case 1: p = (sourcePoint.y, 1 - sourcePoint.x)
        case 2: p = (1 - sourcePoint.x, 1 - sourcePoint.y)
        case 3: p = (1 - sourcePoint.y, sourcePoint.x)
        default: p = sourcePoint
        }
        if horizontallyMirrored { p.x = 1 - p.x }
        return p
    }

    /// Maps an output point back to the source, both normalized from bottom left.
    public func sourcePoint(for outputPoint: (x: Double, y: Double)) -> (x: Double, y: Double) {
        var p = outputPoint
        if horizontallyMirrored { p.x = 1 - p.x }
        switch quarterTurns {
        case 1: return (1 - p.y, p.x)
        case 2: return (1 - p.x, 1 - p.y)
        case 3: return (p.y, 1 - p.x)
        default: return p
        }
    }
}

public enum FilmEdgeCompositeSource: Equatable, Sendable {
    case edge(x: Double, y: Double)
    case picture(x: Double, y: Double)

    public var isPicture: Bool {
        if case .picture = self { return true }
        return false
    }
}

/// Shared geometry for the stage-one edge prototype.
///
/// `opening` is measured in the edge frame's bottom-left pixel coordinates.
/// The output keeps the edge source's full extent and turns it as a whole.
/// Every pixel centre in the opening is sourced from the close picture, so the
/// opening has no light gap or synthetic seam. Pixels outside it come directly
/// from the real edge source.
public struct FilmEdgeCompositeGeometry: Equatable, Sendable {
    public let edgeSize: RenderSize
    public let pictureSize: RenderSize
    public let opening: RenderRect
    public let edgeOrientation: FilmEdgeOrientation
    public let pictureOrientation: FilmEdgeOrientation
    public let outputSize: RenderSize
    /// Center crop of the picture when its aspect does not equal the opening.
    /// This keeps the opening filled instead of introducing a light strip.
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
        let pictureAspect = Double(pictureSize.width) / Double(pictureSize.height)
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
}
