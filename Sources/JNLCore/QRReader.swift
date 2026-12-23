import Foundation

/// Finds recipe codes in saved cards. Cards travel through chats that scale
/// and recompress them or put them into a screenshot, but they stay upright,
/// so no perspective has to be corrected.
public enum QRReader {
    /// The texts of all codes that can be read, largest first.
    public static func texts(in picture: PrintRaster) -> [String] {
        let gray = Gray(picture)
        var result = [String]()
        for corners in candidates(gray) {
            for modules in corners.sizes {
                if let text = read(gray, corners, modules: modules) {
                    if !result.contains(text) { result.append(text) }
                    break
                }
            }
        }
        return result
    }

    private struct Gray {
        let width: Int
        let height: Int
        let values: [UInt8]

        init(_ picture: PrintRaster) {
            width = picture.width
            height = picture.height
            values = picture.rgba.withUnsafeBufferPointer { source in
                [UInt8](unsafeUninitializedCapacity: picture.width * picture.height) { target, count in
                    count = picture.width * picture.height
                    for index in 0..<count {
                        let red = Int(source[index * 4]), green = Int(source[index * 4 + 1]), blue = Int(source[index * 4 + 2])
                        target[index] = UInt8((red * 54 + green * 183 + blue * 19) >> 8)
                    }
                }
            }
        }

        func isDark(_ x: Int, _ y: Int) -> Bool { values[y * width + x] < 128 }
    }

    /// Center of a finder pattern.
    private struct Finder {
        var x: Double
        var y: Double
        var module: Double
        var hits = 1.0
    }

    private struct Corners {
        let origin: Finder
        let width: Double
        let height: Double

        /// Likely numbers of modules, best first.
        var sizes: [Int] {
            let estimate = (width + height) / 2 / origin.module + 7
            let version = Int(((estimate - 17) / 4).rounded())
            return [version, version - 1, version + 1].filter { (1...40).contains($0) }.map { $0 * 4 + 17 }
        }
    }

    /// Centers of the runs dark, light, dark, light, dark in 1:1:3:1:1.
    private static func pattern(_ runs: ArraySlice<Int>) -> Double? {
        let total = runs.reduce(0, +)
        guard total >= 14 else { return nil }
        let module = Double(total) / 7
        let first = runs.startIndex
        for (offset, expected) in [1.0, 1, 3, 1, 1].enumerated()
        where abs(Double(runs[first + offset]) - expected * module) > module * (expected == 3 ? 1 : 0.65) { return nil }
        return module
    }

    /// The same pattern through a point along one line, as its center.
    private static func center(_ gray: Gray, x: Int, y: Int, horizontal: Bool, module: Double) -> (Double, Double)? {
        let limit = horizontal ? gray.width : gray.height, start = horizontal ? x : y
        func dark(_ at: Int) -> Bool { horizontal ? gray.isDark(at, y) : gray.isDark(x, at) }
        guard dark(start) else { return nil }
        func run(_ from: Int, _ step: Int, _ value: Bool) -> Int {
            var at = from, count = 0
            while at >= 0, at < limit, dark(at) == value, count <= Int(module * 5) { (at, count) = (at + step, count + 1) }
            return count
        }
        let left = run(start, -1, true), right = run(start + 1, 1, true)
        let leftGap = run(start - left, -1, false), rightGap = run(start + 1 + right, 1, false)
        let leftEdge = run(start - left - leftGap, -1, true), rightEdge = run(start + 1 + right + rightGap, 1, true)
        guard let found = pattern([leftEdge, leftGap, left + right, rightGap, rightEdge]), abs(found - module) < module * 0.4
        else { return nil }
        return (Double(start + right - left) / 2 + Double(start) / 2 + 1, found)
    }

    private static func finders(_ gray: Gray) -> [Finder] {
        var result = [Finder]()
        for y in stride(from: 0, to: gray.height, by: 2) {
            var runs = [Int](), start = 0
            for x in 1...max(1, gray.width) {
                guard x == gray.width || gray.isDark(x, y) != gray.isDark(start, y) else { continue }
                runs.append(x - start)
                // A run that ends here and started dark completes a pattern.
                if runs.count >= 5, gray.isDark(start, y), let module = pattern(runs.suffix(5)) {
                    let middle = x - runs.suffix(3).reduce(0, +) + runs[runs.count - 3] / 2
                    if let (cy, tall) = center(gray, x: middle, y: y, horizontal: false, module: module),
                       let (cx, wide) = center(gray, x: middle, y: min(gray.height - 1, Int(cy)), horizontal: true, module: module) {
                        add(Finder(x: cx, y: cy, module: (tall + wide) / 2), to: &result)
                    }
                }
                start = x
            }
        }
        return result.sorted { $0.hits > $1.hits }
    }

    private static func add(_ found: Finder, to result: inout [Finder]) {
        guard let index = result.firstIndex(where: {
            abs($0.x - found.x) < found.module * 2 && abs($0.y - found.y) < found.module * 2
                && abs($0.module - found.module) < found.module * 0.5
        }) else { return result.append(found) }
        let old = result[index], hits = old.hits + 1
        result[index] = Finder(x: old.x + (found.x - old.x) / hits, y: old.y + (found.y - old.y) / hits,
                               module: old.module + (found.module - old.module) / hits, hits: hits)
    }

    private static func candidates(_ gray: Gray) -> [Corners] {
        guard gray.width >= 42, gray.height >= 42 else { return [] }
        // A busy photo can contain a few accidental patterns.
        let found = Array(finders(gray).prefix(24))
        var result = [Corners]()
        for origin in found {
            func matches(_ other: Finder) -> Bool { abs(other.module - origin.module) < origin.module * 0.25 }
            for right in found where matches(right) && right.x - origin.x > origin.module * 13
                && abs(right.y - origin.y) < origin.module * 1.5 {
                for below in found where matches(below) && below.y - origin.y > origin.module * 13
                    && abs(below.x - origin.x) < origin.module * 1.5 {
                    let width = right.x - origin.x, height = below.y - origin.y
                    if abs(width - height) < origin.module * 3 {
                        result.append(Corners(origin: origin, width: width, height: height))
                    }
                }
            }
        }
        return result.sorted { $0.width > $1.width }
    }

    private static func read(_ gray: Gray, _ corners: Corners, modules size: Int) -> String? {
        let stepX = corners.width / Double(size - 7), stepY = corners.height / Double(size - 7)
        guard stepX >= 1.8, stepY >= 1.8 else { return nil }
        let reach = Int(min(stepX, stepY) * 0.25)
        var bits = [Bool]()
        bits.reserveCapacity(size * size)
        for row in 0..<size {
            let y = Int(corners.origin.y + (Double(row) - 3) * stepY)
            for column in 0..<size {
                let x = Int(corners.origin.x + (Double(column) - 3) * stepX)
                guard x >= reach, y >= reach, x + reach < gray.width, y + reach < gray.height else { return nil }
                var sum = 0
                for dy in -reach...reach { for dx in -reach...reach { sum += Int(gray.values[(y + dy) * gray.width + x + dx]) } }
                bits.append(sum < 128 * (2 * reach + 1) * (2 * reach + 1))
            }
        }
        return QRCode.text(size: size, modules: bits)
    }
}
