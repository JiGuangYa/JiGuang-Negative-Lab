import Foundation

/// A quadrilateral picked clockwise from the top left on the crop preview.
/// The scan points stay fixed while we turn the whole scan underneath them.
public enum PerspectiveCrop {
    public static func solve(scan: [NormalizedPoint], aspect: Double,
                             adjustments: FilmAdjustments, analysis: FilmAnalysis?) -> FilmAdjustments? {
        guard scan.count == 4, aspect > 0, aspect.isFinite,
              scan.allSatisfy({ (-1e-6...1.000001).contains($0.x) && (-1e-6...1.000001).contains($0.y) }) else { return nil }
        let turns = adjustments.rotationQuarterTurns ?? 0
        let flip = adjustments.isHorizontallyFlipped == true
        let limit = StraightenGeometry.maximumDegrees
        func settings(_ v: [Double]) -> FilmAdjustments {
            var a = adjustments
            a.geometryOrder = .scanFirst
            a.straightenDegrees = abs(v[0]) < 1e-9 ? nil : v[0] * limit
            a.keystoneVertical = abs(v[1]) < 1e-9 ? nil : v[1]
            a.keystoneHorizontal = abs(v[2]) < 1e-9 ? nil : v[2]
            return a
        }
        func oriented(_ p: NormalizedPoint) -> NormalizedPoint {
            p.verticallyFlipped().oriented(quarterTurns: turns, horizontallyFlipped: flip)
        }
        // Work in pixels, before the film frame is cut out. A frame that
        // clips a corner during the iteration must not change its angle.
        func angles(_ v: [Double]) -> [Double] {
            let canvas = settings(v).scanLevel(aspect: aspect).map(ScanCanvas.init)
            let ratio = canvas?.aspect ?? aspect
            let width = turns % 2 == 0 ? ratio : 1 / ratio
            let points = scan.map { oriented(canvas?.point(forScanPoint: $0) ?? $0) }
            return [(0, 1, true), (3, 2, true), (0, 3, false), (1, 2, false)].map { i, j, horizontal in
                let dx = (points[j].x - points[i].x) * width, dy = points[j].y - points[i].y
                return horizontal ? atan2(dy, dx) : atan2(-dx, dy)
            }
        }

        var v = [adjustments.resolvedStraightenDegrees / limit,
                 adjustments.resolvedKeystoneVertical, adjustments.resolvedKeystoneHorizontal]
        // Four edge directions, three controls. Damped Gauss-Newton with a
        // one-sided derivative at either stop and a bounded line search.
        func dot(_ a: [Double], _ b: [Double]) -> Double { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }
        for _ in 0..<15 {
            let error = angles(v)
            let loss = dot(error, error)
            if loss < 1e-16 { break }
            let columns = v.indices.map { i -> [Double] in
                var next = v
                let step = v[i] > 0 ? -1e-5 : 1e-5
                next[i] += step
                return zip(angles(next), error).map { ($0 - $1) / step }
            }
            var rows = columns.map { column in columns.map { dot(column, $0) } + [-dot(column, error)] }
            for i in 0..<3 { rows[i][i] += 1e-8 }
            for i in 0..<3 {
                let pivot = rows[i][i]
                for j in i...3 { rows[i][j] /= pivot }
                for k in 0..<3 where k != i {
                    let factor = rows[k][i]
                    for j in i...3 { rows[k][j] -= factor * rows[i][j] }
                }
            }
            var improved = false
            var step = 1.0
            for _ in 0..<8 {
                let next = v.indices.map { min(1, max(-1, v[$0] + step * rows[$0][3])) }
                let e = angles(next)
                if dot(e, e) < loss {
                    improved = true
                    v = next
                    break
                }
                step /= 2
            }
            if !improved { break }
        }
        // Allow a little hand-placement error, never a visibly skewed crop.
        guard angles(v).allSatisfy({ abs($0) < .pi / 180 }) else { return nil }
        var result = settings(v)
        let framing = ScanFraming(result, analysis: analysis, aspect: aspect)
        let r = framing.aperture
        guard r.width > 0, r.height > 0 else { return nil }
        var corners = [NormalizedPoint]()
        for point in scan {
            let p = framing.canvas?.point(forScanPoint: point) ?? point
            let local = NormalizedPoint(x: (p.x - r.x) / r.width, y: (p.y - r.y) / r.height)
            guard (-0.002...1.002).contains(local.x), (-0.002...1.002).contains(local.y) else { return nil }
            corners.append(oriented(local))
        }
        let x = (corners[0].x + corners[3].x) / 2, y = (corners[0].y + corners[1].y) / 2
        let width = (corners[1].x + corners[2].x) / 2 - x, height = (corners[2].y + corners[3].y) / 2 - y
        guard width >= FrameCrop.minimumExtent, height >= FrameCrop.minimumExtent else { return nil }
        let ratio = framing.aspect(of: r)
        result.crop = FrameCrop(orientation: .matching(aspect: width / height * (turns % 2 == 0 ? ratio : 1 / ratio)),
                                rect: .init(x: x, y: y, width: width, height: height))
        return result
    }
}
