import CoreGraphics
import Foundation
import JNLCore

// Compiled alongside JNLRender so probes can exercise its actual inner
// loops without making them part of the decoder or studio API.
@main
struct Residuals {
    struct Report {
        var errors = [Float]()

        mutating func append(_ actual: RGB, _ expected: RGB) {
            let d = actual - expected
            for i in 0..<3 { errors.append(abs(d[i])) }
        }

        func printSummary(_ name: String) {
            let sorted = errors.sorted()
            let mean = sorted.reduce(0.0) { $0 + Double($1) } / Double(sorted.count)
            let p99 = sorted[Int(ceil(0.99 * Double(sorted.count))) - 1]
            print(name, "mean", mean, "p99", p99, "max", sorted.last!)
        }
    }

    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        func read(_ name: String) throws -> [RGB] {
            let data = try Data(contentsOf: directory.appendingPathComponent(name + ".f32"))
            return data.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 16).map {
                    let value = bytes.loadUnaligned(fromByteOffset: $0, as: Pixel.self)
                    return RGB(value.x, value.y, value.z)
                }
            }
        }
        let input: [RGB] = [
            .zero, RGB(1, 0, 0), RGB(0, 1, 0), RGB(0, 0, 1), .one,
            RGB(0.1, 0.25, 0.5), RGB(1.2, 0.3, 0.2), RGB(-0.1, 0.4, 1.5)
        ]
        func test(_ name: String, _ a: FilmAdjustments) throws {
            var report = Report()
            let tone = GlobalTone(a)
            for (c, r) in zip(input, try read(name)) { report.append(tone.apply(c), r) }
            report.printSummary(name)
        }
        var controls = FilmAdjustments.neutral
        controls.exposure = 0.25
        try test("ev", controls)
        controls.exposure = 0
        controls.saturation = -1
        try test("sat", controls)
        controls.saturation = 0.4
        controls.contrast = 0.3
        controls.toneModel = .offsetLegacy
        controls.whites = 0.03 / 0.035
        try test("controls", controls)
        var balance = Report()
        for t in stride(from: -2000, through: 2000, by: 200) {
            for tint in stride(from: -75, through: 75, by: 50) {
                let matrix = GlobalTone.balance(Double(t), Double(tint))
                for (c, r) in zip(input, try read("temp_\(t)_\(tint)")) {
                    balance.append(matrix.apply(c), r)
                }
            }
        }
        balance.printSummary("temperature/tint")
        for i in [-10, 3, 6, 10, 20, 30, 40] {
            let model = Recovery(
                highlights: i == 30 ? -0.2 : i == 40 ? -0.5 : 0,
                shadows: i == 30 ? 0.15 : i == 40 ? 0.5 : Double(i) / 20)
            var report = Report()
            for (k, reference) in try read("cube_\(i)").enumerated() {
                let c = RGB(Float(k % 65), Float(k / 65 % 65), Float(k / 4225)) / 64
                report.append(model.apply(c), reference)
            }
            report.printSummary("cube \(i)")
        }
        var highlight = Report()
        for i in 21...40 {
            let recovery = Recovery(highlights: -Double(i - 20) / 20, shadows: 0)
            for (k, reference) in try read("atlas_\(i)").enumerated() where k % 513 <= 384 {
                let m = pow(Float(k % 513) / 384, 2)
                let f = Float(k / 513) / 128
                highlight.append(recovery.apply(RGB(m, m * f, m * (1 - f))), reference)
            }
        }
        highlight.printSummary("highlight atlas")
        let repeated = zip(try read("input"), try read("noise")).filter { $0.0.x == 0.12 }.map { $0.1.x }
        print("Noise grey samples", repeated.count, "min", repeated.min()!, "max", repeated.max()!)
        var entries = [RGBValue]()
        for b in 0...4 {
            for g in 0...4 {
                for r in 0...4 {
                    let x = Float(r) / 4
                    let y = Float(g) / 4
                    let z = Float(b) / 4
                    entries.append(
                        RGB(
                            0.04 + 0.9 * x + 0.06 * y * y, 0.03 + 0.86 * y + 0.05 * x * z,
                            0.08 + 0.8 * z + 0.1 * (1 - x)
                        ).value)
                }
            }
        }
        let lut = ColorCube(try CubeLUT(title: "probe", size: 5, values: entries))
        var lookup = Report()
        for (c, r) in zip(try read("lutInput"), try read("lutOutput")) {
            lookup.append(Curve.decode(lut.sample(Curve.encode(c))), r)
        }
        lookup.printSummary("LUT")
        var levels = Report()
        var domain = Report()
        var mask = Report()
        var a = FilmAdjustments.neutral
        a.highlights = 0.46
        a.whites = -0.21
        a.blacks = 0.15
        let model = GlobalTone(a)
        let values = try read("lutInput")
        for (p, r) in zip(values, try read("levels")) { levels.append(model.apply(p), r) }
        for (p, r) in zip(values, try read("domain")) {
            let red = RGBColor.decode(RGBColor.encode(p.x) * 1.25 - 0.125)
            domain.append(RGB(red, p.y, p.z), r)
        }
        for (i, r) in try read("mask").enumerated() {
            mask.append((113..<963).contains(i % 1024) && (1...6).contains(i / 1024) ? values[i] : .zero, r)
        }
        levels.printSummary("levels")
        domain.printSummary("domain")
        mask.printSummary("mask")
        for name in ["narrow", "offset", "integral", "fractional"] {
            print("Area", name, try read("average-" + name))
        }
        var orient = Report()
        for (i, r) in try read("orient").enumerated() {
            let x = i / 256
            let y = i % 256
            orient.append(RGB(x == 127 ? 1 : 0, Float(x % 2), Float(y) / 255), r)
        }
        orient.printSummary("orientation")
        var profiles = Report()
        for (space, name) in [
            (ExportColorSpace.sRGB, CGColorSpace.sRGB), (.displayP3, CGColorSpace.displayP3),
            (.adobeRGB1998, CGColorSpace.adobeRGB1998)
        ] {
            guard let actual = CGColorSpace(iccData: ICCProfile.data(for: space) as CFData),
                let native = CGColorSpace(name: name),
                let target = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            else { throw RenderError.invalidFile }
            for c in input where c.min() >= 0 && c.max() <= 1 {
                func convert(_ from: CGColorSpace) throws -> RGB {
                    let components: [CGFloat] = [CGFloat(c.x), CGFloat(c.y), CGFloat(c.z), 1]
                    guard let color = CGColor(colorSpace: from, components: components),
                        let p = color.converted(to: target, intent: .relativeColorimetric, options: nil)?
                            .components
                    else { throw RenderError.invalidFile }
                    return RGB(Float(p[0]), Float(p[1]), Float(p[2]))
                }
                profiles.append(try convert(actual), try convert(native))
            }
        }
        profiles.printSummary("ICC vs system")
        var lanczos = Report()
        for scale in [0.125, 0.25, 0.375, 0.5, 0.625, 0.9375] {
            let n = Int(scale * 256)
            let filter = Lanczos(input: 256, output: n, scale: scale)
            let values = try Lanczos.strip(filter, filter, first: 0, count: n) { x, y in
                Pixel(x == 127 ? 1 : 0, Float(x % 2), Float(y) / 255, 1)
            }
            for (p, r) in zip(values, try read("lanczos_\(scale)")) {
                lanczos.append(RGB(p.x, p.y, p.z), r)
            }
        }
        lanczos.printSummary("Lanczos")
    }
}
