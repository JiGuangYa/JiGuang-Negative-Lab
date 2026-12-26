import Foundation

/// Differences of light between the shots, in stops: one exposure per shot
/// and channel, and a falloff that belongs to the camera and so is the same
/// in all of them. Both are measured where shots show the same film.
struct StitchShading: Sendable {
    static let terms = 6
    /// Per shot.
    var exposure: [SIMD3<Double>]
    var falloff: [SIMD3<Double>]

    static func basis(_ u: SIMD2<Double>) -> [Double] {
        let r = u.x * u.x + u.y * u.y
        return [r, r * r, u.x * u.x - u.y * u.y, u.x * u.y, u.x, u.y]
    }

    /// What a shot is too bright at this place.
    func light(_ shot: Int, _ u: SIMD2<Double>) -> SIMD3<Double> {
        var sum = exposure[shot]
        let b = Self.basis(u)
        for t in 0..<Self.terms { sum += falloff[t] * b[t] }
        return sum
    }

    /// Light that burnt out, or none at all, says nothing.
    static let usable: ClosedRange<Float> = 0.0004...0.9

    init(_ colors: [[SIMD3<Float>]], width: Int, height: Int, step: Int, half: Double, size: SIMD2<Double>,
         alignment: StitchAlignment) throws {
        let count = colors.count, g = alignment.geometry, unknown = count - 1 + Self.terms
        exposure = Array(repeating: .zero, count: count)
        falloff = Array(repeating: .zero, count: Self.terms)
        struct Sample { let i: Int, j: Int, row: [Double], value: SIMD3<Double> }
        var samples: [Sample] = []
        func point(_ x: Double, _ y: Double) -> SIMD2<Double> { (SIMD2(x + 0.5, y + 0.5) * Double(step) - size / 2) / half }
        func isUsable(_ c: SIMD3<Float>) -> Bool { c.min() > Self.usable.lowerBound && c.max() < Self.usable.upperBound }
        for (i, j) in alignment.pairs {
            try Task.checkCancellation()
            var places: [(Int, Int, SIMD2<Double>)] = []
            for y in stride(from: 1, to: height - 1, by: 2) {
                for x in stride(from: 1, to: width - 1, by: 2) {
                    let v = g.shot(j, g.film(i, point(Double(x), Double(y))))
                    let p = (v * half + size / 2) / Double(step) - 0.5
                    if p.x > 1, p.y > 1, p.x < Double(width - 2), p.y < Double(height - 2) { places.append((x, y, p)) }
                }
            }
            let every = max(1, places.count / 3000)
            for n in stride(from: 0, to: places.count, by: every) {
                let (x, y, p) = places[n]
                let a = colors[i][y * width + x]
                let left = Int(p.x), top = Int(p.y), fx = Float(p.x - Double(left)), fy = Float(p.y - Double(top)), at = top * width + left
                let corners = [colors[j][at], colors[j][at + 1], colors[j][at + width], colors[j][at + width + 1]]
                guard isUsable(a), corners.allSatisfy(isUsable) else { continue }
                // An edge would compare two different places.
                let brightest = corners.map { $0.sum() }.max()!, darkest = corners.map { $0.sum() }.min()!
                guard brightest < darkest * 1.35 else { continue }
                let upper = corners[0] + (corners[1] - corners[0]) * fx, lower = corners[2] + (corners[3] - corners[2]) * fx
                let b = upper + (lower - upper) * fy
                let first = Self.basis(point(Double(x), Double(y)))
                let second = Self.basis((((p + 0.5) * Double(step)) - size / 2) / half)
                samples.append(Sample(i: i, j: j, row: zip(first, second).map(-), value: SIMD3(
                    log2(Double(a.x) / Double(b.x)), log2(Double(a.y) / Double(b.y)), log2(Double(a.z) / Double(b.z)))))
            }
        }
        guard samples.count >= 30 else { return }
        for channel in 0..<3 {
            var found = [Double](repeating: 0, count: unknown)
            func error(_ s: Sample) -> Double {
                var e = -s.value[channel]
                if s.i > 0 { e += found[s.i - 1] }
                if s.j > 0 { e -= found[s.j - 1] }
                for t in 0..<Self.terms { e += found[count - 1 + t] * s.row[t] }
                return e
            }
            for round in 0..<6 {
                let errors = samples.map(error)
                let spread = max(0.004, errors.map(abs).sorted()[errors.count / 2] * 1.5) * (round == 0 ? 8 : 4)
                var normal = [Double](repeating: 0, count: unknown * unknown), right = [Double](repeating: 0, count: unknown)
                for (s, e) in zip(samples, errors) {
                    let far = e * e / (spread * spread)
                    guard far < 1 else { continue }
                    let weight = (1 - far) * (1 - far)
                    var row: [(Int, Double)] = []
                    if s.i > 0 { row.append((s.i - 1, 1)) }
                    if s.j > 0 { row.append((s.j - 1, -1)) }
                    for t in 0..<Self.terms { row.append((count - 1 + t, s.row[t])) }
                    for (p, a) in row {
                        right[p] += weight * a * s.value[channel]
                        for (q, b) in row { normal[p * unknown + q] += weight * a * b }
                    }
                }
                // A lens darkens in circles. Anything else needs proof, and
                // a slope over the whole shot looks just like another
                // exposure.
                for p in 0..<unknown {
                    let trust = p < count - 1 ? 0.0001 : p < count + 1 ? 0.0002 : p < count + 3 ? 0.02 : 0.1
                    normal[p * unknown + p] += trust * Double(samples.count) * 0.01
                }
                guard let solution = stitchSolve(normal, right) else { break }
                found = solution
            }
            for shot in 1..<count { exposure[shot][channel] = found[shot - 1] }
            for t in 0..<Self.terms { falloff[t][channel] = found[count - 1 + t] }
        }
    }
}
