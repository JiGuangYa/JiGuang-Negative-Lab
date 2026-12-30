import Foundation
import Testing
@testable import JNLCore

@Suite(.serialized)
struct ThreeLightTests {
    let w = 288, h = 208
    let gains = [2.0, 0.8, 1.25]

    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    /// A continuous, non-periodic texture. The dye layers disagree strongly
    /// about the colour of the scene, particularly in the middle two patches.
    private func film(_ x: Double, _ y: Double, _ c: Int) -> Double {
        if abs(y - 90) < 13 {
            if abs(x - 60) < 13 { return [0.00032, 0.0045, 0.0011][c] }
            if abs(x - 112) < 13 { return [0.75, 0.1, 0.06][c] }
            if abs(x - 164) < 13 { return [0.2, 0.53, 0.38][c] }
            if abs(x - 216) < 13 { return [1.48, 1.48, 1.48][c] }
        }
        let fine = sin(x * 0.32 + 1.8 * cos(y / 8)) + cos(y * 0.38 + 2.3 * cos(x / 12))
        let texture = 0.48 + 0.08 * fine + 0.1 * sin(0.001 * x * y) + 0.08 * sin(x / 28 - y / 12)
        return texture * [0.92, 0.41, 0.23][c] * (1 + 0.09 * sin(Double(c + 1) * x / 68))
    }

    // Ground truth maps moving pixel centres to the first shot. Deliberately
    // independent of the production transforms and resampler.
    private func point(_ x: Double, _ y: Double, _ c: Int) -> (Double, Double) {
        let angle = [0, 0.73, -0.49][c] * .pi / 180
        let dx = x - 143.5, dy = y - 103.5
        return (143.5 + cos(angle) * dx - sin(angle) * dy + [0, 3.25, -2.7][c],
                103.5 + sin(angle) * dx + cos(angle) * dy + [0, -1.8, 2.45][c])
    }

    private func plane(_ folder: URL, _ c: Int, width: Int? = nil, height: Int? = nil,
                       custom: ((Int, Int) -> Double)? = nil) throws -> SameViewPlane {
        let w = width ?? w, h = height ?? h
        let writer = try LightPlaneWriter(width: w, height: h, channel: c, file: folder.appendingPathComponent(UUID().uuidString))
        var values = [Float](repeating: 0.017, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let p = point(Double(x), Double(y), c)
                let at = 4 * (y * w + x)
                values[at + c] = Float(custom?(x, y) ?? (film(p.0, p.1, c) / gains[c]))
                values[at + 3] = 1
            }
        }
        try values.withUnsafeBufferPointer { try writer.append($0) }
        return try writer.finish()
    }

    @Test func linearSamplesAndSubpixelGeometry() throws {
        try withFolder { folder in
            let planes = try (0..<3).map { try plane(folder, $0) }
            let file = folder.appendingPathComponent("combined.tif")
            let result = try ThreeLightNegative.write(planes, gains: gains, to: file)
            let registration = result.registration
            var worst = 0.0
            for i in 0..<3 {
                for x in [0.0, 143.5, 287] {
                    for y in [0.0, 103.5, 207] {
                        let truePoint = point(x, y, i)
                        let p = registration.source(i, x: truePoint.0, y: truePoint.1)
                        worst = max(worst, hypot(p.x - x, p.y - y))
                    }
                }
            }
            #expect(worst < 0.22)
            let width = registration.width, height = registration.height
            #expect((275...281).contains(width) && (194...202).contains(height))
            #expect(abs(result.scale - 1 / 1.48) < 0.0001)
            for i in 0..<3 {
                for x in [registration.left, registration.left + width - 1] {
                    for y in [registration.top, registration.top + height - 1] {
                        let p = registration.source(i, x: Double(x), y: Double(y))
                        #expect((0...287.0).contains(p.x) && (0...207.0).contains(p.y))
                    }
                }
            }
            let bytes = try Data(contentsOf: file)
            func u16(_ p: Int) -> Int { Int(bytes[p]) + Int(bytes[p + 1]) * 256 }
            func u32(_ p: Int) -> Int { u16(p) + u16(p + 2) * 65536 }
            #expect(u32(0) == 0x2a4949)
            let ifd = u32(4)
            var entries: [Int: Int] = [:]
            for index in 0..<u16(ifd) {
                let p = ifd + 2 + 12 * index
                entries[u16(p)] = u32(p + 8)
            }
            #expect(entries[256] == width && entries[257] == height && entries[274] == 1)
            let bits = try #require(entries[258])
            let sampleBits: [Int] = [u16(bits), u16(bits + 2), u16(bits + 4)]
            #expect(sampleBits == [16, 16, 16])
            let profile = try #require(entries[34675])
            func big(_ n: Int) -> Int { (0..<4).reduce(0) { $0 * 256 + Int(bytes[profile + n + $1]) } }
            #expect(big(36) == 0x61637370)
            var tags: [String: Int] = [:]
            for i in 0..<big(128) {
                let p = 132 + i * 12
                tags[String(decoding: bytes[(profile + p)..<(profile + p + 4)], as: UTF8.self)] = big(p + 4)
            }
            for key in ["rTRC", "gTRC", "bTRC"] {
                let tag = try #require(tags[key])
                #expect(big(tag) == 0x63757276 && big(tag + 8) == 0)
            }
            for (key, y) in [("rXYZ", 0.2225), ("gXYZ", 0.71688), ("bXYZ", 0.06062)] {
                let tag = try #require(tags[key])
                #expect(abs(Double(big(tag + 12)) / 65536 - y) < 0.00002)
            }
            let strips = try #require(entries[273]), rows = try #require(entries[278])
            var error = 0.0
            for x in [60, 112, 164, 216] {
                for c in 0..<3 {
                    let y = 90 - registration.top
                    let offset = u32(strips + 4 * (y / rows)) + 6 * (width * (y % rows) + x - registration.left)
                    let sample = Double(u16(offset + c * 2)) / 65535
                    error = max(error, abs(sample - film(Double(x), 90, c) / 1.48))
                }
            }
            #expect(error < 0.000009)
            print("RGB control points max error \(worst) px, \(width)x\(height), linear 16-bit patch max error \(error), scale \(result.scale)")
        }
    }

    @Test func cancellationWithinRegistrationAndExclusiveOutput() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = try plane(folder, 0), second = try plane(folder, 1)
        let cancelled = Task {
            try SameViewRegistration.align([first, second, first]) { progress in
                if progress >= 0.5 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await cancelled.value
            Issue.record("A cancelled alignment returned a result")
        } catch is CancellationError {}
        let target = folder.appendingPathComponent("existing.tif")
        let original = Data([1, 2, 3])
        try original.write(to: target)
        #expect(throws: (any Error).self) { try LinearTIFF(width: 5, height: 5, file: target, linearSRGB: true, exclusive: true) }
        #expect(try Data(contentsOf: target) == original)
    }

    @Test func clippingCutoffIsChannelSpecificAndMeasuredInTheInterior() throws {
        try withFolder { folder in
            // A 200×160 frame has 160×128 = 20,480 interior samples.
            let w = 200, h = 160
            func write(_ clipped: Int, bit: UInt8?, peg: Float = 1) throws -> SameViewPlane {
                let file = folder.appendingPathComponent(UUID().uuidString)
                let writer = try LightPlaneWriter(width: w, height: h, channel: 1, file: file)
                var rgba = [Float](repeating: 0.35, count: 4 * w * h)
                var mask = [UInt8](repeating: 0, count: w * h)
                for n in 0..<clipped {
                    let pixel = (16 + n / 160) * w + 20 + n % 160
                    if let bit { mask[pixel] = bit }
                    rgba[4 * pixel + 1] = peg
                }
                try rgba.withUnsafeBufferPointer { try writer.append($0, sensorMask: bit == nil ? nil : mask[...]) }
                return try writer.finish()
            }
            let below = try write(204, bit: nil)
            #expect(below.peak == 1)
            #expect(throws: SameViewProblem.clipped) { try write(205, bit: nil) }
            #expect(throws: SameViewProblem.clipped) { try write(205, bit: nil, peg: 0) }
            #expect(throws: SameViewProblem.clipped) { try write(205, bit: 2, peg: 1.7) }
            let otherLight = try write(205, bit: 1, peg: 1.7)
            #expect(otherLight.peak > 1.6)
            print("RGB clipping 204/20480 accepted, 205/20480 refused for selected channel only")
        }
    }

    @Test func rejectsIncompleteWeakWrongMovedAndClippedInputs() throws {
        try withFolder { folder in
            let one = try plane(folder, 0)
            let file = folder.appendingPathComponent("none.tif")
            #expect(throws: SameViewProblem.size) { try plane(folder, 1, width: 65) }
            #expect(throws: SameViewProblem.size) { try SameViewRegistration.align([one, plane(folder, 1, height: 210)]) }
            #expect(throws: SameViewProblem.count) { try ThreeLightNegative.write([one, one], gains: gains, to: file) }
            #expect(throws: SameViewProblem.calibration) { try ThreeLightNegative.write([one, one, one], gains: [1, 0, 1], to: file) }
            #expect(throws: SameViewProblem.clipped) { try plane(folder, 1) { x, _ in x < 115 ? 1 : 0.6 } }
            #expect(throws: SameViewProblem.signal) { try plane(folder, 2) { _, _ in 0 } }
            #expect(throws: SameViewProblem.signal) { try plane(folder, 2) { _, _ in 0.2 } }
            let writer = try LightPlaneWriter(width: w, height: h, channel: 0, file: folder.appendingPathComponent("part"))
            #expect(throws: SameViewProblem.partial) { try writer.finish() }
            let unrelated = try plane(folder, 1) { x, y in self.film(Double(y + 311), Double(x), 2) }
            let moved = try plane(folder, 2) { x, y in self.film(Double(x + 24), Double(y), 0) }
            for other in [unrelated, moved] {
                #expect(throws: SameViewProblem.self) { try SameViewRegistration.align([one, other]) }
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
        }
    }
}
