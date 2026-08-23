import Foundation
import JNLCore

enum LibrarySection: String, CaseIterable, Identifiable, Codable {
    case roll
    case allPhotos
    case recentImports
    case recentlyEdited
    case trash
    case favorites
    case unconverted
    case missingOriginals

    var id: String { rawValue }

    var title: String {
        switch self {
        case .roll: "当前胶卷"
        case .allPhotos: "全部照片"
        case .recentImports: "最近导入"
        case .recentlyEdited: "最近编辑"
        case .trash: "回收站"
        case .favorites: "收藏"
        case .unconverted: "未校正负片"
        case .missingOriginals: "离线原片"
        }
    }

    var symbol: String {
        switch self {
        case .roll: "film.stack"
        case .allPhotos: "photo.on.rectangle.angled"
        case .recentImports: "clock.arrow.circlepath"
        case .recentlyEdited: "slider.horizontal.3"
        case .trash: "trash"
        case .favorites: "star"
        case .unconverted: "circle.lefthalf.filled"
        case .missingOriginals: "externaldrive.badge.exclamationmark"
        }
    }
}

extension BorderTone {
    var title: String {
        switch self {
        case .warmWhite: "暖白"
        case .charcoal: "炭黑"
        case .transparent: "透明"
        }
    }
}

extension NegativeConversionMethod {
    var title: String {
        switch self {
        case .densityV1: "JNL 密度"
        case .adaptiveLegacy: "0.14 兼容"
        }
    }
}

enum AssetSelectionMode: Sendable {
    case single
    case toggle
    case range
}

enum SpatialEditingMode: String, Sendable {
    case none
    case neutralWhiteBalance
    case radialMask
    case densityFilmBase
    case densityMaximum
}

enum AssetSortOrder: String, CaseIterable, Identifiable, Sendable {
    case filenameAscending
    case importNewest
    case ratingDescending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .filenameAscending: "按文件名"
        case .importNewest: "最新导入"
        case .ratingDescending: "评分优先"
        }
    }
}

enum BatchOperationKind: String, Sendable {
    case conversion

    var title: String {
        switch self {
        case .conversion: "批量去色罩"
        }
    }
}

struct BatchOperationState: Equatable, Sendable {
    var kind: BatchOperationKind?
    var total = 0
    var completed = 0
    var failed = 0
    var currentFilename = ""
    var isCancelling = false

    static let idle = BatchOperationState()

    var isRunning: Bool { kind != nil }

    var fractionCompleted: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    var progressLabel: String {
        guard let kind else { return "" }
        if isCancelling { return "正在取消…" }
        let current = min(total, completed + 1)
        return "\(kind.title) \(current)/\(total)"
    }
}

struct FilmAsset: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var url: URL
    var filename: String
    var importedAt: Date
    var capturedAt: Date?
    var isFavorite: Bool
    var rating: Int
    var colorLabel: Int
    var isConverted: Bool
    var isEdited: Bool
    var adjustments: FilmAdjustments
    /// Optional so v0.3 and earlier libraries decode without migration.
    var filmAnalysis: FilmAnalysis?
    /// Soft-delete marker. JNL never deletes the linked original from disk.
    var trashedAt: Date?
    /// Optional source-space crop for a non-destructive virtual frame. Missing
    /// in v0.9 and earlier libraries and therefore decodes as nil.
    var sourceCrop: NormalizedRect?
    /// The unsplit library asset that owns the linked original file.
    var sourceAssetID: UUID?
    /// One-based reading-order index within the source strip.
    var sourceFrameIndex: Int?

    init(
        id: UUID = UUID(),
        url: URL,
        filename: String? = nil,
        importedAt: Date = .now,
        capturedAt: Date? = nil,
        isFavorite: Bool = false,
        rating: Int = 0,
        colorLabel: Int = 0,
        isConverted: Bool = false,
        isEdited: Bool = false,
        adjustments: FilmAdjustments = FilmAdjustments(),
        filmAnalysis: FilmAnalysis? = nil,
        trashedAt: Date? = nil,
        sourceCrop: NormalizedRect? = nil,
        sourceAssetID: UUID? = nil,
        sourceFrameIndex: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.filename = filename ?? url.lastPathComponent
        self.importedAt = importedAt
        self.capturedAt = capturedAt
        self.isFavorite = isFavorite
        self.rating = rating
        self.colorLabel = colorLabel
        self.isConverted = isConverted
        self.isEdited = isEdited
        self.adjustments = adjustments
        self.filmAnalysis = filmAnalysis
        self.trashedAt = trashedAt
        self.sourceCrop = sourceCrop?.clamped()
        self.sourceAssetID = sourceAssetID
        self.sourceFrameIndex = sourceFrameIndex
    }

    var isVirtualFrame: Bool {
        sourceCrop != nil && sourceAssetID != nil && sourceFrameIndex != nil
    }

    var sourceFilename: String {
        url.lastPathComponent
    }

    var filenameStem: String {
        (filename as NSString).deletingPathExtension
    }
}

struct FilmRoll: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    var createdAt: Date
    var sourceFolder: URL?
    var filmStock: String
    /// One self-contained calibration for the fixed camera/light setup used by
    /// this roll. Optional keeps all pre-0.16 libraries source-compatible.
    var flatFieldProfile: FlatFieldProfile?
    var assets: [FilmAsset]

    init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = .now,
        sourceFolder: URL? = nil,
        filmStock: String = "Kodak Gold 200",
        flatFieldProfile: FlatFieldProfile? = nil,
        assets: [FilmAsset] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceFolder = sourceFolder
        self.filmStock = filmStock
        self.flatFieldProfile = flatFieldProfile
        self.assets = assets
    }
}

struct ImageMetadata: Sendable, Equatable {
    var pixelWidth = 0
    var pixelHeight = 0
    var camera = "未知相机"
    var lens = "未知镜头"
    var cameraSerial: String?
    var lensSerial: String?
    var focalLengthMM: Double?
    var apertureFNumber: Double?
    /// ImageIO EXIF orientation before decoding. Pixel dimensions above are
    /// already normalized to the displayed orientation.
    var sourceOrientation = 1
    var capturedAt: Date?

    var megapixels: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        let value = Double(pixelWidth * pixelHeight) / 1_000_000
        return String(format: "%.1f MP", value)
    }

    var flatFieldCaptureSignature: FlatFieldCaptureSignature {
        FlatFieldCaptureSignature(
            camera: knownValue(camera, placeholder: "未知相机"),
            cameraSerial: knownValue(cameraSerial),
            lens: knownValue(lens, placeholder: "未知镜头"),
            lensSerial: knownValue(lensSerial),
            focalLengthMM: focalLengthMM,
            apertureFNumber: apertureFNumber,
            sourceOrientation: (1...8).contains(sourceOrientation) ? sourceOrientation : nil
        )
    }

    private func knownValue(_ value: String?, placeholder: String? = nil) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != placeholder else { return nil }
        return trimmed
    }
}

struct HistogramData: Sendable, Equatable {
    var red: [Double]
    var green: [Double]
    var blue: [Double]

    static let empty = HistogramData(
        red: Array(repeating: 0, count: 64),
        green: Array(repeating: 0, count: 64),
        blue: Array(repeating: 0, count: 64)
    )
}
