import Foundation

/// A QR code of model 2 with medium error correction (ISO/IEC 18004), so
/// recipe cards look the same on every platform.
public struct QRCode: Hashable, Sendable {
    /// Modules along one side, without the quiet zone around them.
    public let size: Int
    /// Rows from the top, true for dark.
    private(set) var modules: [Bool]
    /// Finder, timing, alignment, format and version modules carry no data.
    private var reserved: [Bool]

    public static let quietZone = 4

    public subscript(x: Int, y: Int) -> Bool { modules[y * size + x] }

    /// nil when the text does not fit into the largest code.
    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard let version = (1...40).first(where: { Self.byteCapacity($0) >= bytes.count }) else { return nil }
        self.init(version: version)
        place(Self.interleave(Self.codewords(bytes, version: version), version: version))
        var best = 0, lowest = Int.max
        for mask in 0..<8 {
            var candidate = self
            candidate.apply(mask: mask)
            candidate.drawFormat(mask: mask)
            let penalty = candidate.penalty
            if penalty < lowest { (best, lowest) = (mask, penalty) }
        }
        apply(mask: best)
        drawFormat(mask: best)
    }

    private init(version: Int) {
        size = version * 4 + 17
        modules = Array(repeating: false, count: size * size)
        reserved = modules
        drawPatterns(version)
    }

    // MARK: Capacity

    static func byteCapacity(_ version: Int) -> Int {
        dataCodewords(version) - (version < 10 ? 2 : 3)
    }

    static func rawCodewords(_ version: Int) -> Int {
        var bits = (16 * version + 128) * version + 64
        if version >= 2 {
            let count = version / 7 + 2
            bits -= (25 * count - 10) * count - 55
            if version >= 7 { bits -= 36 }
        }
        return bits / 8
    }

    static func dataCodewords(_ version: Int) -> Int {
        rawCodewords(version) - correctionLength[version] * blockCount[version]
    }

    /// Error correction codewords per block and blocks per code, level M.
    static let correctionLength = [
        0, 10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
        26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28
    ]
    static let blockCount = [
        0, 1, 1, 1, 2, 2, 4, 4, 4, 5, 5, 5, 8, 9, 9, 10, 10, 11, 13, 14, 16,
        17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49
    ]

    // MARK: Data

    private static func codewords(_ bytes: [UInt8], version: Int) -> [UInt8] {
        let capacity = dataCodewords(version)
        var bits = [Bool]()
        bits.reserveCapacity(capacity * 8)
        func append(_ value: Int, _ count: Int) {
            for bit in (0..<count).reversed() { bits.append(value >> bit & 1 == 1) }
        }
        append(0b0100, 4)
        append(bytes.count, version < 10 ? 8 : 16)
        for byte in bytes { append(Int(byte), 8) }
        append(0, min(4, capacity * 8 - bits.count))
        append(0, (8 - bits.count % 8) % 8)
        var result = stride(from: 0, to: bits.count, by: 8).map { start in
            (0..<8).reduce(UInt8(0)) { $0 << 1 | (bits[start + $1] ? 1 : 0) }
        }
        var pad: UInt8 = 0xEC
        while result.count < capacity {
            result.append(pad)
            pad ^= 0xEC ^ 0x11
        }
        return result
    }

    /// Lengths of the data in each block; the longer ones come last.
    static func blockLengths(_ version: Int) -> [Int] {
        let blocks = blockCount[version], total = dataCodewords(version)
        return (0..<blocks).map { total / blocks + ($0 >= blocks - total % blocks ? 1 : 0) }
    }

    private static func interleave(_ data: [UInt8], version: Int) -> [UInt8] {
        let lengths = blockLengths(version), correction = correctionLength[version]
        let generator = GaloisField.generator(correction)
        var blocks = [[UInt8]](), checks = [[UInt8]](), start = 0
        for length in lengths {
            let block = Array(data[start..<start + length])
            blocks.append(block)
            checks.append(GaloisField.remainder(block, generator))
            start += length
        }
        var result = [UInt8]()
        for index in 0..<(lengths.last ?? 0) {
            for block in blocks where index < block.count { result.append(block[index]) }
        }
        for index in 0..<correction { for check in checks { result.append(check[index]) } }
        return result
    }

    // MARK: Modules

    private mutating func set(_ x: Int, _ y: Int, _ dark: Bool) {
        modules[y * size + x] = dark
        reserved[y * size + x] = true
    }

    static func alignmentCenters(_ version: Int) -> [Int] {
        guard version > 1 else { return [] }
        let count = version / 7 + 2
        let step = (version * 8 + count * 3 + 5) / (count * 4 - 4) * 2
        return [6] + (0..<count - 1).reversed().map { version * 4 + 10 - $0 * step }
    }

    private mutating func drawPatterns(_ version: Int) {
        for index in 0..<size {
            set(6, index, index % 2 == 0)
            set(index, 6, index % 2 == 0)
        }
        for (cx, cy) in [(3, 3), (size - 4, 3), (3, size - 4)] {
            for y in max(0, cy - 4)...min(size - 1, cy + 4) {
                for x in max(0, cx - 4)...min(size - 1, cx + 4) {
                    let distance = max(abs(x - cx), abs(y - cy))
                    set(x, y, distance != 2 && distance != 4)
                }
            }
        }
        let centers = Self.alignmentCenters(version), last = centers.count - 1
        for (row, cy) in centers.enumerated() {
            for (column, cx) in centers.enumerated()
            where !(row == 0 && column == 0 || row == 0 && column == last || row == last && column == 0) {
                for y in -2...2 { for x in -2...2 { set(cx + x, cy + y, max(abs(x), abs(y)) != 1) } }
            }
        }
        drawFormat(mask: 0)
        guard version >= 7 else { return }
        var remainder = version
        for _ in 0..<12 { remainder = remainder << 1 ^ (remainder >> 11) * 0x1F25 }
        let bits = version << 12 | remainder
        for index in 0..<18 {
            let dark = bits >> index & 1 == 1
            set(size - 11 + index % 3, index / 3, dark)
            set(index / 3, size - 11 + index % 3, dark)
        }
    }

    /// Level M is encoded as 00.
    static func formatBits(mask: Int) -> Int {
        var remainder = mask
        for _ in 0..<10 { remainder = remainder << 1 ^ (remainder >> 9) * 0x537 }
        return (mask << 10 | remainder) ^ 0x5412
    }

    private mutating func drawFormat(mask: Int) {
        let bits = Self.formatBits(mask: mask)
        for index in 0..<15 {
            let dark = bits >> index & 1 == 1
            let (first, second) = Self.formatPlaces(index, size: size)
            set(first.0, first.1, dark)
            set(second.0, second.1, dark)
        }
        set(8, size - 8, true)
    }

    /// Both copies of one format bit, as column and row.
    static func formatPlaces(_ index: Int, size: Int) -> ((Int, Int), (Int, Int)) {
        let first = switch index {
        case ..<6: (8, index)
        case 6: (8, 7)
        case 7: (8, 8)
        case 8: (7, 8)
        default: (14 - index, 8)
        }
        return (first, index < 8 ? (size - 1 - index, 8) : (8, size - 15 + index))
    }

    static func isMasked(_ mask: Int, _ x: Int, _ y: Int) -> Bool {
        switch mask {
        case 0: (x + y) % 2 == 0
        case 1: y % 2 == 0
        case 2: x % 3 == 0
        case 3: (x + y) % 3 == 0
        case 4: (x / 3 + y / 2) % 2 == 0
        case 5: x * y % 2 + x * y % 3 == 0
        case 6: (x * y % 2 + x * y % 3) % 2 == 0
        default: ((x + y) % 2 + x * y % 3) % 2 == 0
        }
    }

    private mutating func apply(mask: Int) {
        for y in 0..<size {
            for x in 0..<size where !reserved[y * size + x] && Self.isMasked(mask, x, y) {
                modules[y * size + x].toggle()
            }
        }
    }

    /// Places of the data bits in the order they are written: upwards and
    /// downwards in columns of two, from the right.
    private var path: [Int] {
        var result = [Int]()
        var right = size - 1
        while right >= 1 {
            if right == 6 { right = 5 }
            let upwards = (right + 1) & 2 == 0
            for step in 0..<size {
                let y = upwards ? size - 1 - step : step
                for x in [right, right - 1] where !reserved[y * size + x] { result.append(y * size + x) }
            }
            right -= 2
        }
        return result
    }

    private mutating func place(_ codewords: [UInt8]) {
        for (index, place) in path.prefix(codewords.count * 8).enumerated() {
            modules[place] = codewords[index / 8] >> (7 - index % 8) & 1 == 1
        }
    }

    /// What makes a code hard to read: long runs, blocks, shapes that look
    /// like a finder pattern and an unbalanced amount of black.
    private var penalty: Int {
        var result = 0
        let finder: [Bool] = [true, false, true, true, true, false, true]
        for horizontal in [true, false] {
            for line in 0..<size {
                let row = (0..<size).map { horizontal ? self[$0, line] : self[line, $0] }
                var start = 0
                while start < size {
                    var end = start + 1
                    while end < size, row[end] == row[start] { end += 1 }
                    if end - start >= 5 { result += end - start - 2 }
                    start = end
                }
                for start in 0...(size - 7) where Array(row[start..<start + 7]) == finder {
                    let before = (start - 4..<start).allSatisfy { $0 < 0 || !row[$0] }
                    let after = (start + 7..<start + 11).allSatisfy { $0 >= size || !row[$0] }
                    if before || after { result += 40 }
                }
            }
        }
        for y in 0..<size - 1 {
            for x in 0..<size - 1 {
                let dark = self[x, y]
                if dark == self[x + 1, y], dark == self[x, y + 1], dark == self[x + 1, y + 1] { result += 3 }
            }
        }
        let share = modules.count { $0 } * 20 - modules.count * 10
        return result + abs(share) / modules.count * 10
    }

    // MARK: Reading

    /// The text of a code with exactly these modules, or nil when it cannot
    /// be read. Up to about one seventh of the codewords may be damaged.
    static func text(size: Int, modules: [Bool]) -> String? {
        guard size >= 21, size <= 177, size % 4 == 1, modules.count == size * size else { return nil }
        let version = (size - 17) / 4
        var formats = (0, 0)
        for index in 0..<15 {
            let (first, second) = formatPlaces(index, size: size)
            if modules[first.1 * size + first.0] { formats.0 |= 1 << index }
            if modules[second.1 * size + second.0] { formats.1 |= 1 << index }
        }
        let masks = (0..<8).map { mask in
            let bits = formatBits(mask: mask)
            return (mask, min((bits ^ formats.0).nonzeroBitCount, (bits ^ formats.1).nonzeroBitCount))
        }
        // Only level M is written by JNL; codes of other makers are not recipes.
        guard let (mask, errors) = masks.min(by: { $0.1 < $1.1 }), errors <= 3 else { return nil }
        let blank = QRCode(version: version)
        var bits = [Bool]()
        for place in blank.path {
            bits.append(modules[place] != isMasked(mask, place % size, place / size))
        }
        let received = (0..<rawCodewords(version)).map { index in
            (0..<8).reduce(UInt8(0)) { $0 << 1 | (bits[index * 8 + $1] ? 1 : 0) }
        }
        guard let data = deinterleave(received, version: version) else { return nil }
        return text(data, version: version)
    }

    private static func deinterleave(_ received: [UInt8], version: Int) -> [UInt8]? {
        let lengths = blockLengths(version), correction = correctionLength[version]
        var blocks = lengths.map { _ in [UInt8]() }
        var index = 0
        for column in 0..<(lengths.last ?? 0) {
            for block in blocks.indices where column < lengths[block] {
                blocks[block].append(received[index])
                index += 1
            }
        }
        for _ in 0..<correction {
            for block in blocks.indices {
                blocks[block].append(received[index])
                index += 1
            }
        }
        var data = [UInt8]()
        for (block, length) in zip(blocks, lengths) {
            guard let corrected = GaloisField.correct(block, checks: correction) else { return nil }
            data += corrected.prefix(length)
        }
        return data
    }

    private static func text(_ data: [UInt8], version: Int) -> String? {
        var position = 0
        func read(_ count: Int) -> Int? {
            guard position + count <= data.count * 8 else { return nil }
            var value = 0
            for _ in 0..<count {
                value = value << 1 | Int(data[position / 8] >> (7 - position % 8) & 1)
                position += 1
            }
            return value
        }
        var bytes = [UInt8]()
        while let mode = read(4), mode != 0 {
            guard mode == 0b0100, let count = read(version < 10 ? 8 : 16) else { return nil }
            for _ in 0..<count {
                guard let byte = read(8) else { return nil }
                bytes.append(UInt8(byte))
            }
        }
        return bytes.isEmpty ? nil : String(validating: bytes, as: UTF8.self)
    }
}

/// Arithmetic of the Reed-Solomon code in QR codes: GF(2^8) with x^8 + x^4 +
/// x^3 + x^2 + 1.
enum GaloisField {
    private static let tables: (power: [UInt8], log: [Int]) = {
        var power = [UInt8](repeating: 0, count: 512), log = [Int](repeating: 0, count: 256)
        var value = 1
        for exponent in 0..<255 {
            power[exponent] = UInt8(value)
            power[exponent + 255] = UInt8(value)
            log[value] = exponent
            value <<= 1
            if value > 255 { value ^= 0x11D }
        }
        return (power, log)
    }()

    static func multiply(_ a: UInt8, _ b: UInt8) -> UInt8 {
        a == 0 || b == 0 ? 0 : tables.power[tables.log[Int(a)] + tables.log[Int(b)]]
    }

    static func power(_ exponent: Int) -> UInt8 { tables.power[(exponent % 255 + 255) % 255] }

    static func inverse(_ a: UInt8) -> UInt8 { tables.power[255 - tables.log[Int(a)]] }

    /// Coefficients after the leading one, highest power first.
    static func generator(_ degree: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: degree)
        result[degree - 1] = 1
        for exponent in 0..<degree {
            for index in 0..<degree {
                result[index] = multiply(result[index], power(exponent)) ^ (index + 1 < degree ? result[index + 1] : 0)
            }
        }
        return result
    }

    static func remainder(_ data: [UInt8], _ generator: [UInt8]) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: generator.count)
        for byte in data {
            let factor = byte ^ result[0]
            for index in generator.indices {
                result[index] = (index + 1 < result.count ? result[index + 1] : 0) ^ multiply(generator[index], factor)
            }
        }
        return result
    }

    /// Repairs up to half as many bytes as there are checks.
    static func correct(_ received: [UInt8], checks: Int) -> [UInt8]? {
        func evaluate(_ polynomial: [UInt8], _ x: UInt8) -> UInt8 {
            polynomial.reversed().reduce(0) { multiply($0, x) ^ $1 }
        }
        let syndromes = (0..<checks).map { exponent in
            received.reduce(UInt8(0)) { multiply($0, power(exponent)) ^ $1 }
        }
        guard syndromes.contains(where: { $0 != 0 }) else { return received }
        // Berlekamp-Massey; the lowest power comes first.
        var locator: [UInt8] = [1], previous: [UInt8] = [1]
        var errors = 0, shift = 1, scale: UInt8 = 1
        for index in 0..<checks {
            var difference = syndromes[index]
            for place in 1..<max(1, min(locator.count, index + 1)) {
                difference ^= multiply(locator[place], syndromes[index - place])
            }
            guard difference != 0 else {
                shift += 1
                continue
            }
            let factor = multiply(difference, inverse(scale))
            var next = locator + [UInt8](repeating: 0, count: max(0, previous.count + shift - locator.count))
            for place in previous.indices { next[place + shift] ^= multiply(factor, previous[place]) }
            if 2 * errors <= index {
                (previous, scale, errors, shift) = (locator, difference, index + 1 - errors, 1)
            } else {
                shift += 1
            }
            locator = next
        }
        while locator.last == 0 { locator.removeLast() }
        guard errors * 2 <= checks, locator.count == errors + 1 else { return nil }
        var evaluator = [UInt8](repeating: 0, count: checks)
        for (i, a) in locator.enumerated() {
            for (j, b) in syndromes.enumerated() where i + j < checks { evaluator[i + j] ^= multiply(a, b) }
        }
        var result = received, found = 0
        for position in received.indices {
            let exponent = received.count - 1 - position
            let root = power(-exponent)
            guard evaluate(locator, root) == 0 else { continue }
            // The odd powers are the derivative of the locator.
            var slope: UInt8 = 0, x: UInt8 = 1
            for place in stride(from: 1, to: locator.count, by: 2) {
                slope ^= multiply(locator[place], x)
                x = multiply(x, multiply(root, root))
            }
            guard slope != 0 else { return nil }
            result[position] ^= multiply(power(exponent), multiply(evaluate(evaluator, root), inverse(slope)))
            found += 1
        }
        return found == errors ? result : nil
    }
}
