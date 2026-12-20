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
    package static func detailPixelSize(metadata: ImageMetadata, asset: FilmAsset) -> CGSize {
        let edits = asset.adjustments
        var width = CGFloat(metadata.orientedPixelWidth)
        var height = CGFloat(metadata.orientedPixelHeight)
        guard width > 0, height > 0 else {
            return CGSize(width: CGFloat(metadata.pixelWidth), height: CGFloat(metadata.pixelHeight))
        }
        let aperture = asset.isConverted ? asset.filmAnalysis?.effectiveAperture : nil
        if !edits.preserveSprockets, let aperture {
            let turned = FrameOrientation(edits).quarterTurns % 2 == 1
            let w = turned ? height : width
            let h = turned ? width : height
            let pixels = wholePixels(inside: CGRect(
                x: w * aperture.x, y: h * aperture.y, width: w * aperture.width, height: h * aperture.height
            ))
            width = turned ? pixels.height : pixels.width
            height = turned ? pixels.width : pixels.height
        }
        if edits.hasGeometryCorrection {
            let scale = edits.geometryCorrection(aspect: width / height).cropScale
            width = max(1, (width * scale).rounded(.down))
            height = max(1, (height * scale).rounded(.down))
        }
        let frame = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        if !(edits.preserveSprockets && aperture != nil),
           let crop = edits.effectiveCrop(frameAspect: width / height) {
            return pictureRect(crop, in: frame)?.size ?? frame.size
        }
        return frame.size
    }

    /// Cover both fractional edges, including when reporting full-size dimensions.
    package static func frameRect(_ crop: NormalizedRect, in extent: CGRect) -> CGRect? {
        guard crop.width > 0, crop.height > 0 else { return nil }
        let rect = CGRect(
            x: extent.minX + extent.width * crop.x,
            y: extent.minY + extent.height * crop.y,
            width: extent.width * crop.width,
            height: extent.height * crop.height
        ).integral.intersection(extent)
        return rect.width >= 1 && rect.height >= 1 ? rect : nil
    }

    /// The largest whole-pixel rectangle inside `rect` (with a hair of
    /// tolerance for values that are whole up to rounding error).
    package static func wholePixels(inside rect: CGRect) -> CGRect {
        let tolerance: CGFloat = 0.001
        let minX = (rect.minX - tolerance).rounded(.up)
        let minY = (rect.minY - tolerance).rounded(.up)
        let maxX = (rect.maxX + tolerance).rounded(.down)
        let maxY = (rect.maxY + tolerance).rounded(.down)
        guard maxX - minX >= 1, maxY - minY >= 1 else { return rect.integral }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The final top-left normalized crop, rounded to whole output pixels.
    package static func pictureRect(_ crop: NormalizedRect, in extent: CGRect) -> CGRect? {
        let minX = (extent.minX + extent.width * crop.x).rounded()
        let maxX = (extent.minX + extent.width * crop.maxX).rounded()
        let top = (extent.maxY - extent.height * crop.y).rounded()
        let bottom = (extent.maxY - extent.height * crop.maxY).rounded()
        let rect = CGRect(
            x: minX,
            y: bottom,
            width: max(1, maxX - minX),
            height: max(1, top - bottom)
        ).intersection(extent)
        return rect.width >= 1 && rect.height >= 1 ? rect : nil
    }
}

// Apple Foundation declares the geometry structs but exposes these operations
// as NSGeometry functions. Keep the conveniences internal so AppKit clients
// still see only the native Core Graphics overlay.
#if os(macOS)
extension CGRect {
    init(x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat) {
        self = NSMakeRect(x, y, width, height)
    }

    var width: CGFloat { size.width }
    var height: CGFloat { size.height }
    var minX: CGFloat { NSMinX(self) }
    var minY: CGFloat { NSMinY(self) }
    var maxX: CGFloat { NSMaxX(self) }
    var maxY: CGFloat { NSMaxY(self) }
    var isEmpty: Bool { NSIsEmptyRect(self) }
    var integral: CGRect { NSIntegralRect(self) }
    func intersection(_ other: CGRect) -> CGRect { NSIntersectionRect(self, other) }
    func insetBy(dx: CGFloat, dy: CGFloat) -> CGRect { NSInsetRect(self, dx, dy) }
    func contains(_ other: CGRect) -> Bool { NSContainsRect(self, other) }
}
#endif
