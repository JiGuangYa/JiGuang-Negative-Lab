import Foundation
import JNLCore

/// Output sharpening over one band of finished rows. Same steps as
/// `jnlOutputLuma` and `jnlOutputSharpen` in the macOS renderer.
struct Sharpener: Sendable {
    let weights: [Float]
    let amount: Float
    static let radius = ExportSharpening.radius

    init(_ settings: ExportSharpening) {
        weights = settings.weights.map(Float.init)
        amount = Float(settings.amount)
    }

    /// Gamma 2 luminance, close to how evenly spaced steps look.
    @inline(__always)
    static func luma(_ pixel: Pixel) -> Float {
        let y = pixel.x * 0.2126 + pixel.y * 0.7152 + pixel.z * 0.0722
        return max(0, y).squareRoot()
    }

    @inline(__always)
    static func gain(_ y: Float, blurred: Float, amount: Float) -> Float {
        let detail = y - blurred
        let grain = Float(ExportSharpening.grain)
        let kept = detail * detail / (detail * detail + grain * grain)
        let edge = amount * detail * kept
        let step = edge / (1 + abs(edge) / Float(ExportSharpening.limit))
        let sharpened = max(0, y + step)
        return (sharpened * sharpened + 1e-4) / (y * y + 1e-4)
    }

    /// `rows` starts at picture row `top` and holds every row within the
    /// filter's reach of the band, as far as the picture goes.
    func band(_ rows: [Pixel], top: Int, width: Int, height: Int, first: Int, count: Int) throws -> [Pixel] {
        let radius = Self.radius
        let lines = rows.count / width
        let luma = try parallelRows(width, lines) { x, y in Self.luma(rows[y * width + x]) }
        let across: [Float] = try parallelRows(width, lines) { x, y in
            var sum: Float = 0
            for i in 0..<weights.count {
                let column = min(width - 1, max(0, x + i - radius))
                sum += luma[y * width + column] * weights[i]
            }
            return sum
        }
        return try parallelRows(width, count) { x, y in
            var blurred: Float = 0
            for i in 0..<weights.count {
                let row = min(height - 1, max(0, first + y + i - radius)) - top
                blurred += across[row * width + x] * weights[i]
            }
            let index = (first + y - top) * width + x
            let gain = Self.gain(luma[index], blurred: blurred, amount: amount)
            let pixel = rows[index]
            return Pixel(pixel.x * gain, pixel.y * gain, pixel.z * gain, pixel.w)
        }
    }
}
