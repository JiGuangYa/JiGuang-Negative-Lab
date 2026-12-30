import Foundation

/// The plane a dust search runs on.
public enum DustDetectionChannel: String, Codable, Hashable, Sendable {
    /// A scanner's infrared channel: dyes are transparent to infrared, so
    /// only dust, hairs and scratches darken it (the ICE principle).
    case infrared
    /// The negative's own luminance. Small dark specks on a negative look
    /// exactly like small highlights, so this search is deliberately
    /// conservative and its spots are meant to be reviewed.
    case visible
}

/// The polarity of the defect in the untouched scan. Reversal film has the
/// opposite sign from a colour negative after its positive image is read.
public enum DustDetectionPolarity: String, Codable, Hashable, Sendable {
    case dark
    case light
}

public struct DustDetectionOptions: Hashable, Sendable {
    public var channel: DustDetectionChannel
    public var polarity: DustDetectionPolarity
    /// 0 finds only the most obvious defects, 1 the faintest.
    public var sensitivity: Double
    public var maximumDefects: Int
    /// Pixels to search (bottom-left origin), e.g. the picture aperture.
    public var searchBounds: PixelRect?

    public init(
        channel: DustDetectionChannel,
        polarity: DustDetectionPolarity = .dark,
        sensitivity: Double = 0.5,
        maximumDefects: Int = 400,
        searchBounds: PixelRect? = nil
    ) {
        self.channel = channel
        self.polarity = polarity
        self.sensitivity = min(1, max(0, sensitivity.isFinite ? sensitivity : 0.5))
        self.maximumDefects = max(0, min(HealSpot.maximumCount, maximumDefects))
        self.searchBounds = searchBounds
    }
}

/// One defect found by `DustDetector`, in pixels of the searched plane.
public struct DustDefect: Hashable, Sendable {
    /// A single point for specks, or a path along a hair or scratch.
    public var path: [PixelPoint]
    /// Repair radius, including a margin for the defect's soft edge.
    public var radius: Double
    /// Mean relative darkening of the defect against its surroundings.
    public var depth: Double
    public var area: Int

    public init(path: [PixelPoint], radius: Double, depth: Double, area: Int) {
        self.path = path
        self.radius = radius
        self.depth = depth
        self.area = area
    }
}

/// Finds dust, hairs and scratches as small dark features on a smooth
/// background: a morphological closing estimates the background without
/// them, and pixels clearly darker than it (relative to the measured noise)
/// grow into defects by hysteresis.
public enum DustDetector {
    /// Whether a fourth channel carries infrared dust data rather than
    /// ordinary transparency (constant, or a mostly 0/1 matte).
    public static func isInfraredChannel(_ plane: [Float], width: Int, height: Int) -> Bool {
        guard width > 8, height > 8, plane.count == width * height else { return false }
        let samples = strided(plane, maximum: 40_000).filter(\.isFinite)
        guard samples.count > 64 else { return false }
        let opaque = samples.filter { $0 >= 0.999 }.count
        let clear = samples.filter { $0 <= 0.001 }.count
        guard Double(opaque) < Double(samples.count) * 0.5,
              Double(clear) < Double(samples.count) * 0.5 else { return false }
        let values = samples.map(Double.init)
        let median = HealSpotRenderer.median(values)
        let spread = HealSpotRenderer.median(values.map { abs($0 - median) })
        return median > 0.05 && spread > 0.000_5
    }

    /// Whether a channel that looks like infrared actually shows the
    /// picture. Silver black-and-white film blocks infrared like visible
    /// light, so its "infrared" image is the photograph itself and every
    /// small highlight would look like dust. Compares the local detail of
    /// both planes (block means minus their smooth trend), so shared
    /// illumination falloff or scanner banding does not count.
    public static func infraredShowsPicture(
        infrared: [Float],
        luminance: [Float],
        width: Int,
        height: Int
    ) -> Bool {
        guard width >= 16, height >= 16,
              infrared.count == width * height, luminance.count == width * height else { return false }
        let block = max(2, min(width, height) / 48)
        let columns = width / block
        let rows = height / block
        guard columns >= 8, rows >= 8 else { return false }
        func means(_ plane: [Float]) -> [Double] {
            var result = [Double](repeating: 0, count: columns * rows)
            for row in 0..<rows {
                for column in 0..<columns {
                    var sum = 0.0
                    for y in (row * block)..<((row + 1) * block) {
                        for x in (column * block)..<((column + 1) * block) {
                            let value = plane[y * width + x]
                            sum += value.isFinite ? Double(max(0, value)) : 0
                        }
                    }
                    result[row * columns + column] = log(max(1e-5, sum / Double(block * block)))
                }
            }
            return result
        }
        func detail(_ values: [Double]) -> [Double] {
            var result = values
            for row in 0..<rows {
                for column in 0..<columns {
                    var sum = 0.0
                    var count = 0.0
                    for dy in -2...2 {
                        for dx in -2...2 {
                            let r = row + dy
                            let c = column + dx
                            guard r >= 0, r < rows, c >= 0, c < columns else { continue }
                            sum += values[r * columns + c]
                            count += 1
                        }
                    }
                    result[row * columns + column] = values[row * columns + column] - sum / count
                }
            }
            return result
        }
        let ir = detail(means(infrared))
        let visible = detail(means(luminance))
        let meanIR = ir.reduce(0, +) / Double(ir.count)
        let meanVisible = visible.reduce(0, +) / Double(visible.count)
        var covariance = 0.0
        var varianceIR = 0.0
        var varianceVisible = 0.0
        for index in ir.indices {
            let a = ir[index] - meanIR
            let b = visible[index] - meanVisible
            covariance += a * b
            varianceIR += a * a
            varianceVisible += b * b
        }
        guard varianceIR > 0, varianceVisible > 0 else { return false }
        let correlation = covariance / (varianceIR * varianceVisible).squareRoot()
        // The infrared detail must also be substantial, not just noise.
        let spreadIR = (varianceIR / Double(ir.count)).squareRoot()
        return correlation > 0.5 && spreadIR > 0.02
    }

    /// Closing radius in pixels for a plane of this size: larger than any
    /// dust speck, smaller than picture detail that should never be touched.
    public static func backgroundRadius(width: Int, height: Int) -> Int {
        min(24, max(3, Int((Double(max(width, height)) / 150).rounded())))
    }

    /// `plane` holds one value per pixel, rows bottom to top. `rgb`, when
    /// given for a visible search, lets genuinely opaque specks (which
    /// darken every channel alike) be told from coloured picture detail.
    public static func detect(
        plane: [Float],
        width: Int,
        height: Int,
        options: DustDetectionOptions,
        rgb: HealRaster? = nil
    ) -> [DustDefect] {
        guard width >= 8, height >= 8, plane.count == width * height, options.maximumDefects > 0 else {
            return []
        }
        let imageBounds = PixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
        let bounds = (options.searchBounds ?? imageBounds).intersection(imageBounds)
        guard bounds.width >= 8, bounds.height >= 8 else { return [] }

        let values = plane.map { $0.isFinite ? max(0, $0) : 0 }
        let radius = backgroundRadius(width: width, height: height)
        // A closing estimates the surround of a dark defect. An opening is
        // its symmetric counterpart for a bright defect on reversal film.
        let background = options.polarity == .dark
            ? rankFilter(
                rankFilter(values, width: width, height: height, radius: radius, takesMaximum: true),
                width: width, height: height, radius: radius, takesMaximum: false
            )
            : rankFilter(
                rankFilter(values, width: width, height: height, radius: radius, takesMaximum: false),
                width: width, height: height, radius: radius, takesMaximum: true
            )
        var ratio = [Float](repeating: 1, count: values.count)
        for index in values.indices where background[index] > 1e-4 {
            ratio[index] = values[index] / background[index]
        }

        // Noise from the bounds, skipping a thin border where the closing
        // is less reliable.
        var sample: [Double] = []
        let step = max(1, Int((Double(bounds.width * bounds.height) / 160_000).squareRoot().rounded(.up)))
        for y in stride(from: bounds.minY, to: bounds.maxY, by: step) {
            for x in stride(from: bounds.minX, to: bounds.maxX, by: step) {
                sample.append(Double(ratio[y * width + x]))
            }
        }
        let median = HealSpotRenderer.median(sample)
        let sigma = max(0.002, 1.4826 * HealSpotRenderer.median(sample.map { abs($0 - median) }))
        let sensitivity = options.sensitivity
        let (sigmas, minimumDepth): (Double, Double) = options.channel == .infrared
            ? (10 - 5 * sensitivity, 0.035 - 0.015 * sensitivity)
            : (18 - 5 * sensitivity, 0.10 - 0.03 * sensitivity)
        let strongDepth = max(minimumDepth, sigmas * sigma)
        let weakDepth = max(2.5 * sigma, strongDepth * 0.45)
        let direction = options.polarity == .dark ? -1.0 : 1.0
        // A faint speck can seed a search on a smooth surround. Keep the
        // growth threshold unchanged so existing edges and radii stay put.
        let seedDepth = options.channel == .visible ? strongDepth - 0.45 * minimumDepth : strongDepth
        let strongLimit = Float(median + direction * seedDepth)
        let weakLimit = Float(median + direction * weakDepth)

        var visited = [Bool](repeating: false, count: values.count)
        var defects: [(defect: DustDefect, score: Double, peakCell: Int?)] = []
        var peaks = options.channel == .visible ? PeakDensity(width: width, height: height) : nil
        let maximumArea = 6 * (2 * radius + 1) * (2 * radius + 1)
        var stack: [Int] = []
        var members: [Int] = []
        for y in bounds.minY..<bounds.maxY {
            for x in bounds.minX..<bounds.maxX {
                let seed = y * width + x
                let isStrong = options.polarity == .dark ? ratio[seed] < strongLimit : ratio[seed] > strongLimit
                guard !visited[seed], isStrong, background[seed] > 1e-3 else { continue }
                members.removeAll(keepingCapacity: true)
                stack.append(seed)
                visited[seed] = true
                var strongest = ratio[seed]
                while let index = stack.popLast() {
                    members.append(index)
                    strongest = options.polarity == .dark ? min(strongest, ratio[index]) : max(strongest, ratio[index])
                    let px = index % width
                    let py = index / width
                    for ny in max(bounds.minY, py - 1)...min(bounds.maxY - 1, py + 1) {
                        for nx in max(bounds.minX, px - 1)...min(bounds.maxX - 1, px + 1) {
                            let neighbor = ny * width + nx
                            let isWeak = options.polarity == .dark ? ratio[neighbor] < weakLimit : ratio[neighbor] > weakLimit
                            if !visited[neighbor], isWeak {
                                visited[neighbor] = true
                                stack.append(neighbor)
                            }
                        }
                    }
                }
                // Large blobs are picture detail, but a hair or scratch may
                // be long. Visible ridges are traced separately below.
                if members.count > maximumArea {
                    guard options.channel == .infrared,
                          isThinLine(members, width: width, maximumThickness: Double(2 * radius + 1))
                    else { continue }
                }
                let mean = members.reduce(0.0) { $0 + Double(ratio[$1]) } / Double(members.count)
                let depth = abs(median - mean)
                // A lone pixel must be well clear of the noise to count.
                if members.count == 1, abs(median - Double(strongest)) < strongDepth * 1.6 { continue }
                var peakCell: Int?
                if options.channel == .visible {
                    let peak = abs(median - Double(strongest))
                    let faint = peak < strongDepth
                    if faint, members.count < 4 { continue }
                    // Without infrared, picture detail (text, edges, texture,
                    // small highlights) looks like dust. Keep only small,
                    // compact specks that stand alone on a smooth surround
                    // and darken every channel alike.
                    guard isIsolatedSpeck(
                        members,
                        width: width,
                        height: height,
                        ratio: ratio,
                        closingRadius: radius,
                        noise: sigma,
                        faint: faint,
                        polarity: options.polarity
                    ) else { continue }
                    // Coloured lights count as neighbours even when they
                    // fail the opacity test themselves.
                    if !hasSolidCore(members, ratio: ratio, median: median, peak: peak, floor: weakDepth) {
                        peakCell = peaks?.record(x: x, y: y)
                    }
                    if let rgb, !darkensChannelsAlike(
                        members, width: width, rgb: rgb, polarity: options.polarity,
                        peakNoise: peakCell == nil ? nil : sigma
                    ) { continue }
                }
                for defect in shapes(of: members, width: width, depth: depth, allowStrokes: options.channel == .infrared) {
                    let score = options.channel == .visible
                        ? depth / max(1, Double(defect.area).squareRoot())
                        : depth * Double(defect.area).squareRoot()
                    defects.append((defect, score, peakCell))
                }
            }
        }
        if let peaks {
            defects.removeAll { candidate in
                guard let cell = candidate.peakCell else { return false }
                return peaks.isCrowded(cell)
            }
            for line in visibleStrokes(values, width: width, bounds: bounds, sensitivity: sensitivity, noise: sigma, rgb: rgb,
                                       polarity: options.polarity) {
                defects.append((line, line.depth * Double(line.area).squareRoot(), nil))
            }
        }
        let visibleLimit = options.channel == .visible
            ? min(options.maximumDefects, max(3, ((bounds.width * bounds.height + 99_999) / 100_000) * 3))
            : options.maximumDefects
        return defects
            .sorted { $0.score > $1.score }
            .prefix(visibleLimit)
            .map(\.defect)
    }

    /// Heal spots for defects found in a `width` × `height` plane. Sources
    /// start on the target; pick them with `HealSourceFinder`.
    public static func healSpots(
        for defects: [DustDefect],
        imageWidth width: Int,
        imageHeight height: Int,
        origin: HealSpotOrigin
    ) -> [HealSpot] {
        let w = Double(max(1, width))
        let h = Double(max(1, height))
        let shortSide = min(w, h)
        return defects.map { defect in
            let points = defect.path.map { NormalizedPoint(x: $0.x / w, y: $0.y / h) }
            return HealSpot(
                points: points,
                radius: defect.radius / shortSide,
                feather: 0.3,
                origin: origin,
                isEnabled: origin != .automatic,
                isPendingReview: origin == .automatic ? true : nil
            )
        }
    }

    // MARK: - Shapes

    static func shapes(of members: [Int], width: Int, depth: Double, allowStrokes: Bool) -> [DustDefect] {
        let count = Double(members.count)
        var meanX = 0.0
        var meanY = 0.0
        for index in members {
            meanX += Double(index % width) + 0.5
            meanY += Double(index / width) + 0.5
        }
        meanX /= count
        meanY /= count
        var farthest = 0.0
        for index in members {
            let dx = Double(index % width) + 0.5 - meanX
            let dy = Double(index / width) + 0.5 - meanY
            farthest = max(farthest, dx * dx + dy * dy)
        }
        let spread = farthest.squareRoot() + 0.5
        let thickness = Double(lineThickness(members, width: width))
        let length = count / thickness

        guard allowStrokes, length >= 8, length >= 3.5 * thickness else {
            return [DustDefect(
                path: [PixelPoint(x: meanX, y: meanY)],
                radius: spread + max(1, 0.35 * spread),
                depth: depth,
                area: members.count
            )]
        }

        // Hairs and scratches: chain cell centroids into paths so curved
        // fibres are followed instead of covered by one huge circle.
        let cell = max(3, Int((thickness * 1.5).rounded(.up)) + 1)
        var cells: [Int: (x: Double, y: Double, count: Int)] = [:]
        for index in members {
            let x = index % width
            let y = index / width
            let key = (y / cell) * 1_000_003 + x / cell
            let entry = cells[key] ?? (0, 0, 0)
            cells[key] = (entry.x + Double(x) + 0.5, entry.y + Double(y) + 0.5, entry.count + 1)
        }
        var remaining = cells.values.map { PixelPoint(x: $0.x / Double($0.count), y: $0.y / Double($0.count)) }
        let strokeRadius = thickness / 2 + max(1.25, 0.4 * thickness)
        let maximumStep = Double(cell) * 2.6
        var results: [DustDefect] = []
        while !remaining.isEmpty {
            // Start at the end farthest from the middle.
            let startIndex = remaining.indices.max {
                hypot(remaining[$0].x - meanX, remaining[$0].y - meanY)
                    < hypot(remaining[$1].x - meanX, remaining[$1].y - meanY)
            } ?? 0
            var chain = [remaining.remove(at: startIndex)]
            while let last = chain.last,
                  let nextIndex = remaining.indices.min(by: {
                      hypot(remaining[$0].x - last.x, remaining[$0].y - last.y)
                          < hypot(remaining[$1].x - last.x, remaining[$1].y - last.y)
                  }),
                  hypot(remaining[nextIndex].x - last.x, remaining[nextIndex].y - last.y) <= maximumStep {
                chain.append(remaining.remove(at: nextIndex))
            }
            let share = max(1, members.count * chain.count / max(1, cells.count))
            if chain.count == 1 {
                results.append(DustDefect(path: chain, radius: Double(cell) / 2 + strokeRadius, depth: depth, area: share))
            } else {
                // A very long fibre becomes consecutive strokes that share
                // their joints, so none of it is dropped.
                let limit = HealSpot.maximumPathPoints
                var start = 0
                while start < chain.count - 1 {
                    let end = min(chain.count, start + limit)
                    results.append(DustDefect(
                        path: Array(chain[start..<end]),
                        radius: strokeRadius,
                        depth: depth,
                        area: max(1, share * (end - start) / chain.count)
                    ))
                    start = end - 1
                }
            }
        }
        return results
    }

    /// Whether a component is a thin line (a hair or scratch) rather than
    /// a blob: long against its true width and no wider than the window.
    static func isThinLine(_ members: [Int], width: Int, maximumThickness: Double) -> Bool {
        let thickness = Double(lineThickness(members, width: width))
        let length = Double(members.count) / thickness
        return length >= 8 && length >= 3.5 * thickness && thickness <= maximumThickness
    }

    /// The component's width in pixels from its inscribed distance (a
    /// chessboard distance transform), so a curved fibre measures as thin
    /// as it is rather than as wide as its curve.
    static func lineThickness(_ members: [Int], width: Int) -> Int {
        guard !members.isEmpty else { return 1 }
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min
        for index in members {
            minX = min(minX, index % width)
            maxX = max(maxX, index % width)
            minY = min(minY, index / width)
            maxY = max(maxY, index / width)
        }
        // One empty pixel of margin so the boundary is background.
        let gridWidth = maxX - minX + 3
        let gridHeight = maxY - minY + 3
        var distance = [Int](repeating: 0, count: gridWidth * gridHeight)
        for index in members {
            distance[(index / width - minY + 1) * gridWidth + (index % width - minX + 1)] = Int.max / 2
        }
        for y in 1..<(gridHeight - 1) {
            for x in 1..<(gridWidth - 1) where distance[y * gridWidth + x] > 0 {
                let i = y * gridWidth + x
                distance[i] = min(
                    distance[i],
                    distance[i - 1] + 1,
                    distance[i - gridWidth - 1] + 1,
                    distance[i - gridWidth] + 1,
                    distance[i - gridWidth + 1] + 1
                )
            }
        }
        var deepest = 1
        for y in stride(from: gridHeight - 2, through: 1, by: -1) {
            for x in stride(from: gridWidth - 2, through: 1, by: -1) where distance[y * gridWidth + x] > 0 {
                let i = y * gridWidth + x
                distance[i] = min(
                    distance[i],
                    distance[i + 1] + 1,
                    distance[i + gridWidth + 1] + 1,
                    distance[i + gridWidth] + 1,
                    distance[i + gridWidth - 1] + 1
                )
                deepest = max(deepest, distance[i])
            }
        }
        return max(1, 2 * deepest - 1)
    }

    /// A point light tapers away from its peak. A speck can have a soft
    /// rim but a broad, opaque centre. Squaring contrast above the growth
    /// threshold gives faint rim pixels less influence than the centre.
    private static func hasSolidCore(
        _ members: [Int], ratio: [Float], median: Double, peak: Double, floor: Double
    ) -> Bool {
        guard members.count >= 5 else { return false }
        let height = peak - floor
        var core = 0, energy = 0.0
        for index in members {
            let excess = max(0, abs(Double(ratio[index]) - median) - floor)
            if 2 * excess >= height { core += 1 }
            energy += excess * excess
        }
        // A uniform ramp from zero to the peak has mean square height²/3.
        // Require that much support and a resolved half-height core.
        return core >= 5 && 3 * energy >= Double(members.count) * height * height
    }

    /// Count neighbouring peaks in constant time. Eight peaks in a 3×3
    /// group of 96 px cells is over three times the visible proposal density.
    /// A patch of ripples should not hide an isolated speck elsewhere.
    private struct PeakDensity {
        private let side = 96
        private let stride: Int
        private var counts: [Int]

        init(width: Int, height: Int) {
            // One empty cell on each side for the outermost votes.
            stride = (width - 1) / side + 3
            counts = Array(repeating: 0, count: stride * ((height - 1) / side + 3))
        }

        mutating func record(x: Int, y: Int) -> Int {
            let cell = (y / side + 1) * stride + x / side + 1
            for row in -1...1 {
                let center = cell + row * stride
                for i in (center - 1)...(center + 1) { counts[i] += 1 }
            }
            return cell
        }

        func isCrowded(_ cell: Int) -> Bool { counts[cell] >= 8 }
    }

    /// A small, round, isolated dark speck: compact (not a line or a text
    /// stroke), much smaller than the closing window, and clearly deeper
    /// than the texture of the ring around it.
    static func isIsolatedSpeck(
        _ members: [Int],
        width: Int,
        height: Int,
        ratio: [Float],
        closingRadius: Int,
        noise: Double,
        faint: Bool,
        polarity: DustDetectionPolarity
    ) -> Bool {
        let count = Double(members.count)
        var meanX = 0.0
        var meanY = 0.0
        var inside = 0.0
        for index in members {
            meanX += Double(index % width) + 0.5
            meanY += Double(index / width) + 0.5
            inside += Double(ratio[index])
        }
        meanX /= count
        meanY /= count
        inside /= count
        var xx = 0.0
        var yy = 0.0
        var xy = 0.0
        var farthest = 0.0
        for index in members {
            let dx = Double(index % width) + 0.5 - meanX
            let dy = Double(index / width) + 0.5 - meanY
            xx += dx * dx
            yy += dy * dy
            xy += dx * dy
            farthest = max(farthest, dx * dx + dy * dy)
        }
        let spread = farthest.squareRoot() + 0.5
        guard spread <= Double(closingRadius) + 1 else { return false }
        xx /= count
        yy /= count
        xy /= count
        let root = ((xx - yy) * (xx - yy) / 4 + xy * xy).squareRoot()
        let major = max(0, (xx + yy) / 2 + root)
        let minor = max(0, (xx + yy) / 2 - root)
        let length = (12 * major).squareRoot()
        let thickness = max(1, (12 * minor).squareRoot())
        guard length <= 2.2 * thickness else { return false }
        guard count >= 0.3 * Double.pi * spread * spread || count <= 3 else { return false }

        // The ring just outside the speck must be smooth.
        let inner = spread + 1.5
        let outer = inner + max(3, spread * 1.5)
        var ring: [Double] = []
        let minX = max(0, Int((meanX - outer).rounded(.down)))
        let maxX = min(width - 1, Int((meanX + outer).rounded(.up)))
        let minY = max(0, Int((meanY - outer).rounded(.down)))
        let maxY = min(height - 1, Int((meanY + outer).rounded(.up)))
        guard minX <= maxX, minY <= maxY else { return false }
        for y in minY...maxY {
            for x in minX...maxX {
                let distance = hypot(Double(x) + 0.5 - meanX, Double(y) + 0.5 - meanY)
                if distance >= inner, distance <= outer {
                    ring.append(Double(ratio[y * width + x]))
                }
            }
        }
        guard ring.count >= 12 else { return false }
        let ringMedian = HealSpotRenderer.median(ring)
        let ringSpread = 1.4826 * HealSpotRenderer.median(ring.map { abs($0 - ringMedian) })
        let ringRange = (ring.max() ?? ringMedian) - (ring.min() ?? ringMedian)
        // The lower seed threshold is only for a locally smooth background.
        if faint, ringRange > 0.04 { return false }
        let contrast = polarity == .dark ? ringMedian - inside : inside - ringMedian
        // A real speck has no continuation beyond its compact boundary. A
        // branch, wire or letter stroke usually crosses several of these
        // eight radial probes. Reject those before the colour test.
        let continuationLimit = max(0.02, 4 * max(ringSpread, noise))
        var continuations = 0
        for index in 0..<8 {
            let angle = Double(index) * Double.pi / 4
            let x = min(width - 1, max(0, Int((meanX + cos(angle) * (inner + 1.5)).rounded(.down))))
            let y = min(height - 1, max(0, Int((meanY + sin(angle) * (inner + 1.5)).rounded(.down))))
            let value = Double(ratio[y * width + x])
            let difference = polarity == .dark ? ringMedian - value : value - ringMedian
            if difference > continuationLimit { continuations += 1 }
        }
        guard continuations < 3 else { return false }
        return contrast >= 6 * max(ringSpread, noise) && contrast >= 1.5 * ringRange
    }

    /// Opaque dust blocks every wavelength alike; coloured picture detail
    /// darkens one channel much more than another.
    static func darkensChannelsAlike(
        _ members: [Int], width: Int, rgb: HealRaster, polarity: DustDetectionPolarity, peakNoise: Double?
    ) -> Bool {
        var inside = SIMD3<Double>(repeating: 0)
        var minX = Int.max
        var minY = Int.max
        var maxX = Int.min
        var maxY = Int.min
        for index in members {
            let x = index % width
            let y = index / width
            inside += rgb.pixel(x: x, y: y)
            minX = min(minX, x)
            minY = min(minY, y)
            maxX = max(maxX, x)
            maxY = max(maxY, y)
        }
        inside /= Double(members.count)
        let margin = 2 + max(maxX - minX, maxY - minY) / 2
        var ring = SIMD3<Double>(repeating: 0)
        var ringCount = 0.0
        for y in (minY - margin)...(maxY + margin) {
            for x in (minX - margin)...(maxX + margin)
            where x < minX - 1 || x > maxX + 1 || y < minY - 1 || y > maxY + 1 {
                ring += rgb.pixel(x: x, y: y)
                ringCount += 1
            }
        }
        guard ringCount > 0 else { return false }
        ring /= ringCount
        let drops = polarity == .dark
            ? SIMD3(
                1 - inside.x / max(1e-6, ring.x),
                1 - inside.y / max(1e-6, ring.y),
                1 - inside.z / max(1e-6, ring.z)
            )
            : SIMD3(
                inside.x / max(1e-6, ring.x) - 1,
                inside.y / max(1e-6, ring.y) - 1,
                inside.z / max(1e-6, ring.z) - 1
            )
        let strongest = drops.max()
        guard strongest > 0 else { return false }
        // A small peak has little shape evidence. Require proportional
        // attenuation within the measured grain of the scan.
        if let peakNoise, strongest - drops.min() > max(4 * peakNoise, 0.12 * strongest) { return false }
        return drops.min() / strongest >= 0.4
    }

    // MARK: - Morphology

    /// Separable square max (dilation) or min (erosion) filter with edge
    /// replication, O(1) per pixel (van Herk / Gil-Werman).
    static func rankFilter(
        _ plane: [Float],
        width: Int,
        height: Int,
        radius: Int,
        takesMaximum: Bool
    ) -> [Float] {
        guard radius > 0 else { return plane }
        var output = plane
        var line = [Float](repeating: 0, count: max(width, height))
        var filtered = [Float](repeating: 0, count: max(width, height))
        for y in 0..<height {
            let row = y * width
            for x in 0..<width { line[x] = output[row + x] }
            filterLine(line, count: width, radius: radius, takesMaximum: takesMaximum, into: &filtered)
            for x in 0..<width { output[row + x] = filtered[x] }
        }
        for x in 0..<width {
            for y in 0..<height { line[y] = output[y * width + x] }
            filterLine(line, count: height, radius: radius, takesMaximum: takesMaximum, into: &filtered)
            for y in 0..<height { output[y * width + x] = filtered[y] }
        }
        return output
    }

    static func filterLine(
        _ line: [Float],
        count: Int,
        radius: Int,
        takesMaximum: Bool,
        into output: inout [Float]
    ) {
        let window = 2 * radius + 1
        let padded = count + 2 * radius
        let total = (padded + window - 1) / window * window
        var values = [Float](repeating: 0, count: total)
        for index in 0..<total {
            values[index] = line[min(count - 1, max(0, index - radius))]
        }
        var prefix = values
        var suffix = values
        for start in stride(from: 0, to: total, by: window) {
            for offset in 1..<window {
                let index = start + offset
                prefix[index] = takesMaximum ? max(prefix[index - 1], values[index]) : min(prefix[index - 1], values[index])
            }
            for offset in stride(from: window - 2, through: 0, by: -1) {
                let index = start + offset
                suffix[index] = takesMaximum ? max(suffix[index + 1], values[index]) : min(suffix[index + 1], values[index])
            }
        }
        for index in 0..<count {
            let a = suffix[index]
            let b = prefix[index + 2 * radius]
            output[index] = takesMaximum ? max(a, b) : min(a, b)
        }
    }

    static func strided(_ values: [Float], maximum: Int) -> [Float] {
        guard values.count > maximum else { return values }
        let step = Double(values.count) / Double(maximum)
        return (0..<maximum).map { values[min(values.count - 1, Int(Double($0) * step))] }
    }
}

/// Dust found by a renderer's dust detection, with heal sources already chosen.
/// Infrared finds are applied; visible-light finds are proposals. Shared by the
/// macOS pipeline and the portable renderer so both report the same type.
public struct DustDetectionResult: Sendable {
    public var spots: [HealSpot]
    public var channel: DustDetectionChannel
    /// The file has an infrared channel, but it shows the picture (silver
    /// black-and-white film), so the visible-light search was used.
    public var infraredShowsPicture: Bool

    public init(spots: [HealSpot], channel: DustDetectionChannel, infraredShowsPicture: Bool = false) {
        self.spots = spots
        self.channel = channel
        self.infraredShowsPicture = infraredShowsPicture
    }
}
