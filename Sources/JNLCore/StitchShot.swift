import Dispatch
import Foundation

/// Why shots cannot become one picture. Numbers count the shots from zero.
public enum StitchProblem: Error, Equatable, Sendable {
    case wrongCount
    /// Another camera, crop or orientation than the first shot.
    case differentSize([Int])
    /// These share too little detail with the others.
    case noOverlap([Int])
    /// The shots overlap, but no single picture fits them all.
    case moved
    /// All of them show the same part of the film.
    case samePart
    /// The shots leave an open corner or a gap.
    case gaps
    case tooLarge
    case unreadable
}

struct UnsafeSendable<T>: @unchecked Sendable { let value: T }

/// Runs `body` for every index on all cores.
func stitchParallel(_ count: Int, _ body: @Sendable (Int) -> Void) throws {
    try Task.checkCancellation()
    DispatchQueue.concurrentPerform(iterations: count, execute: body)
    try Task.checkCancellation()
}

/// Linear light in wide primaries, so that no colour of a camera is cut off.
/// The columns are the D50 colorants of the profile that goes into the file.
enum StitchColor {
    static let columns: [[Double]] = [
        [0.673492, 0.279033, -0.001939], [0.165665, 0.675354, 0.029984], [0.125046, 0.045613, 0.796857]
    ]
    static let sRGB: [[Double]] = [
        [0.436075, 0.222505, 0.013932], [0.385065, 0.716879, 0.097104], [0.143080, 0.060617, 0.714173]
    ]
    /// Columns of the matrices from and to linear sRGB.
    static let fromSRGB = matrix(from: sRGB, to: columns)
    static let toSRGB = matrix(from: columns, to: sRGB)

    private static func matrix(from source: [[Double]], to a: [[Double]]) -> [SIMD3<Float>] {
        func minor(_ r: Int, _ c: Int) -> Double {
            let rows = [0, 1, 2].filter { $0 != r }, cols = [0, 1, 2].filter { $0 != c }
            let first = a[cols[0]][rows[0]] * a[cols[1]][rows[1]]
            let second = a[cols[1]][rows[0]] * a[cols[0]][rows[1]]
            return ((r + c) % 2 == 0 ? 1 : -1) * (first - second)
        }
        var determinant = 0.0
        for c in 0..<3 { determinant += a[c][0] * minor(0, c) }
        return source.map { column in
            var out = SIMD3<Float>()
            for c in 0..<3 {
                var sum = 0.0
                for r in 0..<3 { sum += minor(r, c) * column[r] }
                out[c] = Float(sum / determinant)
            }
            return out
        }
    }
}

/// One decoded shot on disk. The system pages it in and out, so nine large
/// scans need no more memory than one.
public final class StitchShot: Sendable {
    public let width: Int
    public let height: Int
    private let data: Data

    /// Values are stored as square roots: 16 bits keep the shadows of a dense
    /// negative finer than its grain, and light up to four times white.
    static let range: Float = 4
    static let linear: [Float] = (0...65535).map { code in
        let root = Float(code) / 65535
        return root * root * range
    }

    static func code(_ value: Float) -> UInt16 {
        guard value > 0 else { return 0 }
        return UInt16(min(65535, (value / range).squareRoot() * 65535 + 0.5))
    }

    fileprivate init(width: Int, height: Int, file: URL) throws {
        self.width = width
        self.height = height
        data = try Data(contentsOf: file, options: .alwaysMapped)
        guard data.count == width * height * 6 else { throw StitchProblem.unreadable }
    }

    func withCodes<R>(_ body: (UnsafeBufferPointer<UInt16>) throws -> R) rethrows -> R {
        try data.withUnsafeBytes { try body($0.bindMemory(to: UInt16.self)) }
    }

    /// The mean of whole blocks of `step` pixels.
    func reduced(by step: Int) throws -> [SIMD3<Float>] {
        let w = width / step, h = height / step
        var out = [SIMD3<Float>](repeating: .zero, count: w * h)
        try out.withUnsafeMutableBufferPointer { buffer in
            let target = UnsafeSendable(value: buffer.baseAddress!)
            try stitchParallel(h) { row in
                withCodes { codes in
                    Self.linear.withUnsafeBufferPointer { table in
                        let scale = 1 / Float(step * step)
                        for x in 0..<w {
                            var r: Float = 0, g: Float = 0, b: Float = 0
                            for j in 0..<step {
                                var at = ((row * step + j) * width + x * step) * 3
                                for _ in 0..<step {
                                    r += table[Int(codes[at])]
                                    g += table[Int(codes[at + 1])]
                                    b += table[Int(codes[at + 2])]
                                    at += 3
                                }
                            }
                            target.value[row * w + x] = SIMD3(r, g, b) * scale
                        }
                    }
                }
            }
        }
        return out
    }
}

/// Takes a shot in strips from the top, as the decoders deliver it.
public final class StitchShotWriter {
    public let width: Int
    public let height: Int
    private let file: URL
    private let handle: FileHandle
    private var rows = 0

    public init(width: Int, height: Int, file: URL) throws {
        guard width >= 64, height >= 64, width <= 100_000, height <= 100_000 else { throw StitchProblem.unreadable }
        self.width = width
        self.height = height
        self.file = file
        try Data().write(to: file)
        handle = try FileHandle(forWritingTo: file)
    }

    deinit { try? handle.close() }

    /// Whole rows of linear sRGB with four values per pixel.
    public func append(_ rgba: UnsafeBufferPointer<Float>) throws {
        let count = rgba.count / (width * 4)
        guard count > 0, rgba.count == count * width * 4, rows + count <= height else { throw StitchProblem.unreadable }
        let width = width
        var codes = [UInt16](repeating: 0, count: count * width * 3)
        try codes.withUnsafeMutableBufferPointer { buffer in
            let target = UnsafeSendable(value: buffer.baseAddress!), source = UnsafeSendable(value: rgba.baseAddress!)
            let m = StitchColor.fromSRGB
            try stitchParallel(count) { y in
                for x in 0..<width {
                    let from = (y * width + x) * 4, to = (y * width + x) * 3
                    let color = m[0] * source.value[from] + m[1] * source.value[from + 1] + m[2] * source.value[from + 2]
                    for c in 0..<3 { target.value[to + c] = StitchShot.code(color[c].isFinite ? color[c] : 0) }
                }
            }
        }
        try codes.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        rows += count
    }

    public func finish() throws -> StitchShot {
        try handle.close()
        guard rows == height else { throw StitchProblem.unreadable }
        return try StitchShot(width: width, height: height, file: file)
    }
}
