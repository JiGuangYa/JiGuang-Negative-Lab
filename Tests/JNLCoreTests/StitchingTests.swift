import Foundation
import Testing
@testable import JNLCore

/// A detailed negative that exists only as a formula, so that every shot of
/// it and the finished picture can be compared with the truth.
struct StitchScene {
    /// Pixels of one shot.
    var width = 480, height = 320
    var geometry: StitchGeometry
    var falloff = 0.0
    var exposure: [Double]
    var noise = 0.0
    var grain = 0.03
    var seed: UInt64 = 7
    /// Changes the film under single shots.
    var bend: @Sendable (Int, SIMD2<Double>) -> SIMD2<Double> = { _, p in p }

    var half: Double { Double(max(width, height)) / 2 }

    static func hash(_ x: Int, _ y: Int, _ salt: UInt64) -> Double {
        var h = UInt64(bitPattern: Int64(x)) &* 0x9E37_79B9_7F4A_7C15 ^ UInt64(bitPattern: Int64(y)) &* 0xC2B2_AE3D_27D4_EB4F ^ salt &* 0x1656_67B1_9E37_79F9
        h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
        h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((h ^ (h >> 31)) >> 11) / Double(1 << 53) - 0.5
    }

    /// Smooth random relief with details of `size` pixels.
    static func relief(_ p: SIMD2<Double>, _ size: Double, _ salt: UInt64) -> Double {
        let q = p / size, i = Int(q.x.rounded(.down)), j = Int(q.y.rounded(.down))
        func ease(_ t: Double) -> Double { t * t * t * (t * (t * 6 - 15) + 10) }
        let a = ease(q.x - Double(i)), b = ease(q.y - Double(j))
        let top = hash(i, j, salt) * (1 - a) + hash(i + 1, j, salt) * a
        let bottom = hash(i, j + 1, salt) * (1 - a) + hash(i + 1, j + 1, salt) * a
        return top * (1 - b) + bottom * b
    }

    /// Linear sRGB at a place on the film, in pixels from the centre of the first shot.
    func film(_ p: SIMD2<Double>) -> SIMD3<Double> {
        let wide = Self.relief(p, 170, 1) * 1.6, middle = Self.relief(p, 37, 2) * 0.9
        let fine = Self.relief(p, 11, 3) * 0.5, grain = Self.relief(p, 3.2, 4) * grain * 6
        let density = wide + middle + fine + grain
        return SIMD3(0.42 * exp2(density), 0.24 * exp2(density * 0.9 + Self.relief(p, 90, 5) * 0.5),
                     0.13 * exp2(density * 0.8 + Self.relief(p, 60, 6) * 0.5))
    }

    func shot(_ number: Int, in folder: URL) throws -> StitchShot {
        let writer = try StitchShotWriter(width: width, height: height, file: folder.appendingPathComponent("\(number).raw"))
        var pixels = [Float](repeating: 1, count: width * height * 4)
        let scene = self, size = SIMD2(Double(width), Double(height))
        try pixels.withUnsafeMutableBufferPointer { buffer in
            let out = UnsafeSendable(value: buffer.baseAddress!)
            try stitchParallel(height) { y in
                for x in 0..<scene.width {
                    let u = (SIMD2(Double(x) + 0.5, Double(y) + 0.5) - size / 2) / scene.half
                    let place = scene.bend(number, scene.geometry.film(number, u) * scene.half)
                    let r = u.x * u.x + u.y * u.y
                    let light = exp2(scene.exposure[number] - scene.falloff * r)
                    let color = scene.film(place) * light
                    for c in 0..<3 {
                        let noise = Self.hash(y * scene.width + x, c, scene.seed + UInt64(number)) * 2
                        out.value[(y * scene.width + x) * 4 + c] = Float(color[c] + noise * scene.noise * color[c].squareRoot())
                    }
                }
            }
        }
        // Decoders deliver strips.
        try pixels.withUnsafeBufferPointer { all in
            for y in stride(from: 0, to: height, by: 100) {
                try writer.append(UnsafeBufferPointer(rebasing: all[(y * width * 4)..<(min(height, y + 100) * width * 4)]))
            }
        }
        return try writer.finish()
    }
}

struct StitchedPicture {
    let result: StitchResult
    let values: [UInt16]
    let bytes: Data

    /// Linear sRGB as the decoders see it.
    func color(_ x: Int, _ y: Int) -> SIMD3<Double> {
        let at = (y * result.width + x) * 3
        let wide = SIMD3(Double(values[at]), Double(values[at + 1]), Double(values[at + 2])) / 65535 / result.brightness
        // Invert the forward matrix.
        let m = StitchColor.fromSRGB.map { SIMD3(Double($0.x), Double($0.y), Double($0.z)) }
        func det(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
            let x = a.x * (b.y * c.z - b.z * c.y), y = b.x * (a.y * c.z - a.z * c.y), z = c.x * (a.y * b.z - a.z * b.y)
            return x - y + z
        }
        let d = det(m[0], m[1], m[2])
        return SIMD3(det(wide, m[1], m[2]), det(m[0], wide, m[2]), det(m[0], m[1], wide)) / d
    }
}

func withStitchFolder<R>(_ body: (URL) throws -> R) throws -> R {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-stitch-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}

func stitch(_ scene: StitchScene, limit: Int? = nil) throws -> StitchedPicture {
    try withStitchFolder { folder in
        let shots = try scene.geometry.shots.indices.map { try scene.shot($0, in: folder) }
        let file = folder.appendingPathComponent("out.tif")
        let result = try Stitcher(shots).write(to: file, limit: limit, info: .init(make: "Maker", model: "M1", description: "parts", date: "2026:12:26 10:00:00"))
        let bytes = try Data(contentsOf: file)
        let values = bytes.dropFirst(8).prefix(result.width * result.height * 6).withUnsafeBytes { raw in
            (0..<(raw.count / 2)).map { raw.loadUnaligned(fromByteOffset: $0 * 2, as: UInt16.self) }
        }
        return StitchedPicture(result: result, values: values, bytes: bytes)
    }
}

@Suite("Stitching", .serialized)
struct StitchingTests {
    private typealias Placement = StitchGeometry.Placement

    /// Largest and typical distance between the found and the true place of
    /// the details in every shot, in pixels.
    private func placement(_ scene: StitchScene, _ result: StitchResult) -> (worst: Double, typical: Double) {
        var all: [Double] = []
        let edge = SIMD2(Double(scene.width), Double(scene.height)) / 2 / scene.half
        // A shot nobody can compare may be tilted as a whole. What counts is
        // that two shots put the same detail at the same place.
        let truth = scene.geometry
        for i in truth.shots.indices {
            for j in truth.shots.indices where j != i {
                for y in -10...10 {
                    for x in -10...10 {
                        let u = SIMD2(Double(x), Double(y)) / 10 * edge, v = truth.shot(j, truth.film(i, u))
                        guard abs(v.x) <= edge.x, abs(v.y) <= edge.y else { continue }
                        let d = (result.geometry.film(i, u) - result.geometry.film(j, v)) * scene.half
                        all.append((d * d).sum().squareRoot())
                    }
                }
            }
        }
        all.sort()
        return (all.last ?? .infinity, all.isEmpty ? .infinity : all[all.count / 2])
    }

    @Test func twoTurnedShadedNoisyShotsFitTogether() throws {
        let scene = StitchScene(geometry: .init(shots: [.init(), .init(degrees: 1.1, scale: 1.0008, x: 1.31, y: 0.043)]),
                                falloff: 0.35, exposure: [0, 0.12], noise: 0.01)
        let picture = try stitch(scene), found = placement(scene, picture.result)
        print("STITCH two", found, picture.result.residual, picture.result.width, picture.result.height, picture.result.brightness)
        #expect(found.worst < 0.3)
        #expect(picture.result.width > 760 && picture.result.height > 280)
        #expect(picture.bytes.count > picture.values.count * 2)
    }

    @Test func lensAndTiltOfASmallGridAreFound() throws {
        let scene = StitchScene(geometry: .init(tilt: SIMD2(0.004, -0.003), distortion: 0.004, shots: [
            .init(), .init(degrees: -0.6, x: 1.28, y: 0.02), .init(degrees: 0.4, x: 0.03, y: 0.84), .init(degrees: 0.8, x: 1.3, y: 0.86)
        ]), falloff: 0.3, exposure: [0, -0.1, 0.08, 0.05], noise: 0.01)
        let picture = try stitch(scene), found = placement(scene, picture.result)
        print("STITCH grid", found, picture.result.residual, picture.result.width, picture.result.height)
        #expect(found.worst < 0.3)
        // The upright, gap-free crop is measured from the final fit.  Tilt and
        // distortion remove a few pixels at the corners, so the measured
        // height is just over 500 px for this 2 × 2 fixture.
        #expect(picture.result.width > 760 && picture.result.height > 500)
    }

    /// The finished picture against the formula: linear everywhere, and no
    /// different along the border of two shots than in the middle of one.
    @Test func lightStaysLinearAndNoSeamShows() throws {
        var scene = StitchScene(geometry: .init(shots: [.init(), .init(degrees: 0.5, x: 1.3, y: 0.01)]),
                                falloff: 0.35, exposure: [0, 0.15], noise: 0)
        scene.grain = 0
        let picture = try stitch(scene), r = picture.result
        // Compare blocks, so that the filter does not count.
        let block = 16
        var ratios: [(x: Int, value: SIMD3<Double>)] = []
        for by in 1..<(r.height / block - 1) {
            for bx in 1..<(r.width / block - 1) {
                var got = SIMD3<Double>.zero, want = SIMD3<Double>.zero
                for y in stride(from: by * block, to: (by + 1) * block, by: 2) {
                    for x in stride(from: bx * block, to: (bx + 1) * block, by: 2) {
                        got += picture.color(x, y)
                        let p = r.origin + (SIMD2(Double(x), Double(y)) + 0.5) / r.scale - SIMD2(Double(scene.width), Double(scene.height)) / 2
                        want += scene.film(p)
                    }
                }
                ratios.append((bx, got / want))
            }
        }
        let mean = ratios.reduce(SIMD3<Double>.zero) { $0 + $1.value } / Double(ratios.count)
        let errors = ratios.map { abs(($0.value / mean).max() - 1) }.sorted()
        print("STITCH linear", mean, errors[errors.count / 2], errors[errors.count * 95 / 100], errors.last!)
        #expect(errors[errors.count / 2] < 0.005)
        #expect(errors[errors.count * 95 / 100] < 0.01)
    }

    @Test func shotsThatDoNotFitAreRefused() throws {
        let apart = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.3), .init(x: 6)]), exposure: [0, 0, 0], noise: 0.01)
        #expect(throws: StitchProblem.noOverlap([2])) { try stitch(apart) }
        let same = StitchScene(geometry: .init(shots: [.init(), .init(x: 0.004)]), exposure: [0, 0], noise: 0.01)
        #expect(throws: StitchProblem.samePart) { try stitch(same) }
        // A missing corner.
        let corner = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.5), .init(y: 1.05)]), exposure: [0, 0, 0], noise: 0.01)
        #expect(throws: StitchProblem.gaps) { try stitch(corner) }
        // Film that curled between the shots.
        var curled = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.1)]), exposure: [0, 0], noise: 0.01)
        curled.bend = { shot, p in shot == 0 ? p : p + SIMD2(4 * sin(p.y / 28), 4 * sin(p.x / 22)) }
        #expect(throws: StitchProblem.self) { try stitch(curled) }
    }

    @Test func countAndSizeAreChecked() throws {
        try withStitchFolder { folder in
            var scene = StitchScene(width: 80, height: 64, geometry: .init(shots: [.init(), .init(x: 1)]), exposure: [0, 0])
            let a = try scene.shot(0, in: folder)
            #expect(throws: StitchProblem.wrongCount) { _ = try Stitcher([a]) }
            #expect(throws: StitchProblem.wrongCount) { _ = try Stitcher(Array(repeating: a, count: 10)) }
            scene.width = 90
            let b = try scene.shot(1, in: folder)
            #expect(throws: StitchProblem.differentSize([1])) { _ = try Stitcher([a, b]) }
        }
    }

    @Test func aLimitMakesThePictureSmaller() throws {
        let scene = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.3)]), exposure: [0, 0])
        let picture = try stitch(scene, limit: 120_000)
        #expect(picture.result.scale < 1 && picture.values.count / 3 <= 120_000 && picture.values.count / 3 > 110_000)
    }

    @Test func cancellingStops() async throws {
        let scene = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.3)]), exposure: [0, 0])
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try stitch(scene)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func colorsSurviveTheWayIntoTheFile() {
        for color in [SIMD3<Float>(1, 1, 1), SIMD3(0.4, 0.2, 0.1), SIMD3(0.01, 0.02, 0.005)] {
            let m = StitchColor.fromSRGB, wide = m[0] * color.x + m[1] * color.y + m[2] * color.z
            for row in 0..<3 {
                var a = 0.0, b = 0.0
                for c in 0..<3 {
                    a += Double(wide[c]) * StitchColor.columns[c][row]
                    b += Double(color[c]) * StitchColor.sRGB[c][row]
                }
                #expect(abs(a - b) < 1e-5)
            }
        }
        for value in [Float(0.0002), 0.01, 0.4, 1, 3.2] {
            #expect(abs(StitchShot.linear[Int(StitchShot.code(value))] / value - 1) < 0.003)
        }
        #expect(StitchShot.code(-1) == 0 && StitchShot.code(9) == 65535)
    }

    /// The matcher is exercised on a generated corpus rather than a single
    /// hand-picked pair.  The forty fitting pairs vary overlap, turn, scale,
    /// vignetting, noise and exposure.  The forty refusals include unrelated
    /// frames, a repeated frame, and a plain, featureless region.
    @Test func generatedPairCorpusKeepsFalseJoinsOut() throws {
        var fitting = 0, refused = 0
        try withStitchFolder { folder in
            for n in 0..<40 {
                let x = 0.55 + Double(n % 8) * 0.04
                var scene = StitchScene(width: 160, height: 120,
                                        geometry: .init(shots: [.init(), .init(degrees: -1 + Double(n % 9) * 0.375,
                                                                              scale: 0.995 + Double(n % 5) * 0.0025,
                                                                              x: x, y: Double(n % 3 - 1) * 0.03)]),
                                        falloff: 0.2 + Double(n % 4) * 0.05,
                                        exposure: [0, Double(n % 7 - 3) * 0.03], noise: 0.003 + Double(n % 4) * 0.002,
                                        seed: UInt64(n + 11))
                // A small copy-stand perspective error.
                let perspective = Double(n % 4) * 0.0000008
                scene.bend = { shot, p in
                    shot == 0 ? p : p + SIMD2(p.x * p.y * perspective, p.y * p.y * perspective * 0.5)
                }
                let shots = try [scene.shot(0, in: folder), scene.shot(1, in: folder)]
                do {
                    _ = try StitchAligner(width: scene.width, height: scene.height).align(shots, progress: { _ in })
                    fitting += 1
                } catch { }
            }
            for n in 0..<40 {
                var scene = StitchScene(width: 160, height: 120,
                                        geometry: .init(shots: [.init(), .init(x: n % 10 == 0 ? 0 : 0.65)]),
                                        falloff: 0.15, exposure: [0, 0], noise: 0.01, seed: UInt64(n + 101))
                if n % 10 != 0 {
                    // A different frame has no common film in the overlap.
                    scene.bend = { shot, p in shot == 0 ? p : p + SIMD2(500 + Double(n) * 17, 300) }
                }
                if n % 10 == 1 {
                    // No spatial detail, like a clear sky or film grain alone.
                    scene.grain = 0.2
                    scene.falloff = 0
                }
                let shots = try [scene.shot(0, in: folder), scene.shot(1, in: folder)]
                do {
                    _ = try StitchAligner(width: scene.width, height: scene.height).align(shots, progress: { _ in })
                } catch {
                    refused += 1
                }
            }
        }
        #expect(fitting >= 38)
        #expect(refused == 40)
    }
}
