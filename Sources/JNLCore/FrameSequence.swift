import Foundation

/// A caption-free strip of finished pictures. The gap is a percentage of
/// their common height (row) or width (column), independent of resolution.
public struct FrameSequenceSettings: Codable, Hashable, Sendable {
    public var vertical: Bool
    public var gap: Int
    public var background: FrameMatte
    public var longEdge: Int?
    public var format: ExportFileFormat
    public var colorSpace: ExportColorSpace

    public static let counts = 2...6
    public static let gaps = 0...20
    public static let formats: [ExportFileFormat] = [.jpeg, .tiff]
    public static let previewEdge = 1600
    public static let sourcePixels = 80_000_000
    public static let outputPixels = 48_000_000

    public init(vertical: Bool = false, gap: Int = 2, background: FrameMatte = .white, longEdge: Int? = nil,
                format: ExportFileFormat = .jpeg, colorSpace: ExportColorSpace = .sRGB) {
        self.vertical = vertical
        self.gap = gap
        self.background = background
        self.longEdge = longEdge
        self.format = format
        self.colorSpace = colorSpace
    }

    public var valid: Bool {
        Self.gaps.contains(gap) && Self.formats.contains(format) && (longEdge.map(ExportRecipe.longEdgeRange.contains) ?? true)
    }

    /// Only the picture and its colour profile. In particular there is no
    /// source for camera EXIF, catalogue text, a signature or a caption.
    public var recipe: ExportRecipe {
        ExportRecipe(format: format, bitDepth: format == .jpeg ? .eight : .sixteen,
                     colorSpace: colorSpace, filenameSuffix: "", maxLongEdge: longEdge, embedsMetadata: false)
    }

    public static func accepts(width: Int, height: Int, budget: Int? = nil) -> Bool {
        width > 0 && height > 0 && width <= 65_535 && height <= 65_535 &&
            width <= min(sourcePixels, budget ?? sourcePixels) / height
    }
}

public struct FrameSequenceLayout: Equatable, Sendable {
    public struct Cell: Equatable, Sendable {
        public let x, y, width, height: Int
        public var longEdge: Int { max(width, height) }
    }

    public let cells: [Cell]
    public let width, height: Int

    /// Use the largest common cross-axis size that needs no enlargement.
    /// Round *boundaries* just once so even six touching pictures have no
    /// seam or accumulated error. The limit includes all gaps.
    public init?(_ frames: [FilmEdgePixelSize], settings: FrameSequenceSettings, limit: Int? = nil) {
        guard settings.valid, FrameSequenceSettings.counts.contains(frames.count),
              frames.allSatisfy({ FrameSequenceSettings.accepts(width: $0.width, height: $0.height) }) else { return nil }
        let column = settings.vertical
        let side = Double(frames.map { column ? $0.width : $0.height }.min()!)
        let lengths = frames.map { side * (column ? 1 / $0.aspect : $0.aspect) }
        let gap = side * Double(settings.gap) / 100
        let length = lengths.reduce(0, +) + Double(frames.count - 1) * gap
        let edge = min(settings.longEdge ?? Int.max, limit ?? Int.max)
        guard edge > 0 else { return nil }
        let scale = min(1, Double(edge) / max(side, length))
        func scaled(_ x: Double) -> Int { Int((x * scale).rounded()) }
        let across = scaled(side), along = scaled(length)
        guard across > 0, along > 0, max(across, along) <= ExportRecipe.longEdgeRange.upperBound,
              across <= FrameSequenceSettings.outputPixels / along else { return nil }
        width = column ? across : along
        height = column ? along : across
        var start = 0.0, rectangles = [Cell]()
        for (i, distance) in lengths.enumerated() {
            let first = scaled(start)
            let after = i == lengths.count - 1 ? along : scaled(start + distance)
            guard after > first else { return nil }
            rectangles.append(column ? Cell(x: 0, y: first, width: across, height: after - first)
                                     : Cell(x: first, y: 0, width: after - first, height: across))
            start += distance + gap
        }
        cells = rectangles
    }
}

/// Opaque, top-first RGBA in the selected output space. 16-bit samples are
/// little endian. Only one developed tile is needed alongside the canvas.
public struct SequencePixels: Sendable {
    public let width, height: Int
    public let depth: ExportBitDepth
    public private(set) var data: Data

    public init(width: Int, height: Int, depth: ExportBitDepth, data: Data) throws {
        guard FrameSequenceSettings.accepts(width: width, height: height),
              data.count == width * height * (depth.rawValue / 2) else { throw PrintFileError.tooLarge }
        self.width = width
        self.height = height
        self.depth = depth
        self.data = data
    }

    public init(_ layout: FrameSequenceLayout, depth: ExportBitDepth, background: RGBValue) throws {
        let count = layout.width * layout.height
        var data = Data(count: count * (depth.rawValue / 2))
        let channels = [background.red, background.green, background.blue, 1].map { min(1, max(0, $0)) }
        data.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
            if depth == .eight {
                let word = channels.reversed().reduce(UInt32(0)) { $0 << 8 | UInt32(($1 * 255).rounded()) }
                out.baseAddress!.initializeMemory(as: UInt32.self, repeating: word.littleEndian, count: count)
            } else {
                let word = channels.reversed().reduce(UInt64(0)) { $0 << 16 | UInt64(($1 * 65535).rounded()) }
                out.baseAddress!.initializeMemory(as: UInt64.self, repeating: word.littleEndian, count: count)
            }
        }
        try self.init(width: layout.width, height: layout.height, depth: depth, data: data)
    }

    private func reduced(to cell: FrameSequenceLayout.Cell) throws -> Self {
        let stride = depth.rawValue / 2
        let sx = Double(width) / Double(cell.width), sy = Double(height) / Double(cell.height)
        var bytes = Data(count: cell.width * cell.height * stride)
        try data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            try bytes.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for y in 0..<cell.height {
                    try Task.checkCancellation()
                    let top = Double(y) * sy, bottom = Double(y + 1) * sy
                    for x in 0..<cell.width {
                        let left = Double(x) * sx, right = Double(x + 1) * sx
                        var sum = SIMD4<Double>.zero
                        for j in Int(top)..<min(height, Int(ceil(bottom))) {
                            let dy = min(Double(j + 1), bottom) - max(Double(j), top)
                            for i in Int(left)..<min(width, Int(ceil(right))) {
                                let dx = min(Double(i + 1), right) - max(Double(i), left)
                                let offset = (j * width + i) * stride
                                for k in 0..<4 {
                                    let sample = stride == 4 ? UInt16(src[offset + k]) :
                                        UInt16(littleEndian: src.loadUnaligned(fromByteOffset: offset + 2 * k, as: UInt16.self))
                                    sum[k] += Double(sample) * dx * dy
                                }
                            }
                        }
                        let out = (y * cell.width + x) * stride
                        for k in 0..<4 {
                            let value = Int((sum[k] / (sx * sy)).rounded())
                            if stride == 4 { dst[out + k] = UInt8(clamping: value) }
                            else { dst.storeBytes(of: UInt16(clamping: value).littleEndian, toByteOffset: out + 2 * k, as: UInt16.self) }
                        }
                    }
                }
            }
        }
        return try Self(width: cell.width, height: cell.height, depth: depth, data: bytes)
    }

    public mutating func draw(_ tile: Self, in cell: FrameSequenceLayout.Cell) throws {
        guard tile.depth == depth, cell.x + cell.width <= width, cell.y + cell.height <= height else {
            throw PrintFileError.tooLarge
        }
        // Export recipes have a minimum long edge. At small sizes a tile
        // can be well below that floor. Average its pixels to avoid aliasing.
        if tile.width > cell.width + 1 || tile.height > cell.height + 1 {
            try draw(tile.reduced(to: cell), in: cell)
            return
        }
        let stride = depth.rawValue / 2, row = width * stride
        // The normal export renderer performs the reduction. Accommodate
        // fractional crop/edge rounding without leaving a line of paper.
        try tile.data.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
            try data.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) in
                for y in 0..<cell.height {
                    if y % 64 == 0 { try Task.checkCancellation() }
                    let sy = (2 * y + 1) * tile.height / (2 * cell.height)
                    let input = src.baseAddress! + sy * tile.width * stride
                    let output = dst.baseAddress! + (cell.y + y) * row + cell.x * stride
                    if tile.width == cell.width {
                        output.copyMemory(from: input, byteCount: stride * tile.width)
                    } else {
                        for x in 0..<cell.width {
                            let sx = (2 * x + 1) * tile.width / (2 * cell.width)
                            (output + x * stride).copyMemory(from: input + sx * stride, byteCount: stride)
                        }
                    }
                }
            }
        }
    }
}
