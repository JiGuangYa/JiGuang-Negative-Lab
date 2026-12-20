#if canImport(JNLStudio)
import JNLStudio
#endif
import CoreGraphics
import CoreImage
import Foundation
import JNLCore

/// Synthetic inputs shared by the GPU render digest (`JNLRenderDigest.swift`)
/// and the creative-kernel diagnostic (`JNLKernelRenderDiagnostics.swift`).
enum RenderFixtures {
    /// Keep the manual repairs fixed across processes and decoder revisions.
    static func scatteredSpots() -> [HealSpot] {
        var seed: UInt64 = 20261219
        func unit() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 32) / 4294967296
        }
        return (0..<40).map { _ in
            let x = 0.05 + 0.90 * unit(), y = 0.05 + 0.90 * unit()
            let angle = unit() * 2 * Double.pi
            return HealSpot(
                points: [NormalizedPoint(x: x, y: y)],
                source: NormalizedPoint(x: x + 0.027 * cos(angle), y: y + 0.04 * sin(angle)),
                isSourceManual: true
            )
        }
    }

    /// Pixel size of the sweep strip.
    static let sweepSize = (width: 480, height: 320)

    /// Picture area of the sweep strip; outside it are film base and holes.
    static let sweepAperture = NormalizedRect(x: 0.08, y: 0.12, width: 0.84, height: 0.76)

    /// Writes the sweep strip as a 16-bit linear TIFF: a hue, saturation and
    /// value sweep inside the aperture, orange film base and paper-white
    /// sprocket holes outside it.
    static func writeSweepNegative(to url: URL) throws {
        try writeLinearTIFF(
            sweepNegative(width: sweepSize.width, height: sweepSize.height),
            width: sweepSize.width,
            height: sweepSize.height,
            to: url
        )
    }

    /// Exercises the white balance, local tone, skin protection and grading
    /// kernels together, including feathered and hard-edged masks.
    static func applyCreativeEdits(to asset: inout FilmAsset) throws {
        asset.adjustments.neutralWhiteBalance = NeutralWhiteBalance(
            point: NormalizedPoint(x: 0.5, y: 0.5),
            sampledColor: RGBValue(red: 0.52, green: 0.46, blue: 0.40),
            gains: RGBValue(red: 0.88, green: 1.0, blue: 1.17),
            strength: 0.8
        )
        // The digest also compiles against revisions without exposureModel.
        // Decode the original unversioned settings on both sides.
        func legacyTone(_ json: String) throws -> LocalToneAdjustment {
            try JSONDecoder().decode(LocalToneAdjustment.self, from: Data(json.utf8))
        }
        asset.adjustments.localAdjustments = [
            RadialLocalAdjustment(
                id: UUID(uuidString: "D1600000-0000-0000-0000-000000000001")!,
                mask: RadialMask(
                    center: NormalizedPoint(x: 0.42, y: 0.55),
                    radiusX: 0.30,
                    radiusY: 0.36,
                    feather: 0.6
                ),
                tone: try legacyTone(
                    #"{"exposure":0.45,"contrast":0.2,"saturation":0.3,"temperature":0.4,"tint":-0.25}"#
                )
            ),
            RadialLocalAdjustment(
                id: UUID(uuidString: "D1600000-0000-0000-0000-000000000002")!,
                mask: RadialMask(
                    center: NormalizedPoint(x: 0.7, y: 0.35),
                    radiusX: 0.22,
                    radiusY: 0.18,
                    feather: 0
                ),
                tone: try legacyTone(
                    #"{"exposure":-0.6,"contrast":-0.3,"saturation":-0.5,"temperature":-0.3,"tint":0.4}"#
                )
            )
        ]
        asset.adjustments.skinProtection = 0.72
        asset.adjustments.colorGrading = ThreeWayColorGrading(
            shadows: TonalColorAdjustment(hueDegrees: 215, amount: 0.35),
            midtones: TonalColorAdjustment(hueDegrees: 28, amount: 0.45),
            highlights: TonalColorAdjustment(hueDegrees: 48, amount: 0.30)
        )
    }

    /// Older baselines cannot render this scenario. The digest compares
    /// every baseline output, leaving candidate-only renders for inspection.
    static func linearLocalMask() throws -> RadialLocalAdjustment? {
        let tone = LocalToneAdjustment(exposure: 1, contrast: 0.1, saturation: 0.2, temperature: -0.15)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(tone)) as? [String: Any]
        guard object?["exposureModel"] as? String == "linearV1" else { return nil }
        return RadialLocalAdjustment(
            id: UUID(uuidString: "D1600000-0000-0000-0000-000000000003")!,
            mask: RadialMask(radiusX: 0.38, radiusY: 0.35, feather: 0.75),
            tone: tone
        )
    }

    /// Linear RGBA floats for the sweep strip. The aperture and holes are
    /// symmetric top to bottom, so row order does not matter.
    private static func sweepNegative(width: Int, height: Int) -> [Float] {
        let base = (red: 0.85, green: 0.55, blue: 0.35)
        let aperture = (
            minX: sweepAperture.x,
            maxX: sweepAperture.maxX,
            minY: sweepAperture.y,
            maxY: sweepAperture.maxY
        )
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Double(x) + 0.5) / Double(width)
                let v = (Double(y) + 0.5) / Double(height)
                var signal: (Double, Double, Double)
                if u >= aperture.minX, u <= aperture.maxX, v >= aperture.minY, v <= aperture.maxY {
                    let su = (u - aperture.minX) / (aperture.maxX - aperture.minX)
                    let sv = (v - aperture.minY) / (aperture.maxY - aperture.minY)
                    let positive: (Double, Double, Double)
                    if sv < 0.1 {
                        // Neutral ramp from black to white.
                        positive = (su, su, su)
                    } else if sv < 0.2 {
                        // Skin tones, so skin protection has pixels to keep.
                        let s = (sv - 0.1) / 0.1
                        positive = hsv(hue: 14 + 20 * su, saturation: 0.25 + 0.35 * s, value: 0.78 - 0.3 * s)
                    } else {
                        // Hue across, then saturation up and value down.
                        let t = (sv - 0.2) / 0.8
                        let saturation = min(1, t * 2)
                        let value = t < 0.5 ? 0.92 : 0.92 - (t - 0.5) * 1.7
                        positive = hsv(hue: su * 360, saturation: saturation, value: max(0.02, value))
                    }
                    func negative(_ p: Double, _ b: Double) -> Double { b / (1 + 9 * p) }
                    signal = (
                        negative(positive.0, base.red),
                        negative(positive.1, base.green),
                        negative(positive.2, base.blue)
                    )
                } else {
                    // Unexposed film base, with near-white sprocket holes.
                    let inBand = v < aperture.minY || v > aperture.maxY
                    let isHole = inBand && Int(u * 24) % 2 == 0
                        && (v < aperture.minY * 0.7 || v > 1 - (1 - aperture.maxY) * 0.7)
                    signal = isHole ? (0.93, 0.93, 0.91) : (base.red, base.green, base.blue)
                }
                let offset = (y * width + x) * 4
                pixels[offset] = Float(signal.0)
                pixels[offset + 1] = Float(signal.1)
                pixels[offset + 2] = Float(signal.2)
            }
        }
        return pixels
    }

    private static func hsv(hue: Double, saturation: Double, value: Double) -> (Double, Double, Double) {
        let h = (hue.truncatingRemainder(dividingBy: 360)) / 60
        let c = value * saturation
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let m = value - c
        let rgb: (Double, Double, Double)
        switch Int(h) {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        // Treat the sweep as sRGB-encoded so hues are evenly spaced visually.
        func linear(_ e: Double) -> Double {
            e <= 0.04045 ? e / 12.92 : pow((e + 0.055) / 1.055, 2.4)
        }
        return (linear(rgb.0 + m), linear(rgb.1 + m), linear(rgb.2 + m))
    }

    static func writeLinearTIFF(_ pixels: [Float], width: Int, height: Int, to url: URL) throws {
        guard let linear = CGColorSpace(name: CGColorSpace.linearSRGB) else {
            throw RenderFixtureFailure(message: "无法建立线性色彩空间")
        }
        let image = CIImage(
            bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) },
            bytesPerRow: width * MemoryLayout<Float>.size * 4,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: linear
        )
        try CIContext(options: [.workingColorSpace: linear, .outputColorSpace: linear]).writeTIFFRepresentation(
            of: image,
            to: url,
            format: .RGBA16,
            colorSpace: linear,
            options: [:]
        )
    }

    static func creativeCube() throws -> CubeLUT {
        var values: [RGBValue] = []
        let size = 5
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let r = Double(red) / Double(size - 1)
                    let g = Double(green) / Double(size - 1)
                    let b = Double(blue) / Double(size - 1)
                    // Teal shadows, warm highlights, slight cross-channel bend.
                    values.append(RGBValue(
                        red: min(1, 0.04 + 0.9 * r + 0.06 * g * g),
                        green: min(1, 0.03 + 0.86 * g + 0.05 * r * b),
                        blue: min(1, 0.08 + 0.8 * b + 0.1 * (1 - r))
                    ))
                }
            }
        }
        return try CubeLUT(title: "Creative LUT", size: size, values: values)
    }
}

struct RenderFixtureFailure: LocalizedError {
    var message: String

    var errorDescription: String? { message }
}
