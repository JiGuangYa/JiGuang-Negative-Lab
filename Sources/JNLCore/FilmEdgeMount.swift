import Foundation

/// A finished picture in the film edge of another frame of its roll.
///
/// The picture is developed, cropped and sized as if it had no film edge and
/// then laid into the opening pixel for pixel, like a print into a mount: the
/// canvas grows around it. Nothing measured on the picture has to know about
/// the edge, and both platforms get the same canvas from the same numbers.
public struct FilmEdgeMount: Equatable, Sendable {
    public let canvas: FilmEdgePixelSize
    public let picture: FilmEdgePixelSize
    /// Where the picture starts on the canvas, from the top left.
    public let pictureX: Int, pictureY: Int
    /// The holes on the canvas. Everything else beside the picture is film.
    public let matte: FilmEdgeMatte

    /// A picture this close to the shape of the opening fills it; the holes
    /// become as much wider or narrower.
    static let aspectTolerance = 0.03

    /// `orientation` is how the photo is turned for display. The edge turns
    /// with it, and once more if the picture stands across the opening.
    public init?(_ source: FilmEdgeSourceSnapshot, picture: FilmEdgePixelSize, orientation: FilmEdgeOrientation = .init()) {
        guard source.isValid, picture.isValid, let holes = source.matte?.holes, !holes.isEmpty else { return nil }
        let size = SIMD2(Double(source.sourceSize.width), Double(source.sourceSize.height))
        let c = source.corners.map { SIMD2($0.x, $0.y) * size }
        // The sides of the opening. A slightly crooked scan is put straight.
        let along = (c[1] - c[0] + c[2] - c[3]) / 2, up = (c[3] - c[0] + c[2] - c[1]) / 2
        let area = along.x * up.y - along.y * up.x
        let opening = SIMD2(length(along), length(up))
        guard area > 1, opening.min() > 1 else { return nil }
        let origin = (c[0] + c[1] + c[2] + c[3]) / 4 - (along + up) / 2
        /// From the scan to the opening, which is 0…1 on both sides.
        func inOpening(_ point: SIMD2<Double>) -> SIMD2<Double> {
            let d = point * size - origin
            return SIMD2((d.x * up.y - d.y * up.x) / area, (along.x * d.y - along.y * d.x) / area)
        }
        let left = inOpening([0, 0.5]).x, right = inOpening([1, 0.5]).x
        let bottom = inOpening([0.5, 0]).y, top = inOpening([0.5, 1]).y
        guard left <= 0, bottom <= 0, right >= 1, top >= 1 else { return nil }

        var turns = orientation.quarterTurns
        let isWide = opening.x > opening.y
        if picture.width != picture.height, isWide != ((picture.width > picture.height) == (turns % 2 == 0)) { turns = (turns + 1) % 4 }
        let turned = FilmEdgeOrientation(quarterTurns: turns, horizontallyMirrored: orientation.horizontallyMirrored)
        /// Margins around the opening as shares of its sides, as displayed.
        let near = turned.shown([left, bottom]), far = turned.shown([right, top])
        let low = pointwiseMin(near, far), high = pointwiseMax(near, far)
        let aspect = turns % 2 == 0 ? opening.x / opening.y : opening.y / opening.x
        let pixels = SIMD2(Double(picture.width), Double(picture.height)), own = pixels.x / pixels.y
        var hole = pixels
        if abs(own / aspect - 1) > Self.aspectTolerance {
            // Another shape lies whole in the opening, on film.
            hole = own > aspect ? [pixels.x, pixels.x / aspect] : [pixels.y * aspect, pixels.y]
        }
        let x = Int((-low.x * hole.x + (hole.x - pixels.x) / 2).rounded()), y = Int(((high.y - 1) * hole.y + (hole.y - pixels.y) / 2).rounded())
        let full = (high - low) * hole
        let canvas = FilmEdgePixelSize(width: max(x + picture.width, Int(full.x.rounded())), height: max(y + picture.height, Int(full.y.rounded())))
        guard max(canvas.width, canvas.height) <= max(picture.width, picture.height) * 3 else { return nil }
        self.canvas = canvas
        self.picture = picture
        pictureX = x
        pictureY = y
        let extent = SIMD2(Double(canvas.width), Double(canvas.height))
        matte = FilmEdgeMatte(size: canvas, holes: holes.map { hole_ in
            FilmEdgeHole(contour: hole_.contour.map { point in
                let p = (turned.shown(inOpening([point.x, point.y])) - low) * hole / extent
                return NormalizedPoint(x: p.x, y: p.y)
            }, pixelSize: canvas)
        })
    }

    /// 0 on film to 1 in a hole, the top row first. 0 below the picture.
    public func paper() -> [Float] { matte.coverageMask(outputSize: canvas, featherPixels: 1.5) }

    /// The same mount for a picture shown `scale` times as large.
    public var pictureFrame: NormalizedRect {
        NormalizedRect(
            x: Double(pictureX) / Double(canvas.width), y: 1 - Double(pictureY + picture.height) / Double(canvas.height),
            width: Double(picture.width) / Double(canvas.width), height: Double(picture.height) / Double(canvas.height))
    }
}

private func length(_ v: SIMD2<Double>) -> Double { (v * v).sum().squareRoot() }

private extension FilmEdgeOrientation {
    /// Like `NormalizedPoint.oriented`, for points outside the picture too.
    func shown(_ v: SIMD2<Double>) -> SIMD2<Double> {
        let turned: SIMD2<Double> = switch quarterTurns {
        case 1: [1 - v.y, v.x]
        case 2: [1 - v.x, 1 - v.y]
        case 3: [v.y, 1 - v.x]
        default: v
        }
        return horizontallyMirrored ? [1 - turned.x, turned.y] : turned
    }
}
