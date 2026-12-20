import CoreImage
import Foundation
import JNLCore
import Metal

/// Emit top-first, linear RGBAf observations for fitting independently of
/// decoding, quantization and colour matching the final destination.
@main
struct FilterProbe {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(
            mtlDevice: MTLCreateSystemDefaultDevice()!,
            options: [
                .workingColorSpace: space, .outputColorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                .cacheIntermediates: false
            ])
        func make(_ width: Int, _ height: Int, _ fn: (Int, Int) -> SIMD3<Float>) -> CIImage {
            var data = [SIMD4<Float>]()
            for y in 0..<height {
                for x in 0..<width { data.append(SIMD4(fn(x, y), 1)) }
            }
            return CIImage(
                bitmapData: data.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: space)
        }
        func write(_ image: CIImage, _ name: String, bounds: CGRect? = nil) throws {
            let rect = bounds ?? image.extent.integral
            var data = Data(count: Int(rect.width * rect.height) * 16)
            data.withUnsafeMutableBytes {
                context.render(
                    image, toBitmap: $0.baseAddress!, rowBytes: Int(rect.width) * 16,
                    bounds: rect, format: .RGBAf, colorSpace: space)
            }
            try data.write(to: directory.appendingPathComponent("\(name).f32"))
        }
        // One compact table of measured *differences* from identity. Values
        // between the knots are interpolated at render time. The quadratic
        // grid gives the toe most of the precision and preserves neutrals.
        var observations = Data()
        func read(_ input: CIImage) -> [SIMD4<Float>] {
            var output = [SIMD4<Float>](repeating: .zero, count: Int(input.extent.width * input.extent.height))
            context.render(
                input, toBitmap: &output, rowBytes: Int(input.extent.width) * 16,
                bounds: input.extent, format: .RGBAf, colorSpace: space)
            return output
        }
        let nodes = make(17 * 17, 17) { x, y in
            let p = SIMD3(Float(x % 17), Float(x / 17), Float(y)) / 16
            return p * p
        }
        let original = read(nodes)
        for s in -20...20 {
            let result = read(
                nodes.applyingFilter(
                    "CIHighlightShadowAdjust",
                    parameters: [
                        "inputHighlightAmount": 1.0, "inputShadowAmount": Double(s) / 20
                    ]))
            for (a, b) in zip(original, result) {
                for j in 0..<3 {
                    var offset = Int16(((b[j] - a[j]) * 65535).rounded()).littleEndian
                    withUnsafeBytes(of: &offset) { observations.append(contentsOf: $0) }
                }
            }
        }
        let samples: [SIMD3<Float>] = [
            .zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1), .one,
            SIMD3(0.1, 0.25, 0.5), SIMD3(1.2, 0.3, 0.2), SIMD3(-0.1, 0.4, 1.5)
        ]
        let grid = make(8, 1) { x, _ in samples[x] }
        try write(grid.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.25]), "ev")
        for (name, c, s, b) in [("sat", 1.0, 0.0, 0.0), ("controls", 1.3, 1.4, 0.03)] {
            try write(
                grid.applyingFilter(
                    "CIColorControls",
                    parameters: [
                        kCIInputContrastKey: c, kCIInputSaturationKey: s, kCIInputBrightnessKey: b
                    ]), name)
        }
        for temperature in stride(from: -2400, through: 2400, by: 200) {
            for tint in stride(from: -100, through: 100, by: 25) {
                try write(
                    grid.applyingFilter(
                        "CITemperatureAndTint",
                        parameters: [
                            "inputNeutral": CIVector(x: 6500, y: 0),
                            "inputTargetNeutral": CIVector(x: CGFloat(6500 + temperature), y: CGFloat(tint))
                        ]), "temp_\(temperature)_\(tint)")
            }
        }
        for temperature in stride(from: -2000, through: 2000, by: 100) {
            for tint in stride(from: -100, through: 100, by: 10) {
                let data = read(
                    grid.applyingFilter(
                        "CITemperatureAndTint",
                        parameters: [
                            "inputNeutral": CIVector(x: 6500, y: 0),
                            "inputTargetNeutral": CIVector(x: CGFloat(6500 + temperature), y: CGFloat(tint))
                        ]))
                for p in data[1...3] {
                    for j in 0..<3 {
                        var value = p[j].bitPattern.littleEndian
                        withUnsafeBytes(of: &value) { observations.append(contentsOf: $0) }
                    }
                }
            }
        }
        // SwiftPM .embedInCode expands every byte to a Swift expression,
        // requiring several gigabytes of compiler memory on this table.
        let encoded = observations.base64EncodedString(options: [.lineLength76Characters, .endLineWithLineFeed])
        let swift = """
            // Generated by Tests/PortableFilterProbe.swift on macOS 27.3. See docs/render-parity.md.
            import Foundation

            let measuredResponses = Data(base64Encoded: \"\"\"
            \(encoded)
            \"\"\", options: .ignoreUnknownCharacters)!
            """
        try (swift + "\n").write(
            to: directory.appendingPathComponent("Responses.swift"),
            atomically: true, encoding: .utf8)
        let ramp = make(2048, 64) { x, _ in SIMD3(repeating: Float(x) / 1024) }
        let steps = make(512, 256) { x, y in
            let level: [Float] = [0.01, 0.05, 0.2, 0.5]
            return SIMD3(repeating: x < 256 ? level[y / 64] : 0.9)
        }
        let colors = make(512, 64) { x, _ in samples[x / 64] }
        for (h, s) in [
            (1.0, 0.0), (1, 1), (1, 0.5), (1, 0.15), (1, -1), (1, -0.5), (0, 0), (0.5, 0), (0.8, 0), (0.8, 0.15)
        ] {
            for (name, input) in [("ramp", ramp), ("steps", steps), ("colors", colors)] {
                try write(
                    input.applyingFilter(
                        "CIHighlightShadowAdjust",
                        parameters: [
                            "inputHighlightAmount": h, "inputShadowAmount": s
                        ]), "\(name)_\(h)_\(s)")
            }
        }
        let cube = make(65 * 65, 65) { x, y in
            SIMD3(Float(x % 65), Float(x / 65), Float(y)) / 64
        }
        for i in [-10, 3, 6, 10, 20, 30, 40] {
            let h = i == 30 ? 0.8 : i == 40 ? 0.5 : 1
            let s = i == 30 ? 0.15 : i == 40 ? 0.5 : Double(i) / 20
            try write(
                cube.applyingFilter(
                    "CIHighlightShadowAdjust",
                    parameters: [
                        "inputHighlightAmount": h, "inputShadowAmount": s
                    ]), "cube_\(i)")
        }
        var entries = [SIMD4<Float>]()
        for b in 0...4 {
            for g in 0...4 {
                for r in 0...4 {
                    let x = Float(r) / 4
                    let y = Float(g) / 4
                    let z = Float(b) / 4
                    entries.append(
                        SIMD4(
                            0.04 + 0.9 * x + 0.06 * y * y, 0.03 + 0.86 * y + 0.05 * x * z,
                            0.08 + 0.8 * z + 0.1 * (1 - x), 1))
                }
            }
        }
        let lutInput = make(1024, 8) { x, y in
            let t = Float(x) / 1023
            let c = samples[y]
            return SIMD3(c.x == 1 ? t : c.x, c.y == 1 ? t : c.y, c.z == 1 ? t : c.z)
        }
        try write(lutInput, "lutInput")
        try write(
            lutInput.applyingFilter(
                "CIColorCubeWithColorSpace",
                parameters: [
                    "inputCubeDimension": 5, "inputCubeData": entries.withUnsafeBytes { Data($0) },
                    "inputColorSpace": CGColorSpace(name: CGColorSpace.sRGB)!
                ]), "lutOutput")
        let profile = CGColorSpace(name: CGColorSpace.sRGB)!
        let tone = ToneLevels(highlights: 0.46, whites: -0.21, blacks: 0.15)
        let domain = ToneLevels.lookupDomain
        try write(
            lutInput.applyingFilter(
                "CIColorCurves",
                parameters: [
                    "inputCurvesData": tone.lookupTable().withUnsafeBytes { Data($0) },
                    "inputCurvesDomain": CIVector(x: domain.lowerBound, y: domain.upperBound),
                    "inputColorSpace": profile
                ]), "levels")
        let encodedLUT = lutInput.applyingFilter("CILinearToSRGBToneCurve")
        let remapped = encodedLUT.applyingFilter(
            "CIColorMatrix",
            parameters: [
                "inputRVector": CIVector(x: 1.25, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: -0.125, y: 0, z: 0, w: 0)
            ])
        try write(remapped.applyingFilter("CISRGBToneCurveToLinear"), "domain")
        try write(
            lutInput.applyingFilter(
                "CIBlendWithMask",
                parameters: [
                    kCIInputBackgroundImageKey: CIImage(color: .black).cropped(to: lutInput.extent),
                    kCIInputMaskImageKey: CIImage(color: .white).cropped(
                        to: CGRect(x: 113, y: 1, width: 850, height: 6))
                ]), "mask")
        let atlas = make(513, 129) { x, y in
            let m = pow(Float(x) / 384, 2)
            let fraction = Float(y) / 128
            return SIMD3(m, m * fraction, m * (1 - fraction))
        }
        print("Default radius", CIFilter(name: "CIHighlightShadowAdjust")!.value(forKey: "inputRadius") as Any)
        for step in -20...40 {
            let h = step > 20 ? Double(40 - step) / 20 : 1
            let s = step <= 20 ? Double(step) / 20 : 0
            try write(
                atlas.applyingFilter(
                    "CIHighlightShadowAdjust",
                    parameters: [
                        "inputHighlightAmount": h, "inputShadowAmount": s
                    ]), "atlas_\(step)")
        }
        let noise = make(256, 256) { x, y in
            let value = ((x * 97 + y * 227 + x * y) % 17 == 0) ? 0.12 : Double((x * 533 + y * 361) % 253) / 255
            return SIMD3(repeating: Float(value))
        }
        try write(
            noise.applyingFilter(
                "CIHighlightShadowAdjust",
                parameters: [
                    "inputHighlightAmount": 0.8, "inputShadowAmount": 0.15
                ]), "noise")
        try write(noise, "input")
        let pattern = make(256, 256) { x, y in SIMD3(x == 127 ? 1 : 0, Float(x % 2), Float(y) / 255) }
        for (name, rect) in [
            ("narrow", CGRect(x: 126.25, y: 140.25, width: 1.25, height: 1.25)),
            ("offset", CGRect(x: 126.75, y: 140.25, width: 4.75, height: 11.25)),
            ("integral", CGRect(x: 122, y: 140, width: 12, height: 10)),
            ("fractional", CGRect(x: 126.25, y: 140.75, width: 4.5, height: 11.25))
        ] {
            try write(
                pattern.applyingFilter(
                    "CIAreaAverage",
                    parameters: [
                        kCIInputExtentKey: CIVector(cgRect: rect)
                    ]), "average-" + name)
        }
        for scale in [0.125, 0.25, 0.375, 0.5, 0.625, 0.9375] {
            try write(pattern.transformed(by: CGAffineTransform(scaleX: scale, y: scale)), "scale_\(scale)")
            let scaled = pattern.clampedToExtent().applyingFilter(
                "CILanczosScaleTransform",
                parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            try write(
                scaled, "lanczos_\(scale)", bounds: CGRect(x: 0, y: 0, width: scale * 256, height: scale * 256))
        }
        try write(pattern.oriented(.right).oriented(.upMirrored), "orient")
        try write(
            pattern.clampedToExtent().transformed(by: CGAffineTransform(rotationAngle: -0.1)),
            "rotate", bounds: pattern.extent)
        try write(
            pattern.clampedToExtent().applyingFilter(
                "CIPerspectiveTransformWithExtent",
                parameters: [
                    "inputExtent": CIVector(cgRect: pattern.extent),
                    "inputTopLeft": CIVector(x: -16, y: 256), "inputTopRight": CIVector(x: 272, y: 256),
                    "inputBottomLeft": CIVector(x: 16, y: 0), "inputBottomRight": CIVector(x: 240, y: 0)
                ]), "keystone", bounds: pattern.extent)
    }
}
