import Foundation
import JNLCore

/// Forward model independent of densityV1. The defaults reproduce both
/// original C-41 fixtures, including the order of floating-point operations.
struct SimulatedFilm {
    typealias Channels = SIMD3<Double>
    typealias Matrix = (Channels, Channels, Channels)

    var gamma: Channels = [0.58, 0.64, 0.70]
    var speedOffset: Channels = [0, 0.06, -0.05] // log10 exposure, positive is slower
    var toeWidth = 0.22
    var shoulder = 2.4
    var base: Channels = [0.85, 0.55, 0.35]
    var fog: Channels = .zero // added optical density, also present on the rebate
    var sensitivity: Matrix = ([0.86, 0.12, 0.02], [0.08, 0.84, 0.08], [0.02, 0.10, 0.88])
    var dyes: Matrix = ([1, 0.10, 0.03], [0.08, 1, 0.14], [0.02, 0.12, 1])
    var camera: Matrix = ([0.90, 0.09, 0.01], [0.05, 0.89, 0.06], [0.01, 0.10, 0.89])
    var light = (red: 1.0, green: 1.0, blue: 1.0)
    var exposureStops = 0.0

    private func mix(_ matrix: Matrix, _ value: Channels) -> Channels {
        func dot(_ row: Channels) -> Double {
            row.x * value.x + row.y * value.y + row.z * value.z
        }
        return Channels(dot(matrix.0), dot(matrix.1), dot(matrix.2))
    }

    private func signal(density: Channels) -> RGBValue {
        let total = density + fog
        let transmission = base * Channels(pow(10, -total.x), pow(10, -total.y), pow(10, -total.z))
        let result = mix(camera, transmission)
        return RGBValue(red: result.x, green: result.y, blue: result.z)
    }

    var unexposed: RGBValue { signal(density: .zero) }
    var chart: [RGBValue] { ColorChecker.referenceLinear.map(scan) }

    /// Scene lighting acts before the emulsion. The scan backlight stays fixed.
    func scan(_ scene: RGBValue) -> RGBValue {
        let lit = Channels(scene.red * light.red, scene.green * light.green, scene.blue * light.blue)
        let exposure = mix(sensitivity, lit) * pow(2, exposureStops)
        func layer(_ i: Int) -> Double {
            let logE = log10(max(exposure[i], 1e-7) / 0.18) + 1.5 - speedOffset[i]
            let toe = toeWidth * log(1 + exp(logE / toeWidth))
            return shoulder * tanh(gamma[i] * toe / shoulder)
        }
        return signal(density: mix(dyes, Channels(layer(0), layer(1), layer(2))))
    }
}

/// Shared by the anchor, calibration and transfer tests.
enum ChartDevelopment {
    static let grade = 0.88

    static func paper(_ density: RGBValue) -> RGBValue {
        RGBValue(
            red: DensityDevelopmentProfile.paperCurve(density.red, grade: grade),
            green: DensityDevelopmentProfile.paperCurve(density.green, grade: grade),
            blue: DensityDevelopmentProfile.paperCurve(density.blue, grade: grade)
        )
    }

    /// Scale a gray to its reference level without changing channel ratios.
    static func grayChroma(_ rgb: RGBValue, index: Int) -> Double {
        let luminance = 0.2126 * rgb.red + 0.7152 * rgb.green + 0.0722 * rgb.blue
        let scale = ColorChecker.referenceLinear[index].green / max(luminance, 1e-6)
        let lab = ColorScience.lab(fromLinearSRGB: RGBValue(
            red: rgb.red * scale, green: rgb.green * scale, blue: rgb.blue * scale
        ))
        return hypot(lab.a, lab.b)
    }

    static func calibration(_ result: ColorCheckerCalibrator.Result) -> DensityCalibration {
        DensityCalibration().settingColorChart(
            matrix: result.matrix, channelSlope: result.channelSlope, strength: 1, fit: result.fit
        )
    }
}
