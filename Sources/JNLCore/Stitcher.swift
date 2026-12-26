import Foundation

public struct StitchResult: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let geometry: StitchGeometry
    /// Typical distance of a detail between two shots, in pixels of a shot.
    public let residual: Double
    /// Where the picture begins on the film, in pixels of the first shot
    /// from its upper left corner.
    public let origin: SIMD2<Double>
    /// Below one if the picture had to become smaller.
    public let scale: Double
    /// What all values were multiplied with, to keep the brightest below white.
    public let brightness: Double
}

/// Joins shots of one piece of film into one linear picture.
public struct Stitcher: Sendable {
    public static let counts = 2...9

    private let shots: [StitchShot]
    private let half: Double
    private let size: SIMD2<Double>

    public init(_ shots: [StitchShot]) throws {
        guard Self.counts.contains(shots.count) else { throw StitchProblem.wrongCount }
        let other = shots.indices.filter { shots[$0].width != shots[0].width || shots[$0].height != shots[0].height }
        guard other.isEmpty else { throw StitchProblem.differentSize(other) }
        self.shots = shots
        half = Double(max(shots[0].width, shots[0].height)) / 2
        size = SIMD2(Double(shots[0].width), Double(shots[0].height))
    }

    /// Writes the picture to `file`. `limit` is the largest number of pixels
    /// that can be opened again.
    public func write(to file: URL, limit: Int? = nil, info: LinearTIFF.Info = .init(), progress: @Sendable (Double) -> Void = { _ in }) throws -> StitchResult {
        let aligner = StitchAligner(width: shots[0].width, height: shots[0].height)
        let alignment = try aligner.align(shots) { progress(0.4 * $0) }
        let g = alignment.geometry

        let step = StitchAligner.step(shots[0].width, shots[0].height, edge: 320)
        let colors = try shots.map { try $0.reduced(by: step) }
        let shading = try StitchShading(colors, width: shots[0].width / step, height: shots[0].height / step, step: step,
                                        half: half, size: size, alignment: alignment)
        progress(0.45)

        let canvas = try StitchCanvas(geometry: g, half: half, size: size)
        let area = canvas.width * canvas.height
        let most = Double(min(limit ?? .max, 600_000_000))
        let scale = min(1, (most / area).squareRoot())
        guard scale > 0.25 else { throw StitchProblem.tooLarge }
        let width = Int((canvas.width * scale).rounded(.down)), height = Int((canvas.height * scale).rounded(.down))
        guard width >= 64, height >= 64 else { throw StitchProblem.gaps }

        var brightest: Float = 0
        for shot in shots.indices {
            let w = shots[0].width / step
            for n in stride(from: 0, to: colors[shot].count, by: 3) {
                let u = (SIMD2(Double(n % w) + 0.5, Double(n / w) + 0.5) * Double(step) - size / 2) / half
                let light = shading.light(shot, u)
                let gain = SIMD3<Float>(Float(exp2(-light.x)), Float(exp2(-light.y)), Float(exp2(-light.z)))
                let color = colors[shot][n] * gain, m = StitchColor.toSRGB
                // Some decoders end at the white of sRGB, where orange film
                // base gets brighter than in the wide primaries.
                let narrow = m[0] * color.x + m[1] * color.y + m[2] * color.z
                brightest = max(brightest, color.max(), narrow.max())
            }
        }
        let brightness = Double(min(1, 1 / max(0.01, brightest)))

        let frame = Frame(origin: canvas.origin, scale: scale, width: width, height: height)
        let labels = try StitchSeams(shots: shots, geometry: g, shading: shading, half: half, size: size, frame: frame)
        progress(0.55)

        let blender = StitchBlender(shots: shots, geometry: g, shading: shading, half: half, size: size, frame: frame,
                                    labels: labels, brightness: Float(brightness))
        let output = try LinearTIFF(width: width, height: height, file: file, info: info)
        let tile = StitchBlender.tile, columns = (width + tile - 1) / tile, rows = (height + tile - 1) / tile
        for row in 0..<rows {
            let top = row * tile, count = min(tile, height - top)
            var strip = [UInt16](repeating: 0, count: width * count * 3)
            try strip.withUnsafeMutableBufferPointer { buffer in
                let target = UnsafeSendable(value: buffer.baseAddress!)
                try stitchParallel(columns) { column in
                    blender.render(column * tile, top, min(tile, width - column * tile), count, into: target.value, rowPixels: width)
                }
            }
            try output.append(strip)
            progress(0.55 + 0.45 * Double(row + 1) / Double(rows))
        }
        try output.finish()
        return StitchResult(width: width, height: height, geometry: g, residual: alignment.residual,
                            origin: canvas.origin + size / 2, scale: scale, brightness: brightness)
    }

    /// The part of the film that becomes the picture. Its origin is measured
    /// from the centre of the first shot, in pixels.
    struct Frame: Sendable {
        let origin: SIMD2<Double>, scale: Double, width: Int, height: Int

        func film(_ x: Double, _ y: Double, half: Double) -> SIMD2<Double> { (origin + SIMD2(x, y) / scale) / half }
    }
}

/// The largest upright rectangle that the shots cover without a gap.
struct StitchCanvas {
    let origin: SIMD2<Double>
    let width: Double
    let height: Double

    init(geometry g: StitchGeometry, half: Double, size: SIMD2<Double>) throws {
        var low = SIMD2(Double.infinity, Double.infinity), high = -low
        for shot in g.shots.indices {
            for n in 0...16 {
                let t = Double(n) / 16 * 2 - 1
                for edge in [SIMD2(t, -1), SIMD2(t, 1), SIMD2(-1, t), SIMD2(1, t)] {
                    let p = g.film(shot, edge * size / 2 / half) * half
                    low = SIMD2(min(low.x, p.x), min(low.y, p.y))
                    high = SIMD2(max(high.x, p.x), max(high.y, p.y))
                }
            }
        }
        let span = high - low
        guard span.x.isFinite, span.y.isFinite, max(span.x, span.y) < half * 40 else { throw StitchProblem.moved }
        let cell = max(1, max(span.x, span.y) / 1400)
        let columns = Int(span.x / cell), rows = Int(span.y / cell)
        // The filter at the edge needs a few pixels around it.
        let reach = size / 2 - 0.5
        func covered(_ x: Int, _ y: Int) -> Bool {
            let p = (low + SIMD2(Double(x), Double(y)) * cell) / half
            return g.shots.indices.contains { shot in
                let q = g.shot(shot, p) * half
                return abs(q.x) <= reach.x && abs(q.y) <= reach.y
            }
        }
        var nodes = [Bool](repeating: false, count: (columns + 1) * (rows + 1)), total = 0
        for y in 0...rows { for x in 0...columns { nodes[y * (columns + 1) + x] = covered(x, y) } }
        var heights = [Int](repeating: 0, count: columns + 1)
        var best = (area: 0, x: 0, y: 0, width: 0, height: 0)
        for y in 0..<rows {
            var stack: [(start: Int, height: Int)] = []
            for x in 0...columns {
                var full = false
                if x < columns {
                    let at = y * (columns + 1) + x
                    full = nodes[at] && nodes[at + 1] && nodes[at + columns + 1] && nodes[at + columns + 2]
                }
                heights[x] = full ? heights[x] + 1 : 0
                if full { total += 1 }
                var start = x
                while let last = stack.last, last.height >= heights[x] {
                    stack.removeLast()
                    let area = last.height * (x - last.start)
                    if area > best.area { best = (area, last.start, y - last.height + 1, x - last.start, last.height) }
                    start = last.start
                }
                stack.append((start, heights[x]))
            }
        }
        guard best.area > 0, Double(best.area) >= 0.75 * Double(total) else { throw StitchProblem.gaps }
        // On whole pixels of the first shot, which then stays as sharp as it was.
        let corner = low + SIMD2(Double(best.x), Double(best.y)) * cell
        let grid = size / 2
        origin = SIMD2((corner.x + grid.x).rounded(.up) - grid.x, (corner.y + grid.y).rounded(.up) - grid.y)
        width = corner.x + Double(best.width) * cell - origin.x
        height = corner.y + Double(best.height) * cell - origin.y
    }
}

/// Which shot shows a place. The borders run where the shots agree.
struct StitchSeams: Sendable {
    let columns: Int
    let rows: Int
    let cell: Int
    let labels: [UInt8]

    init(shots: [StitchShot], geometry g: StitchGeometry, shading: StitchShading, half: Double, size: SIMD2<Double>,
         frame: Stitcher.Frame) throws {
        let cell = max(4, (max(frame.width, frame.height) + 799) / 800)
        let columns = (frame.width + cell - 1) / cell, rows = (frame.height + cell - 1) / cell
        self.cell = cell
        self.columns = columns
        self.rows = rows
        let step = max(1, min(cell, max(shots[0].width, shots[0].height) / 400))
        let planes = try shots.map { try StitchPlane($0, step: step) }
        let count = columns * rows, number = shots.count
        // How far inside each shot a cell lies, and how much they disagree.
        var inner = [Float](repeating: -1, count: count * number), conflict = [Float](repeating: 0, count: count)
        try inner.withUnsafeMutableBufferPointer { inside in
            try conflict.withUnsafeMutableBufferPointer { differs in
                let depth = UnsafeSendable(value: inside.baseAddress!), out = UnsafeSendable(value: differs.baseAddress!)
                try stitchParallel(rows) { y in
                    for x in 0..<columns {
                        let film = frame.film((Double(x) + 0.5) * Double(cell), (Double(y) + 0.5) * Double(cell), half: half)
                        var low = Float.infinity, high = -Float.infinity
                        for shot in 0..<number {
                            let u = g.shot(shot, film), p = u * half
                            let margin = min(size.x / 2 - abs(p.x), size.y / 2 - abs(p.y)) - Double(cell) - 4
                            guard margin >= 0 else { continue }
                            depth.value[(y * columns + x) * number + shot] = Float(margin / size.min())
                            let plane = planes[shot], q = (p + size / 2) / Double(step) - 0.5
                            let light = shading.light(shot, u)
                            let value = stitchBilinear(plane, q.x, q.y) - Float(light.sum() / 3)
                            low = min(low, value)
                            high = max(high, value)
                        }
                        out.value[y * columns + x] = high > low ? high - low : 0
                    }
                }
            }
        }
        // A cell in the middle of one shot is its own. What is left is given
        // away from the greatest conflict down, so the borders meet at the
        // smallest.
        var labels = [UInt8](repeating: 255, count: count)
        let levels = 64
        var queues = [[Int]](repeating: [], count: levels)
        func level(_ at: Int) -> Int { min(levels - 1, Int(conflict[at] * 160)) }
        for at in 0..<count {
            var best = -1, first: Float = -1, second: Float = -1
            for shot in 0..<number {
                let depth = inner[at * number + shot]
                if depth > first {
                    second = first
                    first = depth
                    best = shot
                } else if depth > second { second = depth }
            }
            if best < 0 {
                // Right at the edge of the only shot there is.
                let film = frame.film((Double(at % columns) + 0.5) * Double(cell), (Double(at / columns) + 0.5) * Double(cell), half: half)
                func out(_ shot: Int) -> Double {
                    let p = g.shot(shot, film) * half
                    return max(abs(p.x) - size.x / 2, abs(p.y) - size.y / 2)
                }
                labels[at] = UInt8((0..<number).min { out($0) < out($1) }!)
            } else if second < 0 || first - second > 0.12 {
                labels[at] = UInt8(best)
            }
        }
        func spread(from at: Int, below limit: Int) {
            let x = at % columns, y = at / columns
            for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] where nx >= 0 && ny >= 0 && nx < columns && ny < rows {
                let next = ny * columns + nx
                if labels[next] == 255, inner[next * number + Int(labels[at])] >= 0 {
                    queues[min(limit, level(next))].append(next * 16 + Int(labels[at]))
                }
            }
        }
        for at in 0..<count where labels[at] != 255 { spread(from: at, below: levels - 1) }
        for current in stride(from: levels - 1, through: 0, by: -1) {
            try Task.checkCancellation()
            var next = 0
            while next < queues[current].count {
                let entry = queues[current][next]
                next += 1
                guard labels[entry / 16] == 255 else { continue }
                labels[entry / 16] = UInt8(entry % 16)
                spread(from: entry / 16, below: current)
            }
        }
        for at in 0..<count where labels[at] == 255 {
            labels[at] = UInt8((0..<number).max { inner[at * number + $0] < inner[at * number + $1] }!)
        }
        self.labels = labels
    }

    func label(_ x: Int, _ y: Int) -> Int {
        Int(labels[min(rows - 1, max(0, y / cell)) * columns + min(columns - 1, max(0, x / cell))])
    }
}

/// Renders the picture in tiles that know nothing of each other. Fine detail
/// changes over at once, so grain is never averaged; what is wide and soft
/// changes over slowly, so no border shows.
struct StitchBlender: Sendable {
    static let tile = 512
    private static let apron = 128, bands = 5, node = 16
    private static let phases = 512

    let shots: [StitchShot]
    let geometry: StitchGeometry
    let shading: StitchShading
    let half: Double
    let size: SIMD2<Double>
    let frame: Stitcher.Frame
    let labels: StitchSeams
    let brightness: Float
    private let taps: Int
    private let filter: [Float]

    init(shots: [StitchShot], geometry: StitchGeometry, shading: StitchShading, half: Double, size: SIMD2<Double>,
         frame: Stitcher.Frame, labels: StitchSeams, brightness: Float) {
        self.shots = shots
        self.geometry = geometry
        self.shading = shading
        self.half = half
        self.size = size
        self.frame = frame
        self.labels = labels
        self.brightness = brightness
        let taps = 2 * Int((3 / frame.scale).rounded(.up))
        var filter: [Float] = []
        func sinc(_ x: Double) -> Double { x == 0 ? 1 : sin(.pi * x) / (.pi * x) }
        for phase in 0...Self.phases {
            let offset = Double(phase) / Double(Self.phases)
            let weights = (0..<taps).map { tap -> Double in
                let d = (Double(tap - taps / 2 + 1) - offset) * frame.scale
                return abs(d) >= 3 ? 0 : sinc(d) * sinc(d / 3)
            }
            let sum = weights.reduce(0, +)
            filter += weights.map { Float($0 / sum) }
        }
        self.taps = taps
        self.filter = filter
    }

    private static let floor: Float = 1 / 65536

    func render(_ left: Int, _ top: Int, _ width: Int, _ height: Int, into out: UnsafeMutablePointer<UInt16>, rowPixels: Int) {
        func store(_ x: Int, _ y: Int, _ c: SIMD3<Float>) {
            let at = (y * rowPixels + left + x) * 3
            for k in 0..<3 { out[at + k] = UInt16(min(65535, max(0, c[k] * brightness * 65535 + 0.5))) }
        }
        let l = left - Self.apron, t = top - Self.apron, side = Self.tile + 2 * Self.apron
        var used: Set<Int> = []
        for y in stride(from: t, through: t + side + labels.cell, by: labels.cell) {
            for x in stride(from: l, through: l + side + labels.cell, by: labels.cell) { used.insert(labels.label(x, y)) }
        }
        if used.count == 1, let only = used.first {
            let pixels = sample(only, left, top, width, height).pixels
            for y in 0..<height { for x in 0..<width { store(x, y, pixels[y * width + x]) } }
            return
        }
        let order = used.sorted()
        var layers: [(pixels: [SIMD3<Float>], inside: [Bool])] = order.map { sample($0, l, t, side, side) }
        var owner = [UInt8](repeating: 0, count: side * side)
        for y in 0..<side { for x in 0..<side { owner[y * side + x] = UInt8(order.firstIndex(of: labels.label(l + x, t + y))!) } }
        // Beyond its edge a shot continues as the others do.
        for n in layers.indices {
            for at in 0..<(side * side) where !layers[n].inside[at] {
                let own = Int(owner[at])
                if own != n { layers[n].pixels[at] = layers[own].pixels[at] }
            }
        }
        var sum: [[SIMD3<Float>]] = []
        for n in layers.indices {
            var picture = layers[n].pixels.map { c in SIMD3(log2(c.x + Self.floor), log2(c.y + Self.floor), log2(c.z + Self.floor)) }
            var mask = owner.map { Int($0) == n ? Float(1) : 0 }
            var edge = side
            for band in 0...Self.bands {
                if n == 0 { sum.append([SIMD3<Float>](repeating: .zero, count: edge * edge)) }
                if band == Self.bands {
                    for at in picture.indices { sum[band][at] += picture[at] * mask[at] }
                    break
                }
                let smaller = Self.reduced(picture, edge), wide = Self.enlarged(smaller, edge / 2)
                for at in picture.indices where mask[at] != 0 { sum[band][at] += (picture[at] - wide[at]) * mask[at] }
                mask = Self.reduced(mask.map { SIMD3(repeating: $0) }, edge).map(\.x)
                picture = smaller
                edge /= 2
            }
        }
        var result = sum[Self.bands]
        for band in stride(from: Self.bands - 1, through: 0, by: -1) {
            let wide = Self.enlarged(result, side >> (band + 1))
            result = zip(sum[band], wide).map(+)
        }
        for y in 0..<height {
            for x in 0..<width {
                let c = result[(y + Self.apron) * side + x + Self.apron]
                store(x, y, SIMD3(exp2(c.x), exp2(c.y), exp2(c.z)) - Self.floor)
            }
        }
    }

    /// A window of the picture as one shot has it, evened out.
    private func sample(_ shot: Int, _ left: Int, _ top: Int, _ width: Int, _ height: Int) -> (pixels: [SIMD3<Float>], inside: [Bool]) {
        let node = Self.node, columns = width / node + 2, rows = height / node + 2
        // Place on the shot and light change slowly: exact at every node.
        var places = [SIMD2<Double>](), gains = [SIMD3<Float>]()
        for y in 0..<rows {
            for x in 0..<columns {
                let film = frame.film(Double(left + x * node) + 0.5, Double(top + y * node) + 0.5, half: half)
                let u = geometry.shot(shot, film)
                places.append(u * half + size / 2 - 0.5)
                let light = shading.light(shot, u)
                gains.append(SIMD3(Float(exp2(-light.x)), Float(exp2(-light.y)), Float(exp2(-light.z))))
            }
        }
        let w = shots[shot].width, h = shots[shot].height, taps = taps
        var pixels = [SIMD3<Float>](repeating: .zero, count: width * height)
        var inside = [Bool](repeating: true, count: width * height)
        shots[shot].withCodes { codes in
            StitchShot.linear.withUnsafeBufferPointer { table in
                filter.withUnsafeBufferPointer { filter in
                    for y in 0..<height {
                        let row = y / node, fy = Double(y % node) / Double(node)
                        for x in 0..<width {
                            let at = row * columns + x / node, fx = Double(x % node) / Double(node)
                            let upper = places[at] + (places[at + 1] - places[at]) * fx
                            let lower = places[at + columns] + (places[at + columns + 1] - places[at + columns]) * fx
                            let p = upper + (lower - upper) * fy
                            if p.x < -0.5 || p.y < -0.5 || p.x > Double(w) - 0.5 || p.y > Double(h) - 0.5 { inside[y * width + x] = false }
                            let px = min(Double(w - 1), max(0, p.x)), py = min(Double(h - 1), max(0, p.y))
                            let ix = Int(px), iy = Int(py)
                            let phaseX = Int((px - Double(ix)) * Double(Self.phases) + 0.5) * taps
                            let phaseY = Int((py - Double(iy)) * Double(Self.phases) + 0.5) * taps
                            var color = SIMD3<Float>.zero
                            for j in 0..<taps {
                                let wy = filter[phaseY + j]
                                if wy == 0 { continue }
                                let line = min(h - 1, max(0, iy + j - taps / 2 + 1)) * w
                                var sum = SIMD3<Float>.zero
                                for i in 0..<taps {
                                    let wx = filter[phaseX + i]
                                    if wx == 0 { continue }
                                    let from = (line + min(w - 1, max(0, ix + i - taps / 2 + 1))) * 3
                                    sum += SIMD3(table[Int(codes[from])], table[Int(codes[from + 1])], table[Int(codes[from + 2])]) * wx
                                }
                                color += sum * wy
                            }
                            let a = Float(fx), b = Float(fy)
                            let high = gains[at] + (gains[at + 1] - gains[at]) * a
                            let low = gains[at + columns] + (gains[at + columns + 1] - gains[at + columns]) * a
                            let value = color * (high + (low - high) * b)
                            pixels[y * width + x] = value.clamped(lowerBound: .zero, upperBound: SIMD3(repeating: StitchShot.range))
                        }
                    }
                }
            }
        }
        return (pixels, inside)
    }

    private static let kernel: [Float] = [0.0625, 0.25, 0.375, 0.25, 0.0625]

    static func reduced(_ image: [SIMD3<Float>], _ edge: Int) -> [SIMD3<Float>] {
        let small = edge / 2
        var across = [SIMD3<Float>](repeating: .zero, count: small * edge), out = [SIMD3<Float>](repeating: .zero, count: small * small)
        for y in 0..<edge {
            for x in 0..<small {
                var sum = SIMD3<Float>.zero
                for k in 0..<5 { sum += image[y * edge + min(edge - 1, max(0, 2 * x + k - 2))] * kernel[k] }
                across[y * small + x] = sum
            }
        }
        for y in 0..<small {
            for x in 0..<small {
                var sum = SIMD3<Float>.zero
                for k in 0..<5 { sum += across[min(edge - 1, max(0, 2 * y + k - 2)) * small + x] * kernel[k] }
                out[y * small + x] = sum
            }
        }
        return out
    }

    /// `edge` is that of the smaller picture.
    static func enlarged(_ image: [SIMD3<Float>], _ edge: Int) -> [SIMD3<Float>] {
        let large = edge * 2
        var across = [SIMD3<Float>](repeating: .zero, count: large * edge), out = [SIMD3<Float>](repeating: .zero, count: large * large)
        @inline(__always) func mix(_ i: Int, _ read: (Int) -> SIMD3<Float>) -> SIMD3<Float> {
            let n = i / 2
            func at(_ k: Int) -> SIMD3<Float> { read(min(edge - 1, max(0, k))) }
            return i % 2 == 0 ? at(n - 1) * 0.125 + at(n) * 0.75 + at(n + 1) * 0.125 : (at(n) + at(n + 1)) * 0.5
        }
        for y in 0..<edge { for x in 0..<large { across[y * large + x] = mix(x) { image[y * edge + $0] } } }
        for y in 0..<large { for x in 0..<large { out[y * large + x] = mix(y) { across[$0 * large + x] } } }
        return out
    }
}
