import Foundation

public extension PrintFile {
    /// Without loss, for drawings and text. A page without colour is stored
    /// as grey, which takes a third of the space.
    static func png(_ page: PrintRaster, pixelsPerInch: Int) -> Data {
        let pixels: [UInt8] = page.rgba
        let isGray: Bool = stride(from: 0, to: pixels.count, by: 4).allSatisfy { (i: Int) -> Bool in
            let red: UInt8 = pixels[i]
            return red == pixels[i + 1] && red == pixels[i + 2]
        }
        let samples = isGray ? 1 : 3, row = page.width * samples
        // Every line as the difference to the pixel on its left.
        var lines = [UInt8]()
        lines.reserveCapacity((row + 1) * page.height)
        for y in 0..<page.height {
            lines.append(1)
            for x in 0..<page.width {
                let i = (y * page.width + x) * 4
                for sample in 0..<samples {
                    let left: UInt8 = x == 0 ? 0 : pixels[i - 4 + sample]
                    lines.append(pixels[i + sample] &- left)
                }
            }
        }
        var data = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
        func chunk(_ name: String, _ body: [UInt8]) {
            let named: [UInt8] = Array(name.utf8) + body
            data.append(contentsOf: bigEndian(UInt32(body.count)))
            data.append(contentsOf: named)
            data.append(contentsOf: bigEndian(checksum(named)))
        }
        let density = bigEndian(UInt32((Double(pixelsPerInch) / 0.0254).rounded()))
        var header: [UInt8] = bigEndian(UInt32(page.width))
        header.append(contentsOf: bigEndian(UInt32(page.height)))
        header.append(contentsOf: [8, isGray ? 0 : 2, 0, 0, 0] as [UInt8])
        chunk("IHDR", header)
        chunk("sRGB", [0])
        chunk("pHYs", density + density + [1])
        chunk("IDAT", [0x78, 0x01] + Deflate.compress(lines) + bigEndian(adler(lines)))
        chunk("IEND", [])
        return data
    }

    private static func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 255), UInt8(value >> 8 & 255), UInt8(value & 255)]
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index)) { value, _ in value & 1 == 1 ? 0xedb8_8320 ^ value >> 1 : value >> 1 }
    }

    private static func checksum(_ bytes: [UInt8]) -> UInt32 {
        let table = table
        return ~bytes.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 255)] ^ $0 >> 8 }
    }

    private static func adler(_ bytes: [UInt8]) -> UInt32 {
        var a: UInt32 = 1, b: UInt32 = 0
        for byte in bytes {
            a = (a + UInt32(byte)) % 65521
            b = (b + a) % 65521
        }
        return b << 16 | a
    }
}

/// RFC 1951 with the fixed codes: repeats are found through a table of the
/// last place each three bytes were seen.
enum Deflate {
    static func compress(_ input: [UInt8]) -> [UInt8] {
        var out = [UInt8](), buffer: UInt64 = 0, bits: UInt64 = 0
        out.reserveCapacity(input.count / 4)
        func put(_ value: Int, _ count: Int) {
            buffer |= UInt64(value) << bits
            bits += UInt64(count)
            while bits >= 8 {
                out.append(UInt8(buffer & 255))
                buffer >>= 8
                bits -= 8
            }
        }
        // Codes are written from their highest bit on.
        let codes: [(value: Int, count: Int)] = (0..<288).map { symbol in
            let (code, count) = switch symbol {
            case ..<144: (0x30 + symbol, 8)
            case ..<256: (0x190 + symbol - 144, 9)
            case ..<280: (symbol - 256, 7)
            default: (0xc0 + symbol - 280, 8)
            }
            return (reversed(code, count), count)
        }
        func symbol(_ index: Int) { put(codes[index].value, codes[index].count) }
        put(1, 1)
        put(1, 2)
        var last = [Int](repeating: -1, count: 1 << 15), i = 0
        while i < input.count {
            var length = 0, distance = 0
            if i + 3 <= input.count {
                let key = (Int(input[i]) << 10 ^ Int(input[i + 1]) << 5 ^ Int(input[i + 2])) & 0x7fff
                let from = last[key]
                last[key] = i
                if from >= 0, i - from <= 32768 {
                    while length < 258, i + length < input.count, input[from + length] == input[i + length] { length += 1 }
                    distance = i - from
                }
            }
            if length >= 3 {
                let (at, extra, rest) = place(length, in: lengths)
                symbol(257 + at)
                put(rest, extra)
                let (far, more, left) = place(distance, in: distances)
                put(reversed(far, 5), 5)
                put(left, more)
                i += length
            } else {
                symbol(Int(input[i]))
                i += 1
            }
        }
        symbol(256)
        if bits > 0 { put(0, 8 - Int(bits)) }
        return out
    }

    private static func reversed(_ code: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 << 1 | code >> $1 & 1 }
    }

    /// The first value of every code.
    private static let lengths = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115,
                                  131, 163, 195, 227, 258]
    private static let distances = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537,
                                    2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577]

    private static func place(_ value: Int, in starts: [Int]) -> (code: Int, extra: Int, rest: Int) {
        var low = 0, high = starts.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if starts[middle] <= value { low = middle } else { high = middle - 1 }
        }
        // 258 has a code of its own without extra bits.
        let extra: Int
        if starts.count == lengths.count {
            extra = low < 8 || low == 28 ? 0 : (low - 4) / 4
        } else {
            extra = low < 4 ? 0 : (low - 2) / 2
        }
        return (low, extra, value - starts[low])
    }
}
