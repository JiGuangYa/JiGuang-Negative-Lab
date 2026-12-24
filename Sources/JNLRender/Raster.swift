import Dispatch
import Foundation

// Bounded by the synchronous concurrentPerform call. Each row is owned by
// one worker, and the backing array cannot escape until all workers join.
private struct Rows<Element>: @unchecked Sendable {
    let base: UnsafeMutablePointer<Element>
}

func parallelRows<T: Sendable>(_ w: Int, _ h: Int, _ pixel: @Sendable (Int, Int) -> T) throws -> [T] {
    try parallelRaster(w, h) { row, y in
        for x in 0..<w { (row + x).initialize(to: pixel(x, y)) }
    }
}

private func parallelRaster<T: Sendable>(
    _ w: Int, _ h: Int,
    _ initialize: @Sendable (UnsafeMutablePointer<T>, Int) -> Void
) throws -> [T] {
    try Task.checkCancellation()
    return try Array(unsafeUninitializedCapacity: w * h) { buffer, count in
        let rows = Rows(base: buffer.baseAddress!)
        DispatchQueue.concurrentPerform(iterations: h) { y in
            initialize(rows.base + y * w, y)
        }
        count = w * h
        try Task.checkCancellation()
    }
}

@inline(__always)
func bilinear<V: SIMD>(_ x: Double, _ y: Double, _ read: (Int, Int) -> V) -> V where V.Scalar == Float {
    let i = Int(floor(x))
    let j = Int(floor(y))
    let a = Float(((x - Double(i)) * 256).rounded()) / 256
    let b = Float(((y - Double(j)) * 256).rounded()) / 256
    var top = read(i, j)
    if a > 0 { top += (read(i + 1, j) - top) * a }
    if b == 0 { return top }
    var bottom = read(i, j + 1)
    if a > 0 { bottom += (read(i + 1, j + 1) - bottom) * a }
    return top + (bottom - top) * b
}

/// A destination-centred, normalized Lanczos-3 footprint. Clamping indices
/// (rather than clipping the kernel) preserves a constant field at edges.
struct Lanczos: Sendable {
    let starts: [Int]
    let weights: [Float]
    let taps: Int
    let length: Int

    init(input: Int, output: Int, scale: Double, shift: Double = 0) {
        length = input
        taps = Int(ceil(6 / scale))
        var starts = [Int]()
        var weights = [Float]()
        func sinc(_ x: Double) -> Double { x == 0 ? 1 : sin(.pi * x) / (.pi * x) }
        for i in 0..<output {
            let center = (Double(i) + 0.5 + shift) / scale - 0.5
            let first = Int(ceil(center - 3 / scale))
            starts.append(first)
            var sum: Float = 0
            for j in 0..<taps {
                let d = (Double(first + j) - center) * scale
                let weight = abs(d) >= 3 ? 0 : Float(sinc(d) * sinc(d / 3))
                sum += weight
                weights.append(weight)
            }
            for j in 0..<taps { weights[i * taps + j] /= sum }
        }
        self.weights = weights
        self.starts = starts
    }

    func sample(_ i: Int, _ read: (Int) -> Pixel) -> Pixel {
        var sum = Pixel.zero
        for j in 0..<taps {
            sum += read(min(length - 1, max(0, starts[i] + j))) * weights[i * taps + j]
        }
        return sum
    }

    /// Filter one output strip with a halo in full-image coordinates.
    static func strip(
        _ horizontal: Lanczos, _ vertical: Lanczos, first: Int, count: Int,
        read: @Sendable (Int, Int) -> Pixel
    ) throws -> [Pixel] {
        let top = max(0, vertical.starts[first])
        let end = min(vertical.length, vertical.starts[first + count - 1] + vertical.taps)
        let width = horizontal.starts.count
        // Each developed input pixel contributes to up to six outputs.
        // Stage one native scanline per worker so overlapping taps never
        // repeat development or require a full-resolution scratch image.
        let rows: [Pixel] = try parallelRaster(width, end - top) { dest, y in
            withUnsafeTemporaryAllocation(of: Pixel.self, capacity: horizontal.length) { line in
                for x in line.indices { line[x] = read(x, y + top) }
                for x in 0..<width {
                    (dest + x).initialize(to: horizontal.sample(x) { line[$0] })
                }
            }
        }
        return try parallelRows(width, count) { x, y in vertical.sample(first + y) { rows[($0 - top) * width + x] }
        }
    }
}

func samplingFactor(_ ratio: Double) -> Int {
    var step = 1
    while Double(step) * 2.2973967 <= ratio { step *= 2 }  // 2^1.2
    return step
}
