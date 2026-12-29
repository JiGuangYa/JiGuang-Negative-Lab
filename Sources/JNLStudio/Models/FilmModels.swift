import Foundation
import JNLCore

package enum LibrarySection: String, CaseIterable, Identifiable, Codable {
    case roll
    case allPhotos
    case recentImports
    case recentlyEdited
    case trash
    case favorites
    case unconverted
    case missingOriginals
    /// The album chosen by `selectedAlbumID`.
    case smartAlbum

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .roll: L10n.text("当前胶卷")
        case .allPhotos: L10n.text("全部照片")
        case .recentImports: L10n.text("最近导入")
        case .recentlyEdited: L10n.text("最近编辑")
        case .trash: L10n.text("回收站")
        case .favorites: L10n.text("收藏")
        case .unconverted: L10n.text("未校正负片")
        case .missingOriginals: L10n.text("离线原片")
        case .smartAlbum: L10n.text("智能相簿")
        }
    }

    package var symbol: String {
        switch self {
        case .roll: "film.stack"
        case .allPhotos: "photo.on.rectangle.angled"
        case .recentImports: "clock.arrow.circlepath"
        case .recentlyEdited: "slider.horizontal.3"
        case .trash: "trash"
        case .favorites: "heart"
        case .unconverted: "circle.lefthalf.filled"
        case .missingOriginals: "externaldrive.badge.exclamationmark"
        case .smartAlbum: "gearshape"
        }
    }
}

package extension BorderTone {
    var title: String {
        switch self {
        case .warmWhite: L10n.text("暖白")
        case .charcoal: L10n.text("炭黑")
        case .transparent: L10n.text("透明")
        }
    }
}

package extension CropAspectPreset {
    var title: String {
        L10n.catalogueTitle("windows." + rawValue, fallback: self == .original ? "原始比例" : ratioLabel ?? "自由")
    }

    var shortTitle: String {
        self == .original ? L10n.catalogueTitle("windows.crop.shortOriginal", fallback: "原始") : ratioLabel ?? title
    }

    func menuTitle(near: CropAspectPreset?) -> String {
        let label = dimensions.map { "\(title) · \($0)" } ?? title
        return self == near ? label + " · " + L10n.catalogueTitle("windows.crop.near", fallback: "接近当前画幅") : label
    }
}

package extension NegativeConversionMethod {
    var title: String {
        switch self {
        case .densityV1: L10n.text("JNL 密度")
        case .adaptiveLegacy: L10n.text("0.14 兼容")
        }
    }
}

package extension ColorPaperResponse {
    var title: String {
        switch self {
        case .neutral: L10n.catalogueTitle("windows.paperResponse.neutral", fallback: "中性")
        case .soft: L10n.catalogueTitle("windows.paperResponse.soft", fallback: "柔和")
        case .contrasty: L10n.catalogueTitle("windows.paperResponse.contrasty", fallback: "反差")
        }
    }
}

/// Preferences domain. `JNL_DEFAULTS_SUITE` isolates QA and diagnostics runs
/// from the user's real preferences, like the `JNL_*_PATH` data overrides.
package enum AppDefaults {
    package nonisolated(unsafe) static let store: UserDefaults = {
        if let suite = ProcessInfo.processInfo.environment["JNL_DEFAULTS_SUITE"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !suite.isEmpty,
           let defaults = UserDefaults(suiteName: suite) {
            return defaults
        }
        return .standard
    }()
}

/// Culling preference: advance to the next photo after a keyboard rating,
/// color label or favorite.
package enum AutoAdvance {
    package static let defaultsKey = "JNLAutoAdvanceAfterMarking"
}

/// Long edge of the interactive preview render. Higher values stay sharp when
/// zoomed in, at the cost of decode time and memory.
package enum PreviewQuality: String, CaseIterable, Identifiable, Sendable, Codable {
    case standard
    case high
    case maximum

    package static let defaultsKey = "JNLPreviewQuality"

    package static var current: PreviewQuality { current(in: AppDefaults.store) }

    package static func current(in defaults: UserDefaults) -> PreviewQuality {
        defaults.string(forKey: defaultsKey).flatMap(PreviewQuality.init(rawValue:)) ?? .standard
    }

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .standard: L10n.text("标准（1800 px）")
        case .high: L10n.text("高（2600 px）")
        case .maximum: L10n.text("极高（3600 px）")
        }
    }

    package var maxDimension: CGFloat {
        switch self {
        case .standard: 1_800
        case .high: 2_600
        case .maximum: 3_600
        }
    }
}

package enum AssetSelectionMode: String, Sendable, Codable {
    case single
    case toggle
    case range
}

package enum SpatialEditingMode: String, Sendable, Codable {
    case none
    case neutralWhiteBalance
    case greyPair
    case fade
    case radialMask
    case densityFilmBase
    case densityMaximum
    case straightenLine
    case colorChecker
    case healSpots
    case crop
}

package enum AssetSortOrder: String, CaseIterable, Identifiable, Sendable, Codable {
    case filenameAscending
    case filenameDescending
    case importNewest
    case importOldest
    case ratingDescending
    case colorLabel
    case frameNumber

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .filenameAscending: L10n.text("文件名（A–Z）")
        case .filenameDescending: L10n.text("文件名（Z–A）")
        case .importNewest: L10n.text("最新导入")
        case .importOldest: L10n.text("最早导入")
        case .ratingDescending: L10n.text("评分优先")
        case .colorLabel: L10n.text("按色标")
        case .frameNumber: L10n.text("按胶卷与帧号")
        }
    }
}

/// Finder-style color labels persisted as `FilmAsset.colorLabel`.
package enum FilmColorLabel: Int, CaseIterable, Identifiable, Sendable, Codable {
    case none = 0
    case red
    case orange
    case yellow
    case green
    case blue
    case purple

    package var id: Int { rawValue }

    /// Unknown values from future libraries decode as no label.
    package init(storedValue: Int) {
        self = FilmColorLabel(rawValue: storedValue) ?? .none
    }

    package var title: String {
        switch self {
        case .none: L10n.text("无色标")
        case .red: L10n.text("红色")
        case .orange: L10n.text("橙色")
        case .yellow: L10n.text("黄色")
        case .green: L10n.text("绿色")
        case .blue: L10n.text("蓝色")
        case .purple: L10n.text("紫色")
        }
    }

    /// Lightroom-compatible digit shortcuts for the four most used labels.
    package var keyboardDigit: Character? {
        switch self {
        case .red: "6"
        case .yellow: "7"
        case .green: "8"
        case .blue: "9"
        default: nil
        }
    }

    package static let labeled: [FilmColorLabel] = allCases.filter { $0 != .none }
}

package enum DevelopmentStateFilter: String, CaseIterable, Identifiable, Sendable, Codable {
    case any
    case converted
    case unconverted

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .any: L10n.text("全部状态")
        case .converted: L10n.text("已去色罩")
        case .unconverted: L10n.text("原始负片")
        }
    }
}

/// Attribute filters layered on top of the current collection and search.
package struct LibraryFilter: Equatable, Sendable, Codable {
    package var minimumRating = 0
    package var colorLabel: FilmColorLabel?
    package var favoritesOnly = false
    package var developmentState: DevelopmentStateFilter = .any
    package var exportState: ExportState?
    package var lockedOnly: Bool?

    package var isActive: Bool { activeCount > 0 }

    package var activeCount: Int {
        [minimumRating > 0, colorLabel != nil, favoritesOnly, developmentState != .any, exportState != nil, lockedOnly == true]
            .filter { $0 }.count
    }

    /// A split can finish under different filters than it started with.
    package func revealing(_ frames: [FilmAsset]) -> Self {
        var result = self
        for frame in frames where !result.matches(frame) {
            if frame.rating < result.minimumRating { result.minimumRating = 0 }
            if let label = result.colorLabel, label != FilmColorLabel(storedValue: frame.colorLabel) {
                result.colorLabel = nil
            }
            if !frame.isFavorite { result.favoritesOnly = false }
            if frame.isLocked != true { result.lockedOnly = nil }
            if !result.matches(frame) { result.developmentState = .any }
            if !result.matches(frame) { result.exportState = nil }
        }
        return result
    }

    /// Only the library knows whether an exported photo was changed since.
    package func matches(
        _ asset: FilmAsset, exportState state: (FilmAsset) -> ExportState = { $0.lastExport == nil ? .never : .current }
    ) -> Bool {
        if let exportState, state(asset) != exportState { return false }
        if asset.rating < minimumRating { return false }
        if let colorLabel, FilmColorLabel(storedValue: asset.colorLabel) != colorLabel { return false }
        if favoritesOnly, !asset.isFavorite { return false }
        if lockedOnly == true, asset.isLocked != true { return false }
        switch developmentState {
        case .any: return true
        case .converted: return asset.isDeveloped
        case .unconverted: return !asset.isDeveloped
        }
    }

    package init() {}
}

package enum BatchOperationKind: String, Sendable, Codable {
    case conversion
    case dust

    package var title: String {
        switch self {
        case .conversion: L10n.text("批量去色罩")
        case .dust: L10n.text("批量自动除尘")
        }
    }
}

package struct BatchOperationState: Equatable, Sendable, Codable {
    package var kind: BatchOperationKind?
    package var total = 0
    package var completed = 0
    package var failed = 0
    package var currentFilename = ""
    package var isCancelling = false
    /// Photos still to come, with the one being worked on. All others can be
    /// edited.
    package var waiting: [UUID] = []

    package static let idle = BatchOperationState()

    package var isRunning: Bool { kind != nil }

    package var fractionCompleted: Double {
        guard total > 0 else { return 0 }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    package var progressLabel: String {
        guard let kind else { return "" }
        if isCancelling { return L10n.text("正在取消…") }
        let current = min(total, completed + 1)
        return "\(kind.title) \(current)/\(total)"
    }
}

package extension FilmAdjustments {
    /// Review metadata and disabled repairs never affect rendered pixels.
    var thumbnailAdjustments: Self {
        guard let spots = healSpots, spots.contains(where: { !$0.isEnabled || $0.isPendingReview != nil })
        else { return self }
        var copy = self
        let enabled = spots.filter(\.isEnabled).map { spot in
            var rendered = spot
            rendered.isPendingReview = nil
            return rendered
        }
        copy.healSpots = enabled.isEmpty ? nil : enabled
        return copy
    }

    @discardableResult
    mutating func removeUnavailableColorLook(in looks: [ColorLook]) -> Bool {
        guard let id = colorLookID, !looks.contains(where: { $0.id == id }) else { return false }
        colorLookID = nil
        return true
    }
}

package enum FilmStripTemplateSaveResult {
    case saved(FilmStripTemplate)
    case pending(UUID)
    case rejected

    package var id: UUID? {
        switch self {
        case .saved(let template): template.id
        case .pending(let id): id
        case .rejected: nil
        }
    }
}

package extension Array where Element == ColorLook {
    mutating func importCube(from url: URL) throws {
        let cube = try CubeLUT.parse(
            data: Data(contentsOf: url),
            fallbackTitle: url.deletingPathExtension().lastPathComponent
        )
        append(ColorLook(name: uniqueColorLookName(base: cube.title), sourceFilename: url.lastPathComponent, cube: cube))
    }

    func uniqueColorLookName(base rawBase: String) -> String {
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Imported LUT"
            : rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = Set(map { $0.name.lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)".lowercased()) { suffix += 1 }
        return "\(base) \(suffix)"
    }
}

package extension Array where Element == DevelopmentPreset {
    /// Preset edits have their own lifetime. Only restore a reference if
    /// the preset has not been replaced since the LUT was deleted.
    mutating func reconcileColorLooks(
        deleting removed: Set<UUID>, restoring restored: Set<UUID> = [], from previous: [DevelopmentPreset] = []
    ) -> Bool {
        let originals = Dictionary(uniqueKeysWithValues: previous.map { ($0.id, $0) })
        var changed = false
        for index in indices {
            if let id = self[index].adjustments.colorLookID {
                guard removed.contains(id) else { continue }
                self[index].adjustments.colorLookID = nil
                self[index].colorLookSourceFilename = nil
            } else {
                guard let original = originals[self[index].id],
                      original.updatedAt == self[index].updatedAt,
                      let id = original.adjustments.colorLookID, restored.contains(id) else { continue }
                self[index].adjustments.colorLookID = id
                self[index].colorLookSourceFilename = original.colorLookSourceFilename
            }
            changed = true
        }
        return changed
    }
}

package extension ExportJob {
    /// A queued job renders its own snapshot even if the catalog later changes.
    var missingColorLookWarning: String? {
        !recipe.isNegativeMaster && asset.adjustments.rendered.colorLookID != nil && colorLook == nil
            ? L10n.text("LUT 不可用，本次按无 LUT 导出") : nil
    }
}

package enum RAWOrientationPolicy: String, Codable, CaseIterable, Sendable {
    case camera
    case ignore

    package var title: String {
        switch self {
        case .camera: L10n.text("按相机方向标记")
        case .ignore: L10n.text("忽略方向标记（翻拍台）")
        }
    }

    package static let defaultsKey = "JNLRAWOrientationPolicy"
    package static var lastSelection: Self {
        get { AppDefaults.store.string(forKey: defaultsKey).flatMap(Self.init(rawValue:)) ?? .camera }
        set { AppDefaults.store.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// JNL renders clockwise quarter turns followed by a horizontal mirror.
package struct FrameOrientation: Equatable, Sendable {
    package let quarterTurns: Int
    package let isFlipped: Bool

    package init(turns: Int = 0, flipped: Bool = false) {
        quarterTurns = ((turns % 4) + 4) % 4
        isFlipped = flipped
    }

    package init(_ adjustments: FilmAdjustments) {
        self.init(turns: adjustments.rotationQuarterTurns ?? 0, flipped: adjustments.isHorizontallyFlipped == true)
    }

    package init(exif: Int) {
        switch exif {
        case 2: self.init(flipped: true)
        case 3: self.init(turns: 2)
        case 4: self.init(turns: 2, flipped: true)
        case 5: self.init(turns: 1, flipped: true)
        case 6: self.init(turns: 1)
        case 7: self.init(turns: 3, flipped: true)
        case 8: self.init(turns: 3)
        default: self.init()
        }
    }

    package var inverse: Self {
        isFlipped ? self : Self(turns: -quarterTurns)
    }

    package func followed(by next: Self) -> Self {
        // A screen turn goes the other way before a mirror.
        Self(turns: quarterTurns + (isFlipped ? -next.quarterTurns : next.quarterTurns),
             flipped: isFlipped != next.isFlipped)
    }
}

package extension FilmAdjustments {
    func hasSameGeometry(as other: Self) -> Bool {
        straightenDegrees == other.straightenDegrees && keystoneVertical == other.keystoneVertical
            && keystoneHorizontal == other.keystoneHorizontal && geometryOrder == other.geometryOrder
    }

    mutating func applyOrientation(_ change: FrameOrientation) {
        guard change != FrameOrientation() else { return }
        let old = FrameOrientation(self)
        let new = old.followed(by: change)
        rotationQuarterTurns = new.quarterTurns == 0 ? nil : new.quarterTurns
        isHorizontallyFlipped = new.isFlipped ? true : nil
        crop = crop?.reoriented(
            fromQuarterTurns: old.quarterTurns, flipped: old.isFlipped,
            toQuarterTurns: new.quarterTurns, flipped: new.isFlipped
        )
        // Keystone follows the content in screen axes. Mirroring also
        // reverses the direction of a later straightening rotation.
        for _ in 0..<change.quarterTurns {
            let vertical = keystoneVertical
            keystoneVertical = keystoneHorizontal
            keystoneHorizontal = vertical.map { -$0 }
        }
        if change.isFlipped {
            straightenDegrees = straightenDegrees.map { -$0 }
            keystoneHorizontal = keystoneHorizontal.map { -$0 }
        }
    }
}

/// ImageIO dimensions of the entire original, before frame crops or user turns.
package struct OriginalFileInfo: Codable, Hashable, Sendable {
    package let width: Int
    package let height: Int
    package let byteCount: Int?
    package let modifiedAt: Date?

    package init?(url: URL, metadata: ImageMetadata) {
        guard metadata.pixelWidth > 0, metadata.pixelHeight > 0 else { return nil }
        width = metadata.pixelWidth
        height = metadata.pixelHeight
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        byteCount = values?.fileSize
        modifiedAt = values?.contentModificationDate
    }

    /// The same picture in a file that was written anew.
    func dated(as url: URL) -> Self {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return Self(width: width, height: height, byteCount: values?.fileSize, modifiedAt: values?.contentModificationDate)
    }

    func withVerifiedDate(_ date: Date) -> Self {
        Self(width: width, height: height, byteCount: byteCount, modifiedAt: date)
    }

    private init(width: Int, height: Int, byteCount: Int?, modifiedAt: Date?) {
        self.width = width
        self.height = height
        self.byteCount = byteCount
        self.modifiedAt = modifiedAt
    }

    package func differs(from previous: Self?) -> Bool {
        guard let previous else { return false }
        if let old = previous.byteCount, let byteCount, old != byteCount { return true }
        if let old = previous.modifiedAt, let modifiedAt, old != modifiedAt { return true }
        return width != previous.width || height != previous.height
    }
}

package struct FilmAsset: Identifiable, Codable, Hashable, Sendable {
    package private(set) var id: UUID
    package var url: URL
    package var filename: String
    package var importedAt: Date
    package var capturedAt: Date?
    package var isFavorite: Bool
    package var rating: Int
    package var colorLabel: Int
    package var isConverted: Bool
    package var isEdited: Bool
    package var adjustments: FilmAdjustments
    /// Optional so v0.3 and earlier libraries decode without migration.
    package var filmAnalysis: FilmAnalysis?
    /// Soft-delete marker. JNL never deletes the linked original from disk.
    package var trashedAt: Date?
    /// Optional source-space crop for a non-destructive virtual frame. Missing
    /// in v0.9 and earlier libraries and therefore decodes as nil.
    package var sourceCrop: NormalizedRect?
    /// The unsplit library asset that owns the linked original file.
    package var sourceAssetID: UUID?
    /// One-based reading-order index within the source strip.
    package var sourceFrameIndex: Int?
    /// Never infer a saved asset's coordinate system from its file.
    package var rawSourceOrientation: RAWSourceOrientation?
    package var rawEXIFOrientation: Int?
    /// Revision 1 uses the full active area of a linear DNG in reduced previews.
    /// Missing on older imports, including snapshots in the export queue.
    package var dngPreviewRevision: Int?
    package var originalFileInfo: OriginalFileInfo?
    /// Recorded only after the photographer reviews a complete file check.
    /// Retain this across moves and relinks so they cannot attest new bytes.
    package var sourceSHA256: String?
    /// Named states of the development, oldest first. Missing before 0.26.
    package var snapshots: [DevelopmentSnapshot]?
    /// The photo a virtual copy was made from. The copies of one photo share
    /// its file, frame and dust repairs; each keeps its own development.
    package var copyOf: UUID?
    /// One-based number of a virtual copy, never reused within its family.
    package var copyIndex: Int?
    /// How the frame was exposed, for all copies of the photo.
    package var record: FrameRecord?
    /// Optional catalogue words attached to this frame. Missing in older
    /// libraries and omitted again when no words were entered.
    package var keywords: [String]?
    /// Optional title and caption supplied by the photographer.
    package var title: String?
    package var caption: String?
    /// Reversal film is a positive already: it is never inverted, and counts
    /// as developed. `isConverted` stays false. Stored only when true.
    package var isSlide: Bool?
    /// A black-and-white negative: it has no colour that could be out of
    /// balance. Stored only when true.
    package var isBlackAndWhite: Bool?
    /// The black-and-white settings the photo had as the other kind of
    /// negative, if it had any.
    package var otherMonochrome: MonochromeSettings?
    /// The settings the photo had as the other kind of film.
    package var otherDevelopment: ParkedDevelopment?
    /// Finished: how it looks stays as it is until it is unlocked. Stored
    /// only when true; copies and frames of the photo have their own.
    package var isLocked: Bool?
    /// The last file made from this photo. Missing before 0.31 and until one
    /// was exported.
    package var lastExport: ExportRecord?
    /// The photo this finished file was made from, to be retouched in another
    /// program. It is a positive for good. Stored only for such files.
    package var retouchedFrom: UUID?
    /// The shots this original was joined from. Their flat field is in it.
    package var stitchedFrom: [UUID]?
    /// Originals of a three-light negative, always in R, G, B order.
    package var threeLightFrom: [UUID]?
    /// Originals of an exposure-bracket negative, in the photographer's
    /// chosen order. Missing on libraries written before bracket merging.
    package var exposureBracketFrom: [UUID]?
    /// On a shot: the original it became a part of. Both are missing before
    /// 0.35 and in photos that were never joined.
    package var stitchedInto: UUID?
    /// Present only when reorienting a fractional crop would lose precision.
    private var cropBeforeRAWPolicyChange: FrameCrop?

    package init(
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
        sourceFrameIndex: Int? = nil,
        rawSourceOrientation: RAWSourceOrientation? = nil,
        rawEXIFOrientation: Int? = nil,
        originalFileInfo: OriginalFileInfo? = nil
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
        self.rawSourceOrientation = rawSourceOrientation
        self.rawEXIFOrientation = rawEXIFOrientation
        self.originalFileInfo = originalFileInfo
        self.keywords = nil
        self.title = nil
        self.caption = nil
    }

    package var filmKind: FilmKind { isSlide == true ? .slide : isBlackAndWhite == true ? .blackAndWhite : .negative }

    /// Ready to be shown and exported as a positive.
    package var isDeveloped: Bool { isConverted || isSlide == true }

    /// Marks a photo that was given a look as developed.
    package mutating func markDeveloped() {
        if isSlide != true {
            isConverted = true
        }
    }

    /// The same photo in another library, with the photos it belongs to.
    mutating func renumber(_ number: (UUID) -> UUID) {
        id = number(id)
        sourceAssetID = sourceAssetID.map(number)
        copyOf = copyOf.map(number)
        retouchedFrom = retouchedFrom.map(number)
    }

    package mutating func relink(to url: URL, info: OriginalFileInfo?, changed: Bool = false) {
        self.url = url
        let previous = originalFileInfo
        originalFileInfo = info
        // A locked photo keeps its measurements, and so how it looks.
        guard isLocked != true, changed || info?.differs(from: previous) == true else { return }
        otherDevelopment?.filmAnalysis?.version = FilmAnalysis.pendingSourceVersion
        // Keep the user's aperture through a save/restart, but no measured
        // values. A non-current version also forces legacy reanalysis.
        if let aperture = filmAnalysis?.manualAperture {
            let level = filmAnalysis?.manualApertureLevel
            filmAnalysis = .fallback
            filmAnalysis?.version = FilmAnalysis.pendingSourceVersion
            filmAnalysis?.manualAperture = aperture
            filmAnalysis?.manualApertureLevel = level
        } else {
            filmAnalysis = nil
        }
    }

    /// Replaces only the user's aperture. A density measurement depends on
    /// the aperture and is taken again by the next render.
    package mutating func setManualAperture(_ aperture: NormalizedRect?, on level: ScanLevel? = nil) {
        guard filmAnalysis?.manualAperture != aperture || filmAnalysis?.manualApertureLevel != level else { return }
        if filmAnalysis == nil {
            filmAnalysis = .fallback
            filmAnalysis?.version = FilmAnalysis.pendingSourceVersion
        }
        filmAnalysis?.setManualAperture(aperture, on: level)
        if adjustments.resolvedNegativeConversionMethod == .densityV1 { filmAnalysis?.densityStatistics = nil }
    }

    package func defaultOrientation(for policy: RAWOrientationPolicy) -> FrameOrientation {
        guard policy == .camera, rawSourceOrientation == .sensor, let rawEXIFOrientation else {
            return FrameOrientation()
        }
        return FrameOrientation(exif: rawEXIFOrientation)
    }

    package mutating func resetOrientation(for policy: RAWOrientationPolicy) {
        cropBeforeRAWPolicyChange = nil
        let orientation = defaultOrientation(for: policy)
        adjustments.rotationQuarterTurns = nil
        adjustments.isHorizontallyFlipped = nil
        adjustments.applyOrientation(orientation)
    }

    package mutating func changeRAWOrientation(from previous: RAWOrientationPolicy, to policy: RAWOrientationPolicy) {
        let old = defaultOrientation(for: previous)
        let new = defaultOrientation(for: policy)
        guard old != new else { return }
        for index in (snapshots ?? []).indices {
            let turned = FrameOrientation(snapshots![index].adjustments)
            let target = new.followed(by: old.inverse.followed(by: turned))
            snapshots![index].adjustments.applyOrientation(turned.inverse.followed(by: target))
        }
        let current = FrameOrientation(adjustments)
        // Replace the default underneath the user's turns and mirrors.
        // A horizontal flip after a camera turn must stay horizontal.
        let edits = old.inverse.followed(by: current)
        let target = new.followed(by: edits)
        let before = adjustments.crop
        adjustments.applyOrientation(current.inverse.followed(by: target))

        // A double reflection can round 0.23 to 0.22999999999999998. Restore
        // the exact original only if it still maps to the current crop.
        func reverse(_ crop: FrameCrop) -> FrameCrop {
            crop.reoriented(
                fromQuarterTurns: target.quarterTurns, flipped: target.isFlipped,
                toQuarterTurns: current.quarterTurns, flipped: current.isFlipped
            )
        }
        if let saved = cropBeforeRAWPolicyChange, reverse(saved) == before {
            adjustments.crop = saved
            cropBeforeRAWPolicyChange = nil
        } else {
            cropBeforeRAWPolicyChange = adjustments.crop.map(reverse) == before ? nil : before
        }
    }

    package var isVirtualFrame: Bool {
        sourceCrop != nil && sourceAssetID != nil && sourceFrameIndex != nil
    }

    package var isVirtualCopy: Bool { copyOf != nil }

    /// The same for a photo and all of its virtual copies.
    package var familyID: UUID { copyOf ?? id }

    /// Another development of the same frame. Named states stay with the
    /// photo they were saved for.
    package func virtualCopy(index: Int, filename: String) -> FilmAsset {
        var copy = FilmAsset(
            url: url, filename: filename, importedAt: importedAt, capturedAt: capturedAt, isFavorite: isFavorite,
            rating: rating, colorLabel: colorLabel, isConverted: isConverted, isEdited: isEdited, adjustments: adjustments,
            filmAnalysis: filmAnalysis, sourceCrop: sourceCrop, sourceAssetID: sourceAssetID,
            sourceFrameIndex: sourceFrameIndex, rawSourceOrientation: rawSourceOrientation,
            rawEXIFOrientation: rawEXIFOrientation, originalFileInfo: originalFileInfo
        )
        copy.cropBeforeRAWPolicyChange = cropBeforeRAWPolicyChange
        copy.dngPreviewRevision = dngPreviewRevision
        copy.copyOf = familyID
        copy.copyIndex = index
        copy.record = record
        copy.keywords = keywords
        copy.title = title
        copy.caption = caption
        copy.isSlide = isSlide
        copy.retouchedFrom = retouchedFrom
        copy.stitchedFrom = stitchedFrom
        copy.threeLightFrom = threeLightFrom
        copy.exposureBracketFrom = exposureBracketFrom
        copy.otherDevelopment = otherDevelopment
        copy.isBlackAndWhite = isBlackAndWhite
        copy.otherMonochrome = otherMonochrome
        return copy
    }

    /// Takes over what the copies of a photo have in common.
    package mutating func shareFraming(of other: FilmAsset) {
        adjustments = adjustments.withFraming(of: other.adjustments)
        setManualAperture(other.filmAnalysis?.manualAperture, on: other.filmAnalysis?.manualApertureLevel)
        // The crop lies on the frame that was found for the other one.
        if other.adjustments.geometryOrder != nil, let found = other.filmAnalysis, found.manualAperture == nil {
            filmAnalysis?.aperture = found.aperture
            filmAnalysis?.apertureLevel = found.apertureLevel
        }
        cropBeforeRAWPolicyChange = other.cropBeforeRAWPolicyChange
        if other.isEdited { isEdited = true }
    }

    package func sharesFraming(with other: FilmAsset) -> Bool {
        adjustments == adjustments.withFraming(of: other.adjustments)
            && filmAnalysis?.manualAperture == other.filmAnalysis?.manualAperture
            && filmAnalysis?.manualApertureLevel == other.filmAnalysis?.manualApertureLevel
            && filmAnalysis?.apertureLevel == other.filmAnalysis?.apertureLevel
    }

    /// Whether the other one was given the same crop, repairs and frame by
    /// hand or by a command. What was only measured does not count.
    package func keepsFraming(of other: FilmAsset) -> Bool {
        adjustments == adjustments.withFraming(of: other.adjustments)
            && filmAnalysis?.manualAperture == other.filmAnalysis?.manualAperture
            && filmAnalysis?.manualApertureLevel == other.filmAnalysis?.manualApertureLevel
    }

    /// Gives a locked photo back how it looked.
    package mutating func keepDevelopment(of before: FilmAsset) {
        adjustments = before.adjustments
        isConverted = before.isConverted
        isEdited = before.isEdited
        isSlide = before.isSlide
        isBlackAndWhite = before.isBlackAndWhite
        otherMonochrome = before.otherMonochrome
        otherDevelopment = before.otherDevelopment
        cropBeforeRAWPolicyChange = before.cropBeforeRAWPolicyChange
        let old = before.filmAnalysis
        if old?.densityStatistics != nil && filmAnalysis?.densityStatistics == nil
            || old?.manualAperture != filmAnalysis?.manualAperture
            || old?.manualApertureLevel != filmAnalysis?.manualApertureLevel { filmAnalysis = old }
    }

    package var sourceFilename: String {
        url.lastPathComponent
    }

    package var filenameStem: String {
        (filename as NSString).deletingPathExtension
    }
}

package extension FilmAsset {
    /// How the photo is cut from its scan, a scan of `aspect` = width / height.
    func framing(aspect: Double) -> ScanFraming {
        ScanFraming(adjustments, analysis: isConverted ? filmAnalysis : nil, aspect: aspect)
    }

    /// The same as `framing`, of the picture that a crop is taken from.
    private func picture(aspect: Double) -> ScanFraming {
        var bare = adjustments
        bare.setFilmEdgeChoice(.none)
        return ScanFraming(bare, analysis: isConverted ? filmAnalysis : nil, aspect: aspect)
    }

    /// Where the parts of the scan are seen on the finished photo.
    func displayMapper(aspect: Double) -> PreviewCoordinateMapper {
        let a = adjustments, framing = framing(aspect: aspect)
        let turns = a.rotationQuarterTurns ?? 0
        let upright = framing.aspect(of: framing.window)
        let display = turns % 2 == 0 ? upright : 1 / upright
        let rest = framing.canvas == nil ? a : a.afterLevelling
        return PreviewCoordinateMapper(
            sourceViewport: framing.window, quarterTurns: turns, horizontallyFlipped: a.isHorizontallyFlipped == true,
            straightenDegrees: rest.resolvedStraightenDegrees, displayAspect: display,
            keystoneVertical: rest.resolvedKeystoneVertical, keystoneHorizontal: rest.resolvedKeystoneHorizontal,
            // With the film edge a crop is a mask, not a cut.
            crop: a.preserveSprockets && isConverted ? nil : a.effectiveCrop(frameAspect: display),
            level: framing.canvas?.level
        )
    }

    /// Photos straightened before 0.29 were cut from the tilted scan. From
    /// the first edit of their geometry or frame on, the whole scan is
    /// turned. What they show stays the same.
    mutating func adoptScanFirst(aspect: Double) {
        guard adjustments.geometryOrder == nil else { return }
        let old = adjustments
        adjustments.geometryOrder = .scanFirst
        guard let level = adjustments.scanLevel(aspect: aspect) else { return }
        let turned = FrameOrientation(old).quarterTurns % 2 == 1
        filmAnalysis?.adopt(level) { frame in
            let shape = aspect * frame.width / max(0.000_001, frame.height)
            return old.geometryCorrection(aspect: turned ? 1 / shape : shape).cropScale
        }
    }

    /// Changes the angle or the keystone. The crop stays on its part of the
    /// photo, as it was on `start`.
    mutating func turnScan(aspect: Double, from start: FilmAsset? = nil, _ change: (inout FilmAdjustments) -> Void) {
        adoptScanFirst(aspect: aspect)
        let start = start ?? self
        change(&adjustments)
        followFrame(of: start, aspect: aspect)
    }

    /// Turns the scan and cuts it along a frame that was found on it, a hair
    /// inside, where no clear film shines in. The crop stays on its part of
    /// the photo.
    mutating func fit(to found: FrameFinder.Result, degrees: Double, aspect: Double) {
        adoptScanFirst(aspect: aspect)
        let start = self
        func turn(_ adjustments: inout FilmAdjustments) { adjustments.straightenDegrees = degrees == 0 ? nil : degrees }
        var turned = adjustments
        turn(&turned)
        let level = turned.scanLevel(aspect: aspect), f = found.frame, inset = 0.0015
        let inner = NormalizedRect(x: f.x + inset, y: f.y + inset, width: f.width - 2 * inset, height: f.height - 2 * inset)
        setManualAperture(ScanCanvas.place(inner, from: found.level, on: level), on: level)
        turnScan(aspect: aspect, from: start, turn)
        measureAgain()
        isEdited = true
    }

    /// Handles the photo as this kind of film.
    mutating func treat(as kind: FilmKind, aspect: Double) {
        guard kind == .slide || !isRetouched else { return }
        treatAsBlackAndWhite(false)
        treatAsSlide(kind == .slide, aspect: aspect)
        treatAsBlackAndWhite(kind == .blackAndWhite)
    }

    /// A black-and-white negative is shown without colour. Tones, crop and
    /// toning stay, and going back brings the setting from before.
    private mutating func treatAsBlackAndWhite(_ enabled: Bool) {
        guard enabled != (isBlackAndWhite == true) else { return }
        let current = adjustments.monochrome
        if enabled {
            var settings = otherMonochrome ?? current ?? MonochromeSettings()
            settings.isEnabled = true
            adjustments.monochrome = settings
            otherMonochrome = current
        } else {
            adjustments.monochrome = otherMonochrome
            otherMonochrome = current == MonochromeSettings() ? nil : current
        }
        isBlackAndWhite = enabled ? true : nil
    }

    /// Takes the look of a preset or another photo. That of a colour picture
    /// does not bring colour into a black-and-white negative.
    mutating func takeLook(_ look: FilmAdjustments) {
        let before = adjustments.monochrome
        adjustments = look
        guard isBlackAndWhite == true, before?.isEnabled == true, look.monochrome?.isEnabled != true else { return }
        adjustments.monochrome = before
    }

    /// Settings of a photo nobody has worked on yet.
    var startingAdjustments: FilmAdjustments {
        var start: FilmAdjustments = isSlide == true ? .neutral : FilmAdjustments()
        if isBlackAndWhite == true { start.monochrome = MonochromeSettings() }
        return start
    }

    /// Handles the photo as reversal film or as a negative. Each kind keeps
    /// its own development; turns, crop and dust repairs belong to both.
    mutating func treatAsSlide(_ slide: Bool, aspect: Double) {
        guard slide != (isSlide == true), slide || !isRetouched else { return }
        let start = self
        func fresh(_ slide: Bool) -> FilmAdjustments {
            (slide ? .neutral : FilmAdjustments()).withFraming(of: adjustments)
        }
        if let other = otherDevelopment {
            adjustments = other.adjustments.withFraming(of: adjustments)
            isConverted = other.isConverted && !slide
            isEdited = other.isEdited
            filmAnalysis = other.filmAnalysis
            // Turned since: the film frame is found again.
            if !other.adjustments.hasSameGeometry(as: adjustments) { measureAgain() }
        } else {
            // Sliders moved on the scan of a slide before it was marked stay.
            let keepsLook = slide && !isConverted && isEdited && adjustments != fresh(false)
            if !keepsLook { adjustments = fresh(slide) }
            isConverted = false
            isEdited = keepsLook
            filmAnalysis = nil
        }
        isSlide = slide ? true : nil
        let isUntouched = !start.isConverted && start.filmAnalysis == nil && start.adjustments == fresh(!slide)
        otherDevelopment = isUntouched ? nil : ParkedDevelopment(start)
        followFrame(of: start, aspect: aspect)
        // Untouched since, the crop returns to the exact numbers it had.
        guard let other = start.otherDevelopment else { return }
        var before = start
        before.adjustments.crop = other.adjustments.crop
        before.isConverted = other.isConverted
        before.filmAnalysis = other.filmAnalysis
        var since = start
        since.followFrame(of: before, aspect: aspect)
        if since.adjustments.crop == start.adjustments.crop { adjustments.crop = other.adjustments.crop }
    }

    /// The next render measures the photo again.
    mutating func measureAgain() {
        if filmAnalysis != nil { filmAnalysis?.version = FilmAnalysis.pendingSourceVersion }
    }

    /// Takes over a new measurement. The crop stays where it was on the photo.
    mutating func reframe(_ analysis: FilmAnalysis, aspect: Double) {
        let start = self
        filmAnalysis = analysis
        followFrame(of: start, aspect: aspect)
    }

    private mutating func followFrame(of start: FilmAsset, aspect: Double) {
        let orientation = FrameOrientation(adjustments)
        adjustments.crop = start.adjustments.crop?.following(
            from: start.picture(aspect: aspect), to: picture(aspect: aspect),
            quarterTurns: orientation.quarterTurns, horizontallyFlipped: orientation.isFlipped)
    }
}

/// What a photo or a roll is handled as.
package enum FilmKind: CaseIterable, Sendable {
    case negative, blackAndWhite, slide
}

/// How a photo was developed as the kind of film it is not handled as now.
package struct ParkedDevelopment: Codable, Hashable, Sendable {
    package var adjustments: FilmAdjustments
    package var isConverted: Bool
    package var isEdited: Bool
    package var filmAnalysis: FilmAnalysis?

    package init(_ asset: FilmAsset) {
        adjustments = asset.adjustments
        isConverted = asset.isConverted
        isEdited = asset.isEdited
        filmAnalysis = asset.filmAnalysis
    }
}

package enum RollArchiveField: String, Codable, Sendable {
    case filmCamera, filmLens, ratedISO, rollNotes
}

/// Shooting information belongs to the roll, independently of the scanner's EXIF.
package struct FilmRollArchive: Equatable, Sendable {
    package static let equipmentLimit = 120
    package static let notesLimit = 1_000
    package static let isoRange = 1...102_400

    package let filmCamera: String?
    package let filmLens: String?
    package let ratedISO: Int?
    package let rollNotes: String?

    package init(filmCamera: String?, filmLens: String?, ratedISO: Int?, rollNotes: String?) {
        func clean(_ value: String?, limit: Int) -> String? {
            // Preserve tabs and line breaks, but never put illegal XML characters in XMP.
            let text = value.map { FrameRecord.clean($0, limit: limit) } ?? ""
            return text.isEmpty ? nil : text
        }
        self.filmCamera = clean(filmCamera, limit: Self.equipmentLimit)
        self.filmLens = clean(filmLens, limit: Self.equipmentLimit)
        self.ratedISO = ratedISO.flatMap { Self.isoRange.contains($0) ? $0 : nil }
        self.rollNotes = clean(rollNotes, limit: Self.notesLimit)
    }
}

package struct FilmRoll: Identifiable, Codable, Hashable, Sendable {
    package internal(set) var id: UUID
    package var name: String
    package var createdAt: Date
    package var sourceFolder: URL?
    /// The film this roll was shot on; empty until the user picks one.
    /// Rolls imported before 0.22 all start as "Kodak Gold 200".
    package var filmStock: String
    package var filmCamera: String?
    package var filmLens: String?
    package var ratedISO: Int?
    package var rollNotes: String?
    /// Stays in the library: neither exported files nor web albums name it.
    package var processing: ProcessingRecord?
    package var rawOrientationPolicy: RAWOrientationPolicy?

    /// One self-contained calibration for the fixed camera/light setup used by
    /// this roll. Optional keeps all pre-0.16 libraries source-compatible.
    package var flatFieldProfile: FlatFieldProfile?
    /// The film base and density range the frames of the roll share. Absent
    /// unless asked for.
    package var sharedRange: SharedDensityRange?
    /// The colour of white, taken from another roll.
    package var borrowedWhite: BorrowedWhite?
    /// The optional physical edge used by photos that choose the roll edge.
    /// Missing in older libraries, which therefore have no roll edge.
    package var filmEdgeSource: FilmEdgeSourceSnapshot?
    /// Photos added to a roll of reversal film are slides from the start.
    /// Stored only when true.
    package var isSlide: Bool?
    /// The same for a roll of black-and-white negatives.
    package var isBlackAndWhite: Bool?
    /// When the roll went to the trash, together with all of its photos. The
    /// ones that lay there before keep a date of their own. Stored only then.
    package var removedAt: Date?
    package var assets: [FilmAsset]

    package init(
        id: UUID = UUID(),
        name: String,
        createdAt: Date = .now,
        sourceFolder: URL? = nil,
        filmStock: String = "",
        filmCamera: String? = nil,
        filmLens: String? = nil,
        ratedISO: Int? = nil,
        rollNotes: String? = nil,
        processing: ProcessingRecord? = nil,
        rawOrientationPolicy: RAWOrientationPolicy? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        assets: [FilmAsset] = []
    ) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.sourceFolder = sourceFolder
        self.filmStock = filmStock
        self.processing = processing
        self.rawOrientationPolicy = rawOrientationPolicy
        self.flatFieldProfile = flatFieldProfile
        self.filmEdgeSource = nil
        self.assets = assets
        archive = FilmRollArchive(filmCamera: filmCamera, filmLens: filmLens, ratedISO: ratedISO, rollNotes: rollNotes)
    }

    package var archive: FilmRollArchive {
        get { FilmRollArchive(filmCamera: filmCamera, filmLens: filmLens, ratedISO: ratedISO, rollNotes: rollNotes) }
        set {
            filmCamera = newValue.filmCamera
            filmLens = newValue.filmLens
            ratedISO = newValue.ratedISO
            rollNotes = newValue.rollNotes
        }
    }

    package var kind: FilmKind {
        get { isSlide == true ? .slide : isBlackAndWhite == true ? .blackAndWhite : .negative }
        set {
            isSlide = newValue == .slide ? true : nil
            isBlackAndWhite = newValue == .blackAndWhite ? true : nil
        }
    }

    package var resolvedRAWOrientationPolicy: RAWOrientationPolicy { rawOrientationPolicy ?? .camera }

    package var containsLegacyRAW: Bool {
        assets.contains { $0.rawSourceOrientation == nil && StudioGeometry.isRAW($0.url) }
    }

    package mutating func appendImportedSources(_ sources: [FilmAsset]) {
        let policy = resolvedRAWOrientationPolicy
        for var source in sources {
            source.adjustments.applyOrientation(source.defaultOrientation(for: policy))
            source.treat(as: kind, aspect: 1.5)
            assets.append(source)
        }
    }

    package mutating func setRAWOrientationPolicy(_ policy: RAWOrientationPolicy) {
        let previous = resolvedRAWOrientationPolicy
        guard policy != previous else { return }
        for index in assets.indices where assets[index].rawSourceOrientation == .sensor {
            assets[index].changeRAWOrientation(from: previous, to: policy)
        }
        rawOrientationPolicy = policy
    }

    /// Brings everything saved before the Core Image row-order fix up to
    /// date: analyses (see `upgradeStoredAnalyses()`) and an upside-down
    /// flat-field map (`FlatFieldProfile.upgradedFromMirroredRows()`).
    /// Idempotent. Returns which of the two changed.
    package mutating func upgradeSavedData() -> (analyses: Bool, flatField: Bool) {
        let analyses = upgradeStoredAnalyses()
        guard let profile = flatFieldProfile else { return (analyses, false) }
        let upgraded = profile.upgradedFromMirroredRows()
        guard upgraded != profile else { return (analyses, false) }
        flatFieldProfile = upgraded
        return (analyses, true)
    }

    /// Brings analyses saved before `FilmAnalysis` version 2 up to date; see
    /// `FilmAnalysis.upgradedFromMirroredCoreImageRows()`. Returns whether
    /// anything changed.
    package mutating func upgradeStoredAnalyses() -> Bool {
        var changed = false
        for index in assets.indices {
            guard let analysis = assets[index].filmAnalysis else { continue }
            let upgraded = analysis.upgradedFromMirroredCoreImageRows()
            if upgraded != analysis {
                assets[index].filmAnalysis = upgraded
                changed = true
            }
        }
        return changed
    }
}

package extension FilmAnalysis {
    // 0.22 upgrades every version below 2 to reusable measurements.
    // Reserve a high value so it remeasures with the saved manual aperture.
    static let pendingSourceVersion = 1_000_000

    /// Version 1 analyses were measured from Core Image rasters read as if
    /// they were bottom row first, while `render(toBitmap:)` writes the top
    /// row first. Their automatic aperture is therefore vertically mirrored.
    /// Tones were sampled on the same mirrored rows as that aperture and stay
    /// valid, so frames on the 0.14 legacy renderer keep their look. Manual
    /// apertures were always set in image coordinates and are kept, but
    /// density statistics measured inside one sampled mirrored rows, so they
    /// are dropped and measured again on the next render.
    func upgradedFromMirroredCoreImageRows() -> FilmAnalysis {
        if version == -1 { // Early 0.23 builds used a negative placeholder.
            var pending = self
            pending.version = Self.pendingSourceVersion
            return pending
        }
        guard version < 2 else { return self }
        var upgraded = self
        upgraded.aperture = aperture.verticallyFlipped()
        if manualAperture != nil {
            upgraded.densityStatistics = nil
        }
        upgraded.version = 2
        return upgraded
    }
}

package struct ImageMetadata: Sendable, Equatable, Codable {
    package var pixelWidth = 0
    package var pixelHeight = 0
    package var camera = "未知相机"
    package var lens = "未知镜头"
    package var cameraSerial: String?
    package var lensSerial: String?
    package var focalLengthMM: Double?
    package var apertureFNumber: Double?
    package var exposureTimeSeconds: Double?
    package var isoSpeed: Double?
    /// ImageIO EXIF orientation before decoding. Pixel dimensions above are
    /// already normalized to the displayed orientation.
    package var sourceOrientation = 1
    package var capturedAt: Date?
    /// A scanner TIFF/PNG with a fourth channel, which may hold infrared
    /// dust data.
    package var mayHaveInfraredChannel = false
    /// Size after the virtual-frame crop and quarter turns, before
    /// straightening and keystone (0 when unknown).
    package var orientedPixelWidth = 0
    package var orientedPixelHeight = 0

    package var capturedTimeText: String? {
        // EXIF stores a wall clock; metadata parsing uses GMT as its carrier.
        capturedAt?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: .gmt))
    }

    package var megapixels: String {
        guard pixelWidth > 0, pixelHeight > 0 else { return "—" }
        let value = Double(pixelWidth * pixelHeight) / 1_000_000
        return String(format: "%.1f MP", value)
    }

    package var flatFieldCaptureSignature: FlatFieldCaptureSignature {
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

    /// Frames share an automatic roll film base only within one session.
    package var densityScanSession: DensityScanSession? {
        let identity = [knownValue(camera, placeholder: "未知相机"), knownValue(cameraSerial)]
            .compactMap { $0 }
            .joined(separator: " #")
        return DensityScanSession(
            camera: identity,
            exposureTimeSeconds: exposureTimeSeconds,
            apertureFNumber: apertureFNumber,
            isoSpeed: isoSpeed
        ).identifying
    }

    private func knownValue(_ value: String?, placeholder: String? = nil) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != placeholder else { return nil }
        return trimmed
    }

    package init(
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        camera: String = "未知相机",
        lens: String = "未知镜头",
        cameraSerial: String? = nil,
        lensSerial: String? = nil,
        focalLengthMM: Double? = nil,
        apertureFNumber: Double? = nil,
        exposureTimeSeconds: Double? = nil,
        isoSpeed: Double? = nil,
        sourceOrientation: Int = 1,
        capturedAt: Date? = nil,
        mayHaveInfraredChannel: Bool = false,
        orientedPixelWidth: Int = 0,
        orientedPixelHeight: Int = 0
    ) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.camera = camera
        self.lens = lens
        self.cameraSerial = cameraSerial
        self.lensSerial = lensSerial
        self.focalLengthMM = focalLengthMM
        self.apertureFNumber = apertureFNumber
        self.exposureTimeSeconds = exposureTimeSeconds
        self.isoSpeed = isoSpeed
        self.sourceOrientation = sourceOrientation
        self.capturedAt = capturedAt
        self.mayHaveInfraredChannel = mayHaveInfraredChannel
        self.orientedPixelWidth = orientedPixelWidth
        self.orientedPixelHeight = orientedPixelHeight
    }
}

package struct HistogramData: Sendable, Equatable, Codable {
    package var red: [Double]
    package var green: [Double]
    package var blue: [Double]
    /// Measured on the full preview, not on the reduced copy the bins count,
    /// so a few blown pixels are not averaged away.
    package var clipping: ClippingSummary?

    package static let empty = HistogramData(
        red: Array(repeating: 0, count: 64),
        green: Array(repeating: 0, count: 64),
        blue: Array(repeating: 0, count: 64)
    )

    package init(
        red: [Double],
        green: [Double],
        blue: [Double],
        clipping: ClippingSummary? = nil
    ) {
        self.red = red
        self.green = green
        self.blue = blue
        self.clipping = clipping
    }
}
