import Foundation

/// The fine detail of one untouched scan, small enough to keep for a roll.
///
/// Dust on the sensor, the lens or the light source lies at the same place of
/// every scan while the pictures change. Compared as density, what it takes
/// away is the same wherever it lies.
public struct FixedDustTrace: Sendable {
    /// Specks have a few pixels at this size.
    public static let longEdge = 1_400
    static let invalid = Int8.min
    private static let detailScale: Float = 800
    private static let densityScale: Float = 16_000

    public let width: Int
    public let height: Int
    /// Density above the surroundings, the bottom row first.
    let detail: [Int8]
    private let density: [UInt16]
    /// How busy the picture is around, for blocks of four pixels.
    private let unrest: [Float]
    private static let block = 4
    /// The picture in coarse blocks without its slow falloff, to tell scenes.
    let scene: [Float]

    /// `area` is the picture on the scan. Film edges and holders outside of
    /// it lie still as well and are no dust.
    public init(_ scan: ScanMap, area: NormalizedRect? = nil) {
        width = scan.width
        height = scan.height
        let source = scan.density, width = scan.width, height = scan.height
        var density = [Float](repeating: 0, count: source.count)
        for y in 0..<height {
            let row = (height - 1 - y) * width
            for x in 0..<width { density[y * width + x] = source[row + x] }
        }
        let area = (area ?? NormalizedRect(x: 0.04, y: 0.04, width: 0.92, height: 0.92)).clamped()
        let inset = max(2, min(width, height) / 100)
        let bounds = PixelRect(
            minX: Int(area.x * Double(width)) + inset, minY: Int(area.y * Double(height)) + inset,
            maxX: Int((area.x + area.width) * Double(width)) - inset, maxY: Int((area.y + area.height) * Double(height)) - inset)
        let reach = Self.reach(width: width, height: height)
        let smooth = Self.blurred(density, width: width, bounds: bounds, radius: 1)
        var level = Self.blurred(density, width: width, bounds: bounds, radius: reach)
        // A speck must not raise the level it is compared with.
        for y in bounds.minY..<bounds.maxY {
            for x in bounds.minX..<bounds.maxX {
                let i = y * width + x
                level[i] = min(level[i] + 0.03, max(level[i] - 0.03, smooth[i]))
            }
        }
        level = Self.blurred(level, width: width, bounds: bounds, radius: reach)
        var detail = [Int8](repeating: Self.invalid, count: density.count)
        for y in bounds.minY..<bounds.maxY {
            for x in bounds.minX..<bounds.maxX {
                let i = y * width + x
                detail[i] = Int8(min(127, max(-127, ((smooth[i] - level[i]) * Self.detailScale).rounded())))
            }
        }
        self.detail = detail
        self.density = density.map { UInt16(min(65_535, max(0, $0 * Self.densityScale))) }
        let squares = detail.map { $0 == Self.invalid ? 0 : Float($0) * Float($0) / (Self.detailScale * Self.detailScale) }
        let power = Self.blurred(squares, width: width, bounds: bounds, radius: reach * 2)
        let blocks = (width + Self.block - 1) / Self.block
        unrest = (0..<blocks * ((height + Self.block - 1) / Self.block)).map { i in
            let x = min(width - 1, i % blocks * Self.block + 1), y = min(height - 1, i / blocks * Self.block + 1)
            // Grain and rounding are always there.
            return max(0.005, power[y * width + x].squareRoot())
        }
        scene = Self.scene(density, width: width, height: height)
    }

    static func reach(width: Int, height: Int) -> Int { max(10, max(width, height) / 70) }

    func excess(_ index: Int) -> Double? {
        detail[index] == Self.invalid ? nil : Double(detail[index]) / Double(Self.detailScale)
    }

    func unrest(_ index: Int) -> Double {
        Double(unrest[index / width / Self.block * ((width + Self.block - 1) / Self.block) + index % width / Self.block])
    }

    /// The light around some pixels, for finding a source.
    func raster(_ rect: PixelRect) -> HealRaster {
        let rect = rect.intersection(PixelRect(minX: 0, minY: 0, maxX: width, maxY: height))
        var pixels: [Float] = []
        pixels.reserveCapacity(max(0, rect.maxX - rect.minX) * max(0, rect.maxY - rect.minY) * 4)
        for y in rect.minY..<rect.maxY {
            for x in rect.minX..<rect.maxX {
                let light = Float(pow(10, -Double(density[y * width + x]) / Double(Self.densityScale)))
                pixels.append(contentsOf: [light, light, light, 1])
            }
        }
        return HealRaster(width: rect.maxX - rect.minX, height: rect.maxY - rect.minY, originX: rect.minX, originY: rect.minY, pixels: pixels)
    }

    /// Mean of a square around every pixel, of the pixels inside `bounds`.
    private static func blurred(_ values: [Float], width: Int, bounds: PixelRect, radius: Int) -> [Float] {
        var result = values
        let columns = bounds.maxX - bounds.minX, rows = bounds.maxY - bounds.minY
        guard columns > 0, rows > 0 else { return result }
        var sums = [Double](repeating: 0, count: (columns + 1) * (rows + 1))
        for y in 0..<rows {
            var line = 0.0
            for x in 0..<columns {
                line += Double(values[(y + bounds.minY) * width + x + bounds.minX])
                sums[(y + 1) * (columns + 1) + x + 1] = sums[y * (columns + 1) + x + 1] + line
            }
        }
        for y in 0..<rows {
            let low = max(0, y - radius), high = min(rows, y + radius + 1)
            for x in 0..<columns {
                let left = max(0, x - radius), right = min(columns, x + radius + 1)
                let sum = sums[high * (columns + 1) + right] - sums[low * (columns + 1) + right]
                    - sums[high * (columns + 1) + left] + sums[low * (columns + 1) + left]
                result[(y + bounds.minY) * width + x + bounds.minX] = Float(sum / Double((high - low) * (right - left)))
            }
        }
        return result
    }

    private static func scene(_ density: [Float], width: Int, height: Int) -> [Float] {
        let block = max(2, max(width, height) / 48), columns = width / block, rows = height / block
        guard columns > 4, rows > 4 else { return [] }
        var means = [Float](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                var sum: Float = 0
                for y in stride(from: row * block, to: (row + 1) * block, by: 2) {
                    for x in stride(from: column * block, to: (column + 1) * block, by: 2) { sum += density[y * width + x] }
                }
                let side = Float((block + 1) / 2)
                means[row * columns + column] = sum / (side * side)
            }
        }
        // The outermost blocks show the holder rather than the picture.
        let middle = PixelRect(minX: 2, minY: 2, maxX: columns - 2, maxY: rows - 2)
        let slow = blurred(means, width: columns, bounds: middle, radius: 5)
        return (middle.minY..<middle.maxY).flatMap { y in
            (middle.minX..<middle.maxX).map { means[y * columns + $0] - slow[y * columns + $0] }
        }
    }

    /// The same subject from the same place, say a bracketed exposure. Its
    /// details lie still like dust, so such scans count as one.
    func showsSameScene(as other: FixedDustTrace) -> Bool {
        guard scene.count == other.scene.count, !scene.isEmpty else { return false }
        var a = 0.0, b = 0.0, both = 0.0
        for (x, y) in zip(scene, other.scene) {
            a += Double(x * x)
            b += Double(y * y)
            both += Double(x * y)
        }
        let count = Double(scene.count)
        // An even surface looks like any other.
        guard (a / count).squareRoot() > 0.01, (b / count).squareRoot() > 0.01 else { return false }
        return both / (a * b).squareRoot() > 0.8
    }
}

/// Dust that lies at the same place of every scan.
public struct FixedDust: Sendable {
    /// Fewer scenes than this cannot tell dust from a detail of the picture.
    public static let minimumScenes = 4
    /// Enough to be sure, however long the roll is.
    public static let sampleLimit = 24
    public static let maximumFinds = 60
    /// Less than this nobody sees.
    static let minimumDepth = 0.02

    public let width: Int
    public let height: Int
    public let defects: [DustDefect]

    /// nil if the scans show fewer than four different scenes.
    public init?(_ traces: [FixedDustTrace]) {
        guard let first = traces.first else { return nil }
        var scenes: [FixedDustTrace] = []
        for trace in traces where trace.width == first.width && trace.height == first.height {
            if !scenes.contains(where: trace.showsSameScene) { scenes.append(trace) }
        }
        guard scenes.count >= Self.minimumScenes else { return nil }
        width = first.width
        height = first.height
        defects = Self.find(scenes, width: width, height: height)
    }

    private static func find(_ scenes: [FixedDustTrace], width: Int, height: Int) -> [DustDefect] {
        // The mean of all scenes, by how quiet each is there.
        var sums = [Float](repeating: 0, count: width * height), weights = sums
        for scene in scenes {
            for i in sums.indices {
                guard let excess = scene.excess(i) else { continue }
                let unrest = scene.unrest(i), weight = Float(1 / (unrest * unrest))
                sums[i] += Float(excess) * weight
                weights[i] += weight
            }
        }
        func mean(_ index: Int) -> Double { weights[index] > 0 ? Double(sums[index] / weights[index]) : 0 }

        /// What the scenes agree on that are quiet enough to tell.
        func certain(_ index: Int) -> Double? {
            let mean = mean(index)
            guard mean > Self.minimumDepth * 0.7 else { return nil }
            var values: [Double] = [], evidence = 0.0
            for scene in scenes {
                guard let excess = scene.excess(index) else { continue }
                let unrest = scene.unrest(index)
                guard unrest < mean * 0.7 else { continue }
                values.append(excess)
                evidence += min(8, excess / unrest)
            }
            // Chance puts details of a few scenes on one spot, but not this
            // clearly.
            guard values.count >= minimumScenes, evidence / Double(values.count).squareRoot() >= 6 else { return nil }
            values.sort()
            let middle = LinearDensityAnalyzer.median(values)
            let needed = values.count < 8 ? values.count : Int((Double(values.count) * 0.7).rounded(.up))
            return middle >= Self.minimumDepth && values[values.count - needed] >= middle * 0.35 ? middle : nil
        }

        /// Dust on the film of one scene must not add to the shape.
        func usual(_ index: Int, _ depth: Double) -> Double {
            var all: [Double] = [], quiet: [Double] = []
            for scene in scenes {
                guard let excess = scene.excess(index) else { continue }
                all.append(excess)
                if scene.unrest(index) < depth { quiet.append(excess) }
            }
            return LinearDensityAnalyzer.median(quiet.count >= minimumScenes ? quiet : all)
        }

        var seeds: [(index: Int, depth: Double)] = sums.indices.compactMap { i in certain(i).map { (i, $0) } }
        seeds.sort { $0.depth > $1.depth }

        let reach = FixedDustTrace.reach(width: width, height: height)
        var visited = Set<Int>(), found: [DustDefect] = []
        for seed in seeds where !visited.contains(seed.index) {
            var members: [Int] = [], stack = [seed.index], sum = 0.0, isWhole = true
            visited.insert(seed.index)
            while let index = stack.popLast() {
                members.append(index)
                sum += usual(index, seed.depth)
                guard members.count <= reach * reach * 4 else { isWhole = false; break }
                let x = index % width, y = index / width
                for (nx, ny) in [(x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)] {
                    guard nx >= 0, ny >= 0, nx < width, ny < height, weights[ny * width + nx] > 0 else {
                        // Cut off by the edge of the picture: an edge, not dust.
                        isWhole = false
                        continue
                    }
                    let next = ny * width + nx
                    if !visited.contains(next), usual(next, seed.depth) >= seed.depth * 0.45 {
                        visited.insert(next)
                        stack.append(next)
                    }
                }
            }
            guard isWhole, members.count > 1 else { continue }
            let columns = members.map { $0 % width }, rows = members.map { $0 / width }
            let extent = hypot(Double(columns.max()! - columns.min()!), Double(rows.max()! - rows.min()!))
            // Hairs are long for their size, whatever way they curl.
            let shapes = DustDetector.shapes(
                of: members, width: width, depth: sum / Double(members.count), allowStrokes: extent > 2.2 * Double(members.count).squareRoot()
            )
            // Dust stands alone. The end of an edge or a pattern does not.
            for shape in shapes where shape.path.count > 1 || isAlone(shape, width: width, height: height, depth: seed.depth, { usual($0, seed.depth) }) {
                found.append(shape)
            }
            // The soft rim belongs to the speck and is not another one.
            for index in members {
                let x = index % width, y = index / width
                for ny in max(0, y - 3)...min(height - 1, y + 3) {
                    for nx in max(0, x - 3)...min(width - 1, x + 3) { visited.insert(ny * width + nx) }
                }
            }
            if found.count >= maximumFinds { break }
        }
        return Array(found.prefix(maximumFinds))
    }

    private static func isAlone(_ shape: DustDefect, width: Int, height: Int, depth: Double, _ usual: (Int) -> Double) -> Bool {
        guard let center = shape.path.first else { return false }
        let distance = shape.radius * 1.5 + 3
        var around = 0.0
        for step in 0..<16 {
            let angle = Double(step) * .pi / 8
            let x = Int(center.x + distance * cos(angle)), y = Int(center.y + distance * sin(angle))
            guard x >= 0, y >= 0, x < width, y < height else { continue }
            around += max(0, usual(y * width + x))
        }
        return around / 16 < depth * 0.25
    }

    /// Whether the speck can be made out here. Over busy detail nobody sees
    /// it, and a repair would only do harm.
    public func isVisible(_ index: Int, in trace: FixedDustTrace) -> Bool {
        guard trace.width == width, trace.height == height, defects.indices.contains(index) else { return false }
        let defect = defects[index]
        var sum = 0.0, count = 0.0
        for point in defect.path {
            let x = min(width - 1, Int(point.x)), y = min(height - 1, Int(point.y))
            guard trace.unrest(y * width + x) < defect.depth else { return false }
            for ny in max(0, y - 1)...min(height - 1, max(0, y + 1)) {
                for nx in max(0, x - 1)...min(width - 1, max(0, x + 1)) {
                    guard let value = trace.excess(ny * width + nx) else { return false }
                    sum += value
                    count += 1
                }
            }
        }
        return count > 0 && sum / count > defect.depth * 0.5
    }

    /// Ordinary repairs for the finds that show in this scan, by find.
    public func repairs(in trace: FixedDustTrace, area: NormalizedRect? = nil) -> [Int: HealSpot] {
        let spots = DustDetector.healSpots(for: defects, imageWidth: width, imageHeight: height, origin: .automatic)
        let pixels = spots.map { $0.pixelSpot(imageWidth: width, imageHeight: height) }
        let allowed = area.map { area in
            PixelRect(minX: Int(area.x * Double(width)), minY: Int(area.y * Double(height)),
                      maxX: Int((area.x + area.width) * Double(width)), maxY: Int((area.y + area.height) * Double(height)))
        }
        var result: [Int: HealSpot] = [:]
        for index in defects.indices where isVisible(index, in: trace) {
            var others = pixels
            others.remove(at: index)
            guard let offset = HealSourceFinder.bestOffset(
                for: pixels[index], in: trace.raster(HealSourceFinder.searchBounds(for: pixels[index])), allowed: allowed, avoiding: others
            ) else { continue }
            var spot = spots[index]
            spot.id = UUID()
            spot.source = NormalizedPoint(x: spot.anchor.x + offset.dx / Double(width), y: spot.anchor.y + offset.dy / Double(height)).clamped()
            spot.isEnabled = true
            spot.isPendingReview = false
            result[index] = spot
        }
        return result
    }
}
