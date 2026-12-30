import Foundation

/// A full-resolution, scene-linear colour scan used for an exposure bracket.
/// Values are float32 RGB samples in top-first row order. They stay in scene
/// linear form until the final TIFF writer, so highlights above display white
/// are available to the merge.
public final class ExposureBracketShot: Sendable {
    public let width: Int
    public let height: Int
    public let peak: Float
    public let minimum: Float
    public let mean: Float
    public let clippedFraction: Double
    let data: Data

    public init(width: Int, height: Int, values: [Float], clippedFraction: Double = 0) throws {
        guard (128...100_000).contains(width), (128...100_000).contains(height),
              width * height <= 100_000_000, values.count == width * height * 3,
              values.allSatisfy({ $0.isFinite && $0 >= 0 }),
              clippedFraction.isFinite, (0...1).contains(clippedFraction) else {
            throw ExposureBracketProblem.invalid
        }
        self.width = width
        self.height = height
        self.data = values.withUnsafeBytes { Data($0) }
        var peak: Float = 0, minimum = Float.infinity, sum = 0.0
        for value in values {
            peak = max(peak, value)
            minimum = min(minimum, value)
            sum += Double(value)
        }
        self.peak = peak
        self.minimum = minimum.isFinite ? minimum : 0
        self.mean = Float(sum / Double(values.count))
        self.clippedFraction = clippedFraction
    }

    /// Reads a float32 RGB file produced by a platform decoder. The file is
    /// deliberately not a TIFF and is private scratch data for one operation.
    public init(width: Int, height: Int, file: URL, clippedFraction: Double = 0) throws {
        let bytes = try Data(contentsOf: file, options: .alwaysMapped)
        guard bytes.count == width * height * 3 * MemoryLayout<Float>.size else { throw ExposureBracketProblem.partial }
        self.width = width
        self.height = height
        self.data = bytes
        var peak: Float = 0, minimum = Float.infinity, sum = 0.0
        bytes.withUnsafeBytes { raw in
            let values = raw.bindMemory(to: Float.self)
            for value in values {
                guard value.isFinite, value >= 0 else { continue }
                peak = max(peak, value)
                minimum = min(minimum, value)
                sum += Double(value)
            }
        }
        guard peak.isFinite, peak > 0 else { throw ExposureBracketProblem.signal }
        self.peak = peak
        self.minimum = minimum.isFinite ? minimum : 0
        self.mean = Float(sum / Double(width * height * 3))
        self.clippedFraction = clippedFraction
    }

    func read<T>(_ body: (UnsafeBufferPointer<Float>) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { try body($0.bindMemory(to: Float.self)) }
    }

    func sampled(x: Double, y: Double) -> SIMD3<Float>? {
        guard x >= 0, y >= 0, x <= Double(width - 1), y <= Double(height - 1) else { return nil }
        let i = min(width - 2, max(0, Int(x))), j = min(height - 2, max(0, Int(y)))
        let dx = Float(x - Double(i)), dy = Float(y - Double(j))
        return read { p in
            let a = (j * width + i) * 3, b = ((j + 1) * width + i) * 3
            let top = SIMD3(p[a], p[a + 1], p[a + 2]) +
                (SIMD3(p[a + 3], p[a + 4], p[a + 5]) - SIMD3(p[a], p[a + 1], p[a + 2])) * dx
            let bottom = SIMD3(p[b], p[b + 1], p[b + 2]) +
                (SIMD3(p[b + 3], p[b + 4], p[b + 5]) - SIMD3(p[b], p[b + 1], p[b + 2])) * dx
            return top + (bottom - top) * dy
        }
    }
}

public enum ExposureBracketProblem: Error, Equatable, Sendable {
    case count
    case size
    case signal
    case clipped
    case flat
    case dim
    case unrelated
    case sameExposure
    case incompatible
    case moved
    case invalid
    case partial
    case tooLarge
}

/// Measurements recorded for every accepted bracket input. `gain` turns that
/// input into the first frame's radiance. `exposureEV` is the measured capture
/// exposure relative to the first frame.
public struct ExposureBracketMeasurement: Equatable, Sendable {
    public let gain: Double
    public let exposureEV: Double
    public let samples: Int
    public let residualEV: Double

    public init(gain: Double, exposureEV: Double, samples: Int, residualEV: Double) {
        self.gain = gain
        self.exposureEV = exposureEV
        self.samples = samples
        self.residualEV = residualEV
    }
}

public struct ExposureBracketResult: Sendable {
    public let registration: SameViewRegistration
    public let measurements: [ExposureBracketMeasurement]
    /// Common multiplier written into the 16-bit TIFF. A value below one means
    /// the merge contained scene-linear values above white.
    public let scale: Double
    /// Number of output pixels where at least two reliable exposures agreed.
    public let retainedPixels: Int
    /// Fraction of output pixels that used more than one input measurement.
    public let retainedFraction: Double

    public init(registration: SameViewRegistration, measurements: [ExposureBracketMeasurement], scale: Double,
                retainedPixels: Int, retainedFraction: Double) {
        self.registration = registration
        self.measurements = measurements
        self.scale = scale
        self.retainedPixels = retainedPixels
        self.retainedFraction = retainedFraction
    }
}

/// Combines two or three repeated copies of one negative. Registration uses
/// the existing rigid same-view matcher. Exposure ratios are measured from
/// overlapping, non-clipped linear samples, so camera tags are only a preview
/// hint and never become an unchecked normalisation.
public enum ExposureBracketNegative {
    public static let counts = 2...3
    public static let minimumExposureSpan = 0.35
    private static let lowFraction: Float = 0.003
    private static let highFraction: Float = 0.997

    public static func write(_ shots: [ExposureBracketShot], to file: URL,
                             info: LinearTIFF.Info = .init(), didCreate: () throws -> Void = {},
                             progress: (Double) -> Void = { _ in }) throws -> ExposureBracketResult {
        guard counts.contains(shots.count) else { throw ExposureBracketProblem.count }
        guard let first = shots.first else { throw ExposureBracketProblem.count }
        guard shots.allSatisfy({ $0.width == first.width && $0.height == first.height }) else { throw ExposureBracketProblem.size }
        guard first.width >= 128, first.height >= 128 else { throw ExposureBracketProblem.size }
        try Task.checkCancellation()
        guard shots.allSatisfy({ $0.peak > 0.00001 && $0.mean > 0.0000001 && $0.peak > $0.minimum * 1.01 }) else {
            throw ExposureBracketProblem.dim
        }
        guard shots.allSatisfy({ $0.clippedFraction < 0.98 }) else { throw ExposureBracketProblem.clipped }

        let registration = try align(shots) { progress(0.18 * $0) }
        guard registration.width >= 64, registration.height >= 64 else { throw ExposureBracketProblem.moved }

        var measurements = [ExposureBracketMeasurement(gain: 1, exposureEV: 0, samples: 0, residualEV: 0)]
        for index in 1..<shots.count {
            let measured: ExposureBracketMeasurement
            measured = try measure(shots[index], against: first, frame: index, registration: registration)
            measurements.append(measured)
            progress(0.18 + 0.17 * Double(index) / Double(shots.count - 1))
        }
        let span = measurements.map(\.exposureEV).max()! - measurements.map(\.exposureEV).min()!
        guard span >= minimumExposureSpan else { throw ExposureBracketProblem.sameExposure }

        let outputURL = file
        let width = registration.width, height = registration.height
        return try withShotViews(shots, measurements: measurements) { views, shotCount in
            let summary = try scanMergedRange(width: width, height: height, views: views, count: shotCount,
                                              registration: registration) {
                progress(0.35 + 0.30 * $0)
            }
            let maximum = summary.maximum
            guard maximum.isFinite, maximum > 0 else { throw ExposureBracketProblem.signal }
            let scale = 1 / max(1, Double(maximum))
            let output = try LinearTIFF(width: width, height: height, file: outputURL, info: normalizedInfo(info, measurements: measurements, scale: scale), linearSRGB: true, exclusive: true)
            try didCreate()
            let factor = Float(scale * 65535)
            let stripHeight = 64
            var fullStrip = [UInt16](repeating: 0, count: min(stripHeight, height) * width * 3)
            for top in stride(from: 0, to: height, by: stripHeight) {
                try Task.checkCancellation()
                let rows = min(stripHeight, height - top)
                let needed = rows * width * 3
                if fullStrip.count != needed { fullStrip = [UInt16](repeating: 0, count: needed) }
                try fullStrip.withUnsafeMutableBufferPointer { buffer in
                    let base = UnsafeSendable(value: buffer.baseAddress!)
                    try stitchParallel(rows) { row in
                        let y = top + row
                        let dst = base.value + row * width * 3
                        for x in 0..<width {
                            let value = mergedPixel(x: x, y: y, views: views, count: shotCount, registration: registration).value
                            let at = x * 3
                            dst[at] = UInt16(max(0, min(65535, (value.x * factor).rounded())))
                            dst[at + 1] = UInt16(max(0, min(65535, (value.y * factor).rounded())))
                            dst[at + 2] = UInt16(max(0, min(65535, (value.z * factor).rounded())))
                        }
                    }
                }
                try output.append(fullStrip)
                progress(0.65 + 0.35 * Double(top + rows) / Double(height))
            }
            try Task.checkCancellation()
            try output.finish()
            return ExposureBracketResult(registration: registration, measurements: measurements, scale: scale,
                                         retainedPixels: summary.retained, retainedFraction: Double(summary.retained) / Double(width * height))
        }
    }

    private struct ShotView: @unchecked Sendable {
        let pixels: UnsafePointer<Float>
        let width: Int
        let height: Int
        let maxX: Double
        let maxY: Double
        let gain: Float
        let peak: Float
        let low: Float
        let ceiling: Float
        let span: Float

        init(_ shot: ExposureBracketShot, base: UnsafePointer<Float>, gain: Double) {
            self.pixels = base
            self.width = shot.width
            self.height = shot.height
            self.maxX = Double(shot.width - 1)
            self.maxY = Double(shot.height - 1)
            self.gain = Float(gain)
            self.peak = shot.peak
            let low = max(shot.peak * ExposureBracketNegative.lowFraction, 1e-7)
            let ceiling = ExposureBracketNegative.clipCeiling(in: shot)
            self.low = low
            self.ceiling = ceiling
            self.span = max(1e-6, min(ceiling, shot.peak) - low)
        }

        @inline(__always)
        func sampled(x: Double, y: Double) -> SIMD3<Float>? {
            guard x >= 0, y >= 0, x <= maxX, y <= maxY else { return nil }
            let i = min(width - 2, max(0, Int(x))), j = min(height - 2, max(0, Int(y)))
            let dx = Float(x - Double(i)), dy = Float(y - Double(j))
            let a = (j * width + i) * 3, b = ((j + 1) * width + i) * 3
            let p = pixels
            let p00 = SIMD3(p[a], p[a + 1], p[a + 2])
            let p10 = SIMD3(p[a + 3], p[a + 4], p[a + 5])
            let p01 = SIMD3(p[b], p[b + 1], p[b + 2])
            let p11 = SIMD3(p[b + 3], p[b + 4], p[b + 5])
            let top = p00 + (p10 - p00) * dx
            let bottom = p01 + (p11 - p01) * dx
            return top + (bottom - top) * dy
        }
    }

    private struct PixelSample {
        var value: SIMD3<Float> = .zero
        var weight: Float = 0
        var reliable: Bool = false
    }

    private static func withShotViews<R>(
        _ shots: [ExposureBracketShot], measurements: [ExposureBracketMeasurement],
        _ body: ((ShotView, ShotView, ShotView?), Int) throws -> R
    ) throws -> R {
        try shots[0].read { b0 in
            guard let p0 = b0.baseAddress else { throw ExposureBracketProblem.partial }
            let v0 = ShotView(shots[0], base: p0, gain: measurements[0].gain)
            return try shots[1].read { b1 in
                guard let p1 = b1.baseAddress else { throw ExposureBracketProblem.partial }
                let v1 = ShotView(shots[1], base: p1, gain: measurements[1].gain)
                if shots.count == 2 {
                    return try body((v0, v1, nil), 2)
                }
                return try shots[2].read { b2 in
                    guard let p2 = b2.baseAddress else { throw ExposureBracketProblem.partial }
                    let v2 = ShotView(shots[2], base: p2, gain: measurements[2].gain)
                    return try body((v0, v1, v2), 3)
                }
            }
        }
    }

    private static func align(_ shots: [ExposureBracketShot], progress: (Double) -> Void) throws -> SameViewRegistration {
        let planes = try shots.map { shot in
            let w = shot.width, h = shot.height
            var luminance = [Float](repeating: 0, count: w * h)
            try shot.read { source in
                guard let srcBase = source.baseAddress else { throw ExposureBracketProblem.partial }
                let src = UnsafeSendable(value: srcBase)
                try luminance.withUnsafeMutableBufferPointer { dstBuf in
                    let dst = UnsafeSendable(value: dstBuf.baseAddress!)
                    try stitchParallel(h) { y in
                        let rowStart = y * w
                        for x in 0..<w {
                            let i = rowStart + x, at = i * 3
                            dst.value[i] = max(0, src.value[at] * 0.2126 + src.value[at + 1] * 0.7152 + src.value[at + 2] * 0.0722)
                        }
                    }
                }
            }
            return try SameViewPlane(width: w, height: h, peak: shot.peak, values: luminance)
        }
        do {
            return try SameViewRegistration.align(planes, progress: progress)
        } catch let problem as SameViewProblem {
            switch problem {
            case .count: throw ExposureBracketProblem.count
            case .size: throw ExposureBracketProblem.size
            case .moved: throw ExposureBracketProblem.moved
            case .ambiguous: throw ExposureBracketProblem.unrelated
            case .signal, .clipped: throw ExposureBracketProblem.signal
            case .partial, .calibration: throw ExposureBracketProblem.invalid
            }
        }
    }

    private static func scanMergedRange(width: Int, height: Int, views: (ShotView, ShotView, ShotView?), count: Int,
                                        registration: SameViewRegistration, progress: (Double) -> Void) throws -> (maximum: Float, retained: Int) {
        var maximum: Float = 0, retained = 0
        let stripHeight = 64
        var rowMaxima = [Float](repeating: 0, count: stripHeight)
        var rowRetained = [Int](repeating: 0, count: stripHeight)
        for top in stride(from: 0, to: height, by: stripHeight) {
            try Task.checkCancellation()
            let rows = min(stripHeight, height - top)
            try rowMaxima.withUnsafeMutableBufferPointer { maxBuf in
                try rowRetained.withUnsafeMutableBufferPointer { retBuf in
                    let maxPtr = UnsafeSendable(value: maxBuf.baseAddress!)
                    let retPtr = UnsafeSendable(value: retBuf.baseAddress!)
                    try stitchParallel(rows) { row in
                        let y = top + row
                        var localMax: Float = 0
                        var localRetained = 0
                        for x in 0..<width {
                            let merged = mergedPixel(x: x, y: y, views: views, count: count, registration: registration)
                            localMax = max(localMax, max(merged.value.x, merged.value.y, merged.value.z))
                            if merged.retained { localRetained += 1 }
                        }
                        maxPtr.value[row] = localMax
                        retPtr.value[row] = localRetained
                    }
                }
            }
            for row in 0..<rows {
                maximum = max(maximum, rowMaxima[row])
                retained += rowRetained[row]
            }
            progress(Double(top + rows) / Double(height))
        }
        return (maximum, retained)
    }

    @inline(__always)
    private static func mergedPixel(x: Int, y: Int, views: (ShotView, ShotView, ShotView?), count: Int,
                                    registration: SameViewRegistration) -> (value: SIMD3<Float>, retained: Bool) {
        let targetX = Double(x + registration.left), targetY = Double(y + registration.top)
        var s0 = PixelSample(), s1 = PixelSample(), s2 = PixelSample()
        var n = 0
        var hasReliable = false
        for index in 0..<count {
            let view = index == 0 ? views.0 : (index == 1 ? views.1 : views.2!)
            let p = registration.source(index, x: targetX, y: targetY)
            guard let sample = view.sampled(x: p.x, y: p.y) else { continue }
            let normalized = sample * view.gain
            let lum = normalized.x * 0.2126 + normalized.y * 0.7152 + normalized.z * 0.0722
            let rawLum = sample.x * 0.2126 + sample.y * 0.7152 + sample.z * 0.0722
            guard normalized.x.isFinite, normalized.y.isFinite, normalized.z.isFinite, rawLum > 0 else { continue }
            let maxCh = max(sample.x, max(sample.y, sample.z))
            let good = rawLum.isFinite && rawLum > view.low && maxCh < view.ceiling
            var weight: Float
            if view.peak <= 0 {
                weight = 0
            } else if rawLum <= view.low || maxCh >= view.ceiling {
                weight = 0.05
            } else {
                let lower = min(1, (rawLum - view.low) / view.span * 2)
                let upper = view.ceiling.isFinite ? min(1, (view.ceiling - maxCh) / view.span * 2) : 1
                weight = max(0.05, min(lower, upper))
            }
            if lum <= 0 { weight = 0 }
            let entry = PixelSample(value: normalized, weight: weight, reliable: good)
            if good { hasReliable = true }
            if n == 0 { s0 = entry }
            else if n == 1 { s1 = entry }
            else { s2 = entry }
            n += 1
        }
        guard n > 0 else { return (.zero, false) }
        // Exclude clipped or noise-floor shots whenever any exposure has an unclipped sample.
        if hasReliable {
            var kept = 0
            if s0.reliable { kept = 1 }
            if n >= 2, s1.reliable {
                if kept == 0 { s0 = s1 }
                kept += 1
            }
            if n == 3, s2.reliable {
                if kept == 0 { s0 = s2 } else if kept == 1 { s1 = s2 }
                kept += 1
            }
            n = kept
        }
        @inline(__always) func brightness(_ s: PixelSample) -> Float { s.value.x + s.value.y + s.value.z }
        if n >= 2, brightness(s1) < brightness(s0) { swap(&s0, &s1) }
        if n == 3, brightness(s2) < brightness(s1) {
            swap(&s1, &s2)
            if brightness(s1) < brightness(s0) { swap(&s0, &s1) }
        }
        let midSample = n == 1 ? s0 : s1
        let middle = midSample.value
        let limit = max(0.00001, 0.35 * max(middle.x, middle.y, middle.z))
        var total: Float = 0
        var weighted = SIMD3<Float>.zero
        var firstValue = SIMD3<Float>.zero
        var useCount = 0
        if distance(s0.value, middle) <= limit {
            firstValue = s0.value
            total += s0.weight
            weighted += s0.value * s0.weight
            useCount = 1
        }
        if n >= 2, distance(s1.value, middle) <= limit {
            if useCount == 0 { firstValue = s1.value }
            total += s1.weight
            weighted += s1.value * s1.weight
            useCount += 1
        }
        if n == 3, distance(s2.value, middle) <= limit {
            if useCount == 0 { firstValue = s2.value }
            total += s2.weight
            weighted += s2.value * s2.weight
            useCount += 1
        }
        if useCount == 0 {
            firstValue = midSample.value
            total = midSample.weight
            weighted = midSample.value * midSample.weight
            useCount = 1
        }
        let value = total > 0 ? weighted / total : firstValue
        return (value, useCount >= 2)
    }

    private static func measure(_ shot: ExposureBracketShot, against reference: ExposureBracketShot, frame: Int,
                                registration: SameViewRegistration) throws -> ExposureBracketMeasurement {
        var logs = [Double](), channelLogs = (r: [Double](), g: [Double](), b: [Double]())
        let gridX = 52, gridY = 52
        for gy in 0..<gridY {
            try Task.checkCancellation()
            let y = Double(registration.top) + Double(gy + 1) * Double(registration.height - 2) / Double(gridY + 1)
            for gx in 0..<gridX {
                let x = Double(registration.left) + Double(gx + 1) * Double(registration.width - 2) / Double(gridX + 1)
                let p = registration.source(frame, x: x, y: y)
                guard let a = reference.sampled(x: x, y: y), let b = shot.sampled(x: p.x, y: p.y) else { continue }
                let la = a.x * 0.2126 + a.y * 0.7152 + a.z * 0.0722
                let lb = b.x * 0.2126 + b.y * 0.7152 + b.z * 0.0722
                guard isReliable(a, in: reference), isReliable(b, in: shot), la > 0, lb > 0 else { continue }
                let ratio = Double(la / lb)
                guard ratio.isFinite, ratio > 0 else { continue }
                logs.append(log2(ratio))
                if reliable(a.x, in: reference), reliable(b.x, in: shot) { channelLogs.r.append(log2(Double(a.x / b.x))) }
                if reliable(a.y, in: reference), reliable(b.y, in: shot) { channelLogs.g.append(log2(Double(a.y / b.y))) }
                if reliable(a.z, in: reference), reliable(b.z, in: shot) { channelLogs.b.append(log2(Double(a.z / b.z))) }
            }
        }
        guard logs.count >= 32 else { throw ExposureBracketProblem.signal }
        let logMiddle = median(logs)
        let channels = [channelLogs.r, channelLogs.g, channelLogs.b].filter { !$0.isEmpty }.map(median)
        let middle = channels.isEmpty ? logMiddle : median(channels)
        let inliers = logs.filter { abs($0 - middle) <= 0.30 }
        if inliers.count < max(32, logs.count * 30 / 100) {
            throw ExposureBracketProblem.moved
        }
        let residual = median(inliers.map { abs($0 - middle) })
        guard residual <= 0.25 else { throw ExposureBracketProblem.moved }
        guard channels.allSatisfy({ abs($0 - middle) <= 0.16 }) else { throw ExposureBracketProblem.incompatible }
        let gain = pow(2, middle)
        guard gain.isFinite, gain > 0.01, gain < 100 else { throw ExposureBracketProblem.incompatible }
        return ExposureBracketMeasurement(gain: gain, exposureEV: -middle, samples: logs.count, residualEV: residual)
    }

    private static func clipCeiling(in shot: ExposureBracketShot) -> Float {
        shot.clippedFraction > 0 || shot.peak >= 0.98 ? shot.peak * highFraction : Float.infinity
    }

    private static func isReliable(_ sample: SIMD3<Float>, in shot: ExposureBracketShot) -> Bool {
        let rawLum = sample.x * 0.2126 + sample.y * 0.7152 + sample.z * 0.0722
        let maxCh = max(sample.x, max(sample.y, sample.z))
        let low = max(shot.peak * lowFraction, 1e-7)
        return rawLum.isFinite && rawLum > low && maxCh < clipCeiling(in: shot)
    }

    private static func reliable(_ value: Float, in shot: ExposureBracketShot) -> Bool {
        value.isFinite && value > max(shot.peak * lowFraction, 1e-7) && value < clipCeiling(in: shot)
    }

    private static func distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
        max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted(), middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    private static func normalizedInfo(_ original: LinearTIFF.Info, measurements: [ExposureBracketMeasurement], scale: Double) -> LinearTIFF.Info {
        var info = original
        let gains = measurements.map { String(format: "%.5f", $0.gain) }.joined(separator: ",")
        let ev = measurements.map { String(format: "%.3f", $0.exposureEV) }.joined(separator: ",")
        let scaleText = String(format: "%.8f", scale)
        let note = "Exposure bracket gains [\(gains)] EV [\(ev)] scale \(scaleText); scene-linear weighted merge"
        info.description = [info.description, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " | ")
        return info
    }
}

/// Streaming writer used by both platform decoders. It keeps the scratch file
/// bounded to one strip while retaining clipping evidence for validation.
public final class ExposureBracketShotWriter {
    public let width: Int
    public let height: Int
    private let file: URL
    private let handle: FileHandle
    private var rows = 0
    private var clipped = 0
    private var samples = 0
    private var peak: Float = 0

    public init(width: Int, height: Int, file: URL) throws {
        guard (128...100_000).contains(width), (128...100_000).contains(height),
              width * height <= 100_000_000 else { throw ExposureBracketProblem.size }
        self.width = width
        self.height = height
        self.file = file
        try Data().write(to: file, options: .withoutOverwriting)
        handle = try FileHandle(forWritingTo: file)
    }

    deinit { try? handle.close() }

    public func append(_ rgba: UnsafeBufferPointer<Float>, sensorMask: ArraySlice<UInt8>? = nil) throws {
        let count = rgba.count / (width * 4)
        guard count > 0, rgba.count == count * width * 4, rows + count <= height,
              sensorMask == nil || sensorMask?.count == count * width else { throw ExposureBracketProblem.partial }
        var rgb = [Float](repeating: 0, count: count * width * 3)
        for row in 0..<count {
            try Task.checkCancellation()
            for x in 0..<width {
                let i = row * width + x, source = i * 4, target = i * 3
                let r = rgba[source], g = rgba[source + 1], b = rgba[source + 2], alpha = rgba[source + 3]
                guard r.isFinite, g.isFinite, b.isFinite, alpha > 0 else { throw ExposureBracketProblem.partial }
                rgb[target] = max(0, r); rgb[target + 1] = max(0, g); rgb[target + 2] = max(0, b)
                peak = max(peak, max(r, max(g, b)))
                if x >= width / 10, x < width - width / 10, rows + row >= height / 10, rows + row < height - height / 10 {
                    samples += 1
                    let mask = sensorMask.map { $0[$0.startIndex + i] }
                    if mask.map({ $0 != 0 }).or((abs(r - 1) < 0.00005 || abs(g - 1) < 0.00005 || abs(b - 1) < 0.00005)) { clipped += 1 }
                }
            }
        }
        try rgb.withUnsafeBytes { try handle.write(contentsOf: Data($0)) }
        rows += count
    }

    public func finish() throws -> ExposureBracketShot {
        try handle.close()
        guard rows == height, peak > 0 else { throw ExposureBracketProblem.signal }
        let fraction = samples > 0 ? Double(clipped) / Double(samples) : 0
        return try ExposureBracketShot(width: width, height: height, file: file, clippedFraction: fraction)
    }
}

private extension Optional where Wrapped == Bool {
    func or(_ fallback: @autoclosure () -> Bool) -> Bool { self ?? fallback() }
}
