import Foundation
import JNLCore

package enum StudioGeometry {
    package static let supportedExtensions: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "dng", "raf", "rw2", "orf", "pef",
        "jpg", "jpeg", "png", "heic", "heif", "tif", "tiff", "bmp"
    ]

    private static let rawExtensions: Set<String> = [
        "nef", "nrw", "cr2", "cr3", "arw", "dng", "raf", "rw2", "orf", "pef"
    ]

    package static func isRAW(_ url: URL) -> Bool {
        rawExtensions.contains(url.pathExtension.lowercased())
    }

    /// Metadata includes the virtual frame and turns, but the aperture can
    /// change the aspect used by geometry, and a final crop can cut it again.
    package static func detailPixelSize(metadata: ImageMetadata, asset: FilmAsset, cropped: Bool = true) -> CGSize {
        let edits = asset.adjustments
        var width = CGFloat(metadata.orientedPixelWidth)
        var height = CGFloat(metadata.orientedPixelHeight)
        guard width > 0, height > 0 else {
            return CGSize(width: CGFloat(metadata.pixelWidth), height: CGFloat(metadata.pixelHeight))
        }
        let aperture = asset.isConverted ? asset.filmAnalysis?.effectiveAperture : nil
        let turned = FrameOrientation(edits).quarterTurns % 2 == 1
        let w = turned ? height : width
        let h = turned ? width : height
        let framing = asset.framing(aspect: Double(w / h)).onPixels(width: Int(w), height: Int(h))
        if framing.canvas != nil {
            let whole = framing.size(of: .wholeFrame, width: Double(w), height: Double(h)), window = framing.window
            let pixels = wholePixels(inside: studioRect(
                x: whole.width * window.x, y: whole.height * window.y,
                width: whole.width * window.width, height: whole.height * window.height
            ))
            width = turned ? pixels.size.height : pixels.size.width
            height = turned ? pixels.size.width : pixels.size.height
        } else if !edits.preserveSprockets, edits.geometryOrder != .wholeScan, let aperture {
            let pixels = wholePixels(inside: studioRect(
                x: w * aperture.x, y: h * aperture.y, width: w * aperture.width, height: h * aperture.height
            ))
            width = turned ? pixels.size.height : pixels.size.width
            height = turned ? pixels.size.width : pixels.size.height
        }
        if framing.canvas == nil, edits.hasGeometryCorrection {
            let scale = edits.geometryCorrection(aspect: width / height).cropScale
            width = max(1, (width * scale).rounded(.down))
            height = max(1, (height * scale).rounded(.down))
        }
        let frame = studioRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        if cropped, !(edits.preserveSprockets && aperture != nil),
           let crop = edits.effectiveCrop(frameAspect: width / height) {
            return pictureRect(crop, in: frame)?.size ?? frame.size
        }
        return frame.size
    }

    /// Cover both fractional edges, including when reporting full-size dimensions.
    package static func frameRect(_ crop: NormalizedRect, in extent: CGRect) -> CGRect? {
        guard crop.width > 0, crop.height > 0 else { return nil }
        let rect = studioRect(
            x: extent.studioMinX + extent.size.width * crop.x,
            y: extent.studioMinY + extent.size.height * crop.y,
            width: extent.size.width * crop.width,
            height: extent.size.height * crop.height
        ).roundedOutward.clipped(to: extent)
        return rect.size.width >= 1 && rect.size.height >= 1 ? rect : nil
    }

    /// The largest whole-pixel rectangle inside `rect` (with a hair of
    /// tolerance for values that are whole up to rounding error).
    package static func wholePixels(inside rect: CGRect) -> CGRect {
        let tolerance: CGFloat = 0.001
        let minX = (rect.studioMinX - tolerance).rounded(.up)
        let minY = (rect.studioMinY - tolerance).rounded(.up)
        let maxX = (rect.studioMaxX + tolerance).rounded(.down)
        let maxY = (rect.studioMaxY + tolerance).rounded(.down)
        guard maxX - minX >= 1, maxY - minY >= 1 else { return rect.roundedOutward }
        return studioRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The final top-left normalized crop, rounded to whole output pixels.
    package static func pictureRect(_ crop: NormalizedRect, in extent: CGRect) -> CGRect? {
        let minX = (extent.studioMinX + extent.size.width * crop.x).rounded()
        let maxX = (extent.studioMinX + extent.size.width * crop.maxX).rounded()
        let top = (extent.studioMaxY - extent.size.height * crop.y).rounded()
        let bottom = (extent.studioMaxY - extent.size.height * crop.maxY).rounded()
        let rect = studioRect(
            x: minX,
            y: bottom,
            width: max(1, maxX - minX),
            height: max(1, top - bottom)
        ).clipped(to: extent)
        return rect.size.width >= 1 && rect.size.height >= 1 ? rect : nil
    }
}

// Foundation exposes the geometry structs on every host, but the Core
// Graphics overlay (including CGRect's convenience initializers) is absent
// from an Apple Foundation-only build. All studio extents have positive axes.
func studioRect(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) -> CGRect {
    CGRect(origin: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
}

extension CGRect {
    var studioMinX: CGFloat { origin.x }
    var studioMinY: CGFloat { origin.y }
    var studioMaxX: CGFloat { origin.x + size.width }
    var studioMaxY: CGFloat { origin.y + size.height }
    var hasNoArea: Bool { size.width <= 0 || size.height <= 0 }

    var roundedOutward: CGRect {
        let x = origin.x.rounded(.down), y = origin.y.rounded(.down)
        return studioRect(x: x, y: y, width: studioMaxX.rounded(.up) - x, height: studioMaxY.rounded(.up) - y)
    }

    func clipped(to other: CGRect) -> CGRect {
        let x = max(origin.x, other.origin.x), y = max(origin.y, other.origin.y)
        return studioRect(x: x, y: y, width: max(0, min(studioMaxX, other.studioMaxX) - x),
                          height: max(0, min(studioMaxY, other.studioMaxY) - y))
    }

    func insetRect(dx: CGFloat, dy: CGFloat) -> CGRect {
        studioRect(x: origin.x + dx, y: origin.y + dy, width: size.width - 2 * dx, height: size.height - 2 * dy)
    }

    func encloses(_ other: CGRect) -> Bool {
        origin.x <= other.origin.x && origin.y <= other.origin.y
            && studioMaxX >= other.studioMaxX && studioMaxY >= other.studioMaxY
    }
}
