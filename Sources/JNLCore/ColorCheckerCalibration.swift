import Foundation

/// The 24-patch ColorChecker Classic as a calibration target for `densityV1`.
///
/// A chart photographed on the roll (same film, camera and light source as
/// the scan) lets JNL fit two things that the automatic Dmin/Dmax anchors
/// cannot know: the residual dye/camera crosstalk between channels and each
/// channel's contrast relative to green. Both live in `DensityCalibration`
/// and transfer to every frame of the roll.
public enum ColorChecker {
    public static let columns = 6
    public static let rows = 4
    public static let patchCount = columns * rows

    /// Widely published sRGB (D65) values of the post-2014 chart, row-major
    /// from dark skin (top-left) to black (bottom-right).
    public static let referenceSRGB8: [RGBValue] = [
        RGBValue(red: 115, green: 82, blue: 68), RGBValue(red: 194, green: 150, blue: 130),
        RGBValue(red: 98, green: 122, blue: 157), RGBValue(red: 87, green: 108, blue: 67),
        RGBValue(red: 133, green: 128, blue: 177), RGBValue(red: 103, green: 189, blue: 170),
        RGBValue(red: 214, green: 126, blue: 44), RGBValue(red: 80, green: 91, blue: 166),
        RGBValue(red: 193, green: 90, blue: 99), RGBValue(red: 94, green: 60, blue: 108),
        RGBValue(red: 157, green: 188, blue: 64), RGBValue(red: 224, green: 163, blue: 46),
        RGBValue(red: 56, green: 61, blue: 150), RGBValue(red: 70, green: 148, blue: 73),
        RGBValue(red: 175, green: 54, blue: 60), RGBValue(red: 231, green: 199, blue: 31),
        RGBValue(red: 187, green: 86, blue: 149), RGBValue(red: 8, green: 133, blue: 161),
        RGBValue(red: 243, green: 243, blue: 242), RGBValue(red: 200, green: 200, blue: 200),
        RGBValue(red: 160, green: 160, blue: 160), RGBValue(red: 122, green: 122, blue: 121),
        RGBValue(red: 85, green: 85, blue: 85), RGBValue(red: 52, green: 52, blue: 52)
    ]

    public static let referenceLinear: [RGBValue] = referenceSRGB8.map {
        RGBValue(
            red: ColorScience.decodeSRGB($0.red / 255),
            green: ColorScience.decodeSRGB($0.green / 255),
            blue: ColorScience.decodeSRGB($0.blue / 255)
        )
    }

    /// The neutral row, white to black.
    public static let grayPatchIndices = Array(18..<24)

    /// The patches the four corner handles sit on, in handle order: dark
    /// skin, bluish green, black and white (the chart's own top-left,
    /// top-right, bottom-right and bottom-left).
    public static let cornerPatchIndices = [0, 5, 23, 18]

    /// Patch centers from the four corner patch centers (handle order).
    /// Works for any rotation of the chart, since the handles say which
    /// corner is which, and for a chart seen at an angle: the grid is
    /// projected through the four corners. Interpolating evenly between
    /// them instead puts the inner rows of a foreshortened chart towards
    /// the neighbouring row.
    public static func patchCenters(corners: [NormalizedPoint]) -> [NormalizedPoint] {
        guard corners.count == 4 else { return [] }
        // A chart is seen as a convex quadrilateral. Corners that are
        // crossed over or have three in a line give a projection that folds
        // the grid onto a line; space those evenly instead.
        guard isConvexQuadrilateral(corners) else { return evenlySpacedCenters(corners: corners) }
        let projected = projectedCenters(corners: corners)
        return projected.allSatisfy { $0.x.isFinite && $0.y.isFinite }
            ? projected
            : evenlySpacedCenters(corners: corners)
    }

    /// All four turns go the same way and none is (nearly) straight.
    static func isConvexQuadrilateral(_ corners: [NormalizedPoint]) -> Bool {
        guard corners.count == 4 else { return false }
        var sign = 0.0
        for index in 0..<4 {
            let a = corners[index]
            let b = corners[(index + 1) % 4]
            let c = corners[(index + 2) % 4]
            let cross = (b.x - a.x) * (c.y - b.y) - (b.y - a.y) * (c.x - b.x)
            guard cross.isFinite, abs(cross) > 1e-9 else { return false }
            if sign == 0 { sign = cross } else if (cross > 0) != (sign > 0) { return false }
        }
        return true
    }

    private static func projectedCenters(corners: [NormalizedPoint]) -> [NormalizedPoint] {
        let projection = Homography.unitSquare(to: corners.map { (x: $0.x, y: $0.y) })
        var centers: [NormalizedPoint] = []
        centers.reserveCapacity(patchCount)
        for row in 0..<rows {
            let v = Double(row) / Double(rows - 1)
            for column in 0..<columns {
                let u = Double(column) / Double(columns - 1)
                let point = projection.apply((x: u, y: v))
                centers.append(NormalizedPoint(x: point.x, y: point.y))
            }
        }
        // The handles themselves, exactly.
        for (corner, index) in zip(corners, cornerPatchIndices) {
            centers[index] = corner
        }
        return centers
    }

    private static func evenlySpacedCenters(corners: [NormalizedPoint]) -> [NormalizedPoint] {
        let (topLeft, topRight, bottomRight, bottomLeft) = (corners[0], corners[1], corners[2], corners[3])
        var centers: [NormalizedPoint] = []
        centers.reserveCapacity(patchCount)
        for row in 0..<rows {
            let v = Double(row) / Double(rows - 1)
            for column in 0..<columns {
                let u = Double(column) / Double(columns - 1)
                let top = (x: topLeft.x + (topRight.x - topLeft.x) * u, y: topLeft.y + (topRight.y - topLeft.y) * u)
                let bottom = (
                    x: bottomLeft.x + (bottomRight.x - bottomLeft.x) * u,
                    y: bottomLeft.y + (bottomRight.y - bottomLeft.y) * u
                )
                centers.append(NormalizedPoint(x: top.x + (bottom.x - top.x) * v, y: top.y + (bottom.y - top.y) * v))
            }
        }
        return centers
    }
}

/// How well a chart calibration fits, for display and for deciding whether
/// a sample set is trustworthy. ΔE is CIEDE2000 after one shared tone curve
/// (what exposure and contrast can reach), so it measures colour only.
public struct ColorChartFit: Codable, Hashable, Sendable {
    public var meanDeltaE: Double
    public var maxDeltaE: Double
    public var uncalibratedMeanDeltaE: Double
    public var sourceAssetID: UUID?
    public var fittedAt: Date

    public init(
        meanDeltaE: Double,
        maxDeltaE: Double,
        uncalibratedMeanDeltaE: Double,
        sourceAssetID: UUID? = nil,
        fittedAt: Date = .now
    ) {
        self.meanDeltaE = meanDeltaE
        self.maxDeltaE = maxDeltaE
        self.uncalibratedMeanDeltaE = uncalibratedMeanDeltaE
        self.sourceAssetID = sourceAssetID
        self.fittedAt = fittedAt
    }
}

public enum ColorCheckerCalibrationError: Error, Hashable, Sendable {
    /// Missing, non-finite or base-brighter samples.
    case invalidSamples
    /// The gray row is denser at black than at white: corners are rotated
    /// by 180° or white and black were swapped.
    case grayRampReversed
    /// The gray row does not step evenly from white to black.
    case grayRampNotMonotonic
    /// Too little contrast between white and black to fit anything.
    case insufficientContrast
    /// The fit did not produce a usable matrix or is no better than before.
    case poorFit(meanDeltaE: Double)
}

/// Fits a density crosstalk matrix and per-channel slopes from the 24 linear
/// scan samples of a chart. The fit runs through the same normalisation and
/// paper curve that render the photo, so the result is what the user sees.
public enum ColorCheckerCalibrator {
    public struct Result: Hashable, Sendable {
        public var matrix: DensityCrosstalkMatrix
        public var channelSlope: RGBValue
        public var fit: ColorChartFit
    }

    /// Off-diagonal regularisation; keeps the matrix physically modest so it
    /// generalises to colours that are not on the chart.
    static let regularization = 3.0
    static let grayWeight = 2.0

    public static func solve(
        patchSignals: [RGBValue],
        base: RGBValue,
        dense: RGBValue,
        grade: Double,
        sourceAssetID: UUID? = nil
    ) throws(ColorCheckerCalibrationError) -> Result {
        guard patchSignals.count == ColorChecker.patchCount,
              patchSignals.allSatisfy({ $0.isFinitePositive }),
              base.isFinitePositive, dense.isFinitePositive else {
            throw .invalidSamples
        }
        let densities = patchSignals.map { DensityDevelopmentProfile.rawDensity(base: base, signal: $0) }
        let range = DensityDevelopmentProfile.rawDensity(base: base, signal: dense)
        guard [range.red, range.green, range.blue].allSatisfy({ $0 >= DensityDevelopmentProfile.minimumDensityRange }) else {
            throw .invalidSamples
        }

        // On the negative, white is the densest gray and black the clearest.
        let grays = ColorChecker.grayPatchIndices.map { densities[$0].mean }
        if grays.first! < grays.last! { throw .grayRampReversed }
        guard zip(grays, grays.dropFirst()).allSatisfy({ $0.0 > $0.1 - 0.01 }) else {
            throw .grayRampNotMonotonic
        }
        guard grays.first! - grays.last! >= 0.3 else { throw .insufficientContrast }

        let references = ColorChecker.referenceLinear
        let parameters = levenbergMarquardt(densities: densities, range: range, grade: grade, references: references)
        let unnormalized = model(parameters, range: range)

        // Store the matrix in the row-normalised form `validatedForDensity`
        // renders with; rescale the slopes so the render is unchanged.
        let rows = unnormalized.matrix.rows
        let sums = rows.map { $0.red + $0.green + $0.blue }
        guard sums.allSatisfy({ $0 > 0.2 && $0.isFinite }) else { throw .poorFit(meanDeltaE: .infinity) }
        let matrix = DensityCrosstalkMatrix(
            row0: rows[0].scaled(by: 1 / sums[0]),
            row1: rows[1].scaled(by: 1 / sums[1]),
            row2: rows[2].scaled(by: 1 / sums[2])
        )
        // `validatedForDensity` falls back to identity for singular input.
        let validated = matrix.validatedForDensity
        guard zip(validated.rows, matrix.rows).allSatisfy({ abs($0.0.red - $0.1.red) + abs($0.0.green - $0.1.green) + abs($0.0.blue - $0.1.blue) < 1e-9 })
        else { throw .poorFit(meanDeltaE: .infinity) }
        let slope = RGBValue(
            red: unnormalized.slope.red * sums[1] / sums[0],
            green: 1,
            blue: unnormalized.slope.blue * sums[1] / sums[2]
        )
        // The renderer only uses a calibration it can apply without floors;
        // refuse anything it would silently ignore.
        guard [slope.red, slope.blue].allSatisfy({ $0.isFinite && $0 > 0.2 && $0 < 5 }),
              matrix.applying(to: range).green >= DensityDevelopmentProfile.minimumDensityRange
        else { throw .poorFit(meanDeltaE: .infinity) }

        let calibrated = densities.map {
            render(
                DensityDevelopmentProfile.calibratedNormalizedDensity(
                    raw: $0, rawRange: range, matrix: matrix, channelSlope: slope
                ),
                grade: grade
            )
        }
        let plain = densities.map {
            render(RGBValue(red: $0.red / range.red, green: $0.green / range.green, blue: $0.blue / range.blue), grade: grade)
        }
        let after = deltaEs(calibrated, references: references)
        let before = deltaEs(plain, references: references)
        let mean = after.reduce(0, +) / Double(after.count)
        let beforeMean = before.reduce(0, +) / Double(before.count)
        guard mean.isFinite, mean < beforeMean else { throw .poorFit(meanDeltaE: mean) }
        return Result(
            matrix: matrix,
            channelSlope: slope,
            fit: ColorChartFit(
                meanDeltaE: mean,
                maxDeltaE: after.max() ?? mean,
                uncalibratedMeanDeltaE: beforeMean,
                sourceAssetID: sourceAssetID
            )
        )
    }

    // MARK: - Model

    /// Six off-diagonals (diagonal fixed at 1) plus red/blue slope factors
    /// relative to the plain Dmin→Dmax normalisation.
    private static func model(_ p: [Double], range: RGBValue) -> (matrix: DensityCrosstalkMatrix, slope: RGBValue) {
        let matrix = DensityCrosstalkMatrix(
            row0: RGBValue(red: 1, green: p[0], blue: p[1]),
            row1: RGBValue(red: p[2], green: 1, blue: p[3]),
            row2: RGBValue(red: p[4], green: p[5], blue: 1)
        )
        let unmixed = matrix.applying(to: range)
        let scale = max(1e-6, unmixed.green)
        return (matrix, RGBValue(
            red: unmixed.red / scale * exp(p[6]),
            green: 1,
            blue: unmixed.blue / scale * exp(p[7])
        ))
    }

    private static func render(_ normalized: RGBValue, grade: Double) -> RGBValue {
        RGBValue(
            red: DensityDevelopmentProfile.paperCurve(normalized.red, grade: grade),
            green: DensityDevelopmentProfile.paperCurve(normalized.green, grade: grade),
            blue: DensityDevelopmentProfile.paperCurve(normalized.blue, grade: grade)
        )
    }

    private static func residuals(
        _ p: [Double],
        densities: [RGBValue],
        range: RGBValue,
        grade: Double,
        references: [RGBValue]
    ) -> [Double] {
        let (matrix, slope) = model(p, range: range)
        let rendered = densities.map {
            render(
                DensityDevelopmentProfile.calibratedNormalizedDensity(
                    raw: $0, rawRange: range, matrix: matrix, channelSlope: slope
                ),
                grade: grade
            )
        }
        let toned = ColorScience.toneMatched(rendered, toGrays: references)
        var out: [Double] = []
        out.reserveCapacity(references.count * 3 + 6)
        for index in references.indices {
            let measured = ColorScience.lab(fromLinearSRGB: toned[index])
            let target = ColorScience.lab(fromLinearSRGB: references[index])
            let weight = ColorChecker.grayPatchIndices.contains(index) ? grayWeight : 1
            let chromaWeight = 1 / (1 + 0.045 * hypot(target.a, target.b))
            out.append(weight * 0.3 * (measured.l - target.l))
            out.append(weight * (measured.a - target.a) * chromaWeight)
            out.append(weight * (measured.b - target.b) * chromaWeight)
        }
        out += p.prefix(6).map { regularization * $0 }
        return out
    }

    private static func levenbergMarquardt(
        densities: [RGBValue],
        range: RGBValue,
        grade: Double,
        references: [RGBValue]
    ) -> [Double] {
        let count = 8
        func evaluate(_ p: [Double]) -> [Double] {
            residuals(p, densities: densities, range: range, grade: grade, references: references)
        }
        func cost(_ r: [Double]) -> Double { r.reduce(0) { $0 + $1 * $1 } }
        var parameters = [Double](repeating: 0, count: count)
        var current = evaluate(parameters)
        var damping = 1e-2
        for _ in 0..<100 {
            var jacobian = [[Double]](repeating: [Double](repeating: 0, count: count), count: current.count)
            for k in 0..<count {
                var probe = parameters
                probe[k] += 1e-5
                let shifted = evaluate(probe)
                for i in current.indices { jacobian[i][k] = (shifted[i] - current[i]) / 1e-5 }
            }
            var normal = [[Double]](repeating: [Double](repeating: 0, count: count), count: count)
            var gradient = [Double](repeating: 0, count: count)
            for i in current.indices {
                for a in 0..<count {
                    gradient[a] -= jacobian[i][a] * current[i]
                    for b in 0..<count { normal[a][b] += jacobian[i][a] * jacobian[i][b] }
                }
            }
            var improved = false
            for _ in 0..<10 {
                var damped = normal
                for a in 0..<count { damped[a][a] += damping * max(normal[a][a], 1e-9) }
                guard let step = solveLinear(damped, gradient) else { damping *= 10; continue }
                let candidate = zip(parameters, step).map { $0 + $1 }
                let candidateResiduals = evaluate(candidate)
                if cost(candidateResiduals) < cost(current) {
                    parameters = candidate
                    current = candidateResiduals
                    damping = max(1e-7, damping / 3)
                    improved = true
                    break
                }
                damping *= 10
            }
            if !improved { break }
        }
        return parameters
    }

    private static func solveLinear(_ a: [[Double]], _ b: [Double]) -> [Double]? {
        var m = a.enumerated().map { $0.element + [b[$0.offset]] }
        let n = b.count
        for column in 0..<n {
            guard let pivot = (column..<n).max(by: { abs(m[$0][column]) < abs(m[$1][column]) }),
                  abs(m[pivot][column]) > 1e-14 else { return nil }
            m.swapAt(column, pivot)
            for row in 0..<n where row != column {
                let factor = m[row][column] / m[column][column]
                for k in column...n { m[row][k] -= factor * m[column][k] }
            }
        }
        return (0..<n).map { m[$0][n] / m[$0][$0] }
    }

    private static func deltaEs(_ rendered: [RGBValue], references: [RGBValue]) -> [Double] {
        let toned = ColorScience.toneMatched(rendered, toGrays: references)
        return references.indices.map {
            ColorScience.deltaE2000(
                ColorScience.lab(fromLinearSRGB: references[$0]),
                ColorScience.lab(fromLinearSRGB: toned[$0])
            )
        }
    }
}

/// Small, portable colour-science helpers (sRGB D65, CIELAB, CIEDE2000).
public enum ColorScience {
    public struct Lab: Hashable, Sendable {
        public var l: Double
        public var a: Double
        public var b: Double
    }

    public static func encodeSRGB(_ linear: Double) -> Double {
        let value = max(0, linear.isFinite ? linear : 0)
        return value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    public static func decodeSRGB(_ encoded: Double) -> Double {
        let value = max(0, encoded.isFinite ? encoded : 0)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }

    public static func lab(fromLinearSRGB rgb: RGBValue) -> Lab {
        let r = max(0, rgb.red), g = max(0, rgb.green), b = max(0, rgb.blue)
        let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
        let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
        let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
        func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return Lab(l: 116 * fy - 16, a: 500 * (fx - fy), b: 200 * (fy - fz))
    }

    public static func deltaE2000(_ first: Lab, _ second: Lab) -> Double {
        let c1 = hypot(first.a, first.b), c2 = hypot(second.a, second.b)
        let meanC = (c1 + c2) / 2
        let g = 0.5 * (1 - sqrt(pow(meanC, 7) / (pow(meanC, 7) + pow(25, 7))))
        let a1 = (1 + g) * first.a, a2 = (1 + g) * second.a
        let c1p = hypot(a1, first.b), c2p = hypot(a2, second.b)
        func hue(_ b: Double, _ a: Double) -> Double {
            guard a != 0 || b != 0 else { return 0 }
            let degrees = atan2(b, a) * 180 / .pi
            return degrees >= 0 ? degrees : degrees + 360
        }
        let h1 = hue(first.b, a1), h2 = hue(second.b, a2)
        var deltaHue = h2 - h1
        if c1p * c2p == 0 {
            deltaHue = 0
        } else if deltaHue > 180 {
            deltaHue -= 360
        } else if deltaHue < -180 {
            deltaHue += 360
        }
        let deltaL = second.l - first.l
        let deltaC = c2p - c1p
        let deltaH = 2 * sqrt(c1p * c2p) * sin(deltaHue / 2 * .pi / 180)
        let meanL = (first.l + second.l) / 2
        let meanCp = (c1p + c2p) / 2
        var meanH = h1 + h2
        if c1p * c2p != 0 {
            if abs(h1 - h2) > 180 { meanH += h1 + h2 < 360 ? 360 : -360 }
            meanH /= 2
        }
        let t = 1 - 0.17 * cos((meanH - 30) * .pi / 180) + 0.24 * cos(2 * meanH * .pi / 180)
            + 0.32 * cos((3 * meanH + 6) * .pi / 180) - 0.20 * cos((4 * meanH - 63) * .pi / 180)
        let deltaTheta = 30 * exp(-pow((meanH - 275) / 25, 2))
        let rc = 2 * sqrt(pow(meanCp, 7) / (pow(meanCp, 7) + pow(25, 7)))
        let sl = 1 + 0.015 * pow(meanL - 50, 2) / sqrt(20 + pow(meanL - 50, 2))
        let sc = 1 + 0.045 * meanCp
        let sh = 1 + 0.015 * meanCp * t
        let rt = -sin(2 * deltaTheta * .pi / 180) * rc
        let lTerm = deltaL / sl, cTerm = deltaC / sc, hTerm = deltaH / sh
        return sqrt(lTerm * lTerm + cTerm * cTerm + hTerm * hTerm + rt * cTerm * hTerm)
    }

    /// Applies one tone curve to all three channels, fitted so the chart's
    /// gray row matches its reference; a cast survives, a tone error does not.
    public static func toneMatched(_ rendered: [RGBValue], toGrays references: [RGBValue]) -> [RGBValue] {
        let anchors = ColorChecker.grayPatchIndices.map { index in
            (
                x: log10(max(1e-6, (rendered[index].red + rendered[index].green + rendered[index].blue) / 3)),
                y: log10(max(1e-6, references[index].green))
            )
        }.sorted { $0.x < $1.x }
        func curve(_ value: Double) -> Double {
            let x = log10(max(1e-6, value))
            var index = 0
            while index < anchors.count - 2 && x > anchors[index + 1].x { index += 1 }
            let lower = anchors[index], upper = anchors[index + 1]
            let slope = (upper.y - lower.y) / max(1e-9, upper.x - lower.x)
            return pow(10, lower.y + slope * (x - lower.x))
        }
        return rendered.map { RGBValue(red: curve($0.red), green: curve($0.green), blue: curve($0.blue)) }
    }
}

extension RGBValue {
    var isFinitePositive: Bool {
        red.isFinite && green.isFinite && blue.isFinite && red > 0 && green > 0 && blue > 0
    }

    var mean: Double { (red + green + blue) / 3 }

    func scaled(by factor: Double) -> RGBValue {
        RGBValue(red: red * factor, green: green * factor, blue: blue * factor)
    }
}

extension DensityCrosstalkMatrix {
    var rows: [RGBValue] { [row0, row1, row2] }
}
