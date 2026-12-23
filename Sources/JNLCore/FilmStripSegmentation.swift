import Foundation

public enum FilmStripAxis: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case horizontal
    case vertical

    public var id: String { rawValue }
}

/// Coordinates of the strip before any per-photo turns or mirrors.
public enum FilmStripRAWCoordinates: String, Codable, Hashable, Sendable {
    case sensor
    case sensorRotated180
}

public struct FilmStripFrame: Codable, Hashable, Identifiable, Sendable {
    public var index: Int
    public var crop: NormalizedRect
    public var confidence: Double

    public var id: Int { index }

    public init(index: Int, crop: NormalizedRect, confidence: Double = 1) {
        self.index = index
        self.crop = crop.clamped()
        self.confidence = min(1, max(0, confidence))
    }
}

public struct FilmStripSegmentation: Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var axis: FilmStripAxis
    public var frames: [FilmStripFrame]
    public var confidence: Double

    public init(
        version: Int = FilmStripSegmentation.currentVersion,
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        confidence: Double
    ) {
        self.version = version
        self.axis = axis
        self.frames = frames
        self.confidence = min(1, max(0, confidence))
    }

    public var hasUsableFrames: Bool {
        FilmStripLayout.isUsable(frames, axis: axis)
    }
}

/// Visual rectangle edges used by native editors on every platform. `top`
/// and `bottom` follow what the user sees while crops remain stored in the
/// bottom-left image coordinate system.
public enum FilmStripFrameEdge: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case left
    case top
    case right
    case bottom

    public var id: String { rawValue }
}

/// Deterministic manual geometry shared by the native macOS and Windows shells.
/// Leading/trailing follow visual reading order: left/right for a horizontal
/// strip and top/bottom for a vertical strip.
public enum FilmStripLayout {
    public static let minimumFrameExtent = 0.02

    public static func equalFrames(
        axis: FilmStripAxis,
        count: Int,
        leadingInset: Double = 0.02,
        trailingInset: Double = 0.02,
        crossInset: Double = 0,
        gap: Double = 0.012
    ) -> [FilmStripFrame] {
        let safeCount = min(24, max(2, count))
        let safeLeading = min(0.45, max(0, leadingInset))
        let safeTrailing = min(0.45, max(0, trailingInset))
        let safeCross = min(0.45, max(0, crossInset))
        let maximumGap = max(0, (1 - safeLeading - safeTrailing - 0.02 * Double(safeCount))
            / Double(max(1, safeCount - 1)))
        let safeGap = min(maximumGap, max(0, gap))
        let available = max(
            0.02 * Double(safeCount),
            1 - safeLeading - safeTrailing - safeGap * Double(safeCount - 1)
        )
        let extent = available / Double(safeCount)

        return (0..<safeCount).map { offset in
            let start = safeLeading + Double(offset) * (extent + safeGap)
            let crop: NormalizedRect
            switch axis {
            case .horizontal:
                crop = NormalizedRect(
                    x: start,
                    y: safeCross,
                    width: extent,
                    height: 1 - 2 * safeCross
                )
            case .vertical:
                crop = NormalizedRect(
                    x: safeCross,
                    y: 1 - start - extent,
                    width: 1 - 2 * safeCross,
                    height: extent
                )
            }
            return FilmStripFrame(index: offset + 1, crop: crop, confidence: 1)
        }
    }

    /// Clamps, sorts and numbers arbitrary frame rectangles in visual reading
    /// order. This is shared by drag editors, imported templates and batch
    /// slicing so every platform persists identical geometry.
    public static func reindexed(
        _ frames: [FilmStripFrame],
        axis: FilmStripAxis,
        preservingNumbers: Bool = false
    ) -> [FilmStripFrame] {
        let ordered = spatialOrder(frames, axis: axis, preservingNumbers: preservingNumbers)
        return ordered.first?.index == 1 ? ordered : Array(ordered.reversed())
    }

    private static func spatialOrder(
        _ frames: [FilmStripFrame], axis: FilmStripAxis, preservingNumbers: Bool
    ) -> [FilmStripFrame] {
        var ordered = frames.map { frame in
            FilmStripFrame(index: frame.index, crop: frame.crop, confidence: frame.confidence)
        }
        switch axis {
        case .horizontal:
            ordered.sort {
                $0.crop.x == $1.crop.x
                    ? $0.crop.y > $1.crop.y
                    : $0.crop.x < $1.crop.x
            }
        case .vertical:
            ordered.sort {
                $0.crop.maxY == $1.crop.maxY
                    ? $0.crop.x < $1.crop.x
                    : $0.crop.maxY > $1.crop.maxY
            }
        }
        // A half-turned template has descending frame numbers on screen.
        if preservingNumbers, ordered.indices.allSatisfy({ ordered[$0].index == ordered.count - $0 }) {
            return ordered
        }
        for index in ordered.indices { ordered[index].index = index + 1 }
        return ordered
    }

    public static func mapped(
        _ frames: [FilmStripFrame], from source: FilmStripRAWCoordinates?, to target: FilmStripRAWCoordinates?
    ) -> [FilmStripFrame] {
        guard let source, let target, source != target else { return frames }
        // Move each number with its crop, including when frame sizes differ.
        return frames.map { frame in
            let r = frame.crop
            return FilmStripFrame(
                index: frame.index,
                crop: NormalizedRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height),
                confidence: frame.confidence
            )
        }
    }

    public static func isUsable(
        _ frames: [FilmStripFrame],
        axis: FilmStripAxis,
        minimumExtent: Double = FilmStripLayout.minimumFrameExtent
    ) -> Bool {
        guard (2...24).contains(frames.count) else { return false }
        let minimum = min(0.25, max(0.001, minimumExtent))
        let ordered = reindexed(frames, axis: axis)
        guard ordered.allSatisfy({ frame in
            let crop = frame.crop
            return crop.x.isFinite && crop.y.isFinite
                && crop.width.isFinite && crop.height.isFinite
                && crop.x >= 0 && crop.y >= 0
                && crop.maxX <= 1.000_001 && crop.maxY <= 1.000_001
                && crop.width >= minimum && crop.height >= minimum
        }) else { return false }

        for index in 1..<ordered.count {
            switch axis {
            case .horizontal:
                if ordered[index - 1].crop.maxX > ordered[index].crop.x + 0.000_001 {
                    return false
                }
            case .vertical:
                if ordered[index].crop.maxY > ordered[index - 1].crop.y + 0.000_001 {
                    return false
                }
            }
        }
        return true
    }

    /// Moves one visual edge while preserving minimum size and preventing
    /// overlap with its reading-order neighbours. `frameNumber` is one-based.
    public static func movingEdge(
        in frames: [FilmStripFrame],
        axis: FilmStripAxis,
        frameNumber: Int,
        edge: FilmStripFrameEdge,
        to position: Double,
        minimumExtent: Double = FilmStripLayout.minimumFrameExtent,
        minimumGap: Double = 0
    ) -> [FilmStripFrame] {
        // Neighbour constraints are spatial even when numbering runs backwards.
        var ordered = spatialOrder(frames, axis: axis, preservingNumbers: true)
        guard let offset = ordered.firstIndex(where: { $0.index == frameNumber }) else {
            return ordered.sorted { $0.index < $1.index }
        }

        let minimum = min(0.25, max(0.001, minimumExtent))
        let gap = min(0.25, max(0, minimumGap))
        let position = min(1, max(0, position))
        var crop = ordered[offset].crop.clamped()

        switch edge {
        case .left:
            let lower = axis == .horizontal && offset > 0
                ? ordered[offset - 1].crop.maxX + gap
                : 0
            let upper = crop.maxX - minimum
            let left = min(upper, max(lower, position))
            crop.width = crop.maxX - left
            crop.x = left

        case .right:
            let lower = crop.x + minimum
            let upper = axis == .horizontal && offset + 1 < ordered.count
                ? ordered[offset + 1].crop.x - gap
                : 1
            crop.width = min(upper, max(lower, position)) - crop.x

        case .top:
            let lower = crop.y + minimum
            let upper = axis == .vertical && offset > 0
                ? ordered[offset - 1].crop.y - gap
                : 1
            let top = min(upper, max(lower, position))
            crop.height = top - crop.y

        case .bottom:
            let lower = axis == .vertical && offset + 1 < ordered.count
                ? ordered[offset + 1].crop.maxY + gap
                : 0
            let upper = crop.maxY - minimum
            let bottom = min(upper, max(lower, position))
            crop.height = crop.maxY - bottom
            crop.y = bottom
        }

        ordered[offset].crop = crop.clamped()
        ordered[offset].confidence = 1
        return ordered.sorted { $0.index < $1.index }
    }
}

public struct FilmStripTemplate: Codable, Hashable, Identifiable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var name: String
    public var summary: String
    public var axis: FilmStripAxis
    public var frames: [FilmStripFrame]
    public var rawCoordinates: FilmStripRAWCoordinates?
    public var createdAt: Date
    public var updatedAt: Date
    public var isBuiltIn: Bool

    public init(
        version: Int = FilmStripTemplate.currentVersion,
        id: UUID = UUID(),
        name: String,
        summary: String = "",
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        rawCoordinates: FilmStripRAWCoordinates? = nil,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        isBuiltIn: Bool = false
    ) {
        self.version = version
        self.id = id
        self.name = name
        self.summary = summary
        self.axis = axis
        self.frames = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: rawCoordinates != nil)
        self.rawCoordinates = rawCoordinates
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isBuiltIn = isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        summary = try values.decode(String.self, forKey: .summary)
        axis = try values.decode(FilmStripAxis.self, forKey: .axis)
        frames = try values.decode([FilmStripFrame].self, forKey: .frames)
        // Unknown coordinates must not make the entire catalog unreadable.
        rawCoordinates = try? values.decode(FilmStripRAWCoordinates.self, forKey: .rawCoordinates)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        updatedAt = try values.decode(Date.self, forKey: .updatedAt)
        isBuiltIn = try values.decode(Bool.self, forKey: .isBuiltIn)
    }

    public func frames(for target: FilmStripRAWCoordinates?) -> [FilmStripFrame] {
        let numbered = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: rawCoordinates != nil)
        return FilmStripLayout.mapped(numbered, from: rawCoordinates, to: target)
    }

    public var hasUsableLayout: Bool {
        FilmStripLayout.isUsable(frames, axis: axis)
    }

    /// Validate the serialized rectangles before reindexing can clamp bad input.
    public func portable() throws -> Self {
        var result = self
        result.name = name.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !result.name.isEmpty else { throw FilmStripTemplateDocument.ValidationError.emptyName }
        guard hasUsableLayout, frames.allSatisfy({
            let crop = $0.crop
            return crop.x >= 0 && crop.y >= 0 && crop.maxX <= 1.000_001 && crop.maxY <= 1.000_001
        }) else { throw FilmStripTemplateDocument.ValidationError.invalidLayout }
        result.frames = frames(for: rawCoordinates)
        result.isBuiltIn = false
        return result
    }
}

public struct FilmStripTemplateDocument: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var templates: [FilmStripTemplate]

    public init(
        schemaVersion: Int = FilmStripTemplateDocument.currentSchemaVersion,
        templates: [FilmStripTemplate]
    ) {
        self.schemaVersion = schemaVersion
        self.templates = templates
    }

    public enum ValidationError: Error, Equatable {
        case unsupportedSchema(Int), emptyDocument, emptyName, invalidLayout
    }

    /// A local catalog can be empty. A portable file must import in full.
    public static func decodePortable(from data: Data) throws -> Self {
        var document = try JSONDecoder().decode(Self.self, from: data)
        guard document.schemaVersion <= currentSchemaVersion else {
            throw ValidationError.unsupportedSchema(document.schemaVersion)
        }
        guard !document.templates.isEmpty else { throw ValidationError.emptyDocument }
        document.templates = try document.templates.map { try $0.portable() }
        return document
    }
}

public enum FilmStripTemplateCatalog {
    /// Compare in visual order, independent of the numbering direction of RAW frames.
    /// The aspect estimate accounts for margins, gaps and cross-axis cropping.
    public static func recommendedTemplate(
        for segmentation: FilmStripSegmentation,
        pixelSize: (width: Int, height: Int),
        from templates: [FilmStripTemplate],
        rawCoordinates: FilmStripRAWCoordinates? = nil
    ) -> FilmStripTemplate? {
        guard pixelSize.width > 0, pixelSize.height > 0 else { return nil }
        let horizontal = segmentation.axis == .horizontal
        let aspect = horizontal
            ? Double(pixelSize.width) / Double(pixelSize.height)
            : Double(pixelSize.height) / Double(pixelSize.width)
        guard aspect >= 1.45 else { return nil }
        let detected = segmentation.hasUsableFrames
            ? FilmStripLayout.reindexed(segmentation.frames, axis: segmentation.axis) : []
        var best: (template: FilmStripTemplate, score: Double)?
        for template in templates where template.axis == segmentation.axis && template.hasUsableLayout {
            let count = template.frames.count
            guard detected.isEmpty || detected.count == count else { continue }
            let width = template.frames.reduce(0) { $0 + $1.crop.width }
            let height = template.frames.reduce(0) { $0 + $1.crop.height }
            let frameAspect = aspect * (horizontal ? width / height : height / width)
            // Three-frame 120 strips tend toward square frames, 35mm toward 3:2.
            let expected = count == 3 ? 1.125 : 1.5
            let aspectError = abs(log(frameAspect / expected))
            guard aspectError <= log(detected.isEmpty ? 1.4 : 1.8) else { continue }
            var score = aspectError
            if !detected.isEmpty {
                let mapped = FilmStripLayout.mapped(template.frames, from: template.rawCoordinates, to: rawCoordinates)
                let candidate = FilmStripLayout.reindexed(mapped, axis: template.axis)
                let overlap = zip(detected, candidate).reduce(0.0) { total, pair in
                    total + intersectionOverUnion(pair.0.crop, pair.1.crop)
                } / Double(count)
                guard overlap >= 0.4 else { continue }
                score = 1 - overlap + 0.1 * aspectError
            }
            // A small advantage for the user's rig, with a stable final tie-break.
            if !template.isBuiltIn { score -= 0.05 }
            if let best, (score, template.id.uuidString) >= (best.score, best.template.id.uuidString) { continue }
            best = (template, score)
        }
        return best?.template
    }

    private static func intersectionOverUnion(_ a: NormalizedRect, _ b: NormalizedRect) -> Double {
        let width = max(0, min(a.maxX, b.maxX) - max(a.x, b.x))
        let height = max(0, min(a.maxY, b.maxY) - max(a.y, b.y))
        let intersection = width * height
        return intersection / (a.width * a.height + b.width * b.height - intersection)
    }

    public static let builtIn: [FilmStripTemplate] = [
        FilmStripTemplate(
            id: UUID(uuidString: "9B000001-4A4E-4C42-9000-000000000001")!,
            name: "35mm · 6 格",
            summary: "常见整条 35mm 翻拍，保留齿孔与边缘标记",
            axis: .horizontal,
            frames: FilmStripLayout.equalFrames(
                axis: .horizontal,
                count: 6,
                leadingInset: 0.012,
                trailingInset: 0.012,
                gap: 0.008
            ),
            createdAt: .distantPast,
            updatedAt: .distantPast,
            isBuiltIn: true
        ),
        FilmStripTemplate(
            id: UUID(uuidString: "9B000002-4A4E-4C42-9000-000000000002")!,
            name: "35mm · 4 格",
            summary: "适合四格短条或平板扫描",
            axis: .horizontal,
            frames: FilmStripLayout.equalFrames(
                axis: .horizontal,
                count: 4,
                leadingInset: 0.014,
                trailingInset: 0.014,
                gap: 0.010
            ),
            createdAt: .distantPast,
            updatedAt: .distantPast,
            isBuiltIn: true
        ),
        FilmStripTemplate(
            id: UUID(uuidString: "9B000003-4A4E-4C42-9000-000000000003")!,
            name: "120 · 3 格",
            summary: "中画幅三格长条，给片边留出完整空间",
            axis: .horizontal,
            frames: FilmStripLayout.equalFrames(
                axis: .horizontal,
                count: 3,
                leadingInset: 0.016,
                trailingInset: 0.016,
                gap: 0.014
            ),
            createdAt: .distantPast,
            updatedAt: .distantPast,
            isBuiltIn: true
        )
    ]
}

/// Finds textured frame runs separated by low-detail gaps in an elongated film
/// scan. All results are stored in bottom-left image coordinates regardless of
/// the input decoder's row order.
public enum FilmStripAnalyzer {
    public static func analyze(
        _ image: RGBA8Image,
        transferFunction: RGBA8TransferFunction = .sRGB
    ) -> FilmStripSegmentation {
        analyze(
            rgba8: image.pixels,
            width: image.width,
            height: image.height,
            transferFunction: transferFunction,
            rowOrder: .topToBottom
        )
    }

    public static func analyze(
        rgba8 pixels: [UInt8],
        width: Int,
        height: Int,
        transferFunction: RGBA8TransferFunction,
        rowOrder: RGBA8RowOrder
    ) -> FilmStripSegmentation {
        let axis: FilmStripAxis = width >= height ? .horizontal : .vertical
        let empty = FilmStripSegmentation(axis: axis, frames: [], confidence: 0)
        guard width >= 64, height >= 64, pixels.count >= width * height * 4 else {
            return empty
        }

        let longLength = axis == .horizontal ? width : height
        let shortLength = axis == .horizontal ? height : width
        let aspectRatio = Double(longLength) / Double(max(1, shortLength))
        guard aspectRatio >= 1.45 else { return empty }

        let crossStart = Int(Double(shortLength) * 0.16)
        let crossEnd = max(crossStart + 1, Int(Double(shortLength) * 0.84))
        let sampleStride = max(1, (crossEnd - crossStart) / 72)
        var lineMeans = [Double](repeating: 0, count: longLength)
        var activity = [Double](repeating: 0, count: longLength)

        for position in 0..<longLength {
            var values: [Double] = []
            values.reserveCapacity(74)
            var cross = crossStart
            while cross < crossEnd {
                let x = axis == .horizontal ? position : cross
                let y = axis == .horizontal ? cross : position
                let offset = (y * width + x) * 4
                let red = perceptual(pixels[offset], transferFunction: transferFunction)
                let green = perceptual(pixels[offset + 1], transferFunction: transferFunction)
                let blue = perceptual(pixels[offset + 2], transferFunction: transferFunction)
                values.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
                cross += sampleStride
            }

            guard !values.isEmpty else { continue }
            let mean = values.reduce(0, +) / Double(values.count)
            lineMeans[position] = mean
            let variance = values.reduce(0) { partial, value in
                let delta = value - mean
                return partial + delta * delta
            } / Double(values.count)
            var crossEdges = 0.0
            if values.count > 1 {
                for index in 1..<values.count {
                    crossEdges += abs(values[index] - values[index - 1])
                }
                crossEdges /= Double(values.count - 1)
            }
            activity[position] = sqrt(variance) + crossEdges * 0.45
        }

        for position in 1..<longLength {
            activity[position] += abs(lineMeans[position] - lineMeans[position - 1]) * 0.55
        }
        activity = smoothed(activity, radius: max(1, shortLength / 80))

        // Inter-frame gaps may occupy less than one fifth of a tightly scanned
        // strip. A lower baseline percentile keeps those gaps represented even
        // when the frame coverage is very high.
        let low = percentile(activity, fraction: 0.08)
        let high = percentile(activity, fraction: 0.78)
        let contrast = high - low
        guard contrast >= 0.012 else { return empty }
        let threshold = low + contrast * 0.30
        var active = activity.map { $0 > threshold }

        removeShortRuns(
            in: &active,
            matching: true,
            shorterThan: max(2, Int(Double(shortLength) * 0.025))
        )
        removeShortRuns(
            in: &active,
            matching: false,
            shorterThan: max(2, Int(Double(shortLength) * 0.022))
        )

        let minimumFrameLength = max(12, Int(Double(shortLength) * 0.34))
        let expansion = max(2, Int(Double(shortLength) * 0.035))
        var runs = runs(in: active, matching: true)
            .filter { $0.upperBound - $0.lowerBound >= minimumFrameLength }
        guard (2...24).contains(runs.count) else { return empty }

        for index in runs.indices {
            var lower = max(0, runs[index].lowerBound - expansion)
            var upper = min(longLength, runs[index].upperBound + expansion)
            if index > 0 {
                let boundary = (runs[index - 1].upperBound + runs[index].lowerBound) / 2
                lower = max(lower, boundary)
            }
            if index + 1 < runs.count {
                let boundary = (runs[index].upperBound + runs[index + 1].lowerBound) / 2
                upper = min(upper, boundary)
            }
            runs[index] = lower..<max(lower + 1, upper)
        }

        let lengths = runs.map { Double($0.count) }
        let meanLength = lengths.reduce(0, +) / Double(lengths.count)
        let deviation = lengths.reduce(0) { $0 + abs($1 - meanLength) } / Double(lengths.count)
        let regularity = max(0, 1 - deviation / max(meanLength, 1))
        let aspectConfidence = min(1, max(0, (aspectRatio - 1.45) / 2.2))
        let contrastConfidence = min(1, contrast / 0.12)
        let coverage = lengths.reduce(0, +) / Double(longLength)
        let coverageConfidence = min(1, max(0, coverage / 0.55))
        let confidence = min(
            1,
            0.20 + 0.28 * aspectConfidence + 0.24 * contrastConfidence
                + 0.18 * regularity + 0.10 * coverageConfidence
        )

        var frames = runs.enumerated().map { offset, run in
            let start = Double(run.lowerBound) / Double(longLength)
            let extent = Double(run.count) / Double(longLength)
            let memoryCrop: NormalizedRect
            switch axis {
            case .horizontal:
                memoryCrop = NormalizedRect(x: start, y: 0, width: extent, height: 1)
            case .vertical:
                memoryCrop = NormalizedRect(x: 0, y: start, width: 1, height: extent)
            }
            let imageCrop = rowOrder == .topToBottom
                ? memoryCrop.verticallyFlipped()
                : memoryCrop
            return FilmStripFrame(index: offset + 1, crop: imageCrop, confidence: confidence)
        }

        if axis == .vertical {
            frames.sort { $0.crop.maxY > $1.crop.maxY }
            for index in frames.indices { frames[index].index = index + 1 }
        }
        return FilmStripSegmentation(axis: axis, frames: frames, confidence: confidence)
    }

    private static func perceptual(
        _ byte: UInt8,
        transferFunction: RGBA8TransferFunction
    ) -> Double {
        let value = Double(byte) / 255
        guard transferFunction == .linearSRGB else { return value }
        if value <= 0.003_130_8 { return value * 12.92 }
        return 1.055 * pow(value, 1 / 2.4) - 0.055
    }

    private static func smoothed(_ values: [Double], radius: Int) -> [Double] {
        guard radius > 0, values.count > 2 else { return values }
        var prefix = [Double](repeating: 0, count: values.count + 1)
        for index in values.indices { prefix[index + 1] = prefix[index] + values[index] }
        return values.indices.map { index in
            let lower = max(0, index - radius)
            let upper = min(values.count, index + radius + 1)
            return (prefix[upper] - prefix[lower]) / Double(upper - lower)
        }
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let index = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * fraction)))
        return sorted[index]
    }

    private static func runs(in values: [Bool], matching target: Bool) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var index = 0
        while index < values.count {
            guard values[index] == target else {
                index += 1
                continue
            }
            let start = index
            while index < values.count, values[index] == target { index += 1 }
            result.append(start..<index)
        }
        return result
    }

    private static func removeShortRuns(
        in values: inout [Bool],
        matching target: Bool,
        shorterThan minimumLength: Int
    ) {
        for run in runs(in: values, matching: target) where run.count < minimumLength {
            for index in run { values[index] = !target }
        }
    }
}
