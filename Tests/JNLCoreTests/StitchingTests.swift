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
    /// Another film altogether.
    var paint: (@Sendable (Int, SIMD2<Double>) -> SIMD3<Double>)?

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
                    let color = (scene.paint.map { $0(number, place) } ?? scene.film(place)) * light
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
    /// Without optimisation all of it takes minutes. `scripts/test-core.sh`
    /// runs the whole set with an optimised build.
    private static let isThorough = ProcessInfo.processInfo.environment["JNL_STITCH_ALL"] != nil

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

    @Test(.enabled(if: isThorough)) func lensAndTiltOfASmallGridAreFound() throws {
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
    @Test(.enabled(if: isThorough)) func lightStaysLinearAndNoSeamShows() throws {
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

    /// The Windows decoder ends at the white of sRGB. Bright orange film base
    /// must not lose its red there.
    @Test(.enabled(if: isThorough)) func nothingIsBrighterThanTheWhiteOfSRGB() throws {
        let scene = StitchScene(geometry: .init(shots: [.init(), .init(x: 1.2)]), falloff: 0.6, exposure: [1, 1.1])
        let picture = try stitch(scene), r = picture.result
        var brightest = 0.0
        for y in stride(from: 0, to: r.height, by: 3) {
            for x in stride(from: 0, to: r.width, by: 3) { brightest = max(brightest, picture.color(x, y).max() * r.brightness) }
        }
        print("STITCH white", brightest, r.brightness)
        #expect(r.brightness < 1 && brightest > 0.8 && brightest < 1.05)
    }

    @Test(.enabled(if: isThorough)) func shotsThatDoNotFitAreRefused() throws {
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

    @Test(.enabled(if: isThorough)) func aLimitMakesThePictureSmaller() throws {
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

    private func isJoined(_ scene: StitchScene) throws -> Bool {
        try withStitchFolder { folder in
            let shots = try scene.geometry.shots.indices.map { try scene.shot($0, in: folder) }
            let found: StitchAlignment
            do {
                found = try StitchAligner(width: scene.width, height: scene.height).align(shots) { _ in }
            } catch is StitchProblem {
                return false
            }
            // Joined at the wrong place is worse than not at all.
            let result = StitchResult(width: 0, height: 0, geometry: found.geometry, residual: 0, origin: .zero, scale: 1, brightness: 1)
            #expect(placement(scene, result).worst < 0.5)
            return true
        }
    }

    /// A pair as a copy stand makes it: overlaps from 15 to 50 %, beside or
    /// below each other, turned, shaded, noisy, at another exposure.
    private func copyStandPair(_ n: Int) -> StitchScene {
        let step = 2 * (1 - (0.15 + 0.35 * Double(n) / 39)), off = 0.02 * Double(n % 5 - 2)
        let isBelow = n % 3 == 0
        let second = Placement(degrees: Double(n % 9) / 2 - 2, scale: 0.99 + 0.005 * Double(n % 5),
                               x: isBelow ? off : step, y: isBelow ? step * 2 / 3 : off)
        let tilt = SIMD2(0.002 * Double(n % 4), -0.002 * Double(n % 3))
        let geometry = StitchGeometry(tilt: tilt, distortion: 0.001 * Double(n % 5 - 2), shots: [.init(), second])
        var scene = StitchScene(geometry: geometry, exposure: [0, 0.05 * Double(n % 7 - 3)])
        scene.falloff = 0.1 * Double(n % 5)
        scene.noise = 0.002 * Double(n % 6)
        scene.grain = 0.01 + 0.01 * Double(n % 3)
        scene.seed = UInt64(n + 11)
        return scene
    }

    @Test func pairsThatFitAreJoined() throws {
        let all = Self.isThorough ? Array(0..<40) : [11]
        var refused: [Int] = []
        for n in all where try !isJoined(copyStandPair(n)) { refused.append(n) }
        print("STITCH fitting", all.count - refused.count, "of", all.count, "refused", refused)
        #expect(refused.count * 20 <= all.count)
    }

    /// Everything that looks alike on a roll without being the same film.
    @Test(arguments: isThorough ? StitchScene.Stranger.allCases : [.otherFrameWithHoles, .holesOnly]) func pairsThatDoNotFitAreRefused(_ kind: StitchScene.Stranger) throws {
        for n in Self.isThorough ? Array(0..<7) : [1] {
            let second = Placement(degrees: Double(n % 3) - 1, x: 0.9 + 0.1 * Double(n), y: 0)
            var scene = StitchScene(geometry: .init(shots: [.init(), second]), exposure: [0, 0.05 * Double(n % 3)])
            scene.falloff = 0.1 * Double(n % 4)
            scene.noise = 0.004 + 0.002 * Double(n % 4)
            scene.seed = UInt64(n + 101)
            scene.become(kind, n)
            #expect(try !isJoined(scene), "\(kind) \(n)")
        }
    }
}

extension StitchScene {
    enum Stranger: String, CaseIterable, Sendable {
        /// Another frame, also behind the same mask or with the same holes.
        case otherFrame, otherFrameBehindTheMask, otherFrameWithHoles
        /// Film without a picture.
        case holesOnly, sky, grainOnly
        /// The same scene once more, with things that moved.
        case secondExposure
    }

    mutating func become(_ kind: Stranger, _ n: Int) {
        let away = SIMD2(900 + Double(n) * 170, 700 - Double(n) * 60), holes = 31.0 + Double(n % 3) * 9
        /// Light through a row of holes near the upper and the lower edge.
        @Sendable func hole(_ p: SIMD2<Double>, _ phase: Double) -> Bool {
            let u = p.x + phase
            let x = abs(u - (u / holes).rounded() * holes)
            let y = abs(abs(p.y) - 135)
            return x < 8 && y < 11
        }
        let base = SIMD3(0.42, 0.24, 0.13), clear = SIMD3(0.9, 0.88, 0.86)
        switch kind {
        case .otherFrame:
            bend = { shot, p in shot == 0 ? p : p + away }
        case .otherFrameBehindTheMask:
            geometry.shots[1] = .init()
            let original = self
            paint = { shot, p in
                let isMask = abs(p.x) > 200 || abs(p.y) > 130
                return isMask ? base * 0.004 : original.film(shot == 0 ? p : p + away)
            }
        case .otherFrameWithHoles:
            let original = self
            paint = { shot, p in
                let phase = shot == 0 ? 0.0 : Double(n % 2) * 13
                if hole(p, phase) { return clear }
                if abs(p.y) > 118 { return base }
                return original.film(shot == 0 ? p : p + away)
            }
        case .holesOnly:
            paint = { shot, p in hole(p, shot == 0 ? 0 : Double(n) * 5) ? clear : base }
        case .sky:
            paint = { _, p in base * exp2(p.x / 900 + p.y / 1400) }
        case .grainOnly:
            paint = { shot, p in base * exp2(Self.relief(p, 2.4, UInt64(40 + shot)) * 0.5) }
        case .secondExposure:
            let original = self, step = 14.0 + Double(n) * 3
            // Two thirds of what both shots show has moved.
            paint = { shot, p in
                let hasMoved = shot == 1 && p.y > -60
                return original.film(hasMoved ? p + SIMD2(step, 0) : p)
            }
        }
    }
}
