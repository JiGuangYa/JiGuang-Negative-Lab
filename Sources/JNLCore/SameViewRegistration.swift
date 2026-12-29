import Foundation

public enum SameViewProblem: Error, Equatable, Sendable {
    case count, size, signal, clipped, partial, ambiguous, moved, calibration
}

/// Full-resolution, top-first samples of a single physical exposure. Only
/// measurement uses the reduced log planes. The output reads these floats.
public struct SameViewPlane: Sendable {
    public let width: Int
    public let height: Int
    public let peak: Float
    let data: Data

    init(width: Int, height: Int, peak: Float, file: URL) throws {
        self.width = width
        self.height = height
        self.peak = peak
        data = try Data(contentsOf: file, options: .alwaysMapped)
        guard data.count == width * height * 4 else { throw SameViewProblem.partial }
    }

    public init(width: Int, height: Int, peak: Float, values: [Float]) throws {
        guard width > 0, height > 0, values.count == width * height,
              values.allSatisfy({ $0.isFinite && $0 >= 0 }), peak.isFinite, peak > 0 else {
            throw SameViewProblem.partial
        }
        self.width = width
        self.height = height
        self.peak = peak
        self.data = values.withUnsafeBytes { Data($0) }
    }

    func read<T>(_ body: (UnsafeBufferPointer<Float>) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { try body($0.bindMemory(to: Float.self)) }
    }

    private func logPlane(step: Int) throws -> StitchPlane {
        let w = width / step, h = height / step
        var values = [Float](repeating: 0, count: w * h)
        try read { source in
            for y in 0..<h {
                if y.isMultiple(of: 8) { try Task.checkCancellation() }
                for x in 0..<w {
                    var value: Float = 0
                    for row in 0..<step {
                        let start = (y * step + row) * width + x * step
                        for k in 0..<step { value += source[start + k] }
                    }
                    values[y * w + x] = log2(max(1 / 65535, value / Float(step * step)))
                }
            }
        }
        return StitchPlane(width: w, height: h, step: step, values: values)
    }

    fileprivate func levels() throws -> [StitchPlane] {
        var planes = [StitchPlane]()
        for edge in [156, 660, 2400] {
            let step = StitchAligner.step(width, height, edge: edge)
            if step != planes.last?.step { planes.append(try logPlane(step: step)) }
        }
        return planes
    }
}

/// Rigid registration for repeated captures of one field of view. No
/// mosaicking, lens fit, channel assignment or exposure compensation here.
/// Pixel centres start at (0,0) at the top left of the first exposure.
public struct SameViewRegistration: Sendable {
    public let left: Int, top: Int, width: Int, height: Int
    private let center: SIMD2<Double>
    private let transforms: [StitchGeometry.Placement]

    public func source(_ frame: Int, x: Double, y: Double) -> SIMD2<Double> {
        transforms[frame].applied(SIMD2(x, y) - center) + center
    }

    public static func align(_ planes: [SameViewPlane], progress: (Double) -> Void = { _ in }) throws -> Self {
        guard (2...9).contains(planes.count) else { throw SameViewProblem.count }
        let w = planes[0].width, h = planes[0].height
        guard planes.allSatisfy({ $0.width == w && $0.height == h }),
              min(w, h) >= 128, max(w, h) <= 3 * min(w, h) else { throw SameViewProblem.size }
        let aligner = StitchAligner(width: w, height: h)
        let reference = try planes[0].levels()
        var transforms = [StitchGeometry.Placement()]
        for i in 1..<planes.count {
            try Task.checkCancellation()
            transforms.append(try aligner.sameView(reference, planes[i].levels()))
            progress(Double(i) / Double(planes.count - 1))
        }

        // The displacement in each axis is affine, so its extrema are at
        // corners. Only trim the margins moved outside a real source.
        let center = SIMD2(Double(w - 1), Double(h - 1)) / 2
        var low = SIMD2<Double>.zero, high = low
        for transform in transforms {
            for x in [-center.x, center.x] {
                for y in [-center.y, center.y] {
                    let point = SIMD2(x, y)
                    let d = transform.applied(point) - point
                    low = SIMD2(min(low.x, d.x), min(low.y, d.y))
                    high = SIMD2(max(high.x, d.x), max(high.y, d.y))
                }
            }
        }
        let left = Int(ceil(-low.x)), top = Int(ceil(-low.y))
        return Self(left: left, top: top, width: w - left - Int(ceil(high.x)), height: h - top - Int(ceil(high.y)),
                    center: center, transforms: transforms)
    }
}

private extension StitchAligner {
    /// Search only small displacements. A second comparably good location
    /// outside the peak makes a repeating pattern unsafe to register.
    func seed(_ a: StitchPlane, _ b: StitchPlane) throws -> StitchGeometry {
        let fixed = a.detail(radius: 4), moving = b.detail(radius: 4)
        let rx = max(3, a.width / 20), ry = max(3, a.height / 20)
        var proposals = [(x: Int, y: Int, degrees: Double, score: Double)]()
        for degrees in [0.0, -1.0, 1.0] {
            let turned = degrees == 0 ? moving : self.turned(moving, degrees)
            for y in -ry...ry {
                try Task.checkCancellation()
                for x in -rx...rx {
                    proposals.append((x, y, degrees, agreement(fixed, turned, x, y)))
                }
            }
        }
        guard let best = proposals.max(by: { $0.score < $1.score }), best.score > 0.28,
              !proposals.contains(where: {
                  max(abs($0.x - best.x), abs($0.y - best.y)) > 3 && $0.score > 0.96 * best.score
              }) else { throw SameViewProblem.ambiguous }
        let unit = Double(a.step) / half
        return StitchGeometry(shots: [.init(), .init(degrees: best.degrees, x: Double(best.x) * unit, y: Double(best.y) * unit)])
    }

    func sameView(_ first: [StitchPlane], _ second: [StitchPlane]) throws -> StitchGeometry.Placement {
        var g = try seed(first[0], second[0])
        for index in first.indices {
            let a = first[index], b = second[index]
            var matches = [StitchMatch]()
            for round in 0..<(index == 0 ? 3 : 2) {
                matches = try measure(a, b, 0, 1, g, reach: round == 0 ? 5 : 3)
                guard matches.count >= 12 else { throw SameViewProblem.ambiguous }
                (g, _) = try solve(g, matches, rigid: true)
                let p = g.shots[1]
                let scale = hypot(p.a, p.b)
                guard abs(scale - 1) <= 0.003, abs(atan2(p.b, p.a)) <= 2 * .pi / 180,
                      abs(p.x * half) <= 0.05 * Double(width), abs(p.y * half) <= 0.05 * Double(height)
                else { throw SameViewProblem.moved }
                g = StitchGeometry(shots: [.init(), .init(a: p.a / scale, b: p.b / scale, x: p.x, y: p.y)])
            }
            // Texture must agree throughout the frame. Good matches only
            // near a holder edge or numbers in the border are insufficient.
            if index == first.count - 1 {
                let proof = evidence(a, b, 0, 1, g, matches)
                guard proof.agrees, proof.parts >= 8 else { throw SameViewProblem.ambiguous }
                guard proof.distance < max(0.38, 0.14 * Double(a.step)) else { throw SameViewProblem.moved }
            }
        }
        var inverse = g.shots[1].inverse
        inverse.x *= half
        inverse.y *= half
        if hypot(inverse.x, inverse.y) + abs(inverse.b) * half < 0.04 { return .init() }
        return inverse
    }
}
