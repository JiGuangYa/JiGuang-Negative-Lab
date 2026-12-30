import Foundation
import JNLCore

public enum RenderError: Error, Equatable {
    case invalidImage, invalidRegion, invalidSample, outsideAperture, requiresConversion
    case invalidFlatField, incompatibleFlatField, invalidSettings, invalidFile
    case missingStep(String)
}

/// Top row first, straight Float32 RGBA in extended linear sRGB (D65).
/// RGB must already be unassociated. Scanner IR is supplied separately and
/// never attenuates the opaque photographic output. Normalized source points
/// and heal coordinates, in contrast to memory rows, start at the bottom left.
public struct LinearImage: Sendable {
    public let width: Int
    public let height: Int
    public let pixels: [SIMD4<Float>]
    public let infrared: [Float]?
    public let clippingMode: ScanClippingMode
    public let clippingMask: [UInt8]?

    public init(width: Int, height: Int, pixels: [SIMD4<Float>], infrared: [Float]? = nil,
                clippingMode: ScanClippingMode = .display, clippingMask: [UInt8]? = nil) throws {
        guard width > 0, height > 0, width <= Int.max / 16 / height,
            pixels.count == width * height, infrared == nil || infrared?.count == pixels.count,
            clippingMask == nil || clippingMask?.count == pixels.count
        else { throw RenderError.invalidImage }
        // Validate once at the decoder boundary, never in a slider pass.
        guard pixels.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite && $0.w.isFinite }),
            infrared?.allSatisfy(\.isFinite) != false
        else { throw RenderError.invalidImage }
        self.width = width
        self.height = height
        self.pixels = pixels
        self.infrared = infrared
        self.clippingMode = clippingMode
        self.clippingMask = clippingMask
    }

    public init(width: Int, height: Int, rgba: [Float], rowOrder: RGBA8RowOrder) throws {
        guard width > 0, height > 0, width <= Int.max / 16 / height,
            rgba.count == width * height * 4
        else { throw RenderError.invalidImage }
        let pixels = rgba.withUnsafeBytes { bytes in
            (0..<(width * height)).map { i in
                let index = rowOrder == .topToBottom ? i : (height - 1 - i / width) * width + i % width
                return bytes.loadUnaligned(fromByteOffset: index * 16, as: SIMD4<Float>.self)
            }
        }
        try self.init(width: width, height: height, pixels: pixels)
    }
}

public enum RenderTarget: Sendable {
    case preview(longEdge: Int)
    case thumbnail(longEdge: Int = 240)
    /// Display coordinates are top-left normalized. Pass nil for the whole frame.
    case detail(longEdge: Double, rect: RenderRect?)
    case export(ExportRecipe)
}

public enum HealInput: Sendable {
    case scan
    case raw(lensCorrection: Bool, preview: Bool)
}

/// A snapshot of all inputs for a single render. The decoder supplies sensor
/// pixels for .sensor and the historic twice-oriented raster for nil RAW.
/// Camera orientation belongs in the adjustments, never applied again here.
public struct RenderRequest: Sendable {
    public var source: LinearImage
    public var adjustments: FilmAdjustments
    public var isConverted: Bool
    /// Reversal film: developed like any photo, but never inverted.
    public var isSlide = false
    public var target: RenderTarget
    public var analysis: FilmAnalysis?
    public var forceAnalysis = false
    /// A zoom overlay normally refuses any incomplete render.
    public var allowDetailFallback = false
    public var rollReference: RollDensityReference?
    /// Roll edge metadata and its small matte cache. A missing source is
    /// surfaced by the caller and can still render the cached two-tone edge.
    public var filmEdgeSource: FilmEdgeSourceSnapshot? = nil
    public var scanSession: DensityScanSession?
    public var sourceCrop: NormalizedRect?
    public var sourceAssetID: UUID?
    public var colorLook: CubeLUT?
    public var flatField: FlatFieldProfile?
    public var captureSignature: FlatFieldCaptureSignature?
    public var rawSourceOrientation: RAWSourceOrientation?
    public var rawOrientationFlag: Int?
    public var healInput: HealInput = .scan
    /// Full, orientation-adjusted compatibility dimensions for draft decodes.
    public var nativePixelWidth: Int?
    public var nativePixelHeight: Int?
    /// Caption of an export recipe with a gallery margin.
    public var frameLines: [FrameCaptionLine] = []
    public var text: (any TextRasterizer)?

    public init(
        source: LinearImage, adjustments: FilmAdjustments = FilmAdjustments(), isConverted: Bool = true,
        analysis: FilmAnalysis? = nil, target: RenderTarget = .preview(longEdge: 1800),
        filmEdgeSource: FilmEdgeSourceSnapshot? = nil
    ) {
        self.source = source
        self.adjustments = adjustments
        self.isConverted = isConverted
        self.analysis = analysis
        self.target = target
        self.filmEdgeSource = filmEdgeSource ?? FilmEdgeRenderContext.source
    }
}

/// Display RGBA is premultiplied. Export pixels are opaque. Rows start at the top. UInt16 channels are little endian.
/// The JPEG adapter drops opaque alpha before compression.
public struct RenderedPixels: Sendable {
    public init(width: Int, height: Int, colorSpace: ExportColorSpace, bitDepth: ExportBitDepth, data: Data) {
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        self.bitDepth = bitDepth
        self.data = data
    }
    public let width: Int
    public let height: Int
    public let colorSpace: ExportColorSpace
    public let bitDepth: ExportBitDepth
    public internal(set) var data: Data
    public var rowBytes: Int { width * bitDepth.rawValue / 2 }
}

public struct RenderHistogram: Sendable {
    public let red, green, blue: [Double]
    public let clipping: ClippingSummary
}

public struct RenderStatus: Sendable {
    public private(set) var missingStep: String?
    mutating func record(_ step: String) {
        if missingStep == nil { missingStep = step }
    }
}

public struct RenderInfo: Sendable {
    public let analysis: FilmAnalysis?
    public let crop: NormalizedRect?
    public let status: RenderStatus
    public var missingStep: String? { status.missingStep }
    public var analysisToSave: FilmAnalysis? { missingStep == nil ? analysis : nil }
    public let fullSize: RenderSize
    public let rect: RenderRect
    public let targetLongEdge: Double
    public let flatFieldRevision: UUID?
}

public struct RenderResult: Sendable {
    public let image: RenderedPixels
    public let info: RenderInfo
    public let histogram: RenderHistogram?
    public let thumbnail: RenderedPixels?
}

/// Stateless and safe to call simultaneously. Task cancellation is propagated
/// between row bands. Keep the task handle and cancel it when a slider moves.
public enum Renderer {}

public extension RenderedPixels {
    /// Already encoded, top-first rows for a file encoder. No second
    /// development or transfer curve is applied to the completed strip.
    init(_ pixels: SequencePixels, colorSpace: ExportColorSpace, rows: Range<Int>) {
        let stride = pixels.width * (pixels.depth.rawValue / 2)
        self.init(width: pixels.width, height: rows.count, colorSpace: colorSpace, bitDepth: pixels.depth,
                  data: pixels.data.subdata(in: (rows.lowerBound * stride)..<(rows.upperBound * stride)))
    }
}

/// Keep one per independently displayed preview. A slider update cancels
/// its predecessor, and a superseded result cannot replace a newer frame.
/// The actor stays responsive while the CPU work runs off the UI executor.
public actor PreviewRenderer {
    private var pending: Task<RenderResult, Error>?

    public init() {}

    public func cancel() {
        pending?.cancel()
        pending = nil
    }

    public func render(_ request: RenderRequest) async throws -> RenderResult {
        try Task.checkCancellation()
        if case .export = request.target { throw RenderError.invalidSettings }
        pending?.cancel()
        let task = Task.detached(priority: Task.currentPriority) { try Renderer.render(request) }
        pending = task
        defer { if pending == task { pending = nil } }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: {
            task.cancel()
        }
        guard pending == task, !task.isCancelled else { throw CancellationError() }
        try Task.checkCancellation()
        return try result.get()
    }
}

extension RenderInfo {
    /// Reuse a detail tile for small pans and zoom changes. Native zoom
    /// requires full scale to avoid softening dust and grain at 100%.
    public func covers(_ visible: RenderRect, requiredLongEdge: Double, nativeLongEdge: Double) -> Bool {
        let minimum = requiredLongEdge >= nativeLongEdge ? nativeLongEdge - 1e-6 : 0.9 * requiredLongEdge
        return targetLongEdge >= minimum && !visible.isEmpty && rect.x - 1e-12 <= visible.x
            && rect.y - 1e-12 <= visible.y && rect.maxX + 1e-12 >= visible.maxX
            && rect.maxY + 1e-12 >= visible.maxY
    }
}
