import Foundation
import JNLCore
#if os(Windows)
import JNLWindowsImage
#endif

private enum CLIError: Error, CustomStringConvertible {
    case usage
    case selfTestFailed(String)

    var description: String {
        switch self {
        case .usage:
            #if os(Windows)
            "Usage: jnl-core-cli self-test | analyze <image.ppm> | analyze-image <image>"
            #else
            "Usage: jnl-core-cli self-test | analyze <image.ppm>"
            #endif
        case .selfTestFailed(let message):
            "JNLCore self-test failed: \(message)"
        }
    }
}

private struct AnalysisReport: Encodable {
    var schemaVersion = 1
    var width: Int
    var height: Int
    var aperture: NormalizedRect
    var confidence: Double
    var low: RGBValue
    var high: RGBValue
    var channelGamma: RGBValue
    var filmBase: FilmBaseColor
    var apertureSampleCount: Int
    var filmBaseSampleCount: Int
}

private struct SelfTestReport: Encodable {
    var schemaVersion = 1
    var status = "pass"
    var syntheticAperture: NormalizedRect
    var syntheticConfidence: Double
    var flatImageUsedSafeFallback: Bool
    var ppmRoundTripPassed: Bool
}

@main
private enum JNLCoreCLI {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first else { throw CLIError.usage }

        switch command {
        case "self-test" where arguments.count == 1:
            try runSelfTest()
        case "analyze" where arguments.count == 2:
            try analyze(path: arguments[1])
        #if os(Windows)
        case "analyze-image" where arguments.count == 2:
            try analyzeWindowsImage(path: arguments[1])
        #endif
        default:
            throw CLIError.usage
        }
    }

    private static func analyze(path: String) throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let image = try PortablePixmap.decode(data)
        try printAnalysis(image)
    }

    #if os(Windows)
    private static func analyzeWindowsImage(path: String) throws {
        try printAnalysis(WindowsImageDecoder.decode(path: path))
    }
    #endif

    private static func printAnalysis(_ image: RGBA8Image) throws {
        let analysis = FilmFrameAnalyzer.analyze(
            rgba8: image.pixels,
            width: image.width,
            height: image.height
        )
        try printJSON(
            AnalysisReport(
                width: image.width,
                height: image.height,
                aperture: analysis.aperture,
                confidence: analysis.confidence,
                low: analysis.low,
                high: analysis.high,
                channelGamma: analysis.channelGamma,
                filmBase: analysis.filmBase,
                apertureSampleCount: analysis.apertureSampleCount,
                filmBaseSampleCount: analysis.filmBaseSampleCount
            )
        )
    }

    private static func runSelfTest() throws {
        let width = 160
        let height = 120
        let expected = NormalizedRect(x: 0.18, y: 0.14, width: 0.76, height: 0.73)
        let pixels = syntheticNegative(width: width, height: height, aperture: expected)
        let analysis = FilmFrameAnalyzer.analyze(rgba8: pixels, width: width, height: height)

        try require(analysis.confidence >= 0.18, "synthetic aperture confidence is too low")
        try require(abs(analysis.aperture.x - expected.x) < 0.07, "left boundary is outside tolerance")
        try require(abs(analysis.aperture.y - expected.y) < 0.07, "top boundary is outside tolerance")
        try require(abs(analysis.aperture.maxX - expected.maxX) < 0.07, "right boundary is outside tolerance")
        try require(abs(analysis.aperture.maxY - expected.maxY) < 0.07, "bottom boundary is outside tolerance")

        let image = try RGBA8Image(width: width, height: height, pixels: pixels)
        let roundTripped = try PortablePixmap.decode(PortablePixmap.encode(image))
        try require(roundTripped == image, "PPM round trip changed RGBA pixels")

        var flat = [UInt8](repeating: 112, count: width * height * 4)
        for alpha in stride(from: 3, to: flat.count, by: 4) {
            flat[alpha] = 255
        }
        let flatAnalysis = FilmFrameAnalyzer.analyze(rgba8: flat, width: width, height: height)
        let safeFallback = flatAnalysis.confidence < 0.18 && flatAnalysis.aperture == .nearlyFullFrame
        try require(safeFallback, "flat image did not use the safe near-full-frame fallback")

        try printJSON(
            SelfTestReport(
                syntheticAperture: analysis.aperture,
                syntheticConfidence: analysis.confidence,
                flatImageUsedSafeFallback: safeFallback,
                ppmRoundTripPassed: roundTripped == image
            )
        )
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw CLIError.selfTestFailed(message) }
    }

    private static func printJSON<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw CLIError.selfTestFailed("could not encode UTF-8 report")
        }
        print(text)
    }

    private static func syntheticNegative(
        width: Int,
        height: Int,
        aperture: NormalizedRect
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let minX = Int(aperture.x * Double(width))
        let maxX = Int(aperture.maxX * Double(width))
        let minY = Int(aperture.y * Double(height))
        let maxY = Int(aperture.maxY * Double(height))

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let inAperture = x >= minX && x < maxX && y >= minY && y < maxY
                if inAperture {
                    pixels[offset] = UInt8(75 + (x * 3 + y) % 70)
                    pixels[offset + 1] = UInt8(40 + (x + y * 2) % 58)
                    pixels[offset + 2] = UInt8(62 + (x * 2 + y * 3) % 64)
                } else {
                    let isSprocketBand = y < minY || y >= maxY
                    let isHole = isSprocketBand && x > minX && x < maxX
                        && ((x - minX) / 10) % 2 == 0
                        && (y < max(2, minY - 5) || y > min(height - 3, maxY + 4))
                    if isHole {
                        pixels[offset] = 245
                        pixels[offset + 1] = 245
                        pixels[offset + 2] = 242
                    } else {
                        pixels[offset] = 205
                        pixels[offset + 1] = 112
                        pixels[offset + 2] = 82
                    }
                }
                pixels[offset + 3] = 255
            }
        }
        return pixels
    }
}
