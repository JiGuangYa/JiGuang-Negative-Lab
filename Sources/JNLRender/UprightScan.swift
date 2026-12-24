import Foundation
import JNLCore

extension Scan {
    /// How a photo is cut from this scan.
    func framing(_ adjustments: FilmAdjustments, _ analysis: FilmAnalysis?) -> ScanFraming {
        ScanFraming(adjustments, analysis: analysis, aspect: Double(width) / Double(height))
            .onPixels(width: width, height: height)
    }
}

/// The repaired scan as every later step sees it: turned upright on its
/// canvas, or just as it is. Coordinates are bottom-first pixel indices, with
/// pixel centres on whole numbers.
struct UprightScan: Sendable {
    let repairs: Repairs
    let canvas: ScanCanvas?
    /// The canvas in pixels.
    let width, height: Int
    private let across, along, depth: SIMD3<Double>
    private let size, scanSize: SIMD2<Double>
    private let lastX, lastY: Int

    init(_ repairs: Repairs, _ canvas: ScanCanvas?) {
        self.repairs = repairs
        self.canvas = canvas
        let scan = repairs.scan
        width = Int((Double(scan.width) * (canvas?.scaleX ?? 1)).rounded())
        height = Int((Double(scan.height) * (canvas?.scaleY ?? 1)).rounded())
        size = SIMD2(Double(width), Double(height))
        let m = canvas?.inverseMatrix ?? [1, 0, 0, 0, 1, 0, 0, 0, 1]
        across = SIMD3(m[0], m[1], m[2])
        along = SIMD3(m[3], m[4], m[5])
        depth = SIMD3(m[6], m[7], m[8])
        scanSize = SIMD2(Double(scan.width), Double(scan.height))
        lastX = scan.width - 1
        lastY = scan.height - 1
    }

    var extent: RenderRect { RenderRect(x: 0, y: 0, width: width, height: height) }

    @inline(__always) private func clamped(_ x: Int, _ y: Int) -> RGB {
        repairs.read(min(lastX, max(0, x)), min(lastY, max(0, y)))
    }

    /// The pixel index on the scan of one on the canvas.
    @inline(__always) private func scanIndex(_ x: Double, _ y: Double) -> SIMD2<Double> {
        let p = SIMD3((x + 0.5) / size.x, (y + 0.5) / size.y, 1)
        let w = (depth * p).sum()
        return SIMD2((across * p).sum(), (along * p).sum()) / w * scanSize - 0.5
    }

    /// Colour between pixels. The edge of the scan goes on beyond it.
    @inline(__always) func sample(_ x: Double, _ y: Double) -> RGB {
        guard canvas != nil else { return bilinear(x, y, clamped) }
        let p = scanIndex(x, y)
        // Nothing but the edge is left far outside, where a strong keystone
        // could overflow the index.
        let far = SIMD2<Double>(repeating: 4)
        let q = p.clamped(lowerBound: -far, upperBound: scanSize + far)
        return bilinear(q.x, q.y, clamped)
    }

    @inline(__always) func read(_ x: Int, _ y: Int) -> RGB {
        canvas == nil ? clamped(x, y) : sample(Double(x), Double(y))
    }
}
