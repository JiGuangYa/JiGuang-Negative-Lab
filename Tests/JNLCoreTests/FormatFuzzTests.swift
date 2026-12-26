import Foundation
import JNLCore
import Testing

/// Deterministic, structure-aware mutations keep the normal suite quick while
/// exercising the file readers with the same bytes on every platform.
@Suite("JNLCore deterministic format fuzzing")
struct FormatFuzzTests {
    private struct Generator {
        var state: UInt64

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }

        mutating func index(_ count: Int) -> Int {
            Int(next() % UInt64(max(1, count)))
        }
    }

    private var iterations: Int {
        let value = Int(ProcessInfo.processInfo.environment["JNL_FUZZ_ITERATIONS"] ?? "512") ?? 512
        return min(max(value, 1), 100_000)
    }

    @Test("Portable pixmap mutations never escape as an unexpected error")
    func portablePixmapMutations() throws {
        var pixels = [UInt8]()
        pixels.reserveCapacity(8 * 5 * 4)
        for index in 0..<(8 * 5 * 4) {
            let channel = index % 4
            let pixel = index / 4
            let value: UInt8
            switch channel {
            case 0: value = UInt8(pixel)
            case 1: value = UInt8(pixel * 3)
            case 2: value = UInt8(255 - pixel)
            default: value = 255
            }
            pixels.append(value)
        }
        let source = try RGBA8Image(
            width: 8,
            height: 5,
            pixels: pixels
        )
        let fixture = PortablePixmap.encode(source)
        var generator = Generator(state: 0x5049_584D_4150_0001)

        for _ in 0..<iterations {
            let mutated = mutate(fixture, using: &generator)
            do {
                let decoded = try PortablePixmap.decode(mutated)
                #expect(decoded.width > 0)
                #expect(decoded.height > 0)
                #expect(decoded.pixels.count == decoded.width * decoded.height * 4)
            } catch let error as PortablePixmapError {
                _ = error
            } catch {
                Issue.record("PortablePixmap leaked an unexpected error: \(error)")
            }
        }
    }

    @Test("Cube LUT mutations either reject or preserve finite grids")
    func cubeLUTMutations() throws {
        let fixture = Data("""
        TITLE "Identity"
        LUT_3D_SIZE 2
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """.utf8)
        var generator = Generator(state: 0x4355_4245_0000_0001)

        for _ in 0..<iterations {
            do {
                let cube = try CubeLUT.parse(data: mutate(fixture, using: &generator))
                #expect((2...65).contains(cube.size))
                #expect(cube.values.count == cube.size * cube.size * cube.size)
                #expect(cube.values.allSatisfy { $0.red.isFinite && $0.green.isFinite && $0.blue.isFinite })
                let sample = cube.sample(RGBValue(red: 0.37, green: 0.61, blue: 0.19))
                #expect(sample.red.isFinite && sample.green.isFinite && sample.blue.isFinite)
            } catch let error as CubeLUT.ParseError {
                _ = error
            } catch {
                Issue.record("CubeLUT leaked an unexpected error: \(error)")
            }
        }
    }

    @Test("Shared recipe mutations never crash the envelope reader")
    func sharedRecipeMutations() throws {
        let recipe = SharedRecipe(
            name: "A recipe",
            note: "A note",
            filmStock: "Stock",
            colorLookFilename: "look.cube",
            adjustments: FilmAdjustments(exposure: 0.75, contrast: -0.2, gamma: 1.4)
        )
        let fixture = Data("prefix \(recipe.link) suffix".utf8)
        var generator = Generator(state: 0x5245_4349_5045_0001)

        for _ in 0..<iterations {
            do {
                let decoded = try SharedRecipe(file: mutate(fixture, using: &generator))
                #expect(decoded.name.utf8.count <= 120)
                #expect(decoded.note.utf8.count <= 240)
                #expect(decoded.filmStock.utf8.count <= 120)
                #expect(decoded.colorLookFilename.utf8.count <= 120)
            } catch let error as SharedRecipeError {
                _ = error
            } catch {
                Issue.record("SharedRecipe leaked an unexpected error: \(error)")
            }
        }
    }

    @Test("Adjustment JSON mutations remain bounded to decoding failures")
    func adjustmentJSONMutations() throws {
        let fixture = try JSONEncoder().encode(
            FilmAdjustments(exposure: 0.75, contrast: -0.2, gamma: 1.4)
        )
        var generator = Generator(state: 0x4C49_4252_4152_5901)

        for _ in 0..<iterations {
            do {
                let decoded = try JSONDecoder().decode(FilmAdjustments.self, from: mutate(fixture, using: &generator))
                #expect(decoded.exposure.isFinite)
                #expect(decoded.gamma.isFinite)
            } catch is DecodingError {
                continue
            } catch {
                Issue.record("JSON decoder leaked an unexpected error: \(error)")
            }
        }
    }

    private func mutate(_ data: Data, using generator: inout Generator) -> Data {
        var bytes = [UInt8](data)
        switch generator.next() % 3 {
        case 0 where !bytes.isEmpty:
            bytes[generator.index(bytes.count)] ^= UInt8(truncatingIfNeeded: generator.next() | 1)
        case 1 where bytes.count > 1:
            bytes.remove(at: generator.index(bytes.count))
        default:
            let insertion = UInt8(truncatingIfNeeded: generator.next())
            bytes.insert(insertion, at: generator.index(bytes.count + 1))
        }
        return Data(bytes)
    }
}
