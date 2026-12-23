import Foundation
import JNLCore
import Testing

@Suite("JNLCore non-35mm camera scans")
struct Non35mmApertureTests {
    // Linear RGB byte values. Rows and transfer functions vary independently.
    private typealias Pixel = SIMD3<UInt8>
    private let base = Pixel(205, 112, 82)

    @Test("Square, half-frame, panoramic and tight negatives", arguments: [
        NormalizedRect(x: 0.26, y: 0.12, width: 0.48, height: 0.76), // 6×6
        NormalizedRect(x: 0.30, y: 0.09, width: 0.40, height: 0.82), // 18×24
        NormalizedRect(x: 0.07, y: 0.33, width: 0.86, height: 0.34), // XPan
        NormalizedRect(x: 0.09, y: 0.36, width: 0.81, height: 0.28), // 6×17
        NormalizedRect(x: 0.20, y: 0.19, width: 0.48, height: 0.74), // off-centre 6×6
        NormalizedRect(x: 0.11, y: 0.04, width: 0.78, height: 0.92), // tight 6×7
        NormalizedRect(x: 0.03, y: 0.04, width: 0.94, height: 0.92)  // tight 6×9
    ], [RGBA8TransferFunction.linearSRGB, .sRGB])
    func cameraScans(_ frame: NormalizedRect, _ transfer: RGBA8TransferFunction) {
        // Both renderers resample to 128×96 before analysis.
        let tight = frame.height > 0.90
        func scan(_ order: RGBA8RowOrder) -> FilmAnalysis {
            analyze(width: tight ? 128 : 240, height: tight ? 96 : 160, transfer: transfer, order: order) { x, y in
                if x >= frame.x, x < frame.maxX, y >= frame.y, y < frame.maxY {
                    return picture(x, y)
                }
                // A neutral holder obscures the top and bottom of the square.
                if frame.width < 0.50, y < frame.y || y >= frame.maxY { return Pixel(repeating: 8) }
                return base
            }
        }

        let bottom = scan(.bottomToTop)
        let top = scan(.topToBottom)
        for analysis in [bottom, top] {
            #expect(analysis.hasDetectedAperture)
            expectEdges(analysis.aperture, near: frame)
            #expect(analysis.filmBaseSampleCount >= 16)
            #expect(abs(analysis.filmBase.red - 0.908) < 0.005)
            #expect(abs(analysis.filmBase.green - 0.694) < 0.005)
            #expect(abs(analysis.filmBase.blue - 0.603) < 0.005)
        }
        expectEdges(top.aperture, near: bottom.aperture, tolerance: 0.000_001)
        #expect(top.confidence == bottom.confidence)
    }

    @Test("Only supplement fewer than 16 top and bottom samples with the sides")
    func sideSampleThreshold() {
        func scan(_ count: Int) -> FilmAnalysis {
            analyze { x, y in
                if insideBox(x, y) { return picture(x, y) }
                if y < 1.0 / 160, (100..<(100 + count)).contains(Int(x * 240)) { return base }
                if y < 0.12 || y >= 0.88 { return Pixel(repeating: 8) }
                return Pixel(244, 152, 95)
            }
        }
        let sufficient = scan(16)
        #expect(sufficient.hasDetectedAperture)
        #expect(sufficient.filmBaseSampleCount == 16)
        #expect(abs(sufficient.filmBase.red - 0.908) < 0.005)
        let supplemented = scan(15)
        #expect(supplemented.filmBaseSampleCount == scan(0).filmBaseSampleCount + 15)
        #expect(abs(supplemented.filmBase.red - 0.981) < 0.005)
    }

    @Test("A fallback rectangle does not turn warm scene edges into film base")
    func ignoresSidesWithoutAperture() {
        let analysis = analyze { x, _ in x < 0.02 || x > 0.98 ? base : Pixel(repeating: 55) }
        #expect(!analysis.hasDetectedAperture)
        #expect(analysis.filmBaseSampleCount == 0)
        #expect(analysis.filmBase == .fallback)
    }

    @Test("A horizon, box, neutral surround or weak edge is not a film aperture")
    func rejectsSceneEdges() {
        let horizon = analyze { _, y in y > 0.5 ? Pixel(120, 180, 242) : Pixel(20, 68, 15) }
        let darkBox = analyze { x, y in
            insideBox(x, y) ? Pixel(repeating: 15) : base
        }
        let landscape = analyze { x, y in
            if insideBox(x, y) { return picture(x, y) }
            return y > 0.5 ? Pixel(220, 162, 101) : Pixel(136, 89, 54)
        }
        let weak = analyze { x, y in insideBox(x, y) ? Pixel(202, 110, 80) : base }
        let black = analyze { x, y in insideBox(x, y) ? picture(x, y) : Pixel(repeating: 1) }
        let white = analyze { x, y in insideBox(x, y) ? picture(x, y) : Pixel(repeating: 245) }
        for analysis in [horizon, darkBox, landscape, weak, black, white] {
            #expect(!analysis.hasDetectedAperture)
            #expect(analysis.confidence < FilmFrameAnalyzer.minimumApertureConfidence)
            #expect(analysis.aperture == .nearlyFullFrame)
        }
    }

    private func insideBox(_ x: Double, _ y: Double) -> Bool {
        (0.30..<0.70).contains(x) && (0.12..<0.88).contains(y)
    }

    private func picture(_ x: Double, _ y: Double) -> Pixel {
        Pixel(UInt8(40 + 85 * x), UInt8(12 + 47 * y), UInt8(10 + 20 * (x + y)))
    }

    private func expectEdges(_ actual: NormalizedRect, near expected: NormalizedRect, tolerance: Double = 0.03) {
        #expect(abs(actual.x - expected.x) < tolerance)
        #expect(abs(actual.y - expected.y) < tolerance)
        #expect(abs(actual.maxX - expected.maxX) < tolerance)
        #expect(abs(actual.maxY - expected.maxY) < tolerance)
    }

    private func analyze(
        width: Int = 240, height: Int = 160,
        transfer: RGBA8TransferFunction = .linearSRGB, order: RGBA8RowOrder = .bottomToTop,
        pixel: (Double, Double) -> Pixel
    ) -> FilmAnalysis {
        let encoded = (0...255).map { byte -> UInt8 in
            guard transfer == .sRGB else { return UInt8(byte) }
            let linear = Double(byte) / 255
            let value = linear <= 0.003_130_8 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
            return UInt8((value * 255).rounded())
        }
        var bytes = [UInt8]()
        bytes.reserveCapacity(width * height * 4)
        for row in 0..<height {
            let y = order == .bottomToTop ? row : height - 1 - row
            for x in 0..<width {
                let rgb = pixel((Double(x) + 0.5) / Double(width), (Double(y) + 0.5) / Double(height))
                bytes.append(encoded[Int(rgb.x)])
                bytes.append(encoded[Int(rgb.y)])
                bytes.append(encoded[Int(rgb.z)])
                bytes.append(255)
            }
        }
        return FilmFrameAnalyzer.analyze(
            rgba8: bytes, width: width, height: height, transferFunction: transfer, rowOrder: order
        )
    }
}
