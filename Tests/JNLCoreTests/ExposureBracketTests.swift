import Foundation
import Testing
@testable import JNLCore

@Suite("Exposure bracket negative")
struct ExposureBracketTests {
    @Test("two and three inputs register in either order and recover exposure ratios")
    func ratiosAndOrder() throws {
        let truth = synthetic(width: 160, height: 128)
        let dark = scale(truth, 0.25)
        let bright = scale(truth, 4.0, clip: 1.35)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = try ExposureBracketShot(width: 160, height: 128, values: dark, clippedFraction: 0)
        let b = try ExposureBracketShot(width: 160, height: 128, values: truth, clippedFraction: 0)
        let c = try ExposureBracketShot(width: 160, height: 128, values: bright, clippedFraction: 0.03)
        let one = try ExposureBracketNegative.write([a, b], to: folder.appendingPathComponent("two.tif"))
        #expect(one.measurements.count == 2)
        #expect(abs(one.measurements[1].exposureEV - 2) < 0.2)
        #expect(one.retainedFraction > 0.5)
        let three = try ExposureBracketNegative.write([c, b, a], to: folder.appendingPathComponent("three.tif"))
        #expect(three.measurements.count == 3)
        #expect(three.measurements[1].exposureEV < -1.5)
        #expect(three.measurements[2].exposureEV < -3.5)
        #expect(three.retainedFraction > 0.5)
        let output = try Data(contentsOf: folder.appendingPathComponent("three.tif"))
        #expect(output.prefix(4) == Data([73, 73, 42, 0]))
        let directory = Int(output[4]) | Int(output[5]) << 8 | Int(output[6]) << 16 | Int(output[7]) << 24
        #expect(directory > 8 && directory + 2 + 12 <= output.count)
        print("BRACKET_MEASUREMENTS twoEV=\(one.measurements.map(\.exposureEV)) threeEV=\(three.measurements.map(\.exposureEV)) retained=\(three.retainedFraction)")
    }

    @Test("unrelated and locally moved captures are refused before publication")
    func movementAndUnrelated() throws {
        let truth = synthetic(width: 160, height: 128)
        let movedValues = shifted(truth, width: 160, height: 128, dx: 26, dy: 0)
        let unrelatedValues = synthetic(width: 160, height: 128).reversed()
        let first = try ExposureBracketShot(width: 160, height: 128, values: truth)
        let moved = try ExposureBracketShot(width: 160, height: 128, values: movedValues)
        let unrelated = try ExposureBracketShot(width: 160, height: 128, values: Array(unrelatedValues))
        let movedFile = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-moved-\(UUID().uuidString).tif")
        let unrelatedFile = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-unrelated-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: movedFile); try? FileManager.default.removeItem(at: unrelatedFile) }
        #expect(throws: (any Error).self) { try ExposureBracketNegative.write([first, moved], to: movedFile) }
        #expect(throws: (any Error).self) { try ExposureBracketNegative.write([first, unrelated], to: unrelatedFile) }
    }

    @Test("same exposure is refused before publishing a file")
    func sameExposure() throws {
        let values = synthetic(width: 160, height: 128)
        let first = try ExposureBracketShot(width: 160, height: 128, values: values)
        let second = try ExposureBracketShot(width: 160, height: 128, values: values.map { $0 * 1.01 })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-refuse-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(throws: ExposureBracketProblem.sameExposure) {
            try ExposureBracketNegative.write([first, second], to: file)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test("zero-shift merge preserves the final row and column")
    func boundaryPixelsArePreserved() throws {
        let w = 160, h = 128
        let truth = synthetic(width: w, height: h)
        let dark = scale(truth, 0.25)
        let a = try ExposureBracketShot(width: w, height: h, values: dark)
        let b = try ExposureBracketShot(width: w, height: h, values: truth)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-edge-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try ExposureBracketNegative.write([a, b], to: file)
        #expect(result.registration.width == w && result.registration.height == h)
        let pixels = try readRGB16(file, width: w, height: h)
        let factor = Float(result.scale * 65535)
        for y in [0, h / 2, h - 1] {
            let at = (y * w + (w - 1)) * 3
            let expected = UInt16((dark[at] * factor).rounded())
            #expect(abs(Int(pixels[at]) - Int(expected)) <= 200, "right edge y=\(y) got \(pixels[at]) expected \(expected)")
        }
        for x in [0, w / 2, w - 1] {
            let at = ((h - 1) * w + x) * 3
            let expected = UInt16((dark[at] * factor).rounded())
            #expect(abs(Int(pixels[at]) - Int(expected)) <= 200, "bottom edge x=\(x) got \(pixels[at]) expected \(expected)")
        }
    }

    @Test("three-shot and single-channel clipped highlights recover unclipped radiance")
    func recoversClippedHighlights() throws {
        let w = 160, h = 128
        var scene = scale(synthetic(width: w, height: h), 0.35)
        for y in 48..<80 {
            for x in 64..<96 {
                let at = (y * w + x) * 3
                scene[at] = 2.0; scene[at + 1] = 2.0; scene[at + 2] = 2.0
            }
            for x in 20..<48 {
                let at = (y * w + x) * 3
                scene[at] = 1.3; scene[at + 1] = 0.45; scene[at + 2] = 0.18
            }
        }
        let mid = try ExposureBracketShot(width: w, height: h, values: scale(scene, 1.0, clip: 1.0), clippedFraction: 0.08)
        let bright = try ExposureBracketShot(width: w, height: h, values: scale(scene, 2.0, clip: 1.0), clippedFraction: 0.12)
        let dark = try ExposureBracketShot(width: w, height: h, values: scale(scene, 0.25, clip: 1.0), clippedFraction: 0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-hl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let threeFile = folder.appendingPathComponent("three.tif")
        let three = try ExposureBracketNegative.write([mid, bright, dark], to: threeFile)
        let threePixels = try readRGB16(threeFile, width: w, height: h)
        let centerAt = (64 * w + 80) * 3
        let threeCenterR = Double(threePixels[centerAt]) / (three.scale * 65535)
        #expect(abs(threeCenterR - 2.0) < 0.05, "3-shot highlight got \(threeCenterR) expected 2.0")

        let orangeAt = (64 * w + 34) * 3
        let threeOrangeR = Double(threePixels[orangeAt]) / (three.scale * 65535)
        #expect(abs(threeOrangeR - 1.3) < 0.05, "3-shot single-channel red got \(threeOrangeR) expected 1.3")

        let twoFile = folder.appendingPathComponent("two.tif")
        let two = try ExposureBracketNegative.write([mid, dark], to: twoFile)
        let twoPixels = try readRGB16(twoFile, width: w, height: h)
        let twoOrangeR = Double(twoPixels[orangeAt]) / (two.scale * 65535)
        #expect(abs(twoOrangeR - 1.3) < 0.05, "2-shot single-channel red got \(twoOrangeR) expected 1.3")
    }

    @Test("progress is monotonic across alignment, scan and streamed output")
    func progressIsMonotonic() throws {
        let w = 160, h = 128
        let truth = synthetic(width: w, height: h)
        let dark = scale(truth, 0.25)
        let a = try ExposureBracketShot(width: w, height: h, values: dark)
        let b = try ExposureBracketShot(width: w, height: h, values: truth)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-prog-\(UUID().uuidString).tif")
        defer { try? FileManager.default.removeItem(at: file) }
        var steps = [Double]()
        _ = try ExposureBracketNegative.write([a, b], to: file, progress: { steps.append($0) })
        #expect(steps.count >= 4)
        #expect(steps.first ?? -1 >= 0 && steps.last ?? 0 >= 0.99)
        for i in 1..<steps.count {
            #expect(steps[i] >= steps[i - 1], "progress regressed from \(steps[i - 1]) to \(steps[i]) at index \(i)")
        }
    }

    @Test("parallel strip merge is deterministic across partial strips and stops on cancellation")
    func parallelDeterminismAndCancellation() async throws {
        let w = 160, h = 130
        var scene = scale(synthetic(width: w, height: h), 0.35)
        for y in 48..<80 {
            for x in 64..<96 {
                let at = (y * w + x) * 3
                scene[at] = 2.0; scene[at + 1] = 2.0; scene[at + 2] = 2.0
            }
        }
        let mid = try ExposureBracketShot(width: w, height: h, values: scale(scene, 1.0, clip: 1.0), clippedFraction: 0.08)
        let bright = try ExposureBracketShot(width: w, height: h, values: scale(scene, 2.0, clip: 1.0), clippedFraction: 0.12)
        let dark = try ExposureBracketShot(width: w, height: h, values: scale(scene, 0.25, clip: 1.0), clippedFraction: 0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-bracket-det-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }

        let a = folder.appendingPathComponent("a.tif"), b = folder.appendingPathComponent("b.tif")
        _ = try ExposureBracketNegative.write([mid, bright, dark], to: a)
        _ = try ExposureBracketNegative.write([mid, bright, dark], to: b)
        #expect(try Data(contentsOf: a) == Data(contentsOf: b))

        let c = folder.appendingPathComponent("cancelled.tif")
        let task = Task.detached {
            try ExposureBracketNegative.write([mid, dark], to: c, progress: { step in
                if step >= 0.35 { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    private func readRGB16(_ file: URL, width: Int, height: Int) throws -> [UInt16] {
        let data = try Data(contentsOf: file)
        try #require(data.count >= 8 + width * height * 6)
        return (0..<(width * height * 3)).map { i in
            let p = 8 + i * 2
            return UInt16(data[p]) | (UInt16(data[p + 1]) << 8)
        }
    }

    private func synthetic(width: Int, height: Int) -> [Float] {
        var values = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let fx = Double(x) / Double(width - 1), fy = Double(y) / Double(height - 1)
                let detail = 0.06 * (sin(Double(x) * 0.32 + 1.8 * cos(Double(y) / 8))
                    + cos(Double(y) * 0.38 + 2.3 * cos(Double(x) / 12)))
                    + 0.04 * sin(0.001 * Double(x * y)) + 0.03 * sin(Double(x) / 28 - Double(y) / 12)
                let at = (y * width + x) * 3
                values[at] = Float((0.25 + 0.55 * fx + 0.1 * fy + detail) * 0.9)
                values[at + 1] = Float((0.20 + 0.15 * fx + 0.62 * fy + detail * 0.7) * 0.7)
                values[at + 2] = Float((0.12 + 0.31 * fx + 0.28 * fy + detail * 0.4) * 0.5)
            }
        }
        return values
    }

    private func shifted(_ image: [Float], width: Int, height: Int, dx: Int, dy: Int) -> [Float] {
        var output = [Float](repeating: 0, count: image.count)
        for y in 0..<height {
            for x in 0..<width {
                let sx = min(width - 1, max(0, x + dx)), sy = min(height - 1, max(0, y + dy))
                let source = (sy * width + sx) * 3, target = (y * width + x) * 3
                output[target] = image[source]; output[target + 1] = image[source + 1]; output[target + 2] = image[source + 2]
            }
        }
        return output
    }

    private func scale(_ image: [Float], _ factor: Float, clip: Float? = nil) -> [Float] {
        image.map { value in
            let scaled = value * factor
            return clip.map { min($0, scaled) } ?? scaled
        }
    }
}
