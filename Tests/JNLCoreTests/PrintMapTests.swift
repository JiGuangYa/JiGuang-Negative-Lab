import Foundation
import Testing
@testable import JNLCore

struct PrintMapTests {
    @Test func stopsAndTimes() {
        // A darker picture needs more light on the paper.
        #expect(PrintMap.sixths(exposure: -0.5) == 3 && PrintMap.sixths(exposure: 0.35) == -2 && PrintMap.sixths(exposure: 0.05) == 0)
        #expect([0, 1, 2, 3, 4, 5, 6, 8, 15].map(PrintMap.label) == ["0", "+⅙", "+⅓", "+½", "+⅔", "+⅚", "+1", "+1 ⅓", "+2 ½"])
        #expect(PrintMap.label(sixths: -2) == "−⅓" && PrintMap.label(sixths: -12) == "−2")
        #expect(PrintMap.seconds(sixths: 6, base: 10) == 10 && PrintMap.seconds(sixths: -6, base: 10) == 5)
        #expect(abs(PrintMap.seconds(sixths: 3, base: 10) - 4.142) < 0.001 && PrintMap.seconds(sixths: 0, base: 10) == 0)
    }

    @Test func settingsStayInRange() throws {
        #expect(PrintMapSettings(seconds: 0).normalized.seconds == 1 && PrintMapSettings(seconds: 9_999).normalized.seconds == 600)
        #expect(PrintMapSettings(seconds: .nan, format: .pdf).normalized == PrintMapSettings(format: .pdf))
        #expect(PrintMapSettings(seconds: 12.34).normalized.seconds == 12.3)
    }

    @Test func theOutlineLiesAtHalfTheStrength() {
        let soft = RadialMask(center: NormalizedPoint(x: 0.4, y: 0.6), radiusX: 0.3, radiusY: 0.2, feather: 0.5)
        for (feather, expected) in [(0.5, 0.75), (0, 1)] {
            var mask = soft
            mask.feather = feather
            let pieces = PrintMap.outline({ mask.weight(at: NormalizedPoint(x: $0, y: $1)) }, columns: 90, rows: 60)
            #expect(pieces.count > 60)
            for point in pieces.flatMap({ [$0.0, $0.1] }) {
                let distance = hypot((point.x - 0.4) / 0.3, (point.y - 0.6) / 0.2)
                #expect(abs(distance - expected) < 0.002)
            }
        }
        #expect(PrintMap.outline({ _, _ in 1 }, columns: 8, rows: 8).isEmpty)
        #expect(PrintMap.reaches { x, _ in x > 0.99 ? 1 : 0 } && !PrintMap.reaches { _, _ in 0.4 })
    }

    @Test func numbersKeepOutOfEachOthersWay() throws {
        let half: (Double, Double) -> Double = { x, _ in x < 0.5 ? 1 : 0 }
        let first = try #require(PrintMap.anchor(half, aspect: 1.5, taken: []))
        #expect(first.x > 0.1 && first.x < 0.4 && first.y > 0.15 && first.y < 0.85)
        let second = try #require(PrintMap.anchor(half, aspect: 1.5, taken: [first]))
        #expect(abs(second.y - first.y) * 40 >= 3.9 || abs(second.x - first.x) * 60 >= 10.9)
        #expect(PrintMap.anchor({ _, _ in 0 }, aspect: 1, taken: []) == nil)
    }

    @Test func burnsAreHatchedAndDodgesOpen() {
        let picture = PrintRaster(width: 300, height: 200, color: RGBValue(red: 1, green: 0.4, blue: 0.1))
        let row = PrintMapText.Row(name: "", action: "")
        func ink(_ sixths: Int) -> Int {
            let area = PrintMapArea(sixths: sixths, label: "") { x, y in hypot(x - 0.5, y - 0.5) < 0.3 ? 1 : 0 }
            let page = PrintMap.page(picture: picture, areas: [area], text: PrintMapText(title: "", details: [], heading: "", base: "", columns: row, rows: [row]),
                                     pixelsPerMillimetre: 2, typesetter: nil)
            #expect(page.width == 420 && page.height == 594)
            #expect((0..<page.width * page.height).allSatisfy { page.rgba[$0 * 4] == page.rgba[$0 * 4 + 2] })
            return (0..<page.width * page.height).reduce(0) { $0 + (page.rgba[$1 * 4] < 140 ? 1 : 0) }
        }
        #expect(ink(3) > ink(-3) + 1_000)
    }

    @Test func pngFilesDecode() throws {
        var colored = PrintRaster(width: 61, height: 37, color: RGBValue(red: 0.9, green: 0.9, blue: 0.9))
        var seed: UInt32 = 7
        for y in 0..<20 {
            for x in 0..<61 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                colored.blend(x, y, RGBValue(red: Double(seed >> 24) / 255, green: Double(x) / 61, blue: 0.5), 1)
            }
        }
        for page in [colored, colored.paled()] {
            let data = PrintFile.png(page, pixelsPerInch: 300)
            #expect(data.count < 61 * 37 * 3 + 200)
            #expect(try Self.decode([UInt8](data)) == page)
        }
        // Nearly empty pages must stay small.
        #expect(PrintFile.png(PrintRaster(width: 800, height: 800, color: .init(red: 1, green: 1, blue: 1)), pixelsPerInch: 300).count < 16_000)
    }

    private struct Broken: Error {}

    /// Reads what the encoder can write, and nothing else.
    private static func decode(_ file: [UInt8]) throws -> PrintRaster {
        func number(_ i: Int) -> Int { file[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } }
        var at = 8, body = [UInt8](), width = 0, height = 0, samples = 1
        while at < file.count {
            let size = number(at), name = String(decoding: file[at + 4..<at + 8], as: UTF8.self)
            if name == "IHDR" { (width, height, samples) = (number(at + 8), number(at + 12), file[at + 17] == 0 ? 1 : 3) }
            if name == "IDAT" { body = Array(file[at + 8..<at + 8 + size]) }
            at += size + 12
        }
        var bit = 16, out = [UInt8]()
        func read(_ count: Int) -> Int {
            (0..<count).reduce(0) { value, i in defer { bit += 1 }; return value | Int(body[bit / 8] >> UInt8(bit % 8) & 1) << i }
        }
        func code(_ count: Int, _ start: Int = 0) -> Int { (0..<count).reduce(start) { value, _ in value << 1 | read(1) } }
        guard read(3) == 3 else { throw Broken() }
        while true {
            var value = code(7), symbol = 0
            if value < 24 { symbol = 256 + value } else {
                value = code(1, value)
                if value >= 0x30, value <= 0xbf { symbol = value - 0x30 }
                else if value >= 0xc0, value <= 0xc7 { symbol = value - 0xc0 + 280 }
                else { symbol = code(1, value) - 0x190 + 144 }
            }
            if symbol == 256 { break }
            if symbol < 256 { out.append(UInt8(symbol)); continue }
            let l = symbol - 257
            let length = l < 8 ? l + 3 : l == 28 ? 258 : { let e = (l - 4) / 4; return 3 + ((4 + l % 4) << e) + read(e) }()
            let d = code(5)
            let distance = d < 4 ? d + 1 : { let e = (d - 2) / 2; return 1 + ((2 + d % 2) << e) + read(e) }()
            guard distance <= out.count else { throw Broken() }
            for _ in 0..<length { out.append(out[out.count - distance]) }
        }
        let row = width * samples
        guard out.count == (row + 1) * height else { throw Broken() }
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<row {
                let i = y * (row + 1) + 1 + x
                if x >= samples { out[i] = out[i] &+ out[i - samples] }
                let target = (y * width + x / samples) * 4
                if samples == 1 { for c in 0..<3 { pixels[target + c] = out[i] } } else { pixels[target + x % 3] = out[i] }
            }
        }
        return PrintRaster(width: width, height: height, rgba: pixels)!
    }
}
