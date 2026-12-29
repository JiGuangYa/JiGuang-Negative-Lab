import Foundation
import JNLCore

/// Linear, top-first camera scans. Coordinates below use the millimetres
/// of the gate and film, independent of the detector's normalized geometry.
struct EdgeScan {
    enum Gate: String {
        case half, halfThree, full, panorama, wide, maskedPanorama, square, sixFourFive, sixSeven, sixNine, sixTwelve, sixSeventeen
        var sizes: (picture: (Double, Double), scan: (Double, Double), holes: Int) {
            switch self {
            case .half: ((18, 24), (20, 35), 4)
            case .halfThree: ((18, 24), (20, 35), 3)
            case .full: ((36, 24), (39, 35), 8)
            case .panorama: ((65, 24), (68, 35), 14)
            case .wide: ((56, 24), (60, 35), 12)
            case .maskedPanorama: ((36, 13), (39, 35), 8)
            case .square: ((56, 56), (62, 62), 0)
            case .sixFourFive: ((41.5, 56), (46, 62), 0)
            case .sixSeven: ((69, 56), (74, 62), 0)
            case .sixNine: ((84, 56), (90, 62), 0)
            case .sixTwelve: ((112, 56), (119, 62), 0)
            case .sixSeventeen: ((168, 56), (175, 62), 0)
            }
        }
    }

    enum Defect { case none, outerHolder, missingBoth, missingRow, label, holder, weak, box, ordinary, clipped, tight, clippedRow, neutral, rails }
    let width, height: Int
    let aperture: NormalizedRect
    let rgba: [Float]
    let gate: Gate

    init(_ kind: Gate, long: Int = 1024, turned: Bool = false, exposure: Float = 1, defect: Defect = .none) {
        gate = kind
        let (picture, scan, count) = kind.sizes
        let scale = Double(long) / max(scan.0, scan.1)
        let w = Int((scan.0 * scale).rounded()), h = Int((scan.1 * scale).rounded())
        width = turned ? h : w
        height = turned ? w : h
        let left = defect == .tight ? 3 : Int(((scan.0 - picture.0) * 0.43 * scale).rounded())
        let top = Int(((scan.1 - picture.1) * 0.47 * scale).rounded())
        let right = left + Int((picture.0 * scale).rounded()), bottom = top + Int((picture.1 * scale).rounded())
        let frame = NormalizedRect(x: Double(left) / Double(w), y: 1 - Double(bottom) / Double(h),
                                   width: Double(right - left) / Double(w), height: Double(bottom - top) / Double(h))
        aperture = turned ? NormalizedRect(x: frame.y, y: 1 - frame.maxX, width: frame.height, height: frame.width) : frame
        let clear = defect == .neutral || defect == .rails ? SIMD4<Float>(repeating: 0.64) : SIMD4(0.74, 0.41, 0.22, 1)
        let base = clear * exposure
        var pixels = [SIMD4<Float>](repeating: base, count: w * h)
        func offset(_ x: Int, _ y: Int) -> Int { turned ? x * h + h - 1 - y : y * w + x }
        func fill(_ xs: Range<Int>, _ ys: Range<Int>, _ value: SIMD4<Float>) {
            for y in ys { for x in xs { pixels[offset(x, y)] = value } }
        }
        let dark = SIMD4<Float>(0.005, 0.005, 0.005, 1)
        if defect == .outerHolder {
            fill(0..<w, 0..<4, dark)
            fill(0..<w, h - 4..<h, dark)
            fill(0..<4, 0..<h, dark)
            fill(w - 4..<w, 0..<h, dark)
        }
        if defect == .holder { fill(0..<w, 0..<top, dark) }
        if defect == .rails {
            fill(0..<w, 0..<5, .one)
            fill(0..<w, h - 5..<h, .one)
        }
        if defect == .label {
            for x in stride(from: w / 4, to: w / 3, by: 9) { fill(x..<x + 5, top / 3..<top * 2 / 3, dark) }
        }
        for y in (defect == .clipped || defect == .ordinary ? 0 : top)..<(defect == .ordinary ? h : bottom) {
            for x in (defect == .ordinary ? 0 : left)..<(defect == .ordinary ? w : right) {
                let tone = 0.24 + 0.27 * Float(x) / Float(w) + 0.22 * Float(y) / Float(h)
                pixels[offset(x, y)] = defect == .weak ? base * 0.99 : defect == .box ? dark : base * tone
            }
        }
        for row in [0, 1] where defect != .missingBoth && !(row == 1 && defect == .missingRow) {
            let y = Int((row == 0 ? 3.4 : scan.1 - 3.4) * scale)
            for i in 0..<count {
                let x = Int(Double(w) / 2 + (Double(i) - Double(count - 1) / 2) * 4.75 * scale)
                let rx = Int(0.95 * scale), ry = Int(1.39 * scale)
                let start = row == 0 && defect == .clippedRow ? 0 : y - ry
                fill(x - rx..<x + rx, start..<y + ry, SIMD4<Float>(repeating: exposure))
            }
        }
        for index in pixels.indices { pixels[index].w = 1 }
        rgba = pixels.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
