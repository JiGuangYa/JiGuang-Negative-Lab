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
    public let holes: [FilmEdgeHole]

    /// A picture this close to the shape of the opening fills it; the holes
    /// become as much wider or narrower.
    static let aspectTolerance = 0.03

    /// `orientation` is how the photo is turned for display. The edge turns
    /// with it, and once more if the picture stands across the opening.
    public init?(_ source: FilmEdgeSourceSnapshot, picture: FilmEdgePixelSize, orientation: FilmEdgeOrientation = .init()) {
        let holes = source.matte?.holes ?? []
        guard source.isValid, picture.isValid, !holes.isEmpty || source.filmBounds != nil else { return nil }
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
        let film = source.filmBounds ?? .wholeFrame
        let left = inOpening([film.x, 0.5]).x, right = inOpening([film.maxX, 0.5]).x
        let bottom = inOpening([0.5, film.y]).y, top = inOpening([0.5, film.maxY]).y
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
        let full = (high - low) * hole
        // A square picture in a 6×17 or masked panoramic gate can need
        // just over 3× its width. Keep the old limit for full-frame mounts.
        let panoramic = opening.max() / opening.min() > 1.85
        let limit = pixels.max() * (source.filmBounds != nil || panoramic ? 4 : 3)
        guard full.max().rounded() <= limit else { return nil }
        let x = Int((-low.x * hole.x + (hole.x - pixels.x) / 2).rounded()), y = Int(((high.y - 1) * hole.y + (hole.y - pixels.y) / 2).rounded())
        let canvas = FilmEdgePixelSize(width: max(x + picture.width, Int(full.x.rounded())), height: max(y + picture.height, Int(full.y.rounded())))
        guard Double(max(canvas.width, canvas.height)) <= limit else { return nil }
        self.canvas = canvas
        self.picture = picture
        pictureX = x
        pictureY = y
        let extent = SIMD2(Double(canvas.width), Double(canvas.height))
        self.holes = holes.map { hole_ in
            FilmEdgeHole(contour: hole_.contour.map { point in
                let p = (turned.shown(inOpening([point.x, point.y])) - low) * hole / extent
                return NormalizedPoint(x: p.x, y: p.y)
            }, pixelSize: canvas)
        }
    }

    /// The edge a photo asks for. Slides and scans that are not developed
    /// have none, and the photo stays bare while its roll has no source.
    public init?(_ source: FilmEdgeSourceSnapshot?, for adjustments: FilmAdjustments, isNegative: Bool, picture: FilmEdgePixelSize) {
        guard isNegative, adjustments.resolvedFilmEdgeChoice == .roll, let source else { return nil }
        self.init(source, picture: picture, orientation: .init(
            quarterTurns: adjustments.rotationQuarterTurns ?? 0, horizontallyMirrored: adjustments.isHorizontallyFlipped == true))
    }

    /// The same mount around the picture made smaller. A size limit counts for
    /// the canvas, so its size is rounded from the whole canvas; the film
    /// absorbs the last pixel.
    public func scaled(by scale: Double, picture: FilmEdgePixelSize) -> FilmEdgeMount {
        func place(_ start: Int, _ length: Int, _ whole: Int) -> (start: Int, whole: Int) {
            let whole = max(length, Int((Double(whole) * scale).rounded()))
            return (min(whole - length, Int((Double(start) * scale).rounded())), whole)
        }
        let x = place(pictureX, picture.width, canvas.width), y = place(pictureY, picture.height, canvas.height)
        return FilmEdgeMount(canvas: .init(width: x.whole, height: y.whole), picture: picture, pictureX: x.start, pictureY: y.start,
                             outlines: holes.map(\.contour))
    }

    private init(canvas: FilmEdgePixelSize, picture: FilmEdgePixelSize, pictureX: Int, pictureY: Int, outlines: [[NormalizedPoint]]) {
        self.canvas = canvas
        self.picture = picture
        self.pictureX = pictureX
        self.pictureY = pictureY
        holes = outlines.map { FilmEdgeHole(contour: $0, pixelSize: canvas) }
    }

    /// 0 on film to 255 in a hole, the top row first.
    public func paper() -> [UInt8] {
        let feather = 1.5, width = Double(canvas.width), height = Double(canvas.height)
        var result = [UInt8](repeating: 0, count: canvas.width * canvas.height)
        for hole in holes where hole.isValid {
            let box = hole.bounds
            let left = max(0, Int(box.x * width - feather - 1)), right = min(canvas.width - 1, Int(box.maxX * width + feather + 1))
            let top = max(0, Int((1 - box.maxY) * height - feather - 1)), bottom = min(canvas.height - 1, Int((1 - box.y) * height + feather + 1))
            guard left <= right, top <= bottom else { continue }
            for y in top...bottom {
                for x in left...right {
                    let point = NormalizedPoint(x: (Double(x) + 0.5) / width, y: 1 - (Double(y) + 0.5) / height)
                    let value = UInt8((hole.coverage(at: point, featherPixels: feather) * 255).rounded())
                    if value > result[y * canvas.width + x] { result[y * canvas.width + x] = value }
                }
            }
        }
        return result
    }

    /// How much wider and higher than the picture a space must be to show the
    /// whole film while the picture stays in its middle.
    public var reach: (x: Double, y: Double) {
        func reach(_ start: Int, _ length: Int, _ whole: Int) -> Double { 1 + 2 * Double(max(start, whole - start - length)) / Double(length) }
        return (reach(pictureX, picture.width, canvas.width), reach(pictureY, picture.height, canvas.height))
    }

    /// Where the picture lies on the canvas, from the bottom left.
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
