import Foundation

/// One unconverted, colour-managed exposure. Take the named component of
/// linear sRGB (identical components on a monochrome camera), never the
/// average of a weak signal and two channels dominated by leakage.
public final class LightPlaneWriter {
    public let width: Int, height: Int, channel: Int
    private let file: URL
    private let handle: FileHandle
    private var rows = 0, clipped = 0, samples = 0
    private var peak: Float = 0, minimum = Float.infinity
    private var sum = SIMD3<Double>.zero

    public init(width: Int, height: Int, channel: Int, file: URL) throws {
        guard (0...2).contains(channel) else { throw SameViewProblem.count }
        guard (128...100_000).contains(width), (128...100_000).contains(height), width * height <= 100_000_000 else {
            throw SameViewProblem.size
        }
        self.width = width
        self.height = height
        self.channel = channel
        self.file = file
        try Data().write(to: file, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: file)
    }

    deinit { try? handle.close() }

    public func append(_ rgba: UnsafeBufferPointer<Float>, sensorMask: ArraySlice<UInt8>? = nil) throws {
        let count = rgba.count / (width * 4)
        guard count > 0, rows + count <= height, count * width * 4 == rgba.count,
              sensorMask == nil || sensorMask?.count == count * width else { throw SameViewProblem.partial }
        var plane = [Float](repeating: 0, count: count * width)
        for row in 0..<count {
            try Task.checkCancellation()
            let y = rows + row
            for x in 0..<width {
                let i = row * width + x
                let value = rgba[4 * i + channel]
                guard value.isFinite, rgba[4 * i + 3] > 0 else { throw SameViewProblem.partial }
                plane[i] = max(0, value)
                peak = max(peak, value)
                // Ignore the holder for the signal test, never for headroom.
                guard x >= width / 10, x < width - width / 10, y >= height / 10, y < height - height / 10 else { continue }
                minimum = min(minimum, value)
                samples += 1
                for c in 0..<3 { sum[c] += Double(max(0, rgba[4 * i + c])) }
                let saturated = sensorMask.map { ($0[$0.startIndex + i] & (1 << channel)) != 0 }
                // Extended-linear RAW can legitimately be brighter than
                // display white. Check pegged codes, never clamp it to 1.
                if value <= 0 || (saturated ?? (abs(value - 1) < 0.00005)) { clipped += 1 }
            }
        }
        try plane.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        rows += count
    }

    public func finish() throws -> SameViewPlane {
        try handle.close()
        guard rows == height else { throw SameViewProblem.partial }
        guard peak > 0.0001, sum[channel] > 0, sum[channel] >= 0.15 * sum.max() else { throw SameViewProblem.signal }
        guard clipped * 100 <= samples else { throw SameViewProblem.clipped }
        guard peak - minimum > 0.01 * peak else { throw SameViewProblem.signal }
        return try SameViewPlane(width: width, height: height, peak: peak, file: file)
    }
}

/// The gains are measured by the photographer on a neutral reference with
/// the same rig and decoder. A scene statistic cannot distinguish unequal
/// exposures from a real colour cast or a film mask.
public enum ThreeLightNegative {
    public static let gainRange = 0.0625...16.0

    public struct Result: Sendable {
        public let registration: SameViewRegistration
        public let scale: Double
    }

    public static func write(_ planes: [SameViewPlane], gains: [Double], to file: URL,
                             info: LinearTIFF.Info = .init(), didCreate: () throws -> Void = {},
                             progress: (Double) -> Void = { _ in }) throws -> Result {
        guard planes.count == 3 else { throw SameViewProblem.count }
        guard gains.count == 3, gains.allSatisfy(gainRange.contains) else { throw SameViewProblem.calibration }
        let registration = try SameViewRegistration.align(planes) { progress(0.6 * $0) }
        // One common multiplier preserves ratios, including highlights from
        // an extended-linear RAW. Bilinear interpolation cannot overshoot.
        let highest = planes.indices.map { Double(planes[$0].peak) * gains[$0] }.max()!
        let scale = 1 / max(1, highest)
        var info = info
        info.description = (info.description ?? "") + " RGB gains \(gains), scale \(scale)"
        let w = registration.width, h = registration.height
        let output = try LinearTIFF(width: w, height: h, file: file, info: info, linearSRGB: true, exclusive: true)
        // The publishing layer can now track the exclusively created file
        // through readback and discard only its own partial writes.
        try didCreate()
        for top in stride(from: 0, to: h, by: 64) {
            let rows = min(64, h - top)
            var strip = [UInt16](repeating: 0, count: rows * w * 3)
            for c in 0...2 {
                let plane = planes[c], factor = Float(gains[c] * scale * 65535)
                try plane.read { source in
                    for row in 0..<rows {
                        try Task.checkCancellation()
                        let y = Double(top + row + registration.top)
                        let start = registration.source(c, x: Double(registration.left), y: y)
                        let step = registration.source(c, x: Double(registration.left + 1), y: y) - start
                        for x in 0..<w {
                            let p = start + Double(x) * step
                            let i = min(plane.width - 2, max(0, Int(p.x))), j = min(plane.height - 2, max(0, Int(p.y)))
                            let dx = Float(p.x - Double(i)), dy = Float(p.y - Double(j))
                            let a = j * plane.width + i, b = a + plane.width
                            let u = source[a] + (source[a + 1] - source[a]) * dx
                            let v = source[b] + (source[b + 1] - source[b]) * dx
                            let value = (u + (v - u) * dy) * factor
                            strip[(row * w + x) * 3 + c] = UInt16(max(0, min(65535, value.rounded())))
                        }
                    }
                }
            }
            try output.append(strip)
            progress(0.6 + 0.4 * Double(top + rows) / Double(h))
        }
        try Task.checkCancellation()
        try output.finish()
        return Result(registration: registration, scale: scale)
    }
}
