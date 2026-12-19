import AppKit
import Observation
import Foundation
import JNLCore
import UniformTypeIdentifiers

struct FilmStripSplitDraft: Identifiable {
    var sourceAssetID: UUID
    var targetSourceAssetIDs: [UUID]
    var sourceFilename: String
    var previewImage: NSImage
    var previewPixelSize: CGSize
    var automaticSegmentation: FilmStripSegmentation
    var rawCoordinates: [UUID: FilmStripRAWCoordinates]
    var replacingFrameCount: Int

    var id: UUID { sourceAssetID }

    var targetCount: Int { targetSourceAssetIDs.count }

    var isBatch: Bool { targetCount > 1 }

    var previewRAWCoordinates: FilmStripRAWCoordinates? { rawCoordinates[sourceAssetID] }

    var suggestedFrameCount: Int {
        if automaticSegmentation.hasUsableFrames {
            return automaticSegmentation.frames.count
        }
        let long = max(previewPixelSize.width, previewPixelSize.height)
        let short = max(1, min(previewPixelSize.width, previewPixelSize.height))
        return min(24, max(2, Int((long / short / 1.45).rounded())))
    }
}

private struct RollDensityKey: Hashable {
    var rollID: UUID
    var session: DensityScanSession?
}

private struct RollDensityContribution: Equatable {
    var base: RGBValue
    var session: DensityScanSession?
    var flatFieldRevision: UUID?
}

struct ThumbnailRenderFingerprint: Equatable {
    var url: URL
    var isConverted: Bool
    var adjustments: FilmAdjustments
    var analysis: FilmAnalysis?
    var sourceCrop: NormalizedRect?
    var rawSourceOrientation: RAWSourceOrientation?
    var colorLookImportedAt: Date?
    var flatFieldRenderRevision: UUID?
    var rollDensityReference: RollDensityReference?
}

/// Rendered contact-sheet thumbnails, kept apart from `LibraryStore` so that
/// each finished thumbnail refreshes only the thumbnail views instead of the
/// whole window (sidebar, inspector, toolbar and menus).
@MainActor
@Observable
final class ThumbnailCache {
    var images: [UUID: NSImage] = [:]
}

/// How the on-screen preview was rendered.
struct PreviewRenderGeometry: Equatable {
    var isOriginal = false
    var straightenDegrees = 0.0
    var keystoneVertical = 0.0
    var keystoneHorizontal = 0.0
    /// Only the picture aperture is shown (sprockets hidden).
    var showsApertureOnly = false
    /// Rendered for crop editing: the whole picture, without its crop.
    var isCropFrame = false
    /// The crop the preview was cut to (top-left, picture-normalized).
    var crop: NormalizedRect?

    init(
        isOriginal: Bool = false,
        adjustments: FilmAdjustments? = nil,
        isCropFrame: Bool = false,
        crop: NormalizedRect? = nil
    ) {
        self.isOriginal = isOriginal
        straightenDegrees = adjustments?.resolvedStraightenDegrees ?? 0
        keystoneVertical = adjustments?.resolvedKeystoneVertical ?? 0
        keystoneHorizontal = adjustments?.resolvedKeystoneHorizontal ?? 0
        showsApertureOnly = adjustments?.preserveSprockets == false
        self.isCropFrame = isCropFrame
        self.crop = crop
    }

    /// Same framing apart from the crop, which the pipeline resolves at
    /// render time.
    func hasSameLayout(as other: PreviewRenderGeometry) -> Bool {
        var lhs = self
        var rhs = other
        lhs.crop = nil
        rhs.crop = nil
        return lhs == rhs
    }
}

/// Where a library store keeps its catalog and side files. Each path can be
/// overridden through the environment (QA and diagnostics); side files
/// otherwise sit next to the catalog in Application Support.
private struct LibraryStorageLocations {
    let library: URL
    let developmentPresets: URL
    let filmStripTemplates: URL
    let colorLooks: URL
    let exportQueue: URL

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        func override(_ key: String) -> URL? {
            guard let value = environment[key],
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return URL(fileURLWithPath: value).standardizedFileURL
        }
        library = override("JNL_LIBRARY_PATH")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("JiGuang Negative Lab", isDirectory: true)
                .appendingPathComponent("library.json")
        let folder = library.deletingLastPathComponent()
        developmentPresets = override("JNL_PRESETS_PATH") ?? folder.appendingPathComponent("presets.json")
        filmStripTemplates = override("JNL_FILM_STRIP_TEMPLATES_PATH")
            ?? folder.appendingPathComponent("film-strip-templates.json")
        colorLooks = override("JNL_COLOR_LOOKS_PATH") ?? folder.appendingPathComponent("color-looks.json")
        exportQueue = override("JNL_EXPORT_QUEUE_PATH") ?? folder.appendingPathComponent("export-queue.json")
    }
}

/// Copied development settings waiting to be pasted onto other frames.
/// Why the catalog could not be opened, and whether a backup can restore it.
struct LibraryLoadFailure: Equatable {
    var message: String
    var backupDate: Date?
}

struct AdjustmentClipboard: Equatable {
    var adjustments: FilmAdjustments
    var sourceWasConverted: Bool
    var sourceFilename: String
}

/// One reversible state of the library. Value semantics keep snapshots cheap:
/// unchanged rolls and assets share storage with the live library.
private struct LibraryUndoSnapshot: Sendable {
    var takenAt: Date
    var lastRAWPolicy: RAWOrientationPolicy?
    var rolls: [FilmRoll]
    /// Merge catalog changes so undo preserves later imports and preset edits.
    var colorLooks: [ColorLook]
    var presets: [DevelopmentPreset]
    var selectedRollID: UUID?
    var selectedSection: LibrarySection
    var selectedAssetID: UUID?
    var selectedAssetIDs: Set<UUID>
}

struct DragSession<Origin> {
    let start: Origin
    let id = UUID()
}

@MainActor
@Observable
final class LibraryStore {
    var rolls: [FilmRoll] = [] {
        didSet {
            libraryContentDidChange()
            invalidateChangedDetail()
        }
    }
    var selectedRollID: UUID? {
        didSet {
            guard oldValue != selectedRollID else { return }
            invalidateVisibleAssets()
            AppDefaults.store.set(selectedRollID?.uuidString, forKey: Self.selectedRollDefaultsKey)
        }
    }
    var selectedAssetID: UUID? {
        didSet {
            guard oldValue != selectedAssetID else { return }
            isAwaitingRelinkPreview = false
            partiallyAppliedPresetID = nil
            // Leaving before the preview debounce fires cancels its thumbnail too.
            if let oldValue, pendingThumbnailID == oldValue || thumbnails[oldValue] != nil {
                refreshThumbnailIfNeeded(oldValue)
            }
            pendingThumbnailID = nil
            invalidateWhiteBalanceSampling()
            invalidateDensityReferenceSampling()
            invalidatePreviewRendering()
            // Spatial coordinates and active mask IDs belong to one frame.
            // Clear them immediately, before selection-driven thumbnail awaits.
            spatialEditingMode = .none
            selectedLocalAdjustmentID = nil
            selectedHealSpotID = nil
            cancelDustTasks()
            isEditingFilmAperture = false
            // The previous preview stays until the new one renders, but
            // aperture tools copy `filmAnalysis` onto the selected photo:
            // it must already be this photo's own.
            filmAnalysis = selectedAsset?.filmAnalysis?.upgradedFromMirroredCoreImageRows()
        }
    }
    var selectedAssetIDs: Set<UUID> = []
    var selectedSection: LibrarySection = .roll {
        didSet { if oldValue != selectedSection { invalidateVisibleAssets() } }
    }
    var searchText = "" {
        didSet {
            guard oldValue != searchText else { return }
            invalidateVisibleAssets()
            trimSelectionToVisible()
        }
    }
    var sortOrder: AssetSortOrder = .filenameAscending {
        didSet {
            guard oldValue != sortOrder else { return }
            invalidateVisibleAssets()
            AppDefaults.store.set(sortOrder.rawValue, forKey: Self.sortOrderDefaultsKey)
        }
    }
    var libraryFilter = LibraryFilter() {
        didSet {
            guard oldValue != libraryFilter else { return }
            invalidateVisibleAssets()
            trimSelectionToVisible()
        }
    }
    private(set) var adjustmentClipboard: AdjustmentClipboard?
    var pasteGroups: AdjustmentSyncGroups = .standard {
        didSet { AppDefaults.store.set(pasteGroups.rawValue, forKey: Self.pasteGroupsDefaultsKey) }
    }
    var isShowingSelectivePaste = false
    var libraryLoadFailure: LibraryLoadFailure?
    /// Incremented by the Z shortcut; the preview toggles fit / 2× zoom.
    var zoomToggleRequest = 0
    var actualPixelsRequest = 0
    /// Observed only by thumbnail views; see `ThumbnailCache`.
    let thumbnailCache = ThumbnailCache()
    var thumbnails: [UUID: NSImage] {
        get { thumbnailCache.images }
        set { thumbnailCache.images = newValue }
    }
    var previewImage: NSImage? {
        // Any new or cleared preview supersedes a sharper zoom render.
        didSet {
            if previewImage !== oldValue { clearDetailPreview() }
            if previewImage == nil {
                previewMissingStep = nil
                previewAnalysisSource = nil
            }
        }
    }
    private(set) var previewMissingStep: String?
    private var previewAnalysisSource: PreviewSourceIdentity?
    /// The photo `previewImage` shows. After a selection change the previous
    /// photo's preview stays up until the new one has rendered.
    private(set) var previewAssetID: UUID?
    // Inspector commands can create a mask even when the canvas is empty.
    private(set) var isAwaitingRelinkPreview = false
    /// Quarter turns and flip the preview on screen was rendered with.
    @ObservationIgnored private var previewOrientation = FrameOrientation()
    /// False while the preview still shows the previously selected photo,
    /// or this photo before a rotation or flip that has not rendered yet.
    /// Clicks and drags on the picture then point at something else than
    /// the coordinates say and must not edit the photo.
    var previewShowsSelectedPhoto: Bool {
        guard previewImage != nil, previewAssetID == selectedAssetID, let asset = selectedAsset else {
            return false
        }
        return previewOrientation == FrameOrientation(previewRenderVariant(of: asset).asset.adjustments)
    }
    /// Higher-resolution render of `previewImage` for zoomed inspection.
    private(set) var detailPreviewImage: NSImage?
    var detailRegion: RenderedDetailRegion?
    var histogram: HistogramData = .empty
    var metadata = ImageMetadata()
    var filmBase = FilmBaseColor.fallback
    var filmAnalysis: FilmAnalysis?
    // Original comparison replaces the image but keeps the development analysis.
    private var previewAnalysisIsTemporary = false
    private var renderedAperture: NormalizedRect?
    var showFilmAnalysisOverlay = false
    var isEditingFilmAperture = false {
        // Aperture editing shows the level frame; entering or leaving it
        // must re-render whenever the photo is straightened.
        didSet { if oldValue != isEditingFilmAperture { refreshPreviewIfGeometryStale() } }
    }
    /// Geometry of the preview currently on screen. Overlays and tools map
    /// against what the user actually sees, even while a re-render is pending.
    private(set) var renderedPreviewGeometry = PreviewRenderGeometry()
    var spatialEditingMode: SpatialEditingMode = .none {
        didSet {
            // Switching photos, undo or another tool can end chart mode
            // directly; an in-flight sample must not outlive it.
            if oldValue == .colorChecker, spatialEditingMode != .colorChecker {
                colorCheckerTask?.cancel()
                colorCheckerTask = nil
                colorCheckerGeneration &+= 1
                isCalibratingColorChecker = false
            }
            if oldValue == .healSpots, spatialEditingMode != .healSpots {
                selectedHealSpotID = nil
            }
            // Crop editing shows the whole picture; entering or leaving it
            // re-renders.
            if (oldValue == .crop) != (spatialEditingMode == .crop) {
                refreshPreviewIfGeometryStale()
            }
        }
    }
    var selectedLocalAdjustmentID: UUID?
    var selectedHealSpotID: UUID?
    /// Spots waiting for their automatic source, drawn as provisional.
    var pendingHealSpots: [HealSpot] = []
    /// Brush radius for new heal spots (fraction of the short source side).
    var healBrushRadius: Double = LibraryStore.storedHealBrushRadius {
        didSet {
            let clamped = HealSpot.clampedRadius(healBrushRadius)
            if clamped != healBrushRadius { healBrushRadius = clamped; return }
            AppDefaults.store.set(healBrushRadius, forKey: Self.healBrushRadiusDefaultsKey)
        }
    }
    var healSpotMode: HealSpotMode = .heal
    var dustDetectionSensitivity: Double = LibraryStore.storedDustSensitivity {
        didSet { AppDefaults.store.set(dustDetectionSensitivity, forKey: Self.dustSensitivityDefaultsKey) }
    }
    var isDetectingDust = false
    @ObservationIgnored var dustDetectionTask: Task<Void, Never>?
    @ObservationIgnored var dustDetectionGeneration = 0
    @ObservationIgnored private var healSourceTasks: [UUID: Task<Void, Never>] = [:]
    var isRendering = false
    var statusMessage = "准备就绪"
    var showingError: String?
    var showHistogram = false
    var isShowingOriginal = false {
        didSet { if oldValue != isShowingOriginal { clearDetailPreview() } }
    }
    var activeColorGradeRange: TonalRange = .midtones
    private(set) var batchState = BatchOperationState.idle
    private(set) var exportJobs: [ExportJob] = [] {
        didSet { updateDockBadge() }
    }
    private(set) var isExportQueuePausedForSave = false
    var exportRecipe = ExportRecipe.standardJPEG {
        didSet {
            // Settings › 导出 edits must survive a quit without exporting.
            guard oldValue != exportRecipe, !isLoadingExportQueue else { return }
            guard canWriteExportQueue else { return }
            hasUnwrittenExportChanges = true
            exportRecipeSaveTask?.cancel()
            exportRecipeSaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                self?.exportRecipeSaveTask = nil
                self?.saveExportQueue()
            }
        }
    }
    var exportDestinationFolder: URL? {
        didSet {
            // QA/diagnostic overrides must never leak into saved preferences.
            guard ProcessInfo.processInfo.environment["JNL_EXPORT_DESTINATION_PATH"] == nil else { return }
            AppDefaults.store.set(exportDestinationFolder?.path, forKey: Self.exportFolderDefaultsKey)
        }
    }
    var isShowingExportSetup = false
    var isShowingExportQueue = false
    private(set) var customDevelopmentPresets: [DevelopmentPreset] = []
    private(set) var customFilmStripTemplates: [FilmStripTemplate] = []
    private(set) var customColorLooks: [ColorLook] = [] {
        didSet { invalidateChangedDetail() }
    }
    // A preset applied without its missing LUT is still the user's management
    // target. Keep its original ID and filename intact for export and recovery.
    private(set) var partiallyAppliedPresetID: UUID?
    private(set) var activeDevelopmentPresetID: UUID? {
        didSet { partiallyAppliedPresetID = nil }
    }
    var filmStripSplitDraft: FilmStripSplitDraft?
    private(set) var isAnalyzingFilmStrip = false
    private(set) var isImportingFlatField = false

    let pipeline = ImagePipeline()
    private let exportPipeline = ImagePipeline()
    /// Separate actor so a slow full-quality zoom render never delays the
    /// interactive preview behind it.
    let detailPipeline = ImagePipeline()
    @ObservationIgnored var detailRegionTask: Task<Void, Never>?
    @ObservationIgnored var detailRegionGeneration = 0
    @ObservationIgnored var pendingRegion: DetailRegionPlan?
    #if JNL_STORE_DIAGNOSTICS
    @ObservationIgnored var beforeDetailRegionCommit: (() async -> Void)?
    #endif
    @ObservationIgnored private var detailFingerprint: ThumbnailRenderFingerprint?
    @ObservationIgnored private weak var supersededPreview: NSImage?
    @ObservationIgnored private var detailPreviewTask: Task<Void, Never>?
    @ObservationIgnored private var detailPreviewGeneration = 0
    @ObservationIgnored private var detailPreviewLongEdge: CGFloat = 0

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var whiteBalanceTask: Task<Void, Never>?
    @ObservationIgnored private var densityReferenceTask: Task<Void, Never>?
    /// ColorChecker corner handles in displayed-preview coordinates, in
    /// handle order (dark skin, bluish green, black, white).
    var colorCheckerCorners: [NormalizedPoint] = []
    private(set) var isCalibratingColorChecker = false
    @ObservationIgnored private var colorCheckerTask: Task<Void, Never>?
    /// Bumped whenever a calibration starts or is abandoned; only the
    /// current one may end `isCalibratingColorChecker`.
    @ObservationIgnored private var colorCheckerGeneration = 0
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var cachedThumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var pendingThumbnailID: UUID?
    @ObservationIgnored private var batchTask: Task<Void, Never>?
    @ObservationIgnored private var exportQueueTask: Task<Void, Never>?
    private var exportDraftAssets: [FilmAsset] = []
    @ObservationIgnored private var selectionAnchorID: UUID?
    @ObservationIgnored private var previewGeneration = 0 {
        didSet { supersedeDetailPreview() }
    }
    /// Bumped whenever a roll or album is opened; see `showOpenedCollection`.
    @ObservationIgnored private var collectionNavigation = 0
    @ObservationIgnored private var whiteBalanceSampleGeneration = 0
    @ObservationIgnored private var densityReferenceSampleGeneration = 0
    private var isDensityReferencePreviewReady = false
    @ObservationIgnored private var thumbnailRequestsInFlight = Set<UUID>()
    @ObservationIgnored private var thumbnailRecency: [UUID] = []
    @ObservationIgnored private var thumbnailFingerprints: [UUID: ThumbnailRenderFingerprint] = [:]
    @ObservationIgnored private var flatFieldRevisions: [Int: (profile: FlatFieldProfile, revision: UUID?)] = [:]
    #if JNL_STORE_DIAGNOSTICS
    @ObservationIgnored private(set) var thumbnailFlatFieldChecks = 0
    @ObservationIgnored var beforeExportCommit: ((URL) throws -> Void)?
    @ObservationIgnored var beforeDustCommit: ((Int) async -> Void)?
    @ObservationIgnored var beforeRelinkPreview: (() -> Void)?
    #endif
    /// Roll bases per roll and scan session, including nil results.
    @ObservationIgnored private var rollDensityReferenceCache: [RollDensityKey: RollDensityReference?] = [:]
    /// Film base the selected preview was last rendered with.
    private var previewDensityBase: RGBValue?
    /// One visible report per roll/profile revision prevents a broken flat
    /// field from failing every thumbnail silently without producing an alert
    /// storm for the rest of the contact sheet.
    @ObservationIgnored private var reportedFlatFieldThumbnailErrors: [UUID: UUID] = [:]
    /// Must stay above the number of cells a dense contact sheet plus the
    /// filmstrip can show at once, otherwise visible cells evict each other.
    private let thumbnailCacheLimit = 384
    /// Edits are coalesced into one atomic library write shortly after the
    /// last change. `flushPendingSave()` runs before the app terminates.
    @ObservationIgnored private var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored private var librarySaveGeneration: UInt64 = 0
    private let libraryWriter: LibraryWriter
    @ObservationIgnored private var lastLibraryChange = ContinuousClock.now
    @ObservationIgnored private var exportRecipeSaveTask: Task<Void, Never>?
    @ObservationIgnored private var hasUnwrittenExportChanges = false
    private enum SideFile: String {
        case presets = "显影预设"
        case looks = "LUT 目录"
        case templates = "分帧模板"
    }
    @ObservationIgnored private var pendingTemplates: [FilmStripTemplate]?
    @ObservationIgnored private var unwrittenSideFiles: Set<SideFile> = []
    // No safe copy exists. These files must never enter the retry set.
    @ObservationIgnored private var protectedSideFiles: [URL: String] = [:]
    var exportQueueWriteProtection: String? { libraryLockMessage ?? protectedSideFiles[storage.exportQueue] }
    var libraryLockMessage: String? { libraryWriter.lockMessage }
    var backupStatus: LibraryBackupStatus { libraryWriter.backupStatus }
    var canRecoverLibrary: Bool { libraryRecoveryInfo != nil && libraryLockMessage == nil }
    var isLibraryWriteProtected: Bool { libraryLockMessage != nil || libraryRecoveryInfo != nil }
    /// Edits were made while write-protected and will be lost on quit.
    private(set) var hasUnsavedReadOnlyChanges = false
    /// Edits not yet written to `library.json`: a save is pending, or the
    /// last write failed. Cleared only by a successful write.
    @ObservationIgnored private(set) var hasUnwrittenLibraryChanges = false
    /// The catalog on disk was read (or there was none yet) when this
    /// session started. False for the whole session after a load failure.
    @ObservationIgnored private var didReadLibraryIntact = false
    /// Kept while write-protected so the recovery alert can be reopened.
    private var libraryRecoveryInfo: LibraryLoadFailure?
    @ObservationIgnored private var isLoadingExportQueue = false
    @ObservationIgnored private var assetLocations: [UUID: AssetLocation] = [:]
    @ObservationIgnored private var assetLocationsAreValid = false
    @ObservationIgnored private var isMutatingAssetInPlace = false
    /// Lazily filled while views read `filteredAssets` and the sidebar counts,
    /// so the caches themselves are not observed (writing observed state
    /// during a view update would invalidate it again). Reading
    /// `visibleAssetsRevision` registers the dependency instead, even when
    /// the cached value is returned.
    @ObservationIgnored private var cachedVisibleAssets: [FilmAsset]?
    @ObservationIgnored private var cachedCounts: LibraryCounts?
    private var visibleAssetsRevision = 0
    /// `fileExists` is a syscall that can stall on sleeping or disconnected
    /// volumes; views ask for it per cell, so answers are cached until the
    /// app reactivates, a volume mounts/unmounts or a roll is relinked.
    /// Filled during view updates like the caches above; views depend on
    /// `sourceAvailabilityRevision` instead.
    @ObservationIgnored private var sourceAvailability: [URL: Bool] = [:]
    private var sourceAvailabilityRevision = 0
    @ObservationIgnored private var notificationObservers: [NSObjectProtocol] = []

    /// The catalog and side files this store reads and writes, resolved once
    /// from the JNL_* overrides when the store is created. A store therefore
    /// keeps saving the files it loaded even if the overrides change later
    /// (the diagnostics run several isolated stores in one process).
    private let storage = LibraryStorageLocations()

    /// The key window's undo manager, provided by the root view.
    @ObservationIgnored weak var undoManager: UndoManager?
    @ObservationIgnored private var isApplyingUndoSnapshot = false
    /// Set when loading turned an upside-down flat-field map upright, so the
    /// launch explains the changed renders once.
    @ObservationIgnored private var didUpgradeFlatFieldRows = false
    @ObservationIgnored private var activeDragID: UUID?
    @ObservationIgnored private var lastUndoCoalescingKey: String?
    @ObservationIgnored private var lastUndoRegistration = Date.distantPast

    static let sortOrderDefaultsKey = "JNLSortOrder"
    static let selectedRollDefaultsKey = "JNLSelectedRoll"
    static let exportFolderDefaultsKey = "JNLExportFolder"
    static let pasteGroupsDefaultsKey = "JNLPasteGroups"

    init() {
        libraryWriter = LibraryWriter(url: storage.library)
        let defaults = AppDefaults.store
        if let raw = defaults.string(forKey: Self.sortOrderDefaultsKey),
           let order = AssetSortOrder(rawValue: raw) {
            sortOrder = order
        }
        if defaults.object(forKey: Self.pasteGroupsDefaultsKey) != nil {
            let groups = AdjustmentSyncGroups(rawValue: defaults.integer(forKey: Self.pasteGroupsDefaultsKey))
                .intersection(.all)
            pasteGroups = groups.isEmpty ? .standard : groups
        }
        if ProcessInfo.processInfo.environment["JNL_EXPORT_DESTINATION_PATH"] == nil,
           let path = defaults.string(forKey: Self.exportFolderDefaultsKey) {
            exportDestinationFolder = URL(fileURLWithPath: path, isDirectory: true)
        }
        libraryWriter.observeLockLoss { [weak self] in
            self?.exportQueueTask?.cancel()
            self?.updateDockBadge()
        }
        observeEnvironmentChanges()
        Task { await bootstrap() }
    }

    var selectedRoll: FilmRoll? {
        rolls.first { $0.id == selectedRollID }
    }

    var selectedAsset: FilmAsset? {
        guard let selectedAssetID else { return nil }
        return asset(withID: selectedAssetID)
    }

    /// The photos actions apply to, in display order. See `effectiveSelectionIDs`.
    var selectedAssets: [FilmAsset] {
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return [] }
        let visible = filteredAssets.filter { ids.contains($0.id) }
        if visible.count == ids.count { return visible }
        return allAssets.filter { ids.contains($0.id) }
    }

    var selectedAssetCount: Int { selectedAssets.count }

    /// Read-only lookup of any photo in the library by identity.
    func asset(id: UUID) -> FilmAsset? {
        asset(withID: id)
    }

    var builtInDevelopmentPresets: [DevelopmentPreset] {
        DevelopmentPresetCatalog.builtIn
    }

    var allDevelopmentPresets: [DevelopmentPreset] {
        builtInDevelopmentPresets + customDevelopmentPresets
    }

    var builtInFilmStripTemplates: [FilmStripTemplate] {
        FilmStripTemplateCatalog.builtIn
    }

    var allFilmStripTemplates: [FilmStripTemplate] {
        builtInFilmStripTemplates + customFilmStripTemplates
    }

    var activeDevelopmentPreset: DevelopmentPreset? {
        guard let id = activeDevelopmentPresetID ?? partiallyAppliedPresetID else { return nil }
        return developmentPreset(withID: id)
    }

    var activeColorLook: ColorLook? {
        guard let id = selectedAsset?.adjustments.colorLookID else { return nil }
        return customColorLooks.first { $0.id == id }
    }

    var selectedColorLookUnavailable: Bool {
        selectedAsset?.adjustments.colorLookID != nil && activeColorLook == nil
    }

    /// The roll that owns the selected photo. In cross-roll collections such
    /// as 全部照片 this differs from the last roll opened in the sidebar.
    var selectedAssetRoll: FilmRoll? {
        guard let selectedAssetID, let location = location(of: selectedAssetID) else {
            return selectedRoll
        }
        return rolls[location.roll]
    }

    var selectedFilmStockProfile: FilmStockProfile? {
        guard let name = selectedAssetRoll?.filmStock else { return nil }
        return FilmStockProfileCatalog.profile(named: name)
    }

    var activeFlatFieldProfile: FlatFieldProfile? {
        guard let selectedAsset else { return nil }
        return flatFieldProfile(for: selectedAsset)
    }

    var activeFlatFieldRevision: UUID? {
        activeFlatFieldProfile?.effectiveRenderRevision
    }

    /// Automatic film base shared from the selected photo's roll, if any.
    var activeRollDensityReference: RollDensityReference? {
        guard let selectedAsset else { return nil }
        return rollDensityReference(for: selectedAsset)
    }

    /// The density anchors the selected photo renders with (manual samples,
    /// its own border, the roll base or a frame estimate); nil until the
    /// Float32 density analysis exists.
    var activeDensityProfile: DensityDevelopmentProfile? {
        guard let selectedAsset, let filmAnalysis, filmAnalysis.densityStatistics != nil else { return nil }
        return DensityDevelopmentProfile(
            analysis: filmAnalysis,
            calibration: selectedAsset.adjustments.densityCalibration,
            sourceFlatFieldRevision: filmAnalysis.sourceFlatFieldRevision,
            rollReference: renderedRollDensityReference(for: selectedAsset)
        )
    }

    var densityReferencesNeedFlatFieldResampling: Bool {
        guard let calibration = selectedAsset?.adjustments.densityCalibration else { return false }
        return calibration.hasAnyManualReference
            && !calibration.hasAnyManualReference(for: activeFlatFieldRevision)
    }

    var neutralWhiteBalanceNeedsFlatFieldResampling: Bool {
        guard let correction = selectedAsset?.adjustments.neutralWhiteBalance else { return false }
        return correction.sourceFlatFieldRevision != activeFlatFieldRevision
    }

    var filmStockProfiles: [FilmStockProfile] {
        FilmStockProfileCatalog.builtIn
    }

    var canDeleteActiveDevelopmentPreset: Bool {
        activeDevelopmentPreset.map { !$0.isBuiltIn } == true
    }

    var canExportActiveDevelopmentPreset: Bool {
        activeDevelopmentPreset != nil
    }

    var effectiveFilmAperture: NormalizedRect? {
        filmAnalysis?.effectiveAperture
    }

    var selectedLocalAdjustment: RadialLocalAdjustment? {
        guard let selectedLocalAdjustmentID else { return nil }
        return selectedAsset?.adjustments.resolvedLocalAdjustments.first {
            $0.id == selectedLocalAdjustmentID
        }
    }

    var isSpatialEditing: Bool { spatialEditingMode != .none }

    var previewCoordinateMapper: PreviewCoordinateMapper {
        if renderedPreviewGeometry.isOriginal {
            return PreviewCoordinateMapper(
                quarterTurns: previewOrientation.quarterTurns, horizontallyFlipped: previewOrientation.isFlipped
            )
        }
        let adjustments = selectedAsset?.adjustments ?? .neutral
        let geometry = renderedPreviewGeometry
        let viewport: NormalizedRect
        if geometry.showsApertureOnly, let aperture = renderedAperture {
            viewport = aperture
        } else {
            viewport = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        }
        let size = previewImage?.size ?? .zero
        let renderedAspect = size.height > 0 ? Double(size.width / size.height) : 1
        return PreviewCoordinateMapper(
            sourceViewport: viewport,
            quarterTurns: adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true,
            straightenDegrees: geometry.straightenDegrees,
            // Geometry correction keeps the aspect ratio, so the picture's
            // aspect is the rendered preview's before its crop.
            displayAspect: PreviewCoordinateMapper.frameAspect(renderedAspect: renderedAspect, crop: geometry.crop),
            keystoneVertical: geometry.keystoneVertical,
            keystoneHorizontal: geometry.keystoneHorizontal,
            crop: geometry.crop
        )
    }

    var canExportSelection: Bool {
        selectedSection != .trash
            && !selectedAssets.isEmpty
            && selectedAssets.allSatisfy { !isSourceMissing($0) }
    }

    var canDevelopSelection: Bool {
        selectedSection != .trash
            && selectedAsset.map { !isSourceMissing($0) } == true
    }

    var canSplitSelectedFilmStrip: Bool {
        let candidates = filmStripSplitCandidates
        return selectedSection != .trash
            && !candidates.isEmpty
            && candidates.count == selectedAssets.count
            && !isBatchRunning
            && !isAnalyzingFilmStrip
    }

    var filmStripSplitCandidates: [FilmAsset] {
        guard selectedSection != .trash else { return [] }
        return selectedAssets.filter {
            !$0.isVirtualFrame && !isSourceMissing($0)
        }
    }

    var batchConversionCandidates: [FilmAsset] {
        guard selectedSection != .trash else { return [] }
        if hasMultipleSelection {
            return selectedAssets.filter { !$0.isConverted && !isSourceMissing($0) }
        }
        return filteredAssets.filter { !$0.isConverted && !isSourceMissing($0) }
    }

    /// True when more than one visible photo is selected; batch actions then
    /// apply to the selection instead of the whole collection.
    var hasMultipleSelection: Bool {
        effectiveSelectionIDs.count > 1
    }

    var isBatchRunning: Bool { batchState.isRunning }

    /// Work a restart would cut short: a batch conversion, queued or running
    /// exports, or edits a write-protected library would ask about on quit.
    var blocksUpdateRestart: Bool {
        isBatchRunning
            || pendingExportCount > 0
            || (isLibraryWriteProtected && hasUnsavedReadOnlyChanges)
    }

    var activeExportJob: ExportJob? {
        guard libraryLockMessage == nil || exportQueueTask != nil else { return nil }
        return exportJobs.first { $0.status == .running }
    }

    var pendingExportCount: Int {
        // A cancelled encoder can still be unwinding after lock loss.
        if libraryLockMessage != nil { return activeExportJob == nil ? 0 : 1 }
        return exportJobs.filter { $0.status == .queued || $0.status == .running }.count
    }

    var failedExportCount: Int {
        guard libraryLockMessage == nil else { return 0 }
        return exportJobs.filter { $0.status == .failed }.count
    }

    var finishedExportCount: Int {
        exportJobs.filter { $0.status.isFinished }.count
    }

    var exportQueueProgress: Double {
        let current = exportJobs.filter { $0.status == .queued || $0.status == .running || $0.status == .completed || $0.status == .failed }.count
        guard current > 0 else { return 0 }
        let finished = exportJobs.filter { $0.status == .completed || $0.status == .failed }.count
        return Double(finished) / Double(current)
    }

    /// The ordered photos shown in the contact sheet and filmstrip. Views read
    /// this many times per update, so the result is cached until the library,
    /// collection, search, filter or sort order changes.
    var filteredAssets: [FilmAsset] {
        _ = visibleAssetsRevision
        if let cachedVisibleAssets { return cachedVisibleAssets }
        let assets = computeVisibleAssets()
        cachedVisibleAssets = assets
        return assets
    }

    /// Photos in the current collection before search and attribute filters,
    /// used to tell "empty collection" apart from "everything filtered out".
    var unfilteredCollectionCount: Int {
        collectionAssets().count
    }

    private func collectionAssets() -> [FilmAsset] {
        switch selectedSection {
        case .roll:
            selectedRoll?.assets.filter { $0.trashedAt == nil } ?? []
        case .allPhotos:
            activeAssets
        case .recentImports:
            activeAssets.filter { $0.importedAt >= Date.now.addingTimeInterval(-7 * 24 * 60 * 60) }
        case .favorites:
            activeAssets.filter(\.isFavorite)
        case .unconverted:
            activeAssets.filter { !$0.isConverted }
        case .missingOriginals:
            activeAssets.filter(isSourceMissing)
        case .recentlyEdited:
            activeAssets.filter(\.isEdited)
        case .trash:
            allAssets.filter { $0.trashedAt != nil }
        }
    }

    private func computeVisibleAssets() -> [FilmAsset] {
        var assets = collectionAssets()

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            // Match the filename, or the owning roll's name or film stock.
            let matchingRollIndices = Set(rolls.indices.filter {
                rolls[$0].name.localizedCaseInsensitiveContains(query)
                    || rolls[$0].filmStock.localizedCaseInsensitiveContains(query)
            })
            assets = assets.filter { asset in
                asset.filename.localizedCaseInsensitiveContains(query)
                    || location(of: asset.id).map { matchingRollIndices.contains($0.roll) } == true
            }
        }
        if libraryFilter.isActive {
            assets = assets.filter(libraryFilter.matches)
        }

        switch sortOrder {
        case .filenameAscending:
            return assets.sorted(by: filenameSortsBefore)
        case .filenameDescending:
            return assets.sorted { filenameSortsBefore($1, $0) }
        case .importNewest:
            return assets.sorted {
                $0.importedAt == $1.importedAt
                    ? filenameSortsBefore($0, $1)
                    : $0.importedAt > $1.importedAt
            }
        case .importOldest:
            return assets.sorted {
                $0.importedAt == $1.importedAt
                    ? filenameSortsBefore($0, $1)
                    : $0.importedAt < $1.importedAt
            }
        case .ratingDescending:
            return assets.sorted {
                $0.rating == $1.rating
                    ? filenameSortsBefore($0, $1)
                    : $0.rating > $1.rating
            }
        case .colorLabel:
            // Labeled frames first in label order, unlabeled frames last.
            func rank(_ asset: FilmAsset) -> Int {
                let label = FilmColorLabel(storedValue: asset.colorLabel)
                return label == .none ? Int.max : label.rawValue
            }
            return assets.sorted {
                rank($0) == rank($1) ? filenameSortsBefore($0, $1) : rank($0) < rank($1)
            }
        }
    }

    var allAssetCount: Int { libraryCounts.all }
    var favoriteCount: Int { libraryCounts.favorites }
    var editedCount: Int { libraryCounts.edited }
    var recentImportCount: Int { libraryCounts.recentImports }
    var trashCount: Int { libraryCounts.trash }
    var missingOriginalCount: Int { libraryCounts.missing }
    var unconvertedCount: Int { libraryCounts.unconverted }

    /// Sidebar badges, computed in one pass and cached with the visible list.
    private var libraryCounts: LibraryCounts {
        _ = visibleAssetsRevision
        if let cachedCounts { return cachedCounts }
        var counts = LibraryCounts()
        let recentCutoff = Date.now.addingTimeInterval(-7 * 24 * 60 * 60)
        for roll in rolls {
            for asset in roll.assets {
                guard asset.trashedAt == nil else {
                    counts.trash += 1
                    continue
                }
                counts.all += 1
                if asset.isFavorite { counts.favorites += 1 }
                if asset.isEdited { counts.edited += 1 }
                if !asset.isConverted { counts.unconverted += 1 }
                if asset.importedAt >= recentCutoff { counts.recentImports += 1 }
                if isSourceMissing(asset) { counts.missing += 1 }
            }
        }
        cachedCounts = counts
        return counts
    }

    var selectedRollActiveCount: Int {
        selectedRoll?.assets.filter { $0.trashedAt == nil }.count ?? 0
    }

    var collectionTitle: String {
        if rolls.isEmpty, selectedSection == .roll { return "图库" }
        return selectedSection == .roll ? (selectedRoll?.name ?? "未选择胶卷") : selectedSection.title
    }

    private var allAssets: [FilmAsset] {
        rolls.flatMap(\.assets)
    }

    private var activeAssets: [FilmAsset] {
        allAssets.filter { $0.trashedAt == nil }
    }

    func bootstrap() async {
        searchText = ""
        loadDevelopmentPresets()
        loadFilmStripTemplates()
        loadColorLooks()
        loadExportQueue()
        loadLibrary()
        if !rolls.isEmpty {
            let remembered = AppDefaults.store.string(forKey: Self.selectedRollDefaultsKey)
                .flatMap(UUID.init(uuidString:))
            selectedRollID = selectedRollID
                ?? remembered.flatMap { id in rolls.contains(where: { $0.id == id }) ? id : nil }
                ?? rolls.first?.id
            selectedSection = .roll
            // The first photo in the remembered sort order, as the grid shows it.
            selectedAssetID = selectedAssetID ?? filteredAssets.first?.id
        } else {
            selectedRollID = nil
            selectedAssetID = nil
        }
        selectedSection = .roll

        if let selectedAssetID {
            selectedAssetIDs = [selectedAssetID]
            selectionAnchorID = selectedAssetID
        }

        if let firstID = selectedAssetID {
            await selectAsset(firstID)
        }
        await loadThumbnails()
        // Before queued exports run: they adopt the re-measured samples.
        let rowFix = await remeasureSamplesAfterFlatFieldRowFix()
        if didUpgradeFlatFieldRows { announceFlatFieldRowFix(rowFix) }
        startExportQueueIfNeeded()
    }

    func selectRoll(_ id: UUID) async {
        guard rolls.contains(where: { $0.id == id }) else { return }
        invalidateWhiteBalanceSampling()
        selectedRollID = id
        selectedSection = .roll
        searchText = ""
        // Resetting the search may have scheduled a debounced render.
        invalidatePreviewRendering()
        // The first photo the grid shows. The roll's own first photo may be
        // hidden by the attribute filter or sorted elsewhere; selecting it
        // previewed, and let Delete trash, a photo that is not in the grid.
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        let hasPhotos = selectedRoll?.assets.contains { $0.trashedAt == nil } == true
        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: hasPhotos ? "没有符合条件的照片" : "这个胶卷暂时没有照片"
        )
    }

    /// Loads the thumbnails of the collection just opened, then previews its
    /// first photo unless the user moved on meanwhile: another collection,
    /// another photo or a multiple selection made while thumbnails loaded
    /// stands, and has already rendered its own preview.
    private func showOpenedCollection(firstID: UUID?, emptyMessage: String) async {
        collectionNavigation &+= 1
        let navigation = collectionNavigation
        await loadThumbnails()
        guard navigation == collectionNavigation else { return }
        guard let firstID else {
            if selectedAssetID == nil { clearPreview(message: emptyMessage) }
            return
        }
        await previewAfterLoading(firstID)
    }

    /// The first photo is previewed once thumbnails are in. Another photo
    /// picked meanwhile has rendered its own preview; a multiple selection
    /// that still leads with the first photo (Select All) is kept and only
    /// needs the preview.
    private func previewAfterLoading(_ firstID: UUID) async {
        guard selectedAssetID == firstID else { return }
        if selectedAssetIDs == [firstID] {
            await selectAsset(firstID)
        } else {
            syncActiveDevelopmentPreset()
            await renderSelectedPreview()
        }
    }

    func selectSection(_ section: LibrarySection) async {
        invalidateWhiteBalanceSampling()
        selectedSection = section
        searchText = ""
        invalidatePreviewRendering()
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)

        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID

        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: section == .trash ? "回收站为空" : "这个相簿暂时没有照片"
        )
    }

    func selectAsset(_ id: UUID, mode: AssetSelectionMode = .single) async {
        guard applySelection(id, mode: mode) else { return }
        await renderSelectedPreview()
    }

    /// Selects now and renders the preview in the background, for callers
    /// that act on the selection in the same turn (context menus).
    func selectAssetWithoutWaiting(_ id: UUID, mode: AssetSelectionMode = .single) {
        guard applySelection(id, mode: mode) else { return }
        Task { [weak self] in await self?.renderSelectedPreview() }
    }

    /// The synchronous part of a selection change. Returns false when there
    /// is no photo left to preview.
    private func applySelection(_ id: UUID, mode: AssetSelectionMode) -> Bool {
        guard asset(withID: id) != nil else { return false }
        // Invalidate even when the primary ID ultimately stays the same. This
        // prevents an A → B → A selection race from accepting A's old sample.
        invalidateWhiteBalanceSampling()
        let previousPrimaryID = selectedAssetID

        switch mode {
        case .single:
            selectedAssetIDs = [id]
            selectionAnchorID = id
            selectedAssetID = id
        case .toggle:
            if selectedAssetIDs.contains(id) {
                selectedAssetIDs.remove(id)
                if selectedAssetID == id {
                    // From what is left only: `selectedAssets` falls back to
                    // the previewed photo, which kept the photo just
                    // deselected as the target of the next action.
                    selectedAssetID = filteredAssets.first { selectedAssetIDs.contains($0.id) }?.id
                        ?? selectedAssetIDs.first
                }
                if selectionAnchorID == id {
                    selectionAnchorID = selectedAssetID
                }
            } else {
                selectedAssetIDs.insert(id)
                selectedAssetID = id
                selectionAnchorID = selectionAnchorID ?? id
            }
        case .range:
            let visibleIDs = filteredAssets.map(\.id)
            let anchor = selectionAnchorID ?? selectedAssetID ?? id
            if let anchorIndex = visibleIDs.firstIndex(of: anchor),
               let targetIndex = visibleIDs.firstIndex(of: id) {
                let bounds = min(anchorIndex, targetIndex)...max(anchorIndex, targetIndex)
                selectedAssetIDs = Set(bounds.map { visibleIDs[$0] })
            } else {
                selectedAssetIDs = [id]
                selectionAnchorID = id
            }
            selectedAssetID = id
        }

        if selectedAssetID != previousPrimaryID {
            isShowingOriginal = false
            isEditingFilmAperture = false
            finishSpatialEditing(silent: true)
        }

        guard selectedAssetID != nil else {
            clearPreview(message: "未选择照片")
            return false
        }
        syncActiveDevelopmentPreset()
        return true
    }

    /// Refuses whole-library edits up front while a batch runs, so no panel
    /// or dialog is filled in only to be discarded.
    private func refuseDuringBatch(_ action: String) -> Bool {
        guard isBatchRunning else { return false }
        showingError = "批量去色罩进行中，请在完成或取消后再\(action)。"
        return true
    }

    func importWithPanel(into rollID: UUID? = nil) {
        guard !refuseDuringBatch("导入") else { return }
        let panel = NSOpenPanel()
        panel.title = "导入胶片翻拍文件"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.resolvesAliases = true

        guard panel.runModal() == .OK else { return }
        Task { await importURLs(panel.urls, into: rollID) }
    }

    func importFlatFieldWithPanel() {
        guard !refuseDuringBatch("导入平场") else { return }
        guard !isImportingFlatField, let asset = selectedAsset,
              let rollIndex = rollIndex(containing: asset.id) else {
            showingError = "请先选择一个胶卷中的照片"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导入空白灯箱平场图"
        panel.prompt = "生成平场"
        panel.message = "请保持相机位置、镜头、光圈、焦距和灯箱不变，取下胶片后拍摄均匀的参考图。"
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        guard panel.runModal() == .OK, let referenceURL = panel.url else { return }
        guard isSupported(referenceURL) else {
            showingError = "平场图必须是 JNL 支持的 RAW、TIFF、PNG、HEIC 或 JPEG 图像"
            return
        }

        let targetRollID = rolls[rollIndex].id
        let sources = Set(rolls[rollIndex].assets.map(FlatFieldSource.init))
        isImportingFlatField = true
        statusMessage = "正在分析线性平场…"
        Task { [weak self] in
            guard let self else { return }
            defer { isImportingFlatField = false }
            do {
                let profile = try await pipeline.makeFlatFieldProfile(from: referenceURL)
                var sourcesToValidate = sources
                var didCommit = false
                for attempt in 0..<2 {
                    // This call forces decoder + flat kernel evaluation for
                    // every original. Nothing is persisted before it succeeds.
                    try await pipeline.validateFlatFieldProfile(
                        profile,
                        for: sourcesToValidate
                    )
                    guard let currentIndex = rolls.firstIndex(where: { $0.id == targetRollID }) else {
                        throw ImagePipelineError.flatFieldSourceSetChanged
                    }
                    let currentSources = Set(rolls[currentIndex].assets.map(FlatFieldSource.init))
                    if currentSources != sourcesToValidate {
                        guard attempt == 0 else {
                            throw ImagePipelineError.flatFieldSourceSetChanged
                        }
                        sourcesToValidate = currentSources
                        continue
                    }
                    invalidateDensityReferenceSampling()
                    invalidateWhiteBalanceSampling()
                    guard registerUndo("导入平场校正") else { return }
                    rolls[currentIndex].flatFieldProfile = profile
                    reportedFlatFieldThumbnailErrors.removeValue(forKey: targetRollID)
                    saveLibrary()
                    didCommit = true
                    break
                }
                guard didCommit,
                      let currentIndex = rolls.firstIndex(where: { $0.id == targetRollID }) else {
                    throw ImagePipelineError.flatFieldSourceSetChanged
                }
                let rollName = rolls[currentIndex].name
                await refreshFlatFieldRendering(for: targetRollID)
                statusMessage = "已为“\(rollName)”启用平场校正"
            } catch {
                if error is CancellationError { return }
                showingError = error.localizedDescription
                statusMessage = "平场校正未应用"
            }
        }
    }

    func setFlatFieldEnabled(_ enabled: Bool) {
        guard let asset = selectedAsset,
              let index = rollIndex(containing: asset.id),
              rolls[index].flatFieldProfile != nil else { return }
        let rollID = rolls[index].id
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard registerUndo(enabled ? "启用平场校正" : "暂停平场校正") else { return }
        rolls[index].flatFieldProfile?.setEnabled(enabled)
        reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await refreshFlatFieldRendering(for: rollID)
            statusMessage = enabled ? "已启用本卷平场校正" : "已暂停本卷平场校正"
            // Samples a paused, since-upgraded map could not re-measure.
            if enabled { await remeasureSamplesAfterFlatFieldRowFix() }
        }
    }

    func removeFlatFieldWithConfirmation() {
        guard let asset = selectedAsset,
              let index = rollIndex(containing: asset.id),
              let profile = rolls[index].flatFieldProfile else { return }
        let alert = NSAlert()
        alert.messageText = "移除本卷平场校正？"
        alert.informativeText = "将移除由“\(profile.sourceFilename)”生成的校正网格，不会删除任何原片或参考图。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "移除平场")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let rollID = rolls[index].id
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard registerUndo("移除平场校正") else { return }
        rolls[index].flatFieldProfile = nil
        reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await refreshFlatFieldRendering(for: rollID)
            statusMessage = "已移除本卷平场校正"
        }
    }

    func importURLs(_ urls: [URL], into targetRollID: UUID? = nil) async {
        guard !refuseDuringBatch("导入") else { return }
        let files = urls.flatMap(expandURL).filter(isSupported)
        guard !files.isEmpty else {
            showingError = "没有找到支持的 RAW、JPEG、PNG、HEIC 或 TIFF 文件。"
            return
        }

        let sourceFolder = urls.first.flatMap { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
        let rollName = sourceFolder?.deletingPathExtension().lastPathComponent ?? "新胶卷"
        let sorted = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let assets = await pipeline.importSources(sorted)
        if let targetRollID {
            let profile = rolls.first { $0.id == targetRollID }?.flatFieldProfile
            if let profile, profile.isEnabled {
                do {
                    try await pipeline.validateFlatFieldProfile(profile, for: Set(assets.map(FlatFieldSource.init)))
                } catch {
                    showingError = error.localizedDescription
                    return
                }
            }
            guard let index = rolls.firstIndex(where: { $0.id == targetRollID }),
                  rolls[index].flatFieldProfile == profile else {
                showingError = "导入期间胶卷或平场已更改，请重新导入。"
                return
            }
            guard registerUndo("导入胶片到本卷") else { return }
            rolls[index].appendImportedSources(assets)
            selectedRollID = targetRollID
        } else {
            var roll = FilmRoll(name: rollName, sourceFolder: sourceFolder, rawOrientationPolicy: .lastSelection)
            roll.appendImportedSources(assets)
            guard registerUndo("导入胶片") else { return }
            rolls.append(roll)
            selectedRollID = roll.id
        }
        selectedSection = .roll
        // As in `selectRoll`: the first photo the grid shows.
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        saveLibrary()
        statusMessage = "已导入 \(assets.count) 张"
        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: "已导入 \(assets.count) 张，当前筛选条件下没有可显示的照片"
        )
    }

    func beginFilmStripSplit() {
        let sources = filmStripSplitCandidates
        guard
            canSplitSelectedFilmStrip,
            let asset = selectedAsset.flatMap({ selected in
                sources.first(where: { $0.id == selected.id })
            }) ?? sources.first
        else { return }
        let sourceIDs = sources.map(\.id)
        let sourceIDSet = Set(sourceIDs)
        let existingCount = allAssets.filter {
            $0.sourceAssetID.map(sourceIDSet.contains) == true
        }.count
        if existingCount > 0 {
            let alert = NSAlert()
            alert.messageText = sources.count > 1
                ? "重新分割所选 \(sources.count) 张长条？"
                : "重新分割“\(asset.filename)”？"
            alert.informativeText = "现有 \(existingCount) 个虚拟画格会在确认新结果时被替换，链接的原片文件不会修改。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "继续分割")
            alert.addButton(withTitle: "取消")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        isAnalyzingFilmStrip = true
        statusMessage = "正在识别长条底片画格…"
        Task { [weak self] in
            guard let self else { return }
            defer { isAnalyzingFilmStrip = false }
            do {
                let analyzed = try await pipeline.analyzeFilmStrip(
                    for: asset,
                    batchSources: sources.filter { $0.id != asset.id },
                    flatFieldProfile: flatFieldProfile(for: asset)
                )
                guard sources.allSatisfy({ self.asset(withID: $0.id)?.url == $0.url }) else { return }
                filmStripSplitDraft = FilmStripSplitDraft(
                    sourceAssetID: asset.id,
                    targetSourceAssetIDs: sourceIDs,
                    sourceFilename: asset.filename,
                    previewImage: NSImage(cgImage: analyzed.image, size: .zero),
                    previewPixelSize: CGSize(width: analyzed.image.width, height: analyzed.image.height),
                    automaticSegmentation: analyzed.segmentation,
                    rawCoordinates: analyzed.rawCoordinates,
                    replacingFrameCount: existingCount
                )
                let scope = sources.count > 1 ? "，将应用到 \(sources.count) 张长条" : ""
                statusMessage = analyzed.segmentation.hasUsableFrames
                    ? "自动识别到 \(analyzed.segmentation.frames.count) 个画格\(scope)"
                    : "未找到稳定间隔，请手动设置画格\(scope)"
            } catch {
                showingError = error.localizedDescription
                statusMessage = "长条底片识别失败"
            }
        }
    }

    func cancelFilmStripSplit() {
        filmStripSplitDraft = nil
        statusMessage = "已取消分割"
    }

    func commitFilmStripFrames(
        sourceAssetIDs: [UUID],
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        rawCoordinates: FilmStripRAWCoordinates? = nil
    ) {
        let safeFrames = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: rawCoordinates != nil)
        let uniqueSourceIDs = sourceAssetIDs.reduce(into: [UUID]()) { result, id in
            if !result.contains(id) { result.append(id) }
        }
        let sources = uniqueSourceIDs.compactMap { asset(withID: $0) }
        guard
            FilmStripLayout.isUsable(safeFrames, axis: axis),
            !sources.isEmpty,
            sources.count == uniqueSourceIDs.count,
            sources.allSatisfy({ !$0.isVirtualFrame && !isSourceMissing($0) })
        else {
            showingError = "分割结果无效，请检查画格数量与边界。"
            return
        }

        var removedIDs = Set<UUID>()
        var createdChildren: [FilmAsset] = []
        var affectedRollIDs = Set<UUID>()
        guard registerUndo("分割长条底片") else { return }

        for sourceID in uniqueSourceIDs {
            guard
                let rollIndex = rolls.firstIndex(where: { roll in
                    roll.assets.contains(where: { $0.id == sourceID })
                }),
                let source = rolls[rollIndex].assets.first(where: { $0.id == sourceID })
            else { continue }

            removedIDs.formUnion(
                rolls[rollIndex].assets
                    .filter { $0.sourceAssetID == sourceID }
                    .map(\.id)
            )
            rolls[rollIndex].assets.removeAll { $0.sourceAssetID == sourceID }
            guard let sourceIndex = rolls[rollIndex].assets.firstIndex(where: { $0.id == sourceID }) else {
                continue
            }

            let sourceExtension = source.url.pathExtension
            let targetFrames = FilmStripLayout.mapped(
                safeFrames, from: rawCoordinates, to: filmStripSplitDraft?.rawCoordinates[sourceID]
            )
            let children = targetFrames.enumerated().map { offset, frame in
                let frameNumber = offset + 1
                let displayName = "\(source.filenameStem)-帧\(String(format: "%02d", frameNumber))"
                    + (sourceExtension.isEmpty ? "" : ".\(sourceExtension)")
                return FilmAsset(
                    url: source.url,
                    filename: displayName,
                    importedAt: source.importedAt,
                    capturedAt: source.capturedAt,
                    isFavorite: source.isFavorite,
                    rating: source.rating,
                    colorLabel: source.colorLabel,
                    isConverted: source.isConverted,
                    isEdited: source.isEdited,
                    adjustments: source.adjustments.adjustmentsForVirtualFrame,
                    filmAnalysis: nil,
                    sourceCrop: frame.crop,
                    sourceAssetID: source.id,
                    sourceFrameIndex: frameNumber,
                    rawSourceOrientation: source.rawSourceOrientation,
                    rawEXIFOrientation: source.rawEXIFOrientation,
                    originalFileInfo: source.originalFileInfo
                )
            }
            rolls[rollIndex].assets.insert(contentsOf: children, at: sourceIndex + 1)
            createdChildren.append(contentsOf: children)
            affectedRollIDs.insert(rolls[rollIndex].id)
        }

        thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
        let childIDs = Set(createdChildren.map(\.id))
        selectedRollID = affectedRollIDs.count == 1 ? affectedRollIDs.first : selectedRollID
        selectedSection = affectedRollIDs.count == 1 ? .roll : .allPhotos
        let hidden = (libraryFilter.isActive || !searchText.isEmpty)
            && !childIDs.isSubset(of: Set(filteredAssets.map(\.id)))
        var notice = ""
        if hidden {
            let filter = libraryFilter.revealing(createdChildren)
            let cleared = searchText.isEmpty ? "筛选" : filter == libraryFilter ? "搜索" : "搜索和筛选"
            searchText = ""
            libraryFilter = filter
            notice = "已清除\(cleared)以显示新画格。"
        }
        selectedAssetID = createdChildren.first?.id
        selectedAssetIDs = childIDs
        selectionAnchorID = createdChildren.first?.id
        syncActiveDevelopmentPreset()
        filmStripSplitDraft = nil
        isShowingOriginal = false
        saveLibrary()
        let summary = uniqueSourceIDs.count > 1
            ? "已将 \(uniqueSourceIDs.count) 张长条创建为 \(createdChildren.count) 个无损画格"
            : "已创建 \(createdChildren.count) 个无损虚拟画格"
        let completion = notice + summary
        statusMessage = completion

        let primaryID = selectedAssetID
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            guard selectedAssetID == primaryID else { return }
            await renderSelectedPreview()
            if selectedAssetID == primaryID && selectedAssetIDs == childIDs { statusMessage = completion }
        }
    }

    @discardableResult
    func saveFilmStripTemplateWithPrompt(
        axis: FilmStripAxis,
        frames: [FilmStripFrame]
    ) -> FilmStripTemplate? {
        guard canEditSideFile(.templates) else { return nil }
        guard FilmStripLayout.isUsable(frames, axis: axis) else {
            showingError = "当前分帧边界无效，无法存储为模板。"
            return nil
        }

        let field = NSTextField(string: suggestedFilmStripTemplateName(frameCount: frames.count))
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let alert = NSAlert()
        alert.messageText = "存储当前分帧模板"
        alert.informativeText = "模板保存所有已微调边界，可快速应用到同一翻拍机位的其他长条。"
        alert.accessoryView = field
        alert.addButton(withTitle: "存储")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        do {
            guard case .saved(let template) = try saveFilmStripTemplate(
                named: field.stringValue,
                axis: axis,
                frames: frames
            ) else { return nil }
            statusMessage = "已存储分帧模板“\(template.name)”"
            return template
        } catch {
            showingError = error.localizedDescription
            return nil
        }
    }

    func deleteFilmStripTemplateWithConfirmation(_ id: UUID) {
        guard canEditSideFile(.templates) else { return }
        guard let template = customFilmStripTemplates.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "删除分帧模板“\(template.name)”？"
        alert.informativeText = "已使用该模板创建的虚拟画格不会改变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除模板")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        deleteFilmStripTemplate(id)
    }

    func deleteFilmStripTemplate(_ id: UUID) {
        guard canEditSideFile(.templates),
              let template = customFilmStripTemplates.first(where: { $0.id == id }) else { return }
        let staged = (pendingTemplates ?? customFilmStripTemplates).filter { $0.id != id }
        guard saveFilmStripTemplates(staged) else { return }
        statusMessage = "已删除分帧模板“\(template.name)”"
    }

    func convertSelected() {
        guard selectedSection != .trash, selectedAsset != nil else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo("一键去色罩") else { return }
        mutateSelectedAsset { asset in
            asset.filmAnalysis?.densityStatistics = nil
            asset.adjustments.negativeConversionMethod = .densityV1
            asset.isConverted = true
            asset.isEdited = true
        }
        filmAnalysis?.densityStatistics = nil
        syncActiveDevelopmentPreset()
        statusMessage = "正在分析片基色罩…"
        schedulePreviewRender()
    }

    func reanalyzeSelectedFilm() {
        guard let asset = selectedAsset, asset.isConverted, selectedSection != .trash else { return }
        invalidateWhiteBalanceSampling()
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo("重新分析画幅与片基") else { return }
        mutateAsset(asset.id) { $0.filmAnalysis?.densityStatistics = nil }
        filmAnalysis?.densityStatistics = nil
        showFilmAnalysisOverlay = true
        saveLibrary()
        statusMessage = "正在重新识别画幅与片基…"
        Task { [weak self] in
            await self?.renderSelectedPreview(forceAnalysis: true)
        }
    }

    func resetSelected() {
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo(ids.count > 1 ? "重置 \(ids.count) 张" : "重置调整") else { return }

        for id in ids {
            guard let index = location(of: id)?.roll else { continue }
            let policy = rolls[index].resolvedRAWOrientationPolicy
            mutateAsset(id) { asset in
                asset.adjustments = FilmAdjustments()
                asset.resetOrientation(for: policy)
                asset.filmAnalysis = nil
                asset.isConverted = false
                asset.isEdited = false
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        statusMessage = ids.count > 1 ? "正在重置 \(ids.count) 张…" : "正在重置…"

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
        }
    }

    func setExposure(_ value: Double) { updateAdjustment(\.exposure, value, actionName: "曝光") }
    func setContrast(_ value: Double) { updateAdjustment(\.contrast, value, actionName: "对比度") }
    func setHighlights(_ value: Double) {
        // The legacy tone model cannot brighten highlights.
        updateAdjustment(\.highlights, value, actionName: "高光", adoptingToneLevels: value > 0)
    }
    func setShadows(_ value: Double) { updateAdjustment(\.shadows, value, actionName: "阴影") }
    func setWhites(_ value: Double) {
        updateAdjustment(\.whites, value, actionName: "白色色阶", adoptingToneLevels: true)
    }
    func setBlacks(_ value: Double) {
        updateAdjustment(\.blacks, value, actionName: "黑色色阶", adoptingToneLevels: true)
    }
    func setTemperature(_ value: Double) { updateAdjustment(\.temperature, value, actionName: "色温") }
    func setTint(_ value: Double) { updateAdjustment(\.tint, value, actionName: "色调") }

    func setNegativeConversionMethod(_ method: NegativeConversionMethod) {
        guard selectedSection != .trash, let selectedAsset else { return }
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        guard registerUndo("切换显影方法") else { return }
        mutateAsset(selectedAsset.id) { asset in
            asset.adjustments.negativeConversionMethod = method
            asset.isEdited = true
        }
        filmAnalysis = selectedAsset.filmAnalysis
        saveLibrary()
        schedulePreviewRender()
        statusMessage = method == .densityV1 ? "已切换为 JNL 密度显影" : "已切换为 0.14 兼容显影"
    }

    func beginDensityFilmBaseSampling() {
        beginDensityReferenceSampling(mode: .densityFilmBase)
    }

    func beginDensityMaximumSampling() {
        beginDensityReferenceSampling(mode: .densityMaximum)
    }

    private func beginDensityReferenceSampling(mode: SpatialEditingMode) {
        guard
            mode == .densityFilmBase || mode == .densityMaximum,
            selectedSection != .trash,
            let asset = selectedAsset,
            asset.isConverted,
            !isSourceMissing(asset)
        else {
            showingError = "请先选择并转换一张可用底片"
            return
        }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        // Display the untouched full scan so border/leader points remain
        // visible even when the positive preview normally crops the aperture.
        isShowingOriginal = true
        isDensityReferencePreviewReady = false
        spatialEditingMode = mode
        schedulePreviewRender()
        statusMessage = mode == .densityFilmBase
            ? "点选未曝光、均匀的橙色透明片基（Dmin）"
            : "点选充分曝光的黑色片头或最密区域（Dmax）"
    }

    func requestDensityReferenceSample(at point: NormalizedPoint) {
        guard
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash,
            isShowingOriginal,
            isDensityReferencePreviewReady,
            spatialEditingMode == .densityFilmBase || spatialEditingMode == .densityMaximum
        else {
            if spatialEditingMode == .densityFilmBase || spatialEditingMode == .densityMaximum {
                statusMessage = "正在准备未调整原片，请稍候再点取"
            }
            return
        }
        let mode = spatialEditingMode
        let flatFieldProfileSnapshot = flatFieldProfile(for: asset)
        let flatFieldRevision = flatFieldProfileSnapshot?.effectiveRenderRevision
        densityReferenceTask?.cancel()
        densityReferenceSampleGeneration &+= 1
        let generation = densityReferenceSampleGeneration
        statusMessage = "正在读取线性密度参考…"
        densityReferenceTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.sampleDensityReference(
                at: point,
                mode: mode,
                generation: generation,
                snapshot: asset,
                flatFieldProfileSnapshot: flatFieldProfileSnapshot,
                expectedFlatFieldRevision: flatFieldRevision
            )
        }
    }

    private func sampleDensityReference(
        at point: NormalizedPoint,
        mode: SpatialEditingMode,
        generation: Int,
        snapshot asset: FilmAsset,
        flatFieldProfileSnapshot: FlatFieldProfile?,
        expectedFlatFieldRevision: UUID?
    ) async {
        guard isCurrentDensityReferenceSample(
            generation,
            mode: mode,
            snapshot: asset,
            expectedFlatFieldRevision: expectedFlatFieldRevision
        ) else { return }
        do {
            let reference = try await pipeline.sampleDensityReference(
                for: asset,
                at: point,
                flatFieldProfile: flatFieldProfileSnapshot
            )
            guard reference.sourceFlatFieldRevision == expectedFlatFieldRevision,
                  isCurrentDensityReferenceSample(
                    generation,
                    mode: mode,
                    snapshot: asset,
                    expectedFlatFieldRevision: expectedFlatFieldRevision
                  ),
                  let current = self.asset(withID: asset.id) else { return }
            // Start from the calibration as it is now: chart edits made while
            // the sample was read (strength, clearing) must not be undone.
            var calibration = current.adjustments.densityCalibration ?? DensityCalibration()
            if mode == .densityFilmBase {
                calibration.filmBase = reference
            } else {
                calibration.maximumDensity = reference
            }
            guard densityCalibrationIsPlausible(
                calibration,
                flatFieldRevision: expectedFlatFieldRevision
            ) else {
                showingError = "Dmin 必须比 Dmax 更透亮；请分别选择橙色透明片基和充分曝光的深色片头"
                statusMessage = "密度参考未应用"
                return
            }
            guard registerUndo(mode == .densityFilmBase ? "Dmin 片基取样" : "Dmax 片头取样") else {
                finishSpatialEditing(silent: true)
                return
            }
            mutateAsset(asset.id) { storedAsset in
                storedAsset.adjustments.negativeConversionMethod = .densityV1
                storedAsset.adjustments.densityCalibration = calibration
                storedAsset.isEdited = true
            }
            isDensityReferencePreviewReady = false
            isShowingOriginal = false
            spatialEditingMode = .none
            saveLibrary()
            await renderSelectedPreview()
            guard generation == densityReferenceSampleGeneration,
                  selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  flatFieldProfile(for: current)?.effectiveRenderRevision
                    == expectedFlatFieldRevision else { return }
            statusMessage = mode == .densityFilmBase ? "Dmin 片基参考已保存" : "Dmax 最大密度参考已保存"
        } catch {
            if error is CancellationError { return }
            guard isCurrentDensityReferenceSample(
                generation,
                mode: mode,
                snapshot: asset,
                expectedFlatFieldRevision: expectedFlatFieldRevision
            ) else { return }
            showingError = error.localizedDescription
            statusMessage = "密度参考未应用，请重新取样"
        }
    }

    func clearDensityCalibration() {
        guard selectedAsset?.adjustments.densityCalibration != nil else { return }
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        guard registerUndo("恢复自动密度参考") else { return }
        mutateSelectedAsset { asset in
            // A ColorChecker calibration is independent of the Dmin/Dmax
            // samples and survives returning to automatic anchors.
            var kept = asset.adjustments.densityCalibration
            kept?.filmBase = nil
            kept?.maximumDensity = nil
            if kept?.hasColorChartCalibration != true {
                kept = kept?.settingColorChart(matrix: nil, channelSlope: nil, strength: nil, fit: nil)
            }
            asset.adjustments.densityCalibration = kept?.isEmpty == false ? kept : nil
            asset.isEdited = true
        }
        spatialEditingMode = .none
        schedulePreviewRender()
        statusMessage = "已恢复自动密度参考"
    }

    func synchronizeDensityCalibrationToCurrentRoll() {
        guard
            let source = selectedAsset,
            let calibration = source.adjustments.densityCalibration,
            calibration.hasAnyManualReference(for: activeFlatFieldRevision),
            let rollIndex = rolls.firstIndex(where: { $0.assets.contains(where: { $0.id == source.id }) })
        else { return }
        let sharedBase = calibration.filmBaseReference(for: activeFlatFieldRevision)?.withoutSpatialMarker()
        let sharedMaximum = calibration.maximumDensityReference(for: activeFlatFieldRevision)?.withoutSpatialMarker()
        let ids = rolls[rollIndex].assets.map(\.id)
        guard registerUndo("同步密度参考到整卷") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.negativeConversionMethod = .densityV1
                // Keep the visible markers on the source frame; coordinates
                // are removed only from the other frames in the roll. Only
                // Dmin/Dmax travel: each frame keeps its own chart calibration.
                if id == source.id {
                    asset.adjustments.densityCalibration = calibration
                } else {
                    var target = asset.adjustments.densityCalibration ?? DensityCalibration()
                    target.filmBase = sharedBase
                    target.maximumDensity = sharedMaximum
                    asset.adjustments.densityCalibration = target.isEmpty ? nil : target
                }
                asset.isEdited = true
            }
        }
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = "已将密度参考同步到当前胶卷 \(ids.count) 张（同一灯源与相机曝光）"
        }
    }

    func beginNeutralWhiteBalanceSampling() {
        guard
            selectedSection != .trash,
            selectedAsset?.isConverted == true,
            selectedAsset.map({ !isSourceMissing($0) }) == true
        else {
            showingError = "请先选择并转换一张可用底片"
            return
        }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        spatialEditingMode = .neutralWhiteBalance
        statusMessage = "在主体画幅内点选有细节的中性灰或白色区域"
    }

    func requestNeutralWhiteBalanceSample(at point: NormalizedPoint) {
        guard
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash,
            spatialEditingMode == .neutralWhiteBalance,
            previewShowsSelectedPhoto
        else { return }
        whiteBalanceTask?.cancel()
        whiteBalanceSampleGeneration &+= 1
        let generation = whiteBalanceSampleGeneration
        let flatFieldProfileSnapshot = flatFieldProfile(for: asset)
        let flatFieldRevision = flatFieldProfileSnapshot?.effectiveRenderRevision
        let rollDensityReferenceSnapshot = renderedRollDensityReference(for: asset)
        statusMessage = "正在分析中性区域…"
        whiteBalanceTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.sampleNeutralWhiteBalance(
                at: point,
                generation: generation,
                snapshot: asset,
                flatFieldProfileSnapshot: flatFieldProfileSnapshot,
                rollDensityReferenceSnapshot: rollDensityReferenceSnapshot,
                expectedFlatFieldRevision: flatFieldRevision
            )
        }
    }

    private func sampleNeutralWhiteBalance(
        at point: NormalizedPoint,
        generation: Int,
        snapshot asset: FilmAsset,
        flatFieldProfileSnapshot: FlatFieldProfile?,
        rollDensityReferenceSnapshot: RollDensityReference?,
        expectedFlatFieldRevision: UUID?
    ) async {
        guard !Task.isCancelled,
              isCurrentWhiteBalanceSample(
                generation,
                snapshot: asset,
                expectedFlatFieldRevision: expectedFlatFieldRevision
              ) else {
            return
        }
        do {
            let correction = try await pipeline.sampleNeutralWhiteBalance(
                for: asset,
                at: point,
                flatFieldProfile: flatFieldProfileSnapshot,
                rollDensityReference: rollDensityReferenceSnapshot
            )
            guard correction.sourceFlatFieldRevision == expectedFlatFieldRevision,
                  isCurrentWhiteBalanceSample(
                    generation,
                    snapshot: asset,
                    expectedFlatFieldRevision: expectedFlatFieldRevision
                  ) else { return }
            guard registerUndo("区域白平衡取样") else {
                finishSpatialEditing(silent: true)
                return
            }
            mutateAsset(asset.id) { storedAsset in
                storedAsset.adjustments.neutralWhiteBalance = correction
                storedAsset.isEdited = true
            }
            spatialEditingMode = .none
            saveLibrary()
            await renderSelectedPreview()
            guard generation == whiteBalanceSampleGeneration,
                  selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  flatFieldProfile(for: current)?.effectiveRenderRevision
                    == expectedFlatFieldRevision else { return }
            statusMessage = "区域白平衡已取样并保存"
        } catch {
            if error is CancellationError { return }
            guard isCurrentWhiteBalanceSample(
                generation,
                snapshot: asset,
                expectedFlatFieldRevision: expectedFlatFieldRevision
            ) else { return }
            showingError = error.localizedDescription
            statusMessage = "取样未应用，请重新选择中性区域"
        }
    }

    func sampleNeutralWhiteBalanceAtApertureCenter() {
        let rect = effectiveFilmAperture ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let center = NormalizedPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
        requestNeutralWhiteBalanceSample(at: center)
    }

    func setNeutralWhiteBalanceStrength(_ value: Double) {
        guard var correction = selectedAsset?.adjustments.neutralWhiteBalance else { return }
        let strength = min(1, max(0, value))
        guard abs(strength - correction.strength) > 0.000_001 else { return }
        correction.strength = strength
        if let selectedAssetID {
            guard registerUndo("区域白平衡强度", coalescing: "wb-strength|\(selectedAssetID)") else { return }
        }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.neutralWhiteBalance = correction
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    func clearNeutralWhiteBalance() {
        guard selectedAsset?.adjustments.neutralWhiteBalance != nil else { return }
        isShowingOriginal = false
        guard registerUndo("移除区域白平衡") else { return }
        mutateSelectedAsset { asset in
            asset.adjustments.neutralWhiteBalance = nil
            asset.isEdited = true
        }
        spatialEditingMode = .none
        schedulePreviewRender()
        statusMessage = "已移除区域白平衡"
    }

    func addRadialLocalAdjustment() {
        guard
            !isAwaitingRelinkPreview,
            selectedSection != .trash,
            let asset = selectedAsset,
            asset.isConverted,
            asset.adjustments.resolvedLocalAdjustments.count < RadialLocalAdjustment.maximumCount
        else { return }
        let aperture = effectiveFilmAperture ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let current = asset.adjustments.resolvedLocalAdjustments
        let adjustment = RadialLocalAdjustment(
            name: "局部 \(current.count + 1)",
            mask: RadialMask(
                center: NormalizedPoint(
                    x: aperture.x + aperture.width / 2,
                    y: aperture.y + aperture.height / 2
                ),
                radiusX: min(0.24, aperture.width * 0.32),
                radiusY: min(0.32, aperture.height * 0.42),
                feather: 0.55
            )
        )
        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo("添加径向蒙版") else { return }
        mutateSelectedAsset { storedAsset in
            storedAsset.adjustments.localAdjustments = current + [adjustment]
            storedAsset.isEdited = true
        }
        selectedLocalAdjustmentID = adjustment.id
        spatialEditingMode = .radialMask
        schedulePreviewRender()
        statusMessage = "拖动蒙版中心和右下控制点，或使用右侧滑杆"
    }

    func selectLocalAdjustment(_ id: UUID) {
        guard !isAwaitingRelinkPreview, selectedAsset?.adjustments.resolvedLocalAdjustments.contains(where: { $0.id == id }) == true else {
            return
        }
        selectedLocalAdjustmentID = id
        spatialEditingMode = .radialMask
        isEditingFilmAperture = false
        isShowingOriginal = false
        refreshPreviewIfGeometryStale()
        statusMessage = "正在编辑局部蒙版"
    }

    func finishSpatialEditing(silent: Bool = false) {
        guard spatialEditingMode != .none || selectedLocalAdjustmentID != nil else { return }
        let finishedMode = spatialEditingMode
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        spatialEditingMode = .none
        if finishedMode == .densityFilmBase || finishedMode == .densityMaximum {
            isShowingOriginal = false
            schedulePreviewRender()
        }
        if !silent {
            switch finishedMode {
            case .densityFilmBase, .densityMaximum: statusMessage = "已取消密度取样"
            case .straightenLine: statusMessage = "已取消画线拉直"
            case .colorChecker: statusMessage = "已取消色卡校准"
            case .healSpots: statusMessage = "除尘已保存"
            case .crop: statusMessage = selectedAsset?.adjustments.crop.map { $0.isEffective(frameAspect: cropFrameAspect) } == true
                ? "裁剪已保存"
                : "未裁剪"
            default: statusMessage = "局部校正已保存"
            }
        }
    }

    func removeSelectedLocalAdjustment() {
        guard let id = selectedLocalAdjustmentID else { return }
        guard registerUndo("删除径向蒙版") else { return }
        mutateSelectedAsset { asset in
            var entries = asset.adjustments.resolvedLocalAdjustments
            entries.removeAll { $0.id == id }
            asset.adjustments.localAdjustments = entries.isEmpty ? nil : entries
            asset.isEdited = true
        }
        let remaining = selectedAsset?.adjustments.resolvedLocalAdjustments ?? []
        selectedLocalAdjustmentID = remaining.first?.id
        if remaining.isEmpty { spatialEditingMode = .none }
        schedulePreviewRender()
        statusMessage = "已删除局部蒙版"
    }

    func setLocalAdjustmentEnabled(_ value: Bool) {
        updateSelectedLocalAdjustment { $0.isEnabled = value }
    }

    func setLocalMaskCenter(_ point: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateSelectedLocalAdjustment { $0.mask.center = point.clamped() }
    }

    func setLocalMaskCenterX(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.x = min(1, max(0, value)) }
    }

    func setLocalMaskCenterY(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.y = min(1, max(0, value)) }
    }

    func setLocalMaskRadii(_ radii: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateSelectedLocalAdjustment {
            $0.mask.radiusX = min(1, max(0.015, radii.x))
            $0.mask.radiusY = min(1, max(0.015, radii.y))
        }
    }

    func setLocalMaskRadiusX(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.radiusX = min(1, max(0.015, value)) }
    }

    func setLocalMaskRadiusY(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.radiusY = min(1, max(0.015, value)) }
    }

    func setLocalMaskFeather(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.feather = min(1, max(0, value)) }
    }

    func setLocalExposure(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.exposure = value }
    }

    func resetLocalExposure() {
        let defaults = LocalToneAdjustment()
        updateSelectedLocalAdjustment {
            $0.tone.exposure = defaults.exposure
            $0.tone.exposureModel = defaults.exposureModel
        }
    }

    func resetLocalTone() {
        updateSelectedLocalAdjustment { $0.tone = LocalToneAdjustment() }
    }

    func setLocalContrast(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.contrast = value }
    }

    func setLocalSaturation(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.saturation = value }
    }

    func setLocalTemperature(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.temperature = value }
    }

    func setLocalTint(_ value: Double) {
        updateSelectedLocalAdjustment { $0.tone.tint = value }
    }

    func setSkinProtection(_ value: Double) {
        guard let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedSkinProtection,
              abs(min(1, max(0, value)) - current) > 0.000_001 else { return }
        guard registerUndo("肤色保护", coalescing: "skin|\(selectedAssetID)") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            let safe = min(1, max(0, value))
            asset.adjustments.skinProtection = safe == 0 ? nil : safe
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    func setColorGradeHue(_ value: Double, range: TonalRange) {
        updateColorGrading { grading in
            grading[range].hueDegrees = value
        }
    }

    func setColorGradeAmount(_ value: Double, range: TonalRange) {
        updateColorGrading { grading in
            grading[range].amount = value
        }
    }

    func setColorGrade(_ adjustment: TonalColorAdjustment, range: TonalRange) {
        updateColorGrading { grading in
            grading[range] = adjustment.clamped
        }
    }

    func resetColorGrading() {
        guard selectedAsset?.adjustments.resolvedColorGrading.isNeutral == false else { return }
        guard registerUndo("重置三向调色") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.colorGrading = nil
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    func setRAWOrientationPolicy(_ policy: RAWOrientationPolicy, for rollID: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == rollID }) else { return }
        guard rolls[index].resolvedRAWOrientationPolicy != policy else {
            RAWOrientationPolicy.lastSelection = policy
            return
        }
        guard registerUndo("更改本卷 RAW 方向", remembersRAWPolicy: true) else { return }
        let active = selectedAssetRoll?.id == rollID && selectedAsset?.rawSourceOrientation == .sensor
            && selectedAsset?.rawEXIFOrientation != 1
        rolls[index].setRAWOrientationPolicy(policy)
        RAWOrientationPolicy.lastSelection = policy
        if active {
            invalidatePreviewRendering()
            invalidateDensityReferenceSampling()
            invalidateWhiteBalanceSampling()
            isShowingOriginal = false
            isEditingFilmAperture = false
            finishSpatialEditing(silent: true)
            syncActiveDevelopmentPreset()
        }
        saveLibrary()
        statusMessage = "“\(rolls[index].name)”的 RAW 已设为\(policy.title)"
        Task { [weak self] in
            guard let self else { return }
            if active, selectedAssetRoll?.id == rollID { await renderSelectedPreview() }
            await loadThumbnails()
        }
    }

    func setSelectedFilmStock(_ profileID: String) {
        guard
            let profile = FilmStockProfileCatalog.profile(id: profileID),
            let rollID = selectedAssetRoll?.id,
            let index = rolls.firstIndex(where: { $0.id == rollID })
        else { return }
        guard registerUndo("设置胶片型号") else { return }
        rolls[index].filmStock = profile.name
        saveLibrary()
        statusMessage = "“\(rolls[index].name)”已标记为 \(profile.name)"
    }

    /// Marks the roll's film as not specified, so exports stop naming one.
    func clearSelectedFilmStock() {
        guard
            let rollID = selectedAssetRoll?.id,
            let index = rolls.firstIndex(where: { $0.id == rollID }),
            !rolls[index].filmStock.isEmpty
        else { return }
        guard registerUndo("清除胶片型号") else { return }
        rolls[index].filmStock = ""
        saveLibrary()
        statusMessage = "胶片型号已设为未指定"
    }

    func applySelectedFilmStockRecommendation() {
        guard selectedSection != .trash, let profile = selectedFilmStockProfile else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        guard registerUndo("应用胶片型号建议") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                let currentLookID = asset.adjustments.colorLookID
                asset.adjustments = asset.adjustments.applyingPreset(profile.recommendedAdjustments)
                asset.adjustments.colorLookID = currentLookID
                asset.isConverted = true
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = ids.count > 1
                ? "已对 \(ids.count) 张应用 \(profile.name) 建议"
                : "已应用 \(profile.name) 建议"
        }
    }

    /// The inspector describes the primary photo. Other selected photos may
    /// have perfectly good LUTs.
    func removeUnavailableColorLook() {
        guard selectedSection != .trash, selectedColorLookUnavailable else { return }
        updateAdjustment(\.colorLookID, nil, actionName: "移除不可用的 LUT")
    }

    func applyColorLook(_ id: UUID?) {
        guard selectedSection != .trash else { return }
        if let id, !customColorLooks.contains(where: { $0.id == id }) { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        guard registerUndo(id == nil ? "移除 LUT" : "应用 LUT") else { return }
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments.colorLookID = id
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let lookName = id.flatMap { selectedID in
            customColorLooks.first { $0.id == selectedID }?.name
        } ?? "无 LUT"
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = ids.count > 1
                ? "已对 \(ids.count) 张应用 \(lookName)"
                : "已应用 \(lookName)"
        }
    }

    func importColorLookWithPanel() {
        guard canEditSideFile(.looks) else { return }
        let panel = NSOpenPanel()
        panel.title = "导入 3D Cube LUT"
        panel.prompt = "导入"
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }

        importColorLooks(from: panel.urls)
    }

    func importColorLooks(from urls: [URL]) {
        guard canEditSideFile(.looks), !urls.isEmpty else { return }
        var staged = customColorLooks
        do {
            for url in urls { try staged.importCube(from: url) }
        } catch {
            reportSideFileFailure("LUT 导入失败：\(error.localizedDescription)")
            return
        }
        let last = staged.last
        staged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        customColorLooks = staged
        if let last { applyColorLook(last.id) }
        statusMessage = "已导入 \(urls.count) 个 Cube LUT"
    }

    func deleteActiveColorLookWithConfirmation() {
        guard canEditSideFile(.looks) else { return }
        guard let look = activeColorLook else { return }
        let affectedCount = allAssets.filter { $0.adjustments.colorLookID == look.id }.count
        let presetCount = customDevelopmentPresets.filter { $0.adjustments.colorLookID == look.id }.count
        let alert = NSAlert()
        alert.messageText = "删除 LUT“\(look.name)”？"
        alert.informativeText = "删除后，\(affectedCount) 张照片和 \(presetCount) 个自定义预设将改用无 LUT，其他显影参数保持不变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除 LUT")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        deleteColorLook(look)
    }

    func deleteColorLook(_ look: ColorLook) {
        guard canEditSideFile(.looks), customColorLooks.contains(where: { $0.id == look.id }),
              !refuseDuringBatch("删除 LUT") else { return }
        var presets = customDevelopmentPresets
        let affectsPresets = presets.reconcileColorLooks(deleting: [look.id])
        guard !affectsPresets || canEditSideFile(.presets) else { return }
        let staged = customColorLooks.filter { $0.id != look.id }
        guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return }
        if affectsPresets && !saveSideFile(DevelopmentPresetDocument(presets: presets), as: .presets) {
            // An earlier undo may have restored a look only in memory.
            if !saveSideFile(ColorLookDocument(looks: customColorLooks), as: .looks) {
                unwrittenSideFiles.insert(.looks)
                reportSideFileFailure("预设保存失败，LUT 目录恢复失败，将在下次保存时重试。")
            }
            return
        }
        // No suspension since the batch check. Undo must capture the old lists.
        guard registerUndo("删除 LUT") else { return }
        customColorLooks = staged
        if affectsPresets { customDevelopmentPresets = presets }
        for rollIndex in rolls.indices {
            for assetIndex in rolls[rollIndex].assets.indices
            where rolls[rollIndex].assets[assetIndex].adjustments.colorLookID == look.id {
                rolls[rollIndex].assets[assetIndex].adjustments.colorLookID = nil
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = "已删除 LUT“\(look.name)”"
        }
    }

    func setPreserveSprockets(_ value: Bool) {
        updateAdjustment(\.preserveSprockets, value, actionName: value ? "保留齿孔" : "裁去齿孔")
    }

    func setBorderTone(_ value: BorderTone) {
        updateAdjustment(\.borderTone, value, actionName: "边框色调")
    }

    func applyDevelopmentPreset(_ id: UUID) {
        guard
            selectedSection != .trash,
            let preset = developmentPreset(withID: id)
        else { return }

        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        isShowingOriginal = false
        isEditingFilmAperture = false
        guard registerUndo("应用显影预设") else { return }
        var adjustments = preset.adjustments
        let missingLook = adjustments.removeUnavailableColorLook(in: customColorLooks)
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments = asset.adjustments.applyingPreset(adjustments)
                asset.isConverted = true
                asset.isEdited = true
            }
        }
        activeDevelopmentPresetID = missingLook ? nil : id
        if missingLook { partiallyAppliedPresetID = id }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let filename = preset.colorLookSourceFilename.map { "（\($0)）" } ?? ""
        let message = missingLook
            ? "预设“\(preset.name)”引用的 LUT\(filename) 不在此图库中，已按无 LUT 套用"
            : ids.count > 1 ? "已对 \(ids.count) 张应用“\(preset.name)”" : "已应用“\(preset.name)”"
        if missingLook { showingError = message }

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = message
        }
    }

    func saveCurrentDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let asset = selectedAsset, selectedSection != .trash else { return }

        let field = NSTextField(string: suggestedDevelopmentPresetName)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)

        let alert = NSAlert()
        alert.messageText = "存储当前显影预设"
        alert.informativeText = "保存去色罩、明暗、白平衡与齿孔设置；不保存每张照片的旋转和翻转。"
        alert.accessoryView = field
        alert.addButton(withTitle: "存储")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            guard let preset = try saveDevelopmentPreset(
                named: field.stringValue,
                adjustments: asset.adjustments
            ) else { return }
            activeDevelopmentPresetID = preset.id
            statusMessage = "已存储显影预设“\(preset.name)”"
        } catch {
            showingError = error.localizedDescription
        }
    }

    func importDevelopmentPresetWithPanel() {
        guard canEditSideFile(.presets) else { return }
        let panel = NSOpenPanel()
        panel.title = "导入 JNL 显影预设"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }

        importDevelopmentPresets(from: panel.urls)
    }

    func importDevelopmentPresets(from urls: [URL]) {
        guard canEditSideFile(.presets) else { return }
        var staged = customDevelopmentPresets
        var importedCount = 0
        var missingLooks: [String] = []
        for url in urls {
            do {
                let count = try importDevelopmentPresetData(
                    Data(contentsOf: url), into: &staged, missingLooks: &missingLooks
                )
                guard count > 0 else { throw DevelopmentPresetStoreError.noImportablePresets }
                importedCount += count
            } catch {
                showingError = "显影预设导入失败，未导入任何预设。“\(url.lastPathComponent)”：\(error.localizedDescription)"
                return
            }
        }
        guard importedCount > 0 else { return }
        guard saveDevelopmentPresets(staged) else { return }
        retrySideFiles()
        syncActiveDevelopmentPreset()
        statusMessage = "已导入 \(importedCount) 个显影预设"
        if !missingLooks.isEmpty {
            statusMessage += "，已移除以下预设中不可用的 LUT 引用：" + missingLooks.joined(separator: "、")
            if showingError == nil { showingError = statusMessage }
        }
    }

    func exportActiveDevelopmentPresetWithPanel() {
        guard let preset = activeDevelopmentPreset else { return }

        let panel = NSSavePanel()
        panel.title = "导出 JNL 显影预设"
        panel.prompt = "导出"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = safePresetFilename(preset.name) + ".jnlpreset.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        exportDevelopmentPreset(preset, to: url)
    }

    func exportDevelopmentPreset(_ preset: DevelopmentPreset, to url: URL) {
        do {
            var portable = preset
            portable.isBuiltIn = false
            portable.adjustments = reusableAdjustments(from: portable.adjustments)
            if let look = customColorLooks.first(where: { $0.id == portable.adjustments.colorLookID }) {
                portable.colorLookSourceFilename = look.sourceFilename
            }
            let document = DevelopmentPresetDocument(presets: [portable])
            try presetEncoder.encode(document).write(to: url, options: .atomic)
            statusMessage = "已导出显影预设“\(preset.name)”"
        } catch {
            showingError = "显影预设导出失败：\(error.localizedDescription)"
        }
    }

    func renameActiveDevelopmentPresetWithPrompt() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }
        let field = NSTextField(string: preset.name)
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        let alert = NSAlert()
        alert.messageText = "重命名显影预设"
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        renameDevelopmentPreset(preset.id, to: field.stringValue)
    }

    func renameDevelopmentPreset(_ id: UUID, to rawName: String) {
        guard canEditSideFile(.presets) else { return }
        guard let index = customDevelopmentPresets.firstIndex(where: { $0.id == id }) else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showingError = DevelopmentPresetStoreError.emptyName.localizedDescription
            return
        }
        guard !allDevelopmentPresets.contains(where: {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            showingError = "已有名为“\(name)”的显影预设，请换一个名称。"
            return
        }
        var staged = customDevelopmentPresets
        staged[index].name = name
        staged[index].updatedAt = .now
        guard saveDevelopmentPresets(staged) else { return }
        statusMessage = "显影预设已重命名为“\(name)”"
    }

    func deleteActiveDevelopmentPresetWithConfirmation() {
        guard canEditSideFile(.presets) else { return }
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }

        let alert = NSAlert()
        alert.messageText = "删除显影预设“\(preset.name)”？"
        alert.informativeText = "已套用到照片上的非破坏性参数不会改变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除预设")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        deleteDevelopmentPreset(preset)
    }

    func deleteDevelopmentPreset(_ preset: DevelopmentPreset) {
        guard canEditSideFile(.presets) else { return }
        guard !preset.isBuiltIn else { return }
        guard saveDevelopmentPresets(customDevelopmentPresets.filter { $0.id != preset.id }) else { return }
        activeDevelopmentPresetID = nil
        syncActiveDevelopmentPreset()
        statusMessage = "已删除显影预设“\(preset.name)”"
    }

    func beginManualApertureEditing() {
        guard
            filmAnalysis != nil,
            selectedAsset?.isConverted == true,
            selectedAsset?.adjustments.preserveSprockets == true,
            selectedSection != .trash
        else { return }
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        // Edges are edited on the level, uncropped frame so all four handles
        // stay reachable whatever the straighten angle (see the didSet).
        statusMessage = "拖动画幅边界，或使用右侧四边滑杆"
    }

    func finishManualApertureEditing() {
        guard isEditingFilmAperture else { return }
        isEditingFilmAperture = false
        statusMessage = filmAnalysis?.isManuallyAdjusted == true ? "手动画幅已保存" : "保持自动画幅"
    }

    // Keep user edits, never the measurements of a fallback preview.
    private func apertureAnalysisToSave(_ analysis: FilmAnalysis, for asset: FilmAsset) -> FilmAnalysis? {
        guard previewAnalysisIsTemporary, previewAssetID == asset.id else { return analysis }
        var saved = asset.filmAnalysis
        if saved == nil, analysis.manualAperture != nil {
            saved = .fallback
            saved?.version = FilmAnalysis.pendingSourceVersion
        }
        saved?.manualAperture = analysis.manualAperture
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 { saved?.densityStatistics = nil }
        return saved
    }

    func setManualAperture(_ aperture: NormalizedRect) {
        guard previewShowsSelectedPhoto else { return }
        guard
            var analysis = filmAnalysis,
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash
        else { return }

        // A click on an edge handle without dragging must not turn an
        // automatic aperture into a "manual" one or add an undo step.
        var proposed = analysis
        proposed.setManualAperture(aperture)
        guard !proposed.effectiveAperture.isApproximatelyEqual(to: analysis.effectiveAperture) else { return }
        invalidateWhiteBalanceSampling()
        guard registerUndo("手动画幅", coalescing: "aperture|\(asset.id)") else { return }
        analysis.setManualAperture(aperture)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isShowingOriginal = false
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        let saved = apertureAnalysisToSave(analysis, for: asset)
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = saved
            storedAsset.isEdited = true
        }
        statusMessage = "正在应用手动画幅…"
        schedulePreviewRender()
    }

    func setManualApertureInset(_ edge: FilmApertureEdge, to value: Double) {
        guard let aperture = effectiveFilmAperture else { return }
        let updated = FilmApertureInsets(aperture: aperture)
            .setting(edge, to: value)
            .aperture()
        setManualAperture(updated)
    }

    func setManualApertureLeft(_ value: Double) {
        setManualApertureInset(.left, to: value)
    }

    func setManualApertureTop(_ value: Double) {
        setManualApertureInset(.top, to: value)
    }

    func setManualApertureRight(_ value: Double) {
        setManualApertureInset(.right, to: value)
    }

    func setManualApertureBottom(_ value: Double) {
        setManualApertureInset(.bottom, to: value)
    }

    func restoreAutomaticAperture() {
        guard
            var analysis = filmAnalysis,
            let asset = selectedAsset,
            analysis.isManuallyAdjusted
        else { return }

        invalidateWhiteBalanceSampling()
        guard registerUndo("恢复自动画幅") else { return }
        analysis.setManualAperture(nil)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isEditingFilmAperture = false
        showFilmAnalysisOverlay = true
        let saved = apertureAnalysisToSave(analysis, for: asset)
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = saved
            storedAsset.isEdited = true
        }
        statusMessage = "正在恢复自动画幅…"
        schedulePreviewRender()
    }

    func toggleOriginalPreview() {
        guard selectedAsset != nil else { return }
        if !isShowingOriginal {
            finishSpatialEditing(silent: true)
            isEditingFilmAperture = false
        }
        isShowingOriginal.toggle()
        statusMessage = isShowingOriginal ? "正在显示未调整原片…" : "正在返回显影效果…"
        Task { [weak self] in
            await self?.renderSelectedPreview()
        }
    }

    func rotateSelection(clockwise: Bool) {
        guard !effectiveSelectionIDs.isEmpty else { return }
        guard registerUndo(clockwise ? "顺时针旋转" : "逆时针旋转") else { return }
        updateSelectedAssets { asset in
            asset.adjustments.applyOrientation(FrameOrientation(turns: clockwise ? 1 : -1))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: clockwise ? "已顺时针旋转" : "已逆时针旋转")
    }

    func flipSelectionHorizontally() {
        guard !effectiveSelectionIDs.isEmpty else { return }
        guard registerUndo("水平翻转") else { return }
        updateSelectedAssets { asset in
            asset.adjustments.applyOrientation(FrameOrientation(flipped: true))
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: "已水平翻转")
    }

    func moveSelectionToTrash() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        guard registerUndo("移到回收站") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = .now }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: "已将 \(ids.count) 张移到回收站")
    }

    func restoreSelectionFromTrash() {
        guard selectedSection == .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        guard registerUndo("从回收站恢复") else { return }
        for id in ids {
            mutateAsset(id) { $0.trashedAt = nil }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        refreshCollectionSelection(completionMessage: "已恢复 \(ids.count) 张")
    }

    func emptyTrashWithConfirmation() {
        guard trashCount > 0, !isBatchRunning else { return }

        let alert = NSAlert()
        alert.messageText = "清空回收站？"
        alert.informativeText = "这会从 JNL 图库中移除 \(trashCount) 条记录，但不会删除磁盘上的原始照片。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "从图库移除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let removedIDs = Set(allAssets.filter { $0.trashedAt != nil }.map(\.id))
        guard registerUndo("清空回收站") else { return }
        for rollIndex in rolls.indices {
            rolls[rollIndex].assets.removeAll { removedIDs.contains($0.id) }
        }
        thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
        saveLibrary()
        Task { [weak self] in
            await self?.selectSection(.trash)
            self?.statusMessage = "回收站已清空，原片未删除"
        }
    }

    func renameRollWithPrompt(_ id: UUID) {
        guard !refuseDuringBatch("重命名胶卷") else { return }
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return }

        let field = NSTextField(string: rolls[index].name)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        let alert = NSAlert()
        alert.messageText = "重命名胶卷"
        alert.informativeText = "只修改 JNL 中的名称，不会重命名磁盘文件夹。"
        alert.accessoryView = field
        alert.addButton(withTitle: "重命名")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            showingError = "胶卷名称不能为空。"
            return
        }
        guard registerUndo("重命名胶卷") else { return }
        rolls[index].name = name
        saveLibrary()
        statusMessage = "胶卷已重命名为 \(name)"
    }

    func relinkRollWithPanel(_ id: UUID) {
        guard !refuseDuringBatch("重新定位原片") else { return }
        guard let rollIndex = rolls.firstIndex(where: { $0.id == id }) else { return }

        let panel = NSOpenPanel()
        panel.title = "重新定位“\(rolls[rollIndex].name)”的原片文件夹"
        panel.prompt = "重新定位"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        Task { await relinkRoll(id, to: folder) }
    }

    func relinkRoll(_ id: UUID, to folder: URL) async {
        guard let roll = rolls.first(where: { $0.id == id }) else { return }
        let files = expandURL(folder).filter(isSupported)
        let result = await pipeline.relinkedSources(
            for: roll.assets, among: files, flatFieldProfile: roll.flatFieldProfile
        )
        // Metadata reads can outlive an undo, a new import or a second relink.
        guard let index = rolls.firstIndex(where: { $0.id == id }),
              rolls[index].flatFieldProfile == roll.flatFieldProfile,
              rolls[index].assets.elementsEqual(roll.assets, by: { $0.id == $1.id && $0.url == $1.url }) else {
            showingError = "核对期间胶卷内容已更改，请重新定位原片。"
            return
        }
        guard !result.matches.isEmpty else {
            statusMessage = result.message
            showingError = result.message
            return
        }
        guard registerUndo("重新定位原片") else { return }
        var updated = rolls[index]
        for i in updated.assets.indices {
            guard let match = result.matches[updated.assets[i].id] else { continue }
            updated.assets[i].relink(to: match.url, info: match.info, changed: match.changed)
            thumbnails.removeValue(forKey: updated.assets[i].id)
        }
        updated.sourceFolder = folder
        if filmStripSplitDraft?.targetSourceAssetIDs.contains(where: { result.matches[$0] != nil }) == true {
            filmStripSplitDraft = nil
        }
        rolls[index] = updated
        refreshSourceAvailability()
        if let selectedAssetID, result.matches[selectedAssetID] != nil {
            // The ID and orientation can survive a change of pixels.
            cancelDustTasks()
            clearPreview(message: result.message)
            isAwaitingRelinkPreview = true
            colorCheckerCorners = []
            syncActiveDevelopmentPreset()
        } else if let previewAssetID, result.matches[previewAssetID] != nil {
            // The previous photo may still be visible during a selection change.
            previewImage = nil
            self.previewAssetID = nil
        }
        saveLibrary()
        statusMessage = result.message
        #if JNL_STORE_DIAGNOSTICS
        beforeRelinkPreview?()
        #endif
        await loadThumbnails()
        if let selectedAssetID, result.matches[selectedAssetID] != nil {
            await renderSelectedPreview()
        }
        statusMessage = result.message
    }

    func removeRollWithConfirmation(_ id: UUID) {
        guard let index = rolls.firstIndex(where: { $0.id == id }), !isBatchRunning else { return }
        let roll = rolls[index]

        let alert = NSAlert()
        alert.messageText = "从 JNL 中移除“\(roll.name)”？"
        alert.informativeText = "显影参数和图库记录会被移除，但磁盘上的 \(roll.assets.count) 张原片不会被删除。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "从图库移除")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        let removedIDs = Set(roll.assets.map(\.id))
        guard registerUndo("移除胶卷") else { return }
        rolls.remove(at: index)
        thumbnails = thumbnails.filter { !removedIDs.contains($0.key) }
        if selectedRollID == id {
            selectedRollID = rolls.first?.id
            selectedSection = .roll
        }
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            if let selectedRollID {
                await selectRoll(selectedRollID)
            } else {
                selectedAssetID = nil
                selectedAssetIDs.removeAll()
                clearPreview(message: "图库为空，请导入一卷胶片")
            }
            statusMessage = "已从图库移除胶卷，原片未删除"
        }
    }

    func revealSelectedOriginal() {
        guard let url = selectedAsset?.url else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func relinkRollContainingAsset(_ assetID: UUID) {
        guard let rollID = rolls.first(where: { $0.assets.contains(where: { $0.id == assetID }) })?.id else { return }
        relinkRollWithPanel(rollID)
    }

    func isSourceMissing(_ asset: FilmAsset) -> Bool {
        _ = sourceAvailabilityRevision
        if let available = sourceAvailability[asset.url] { return !available }
        let available = FileManager.default.fileExists(atPath: asset.url.path)
        sourceAvailability[asset.url] = available
        return !available
    }

    /// Forgets cached file availability so offline/online badges refresh.
    func refreshSourceAvailability() {
        guard !sourceAvailability.isEmpty else { return }
        sourceAvailability.removeAll(keepingCapacity: true)
        sourceAvailabilityRevision &+= 1
        invalidateVisibleAssets()
    }

    private func observeEnvironmentChanges() {
        let center = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.refreshSourceAvailability() }
        }
        notificationObservers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: refresh),
            workspace.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main, using: refresh),
            workspace.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main, using: refresh),
            workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: refresh)
        ]
    }

    func toggleFavorite(_ id: UUID) {
        guard asset(withID: id) != nil else { return }
        registerMarksUndo("收藏", ids: [id])
        mutateAsset(id) { $0.isFavorite.toggle() }
        saveLibrary()
    }

    func setRating(_ value: Int) {
        let ids = effectiveSelectionIDs
        let rating = min(5, max(0, value))
        guard !ids.isEmpty, ids.contains(where: { asset(withID: $0)?.rating != rating }) else { return }
        registerMarksUndo(rating == 0 ? "清除评分" : "评为 \(rating) 星", ids: ids)
        for id in ids {
            mutateAsset(id) { $0.rating = rating }
        }
        statusMessage = rating == 0 ? "已清除评分" : "已评为 \(rating) 星"
        saveLibrary()
    }

    func selectAllVisible() {
        invalidateWhiteBalanceSampling()
        let ids = filteredAssets.map(\.id)
        guard !ids.isEmpty else {
            selectedAssetIDs.removeAll()
            selectedAssetID = nil
            selectionAnchorID = nil
            clearPreview(message: "没有可选择的照片")
            return
        }
        let previousPrimaryID = selectedAssetID
        selectedAssetIDs = Set(ids)
        selectedAssetID = selectedAssetID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        selectionAnchorID = ids.first
        statusMessage = "已选择 \(ids.count) 张"
        // After Deselect All there is no preview; a new primary photo needs one.
        if selectedAssetID != previousPrimaryID {
            syncActiveDevelopmentPreset()
            Task { [weak self] in await self?.renderSelectedPreview() }
        }
    }

    func clearSelection() {
        invalidatePreviewRendering()
        selectedAssetIDs.removeAll()
        selectedAssetID = nil
        selectionAnchorID = nil
        clearPreview(message: "已取消选择")
    }

    func exportSelected() {
        exportSelection()
    }

    func exportSelection() {
        if let exportQueueWriteProtection {
            showingError = exportQueueWriteProtection
            return
        }
        let assets = selectedAssets
        guard !assets.isEmpty, assets.allSatisfy({ !isSourceMissing($0) }) else { return }

        let unconverted = assets.filter { !$0.isConverted }
        guard unconverted.isEmpty else {
            showingError = "所选照片中有 \(unconverted.count) 张尚未去色罩。请先运行一键去色罩或批量处理。"
            return
        }

        exportDraftAssets = assets
        if exportDestinationFolder == nil {
            if let override = ProcessInfo.processInfo.environment["JNL_EXPORT_DESTINATION_PATH"],
               !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                exportDestinationFolder = URL(fileURLWithPath: override, isDirectory: true)
                    .standardizedFileURL
            } else {
                exportDestinationFolder = FileManager.default.urls(
                    for: .picturesDirectory,
                    in: .userDomainMask
                ).first?.appendingPathComponent("JNL Exports", isDirectory: true)
            }
        }
        isShowingExportSetup = true
    }

    var exportDraftAssetCount: Int { exportDraftAssets.count }

    func chooseExportDestinationFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择导出文件夹"
        panel.prompt = "选择"
        panel.directoryURL = exportDestinationFolder
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        exportDestinationFolder = folder.standardizedFileURL
    }

    func cancelExportSetup() {
        exportDraftAssets = []
        isShowingExportSetup = false
    }

    func enqueueExportDraft() {
        guard canWriteExportQueue else { return }
        guard let folder = exportDestinationFolder, !exportDraftAssets.isEmpty else {
            showingError = "请先选择导出文件夹。"
            return
        }

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            showingError = "无法创建导出文件夹：\(error.localizedDescription)"
            return
        }

        let recipe = exportRecipe.normalized
        exportRecipe = recipe
        var reserved = Set(exportJobs.map { $0.destinationURL.standardizedFileURL })
        let exportDate = Date.now
        let jobs = exportDraftAssets.enumerated().map { offset, asset -> ExportJob in
            let destination = uniqueExportDestinationURL(
                folder: folder,
                baseName: exportBaseName(for: asset, sequence: offset + 1, date: exportDate, recipe: recipe)
                    + recipe.filenameSuffix,
                pathExtension: recipe.fileExtension,
                reserved: &reserved
            )
            var job = ExportJob(
                asset: asset,
                colorLook: colorLook(for: asset),
                flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset),
                destinationURL: destination,
                recipe: recipe,
                metadata: exportMetadata(for: asset)
            )
            job.failureMessage = job.missingColorLookWarning
            return job
        }
        exportJobs.append(contentsOf: jobs)
        exportDraftAssets = []
        isShowingExportSetup = false
        saveExportQueue()
        statusMessage = "已加入导出队列 \(jobs.count) 张"
        startExportQueueIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.isShowingExportQueue = true
        }
    }

    func startBatchConversion() {
        guard !batchState.isRunning else { return }
        let assets = batchConversionCandidates
        guard !assets.isEmpty else {
            statusMessage = "当前范围没有待处理负片"
            return
        }

        let ids = assets.map(\.id)
        guard registerUndo("批量去色罩") else { return }
        batchState = BatchOperationState(kind: .conversion, total: ids.count)
        statusMessage = "正在批量分析 \(ids.count) 张负片…"
        batchTask = Task { [weak self] in
            await self?.runBatchConversion(ids: ids)
        }
    }

    func cancelBatchOperation() {
        guard batchState.isRunning else { return }
        batchState.isCancelling = true
        batchTask?.cancel()
    }

    private func runBatchConversion(ids: [UUID]) async {
        var failures = 0
        var missingStep: String?

        for (index, id) in ids.enumerated() {
            if Task.isCancelled { break }

            guard var asset = asset(withID: id) else { continue }
            asset.isConverted = true
            asset.isEdited = true
            asset.adjustments.negativeConversionMethod = .densityV1
            batchState.currentFilename = asset.filename

            do {
                let frame = try await pipeline.thumbnailFrame(
                    for: asset,
                    colorLook: colorLook(for: asset),
                    flatFieldProfile: flatFieldProfile(for: asset),
                    rollDensityReference: renderedRollDensityReference(for: asset)
                )
                if Task.isCancelled { break }
                if let step = frame.missingStep {
                    missingStep = missingStep ?? step
                    throw ImagePipelineError.missingRenderStep(step)
                }
                mutateAsset(id) { storedAsset in
                    storedAsset.isConverted = true
                    storedAsset.isEdited = true
                    storedAsset.adjustments.negativeConversionMethod = .densityV1
                    storedAsset.filmAnalysis = frame.analysisToSave
                }
                // Debounced, so a long batch still writes rarely, but
                // quitting mid-batch keeps the frames already converted.
                saveLibrary()
                if let storedAsset = self.asset(withID: id) {
                    var renderedAsset = asset
                    renderedAsset.isConverted = true
                    renderedAsset.isEdited = true
                    renderedAsset.filmAnalysis = frame.analysisToSave
                    if thumbnailFingerprint(for: renderedAsset) == thumbnailFingerprint(for: storedAsset) {
                        cacheThumbnail(frame.image, for: storedAsset)
                    } else {
                        await loadThumbnail(for: storedAsset)
                    }
                }
            } catch {
                if error is CancellationError || Task.isCancelled { break }
                failures += 1
            }

            batchState.completed = index + 1
            batchState.failed = failures
        }

        saveLibrary()
        let wasCancelled = Task.isCancelled || batchState.isCancelling
        let completed = batchState.completed
        batchState = .idle
        batchTask = nil

        let completionMessage: String
        if wasCancelled {
            completionMessage = "已取消，已处理 \(completed) 张"
        } else if failures > 0 {
            let reason = missingStep.map { "，无法应用\($0)，请恢复后重试" } ?? ""
            completionMessage = "批量处理完成，\(failures) 张失败" + reason
        } else {
            completionMessage = "已批量去色罩 \(completed) 张"
        }

        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview()
        }
        // Later frames can change the roll base used by earlier thumbnails.
        if !isBatchRunning { refreshCachedThumbnails() }
        statusMessage = completionMessage
    }

    func cancelExportJob(_ id: UUID) {
        guard canWriteExportQueue else { return }
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        switch exportJobs[index].status {
        case .queued:
            exportJobs[index].status = .cancelled
            exportJobs[index].finishedAt = .now
        case .running:
            exportJobs[index].cancellationRequested = true
            exportQueueTask?.cancel()
        case .completed, .failed, .cancelled:
            return
        }
        saveExportQueue()
    }

    func cancelPendingExports() {
        guard canWriteExportQueue else { return }
        var hasRunning = false
        for index in exportJobs.indices {
            switch exportJobs[index].status {
            case .queued:
                exportJobs[index].status = .cancelled
                exportJobs[index].finishedAt = .now
            case .running:
                exportJobs[index].cancellationRequested = true
                hasRunning = true
            case .completed, .failed, .cancelled:
                break
            }
        }
        if hasRunning { exportQueueTask?.cancel() }
        saveExportQueue()
        statusMessage = hasRunning ? "正在取消当前导出…" : "已取消待处理导出"
    }

    func retryExportJob(_ id: UUID) {
        guard canWriteExportQueue else { return }
        guard
            let index = exportJobs.firstIndex(where: { $0.id == id }),
            exportJobs[index].canRetry
        else { return }
        let original = exportJobs[index].destinationURL
        var reserved = Set(
            exportJobs.enumerated().compactMap { offset, job in
                offset == index ? nil : job.destinationURL.standardizedFileURL
            }
        )
        let destination = uniqueExportDestinationURL(
            folder: original.deletingLastPathComponent(),
            baseName: original.deletingPathExtension().lastPathComponent,
            pathExtension: exportJobs[index].recipe.fileExtension,
            reserved: &reserved
        )
        exportJobs[index].prepareForRetry(destinationURL: destination)
        adoptRelinkedSource(forJobAt: index)
        saveExportQueue()
        startExportQueueIfNeeded()
    }

    /// A job renders the snapshot taken when it was queued, including the
    /// original's location. When that file is gone and the photo has since
    /// been relinked, export from where the library now finds it.
    private func adoptRelinkedSource(forJobAt index: Int) {
        let job = exportJobs[index]
        guard let current = asset(withID: job.asset.id),
              current.url != job.asset.url,
              !FileManager.default.fileExists(atPath: job.asset.url.path),
              FileManager.default.fileExists(atPath: current.url.path) else { return }
        // A pending analysis can also mean a degraded preview. Only a
        // complete identity match justifies reusing measurements at a new URL.
        let previous = job.asset.originalFileInfo
        let changed = previous?.byteCount == nil || previous?.modifiedAt == nil || previous != current.originalFileInfo
        exportJobs[index].asset.relink(to: current.url, info: current.originalFileInfo, changed: changed)
        if changed { exportJobs[index].rollDensityReference = nil }
    }

    func clearFinishedExports() {
        guard canWriteExportQueue else { return }
        exportJobs.removeAll { $0.status.isFinished }
        saveExportQueue()
    }

    func revealExportJob(_ id: UUID) {
        guard let job = exportJobs.first(where: { $0.id == id }) else { return }
        if FileManager.default.fileExists(atPath: job.destinationURL.path) {
            NSWorkspace.shared.activateFileViewerSelecting([job.destinationURL])
        } else {
            NSWorkspace.shared.open(job.destinationURL.deletingLastPathComponent())
        }
    }

    func resumeExportQueue() {
        guard canWriteExportQueue else { return }
        guard isExportQueuePausedForSave else { return }
        isExportQueuePausedForSave = false
        startExportQueueIfNeeded()
    }

    private var canWriteExportQueue: Bool {
        libraryWriter.canWrite() && exportQueueWriteProtection == nil
    }

    private func startExportQueueIfNeeded() {
        guard canWriteExportQueue, !isExportQueuePausedForSave else { return }
        guard exportQueueTask == nil, exportJobs.contains(where: { $0.status == .queued }) else { return }
        exportQueueTask = Task { [weak self] in
            await self?.runExportQueue()
        }
    }

    /// The running job and the exact path it can commit to must be on disk
    /// before rendering or renaming, including after a name collision.
    private func persistRunningJob(at index: Int) -> Bool {
        if saveExportQueue() { return true }
        exportJobs[index].prepareForRetry()
        exportQueueTask = nil
        if let libraryLockMessage {
            statusMessage = libraryLockMessage
            return false
        }
        isExportQueuePausedForSave = true
        statusMessage = "导出队列保存失败，已暂停。恢复可写后请点按“继续导出”。"
        return false
    }

    private func runExportQueue() async {
        var analysedRolls = Set<UUID>()
        while canWriteExportQueue, let queuedIndex = exportJobs.firstIndex(where: { $0.status == .queued }) {
            var index = queuedIndex
            adoptRelinkedSource(forJobAt: index)
            // A borderless frame enqueued before its siblings were analysed
            // gets the roll base now, independent of what was browsed.
            let pending = exportJobs[index]
            if pending.rollDensityReference == nil,
               pending.asset.isConverted,
               pending.asset.adjustments.resolvedNegativeConversionMethod == .densityV1,
               pending.asset.filmAnalysis?.densityStatistics?.hasOwnFilmBorder != true,
               let location = location(of: pending.asset.id) {
                if analysedRolls.insert(rolls[location.roll].id).inserted {
                    await analyzeMissingRollDensity(forRollOf: pending.asset.id)
                }
                // The queue may have changed while siblings were analysed.
                guard canWriteExportQueue else { break }
                guard let refreshed = exportJobs.firstIndex(where: { $0.id == pending.id }),
                      exportJobs[refreshed].status == .queued else { continue }
                index = refreshed
                adoptRelinkedSource(forJobAt: index)
                guard exportJobs[index].asset.url == pending.asset.url else { continue }
                var probe = pending.asset
                if probe.filmAnalysis?.densityStatistics == nil {
                    probe.filmAnalysis = asset(withID: pending.asset.id)?.filmAnalysis
                }
                exportJobs[index].rollDensityReference = renderedRollDensityReference(for: probe)
            }
            // Queued before its flat-field map was turned upright: take the
            // library's re-measured samples where there are any.
            let needsNewSamples = adoptRemeasuredSamples(forJobAt: index)
            var job = exportJobs[index]
            job.destinationURL = availableDestinationForProcessing(job)
            job.status = .running
            job.startedAt = .now
            job.finishedAt = nil
            job.failureMessage = job.missingColorLookWarning
            job.cancellationRequested = false
            exportJobs[index] = job
            guard persistRunningJob(at: index) else { return }
            statusMessage = "正在导出 \(job.asset.filename)…"

            do {
                var output = try ExportFile(for: job)
                defer { output.discardIfNeeded() }
                guard libraryWriter.canWrite() else { throw CancellationError() }
                let metadataWritten = try await exportPipeline.export(
                    asset: job.asset,
                    colorLook: job.colorLook,
                    flatFieldProfile: job.flatFieldProfile,
                    rollDensityReference: job.rollDensityReference,
                    to: output.temporaryURL,
                    recipe: job.recipe,
                    metadata: job.metadata
                )
                #if JNL_STORE_DIAGNOSTICS
                try beforeExportCommit?(output.temporaryURL)
                #endif
                guard let current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                var collisions = Set<URL>()
                while try !output.commit(to: exportJobs[current].destinationURL, canPublish: libraryWriter.canWrite) {
                    // fileExists misses dangling symlinks, but the rename sees them.
                    collisions.insert(exportJobs[current].destinationURL.standardizedFileURL)
                    exportJobs[current].destinationURL = availableDestinationForProcessing(pending, excluding: collisions)
                    guard persistRunningJob(at: current) else { return }
                }
                exportJobs[current].status = .completed
                // Starts with what was known before rendering (a missing LUT).
                var warnings = [job.failureMessage].compactMap { $0 }
                if !metadataWritten {
                    warnings.append(ImagePipelineError.metadataWriteFailed.localizedDescription)
                }
                if needsNewSamples {
                    warnings.append("平场方向已更正，部分 Dmin/Dmax 或区域白平衡取样需要重新取样，本次导出未使用它们")
                }
                if !warnings.isEmpty {
                    exportJobs[current].failureMessage = warnings.joined(separator: "；")
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
            } catch {
                guard let current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                if !libraryWriter.canWrite() || exportJobs[current].cancellationRequested || Task.isCancelled {
                    exportJobs[current].status = .cancelled
                } else {
                    exportJobs[current].status = .failed
                    exportJobs[current].failureMessage = error.localizedDescription
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
            }
            // The next writer owns recovery of the on-disk running job.
            if libraryLockMessage != nil { break }
            saveExportQueue()
            if Task.isCancelled { break }
        }

        let completed = exportJobs.filter { $0.status == .completed }.count
        let failed = exportJobs.filter { $0.status == .failed }.count
        exportQueueTask = nil
        if let libraryLockMessage {
            statusMessage = libraryLockMessage
            return
        }
        if exportJobs.contains(where: { $0.status == .queued }) {
            startExportQueueIfNeeded()
        } else if failed > 0 {
            statusMessage = "导出队列完成，\(failed) 项失败"
            requestAttentionIfInactive()
        } else if completed > 0 {
            statusMessage = "导出队列完成，共 \(completed) 项"
            requestAttentionIfInactive()
        }
    }

    func renderSelectedPreview(forceAnalysis: Bool = false) async {
        previewTask?.cancel()
        previewGeneration &+= 1
        let generation = previewGeneration
        let task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.performSelectedPreview(
                forceAnalysis: forceAnalysis,
                generation: generation
            )
        }
        previewTask = task
        await task.value
    }

    private func performSelectedPreview(
        forceAnalysis: Bool = false,
        generation: Int
    ) async {
        guard !Task.isCancelled, generation == previewGeneration else { return }
        guard let asset = selectedAsset else {
            clearPreview(message: "未选择照片")
            return
        }

        guard !isSourceMissing(asset) else {
            clearPreview(message: "原片已离线，请重新定位胶卷")
            return
        }

        let variant = previewRenderVariant(of: asset)
        let renderAsset = variant.asset
        let renderedAsOriginal = isShowingOriginal
        var renderedFingerprint = thumbnailFingerprint(for: asset)

        isRendering = true
        defer {
            if generation == previewGeneration {
                isRendering = false
            }
        }
        do {
            let look = colorLook(for: renderAsset)
            let flatField = isShowingOriginal ? nil : flatFieldProfile(for: asset)
            let rollReference = isShowingOriginal ? nil : renderedRollDensityReference(for: asset)
            async let rendered = pipeline.preview(
                for: renderAsset,
                colorLook: look,
                flatFieldProfile: flatField,
                rollDensityReference: rollReference,
                maxDimension: PreviewQuality.current.maxDimension,
                forceAnalysis: forceAnalysis
            )
            async let loadedMetadata = pipeline.metadata(for: asset)
            let (frame, metadataValue) = try await (rendered, loadedMetadata)
            guard asset.id == selectedAssetID, generation == previewGeneration else { return }
            // A mode left while rendering (original comparison, aperture or
            // crop editing) needs the other variant. Mode switches compare
            // only against the preview on screen, so render again here.
            if let current = selectedAsset {
                let now = previewRenderVariant(of: current)
                let expected = PreviewRenderGeometry(
                    isOriginal: isShowingOriginal,
                    adjustments: isShowingOriginal ? nil : now.asset.adjustments,
                    isCropFrame: now.isCropFrame
                )
                if PreviewRenderGeometry(
                    isOriginal: renderedAsOriginal,
                    adjustments: renderedAsOriginal ? nil : renderAsset.adjustments,
                    isCropFrame: variant.isCropFrame
                ).hasSameLayout(as: expected) == false {
                    schedulePreviewRender()
                    return
                }
            }
            previewImage = NSImage(cgImage: frame.image, size: .zero)
            previewAssetID = asset.id
            previewMissingStep = frame.missingStep
            previewAnalysisSource = frame.analysisSource
            isAwaitingRelinkPreview = false
            previewOrientation = FrameOrientation(renderAsset.adjustments)
            renderedPreviewGeometry = PreviewRenderGeometry(
                isOriginal: isShowingOriginal,
                adjustments: renderAsset.adjustments,
                isCropFrame: variant.isCropFrame,
                crop: frame.crop
            )
            renderedAperture = frame.analysis?.effectiveAperture
            histogram = frame.histogram
            filmBase = frame.filmBase
            metadata = metadataValue
            if !isShowingOriginal {
                previewAnalysisIsTemporary = frame.missingStep != nil
                filmAnalysis = frame.analysis
                previewDensityBase = frame.analysis.map {
                    DensityDevelopmentProfile(
                        analysis: $0,
                        calibration: asset.adjustments.densityCalibration,
                        sourceFlatFieldRevision: $0.sourceFlatFieldRevision,
                        rollReference: rollReference
                    ).baseLinear
                }
                // Persist the analysis only while the inputs it was derived
                // from are unchanged; an undo, re-analysis or aperture edit
                // made during the render wins. Tone edits do not matter.
                if let analysis = frame.analysisToSave,
                   asset.filmAnalysis != analysis,
                   let current = self.asset(withID: asset.id),
                   current.filmAnalysis == asset.filmAnalysis,
                   current.url == asset.url,
                   current.sourceCrop == asset.sourceCrop,
                   current.isConverted == asset.isConverted,
                   current.adjustments.resolvedNegativeConversionMethod
                    == asset.adjustments.resolvedNegativeConversionMethod {
                    mutateAsset(asset.id) { $0.filmAnalysis = analysis }
                    saveLibrary()
                }
                // A temporary editing variant or a changed input must never
                // label the wrong pixels with the current fingerprint.
                if let step = frame.missingStep {
                    statusMessage = "预览未应用\(step)，请恢复后重试"
                    return
                }
                if let analysis = frame.analysisToSave { renderedFingerprint.analysis = analysis }
                if renderAsset == asset, let current = self.asset(withID: asset.id),
                   renderedFingerprint == thumbnailFingerprint(for: current) {
                    cacheThumbnail(frame.thumbnail, for: current)
                } else {
                    refreshThumbnailIfNeeded(asset.id)
                }
            } else if spatialEditingMode == .densityFilmBase
                        || spatialEditingMode == .densityMaximum {
                isDensityReferencePreviewReady = true
            }
            statusMessage = isShowingOriginal
                ? "正在对比未调整原片"
                : (asset.isConverted ? analysisStatusMessage : "显示原始负片")
        } catch {
            if error is CancellationError { return }
            guard generation == previewGeneration, asset.id == selectedAssetID else { return }
            showingError = error.localizedDescription
            previewImage = nil
            previewAssetID = nil
        }
    }

    func thumbnailIsCurrent(for asset: FilmAsset) -> Bool {
        thumbnails[asset.id] != nil && thumbnailFingerprints[asset.id] == thumbnailFingerprint(for: asset)
    }

    private func refreshThumbnailIfNeeded(_ id: UUID) {
        guard let asset = asset(withID: id), asset.trashedAt == nil, !thumbnailIsCurrent(for: asset) else { return }
        Task { [weak self] in await self?.loadThumbnail(for: asset) }
    }

    func loadThumbnails() async {
        thumbnailTask?.cancel()
        cachedThumbnailTask?.cancel()
        let first = Array(filteredAssets.prefix(36))
        let task = Task { [weak self] in
            guard let self else { return }
            for asset in first {
                if Task.isCancelled { return }
                await loadThumbnail(for: asset)
            }
        }
        thumbnailTask = task
        await task.value
        if !task.isCancelled {
            refreshCachedThumbnails(excluding: Set(first.map(\.id)))
        }
    }

    /// Undo and multi-photo edits can reach beyond the first screen. Don't
    /// hold up the selected preview or bring evicted entries back.
    private func refreshCachedThumbnails(excluding prefetched: Set<UUID> = []) {
        cachedThumbnailTask?.cancel()
        let ids = thumbnails.keys.filter { !prefetched.contains($0) }
        guard !ids.isEmpty else { return }
        cachedThumbnailTask = Task { [weak self] in
            guard let self else { return }
            for id in ids {
                if Task.isCancelled { return }
                guard thumbnails[id] != nil, let asset = asset(withID: id), !thumbnailIsCurrent(for: asset) else {
                    continue
                }
                await loadThumbnail(for: asset)
            }
        }
    }

    func loadThumbnail(for asset: FilmAsset) async {
        let assetID = asset.id
        var renderAttempts = 0

        while !Task.isCancelled, renderAttempts < 2 {
            guard let currentAsset = self.asset(withID: assetID) else { return }
            let fingerprint = thumbnailFingerprint(for: currentAsset)
            if thumbnails[assetID] != nil,
               thumbnailFingerprints[assetID] == fingerprint {
                touchThumbnail(assetID)
                return
            }

            if isSourceMissing(currentAsset) {
                // There is no replacement render to retire a stale image.
                if thumbnails[assetID] != nil {
                    thumbnails.removeValue(forKey: assetID)
                    thumbnailFingerprints.removeValue(forKey: assetID)
                    thumbnailRecency.removeAll { $0 == assetID }
                }
                return
            }

            if thumbnailRequestsInFlight.contains(assetID) {
                while thumbnailRequestsInFlight.contains(assetID), !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(25))
                }
                // Re-read the latest asset and cache state without adding an
                // async recursion frame. A cancelled producer leaves this
                // waiter free to become the next producer.
                continue
            }

            thumbnailRequestsInFlight.insert(assetID)
            do {
                let frame = try await pipeline.thumbnailFrame(
                    for: currentAsset,
                    colorLook: colorLook(for: currentAsset),
                    flatFieldProfile: flatFieldProfile(for: currentAsset),
                    rollDensityReference: renderedRollDensityReference(for: currentAsset)
                )
                thumbnailRequestsInFlight.remove(assetID)
                guard !Task.isCancelled, let latestAsset = self.asset(withID: assetID) else { return }
                // Keep the analysis a thumbnail had to compute, as batch
                // conversion does, so roll-level anchors do not depend on
                // which photos were opened. The selected photo's preview owns
                // its own, higher-resolution analysis.
                if let analysis = frame.analysisToSave,
                   analysis != currentAsset.filmAnalysis,
                   assetID != selectedAssetID,
                   latestAsset.filmAnalysis == currentAsset.filmAnalysis,
                   latestAsset.url == currentAsset.url,
                   latestAsset.sourceCrop == currentAsset.sourceCrop,
                   latestAsset.isConverted == currentAsset.isConverted,
                   latestAsset.adjustments.resolvedNegativeConversionMethod
                    == currentAsset.adjustments.resolvedNegativeConversionMethod {
                    mutateAsset(assetID) { $0.filmAnalysis = analysis }
                    saveLibrary()
                    var rendered = fingerprint
                    rendered.analysis = analysis
                    if let storedAsset = self.asset(withID: assetID),
                       rendered == thumbnailFingerprint(for: storedAsset) {
                        cacheThumbnail(frame.image, for: storedAsset)
                        return
                    }
                } else if thumbnailFingerprint(for: latestAsset) == fingerprint {
                    cacheThumbnail(frame.image, for: latestAsset, fallback: frame.missingStep != nil)
                    return
                }
                // The photo changed while rendering. Drop this materialized
                // image before one bounded retry so slider drags cannot build
                // an unbounded chain of retained CGImages.
                renderAttempts += 1
            } catch {
                thumbnailRequestsInFlight.remove(assetID)
                reportFlatFieldThumbnailError(error, for: currentAsset)
                return
            }
        }
    }

    private func schedulePreviewRender() {
        pendingThumbnailID = selectedAssetID
        saveLibrary()
        previewTask?.cancel()
        previewGeneration &+= 1
        let generation = previewGeneration
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            await self?.performSelectedPreview(generation: generation)
        }
    }

    private func cacheThumbnail(_ image: CGImage, for asset: FilmAsset, fallback: Bool = false) {
        // Display a fallback until the next request, but never displace a complete render.
        if fallback && thumbnailIsCurrent(for: asset) { return }
        assert(max(image.width, image.height) <= 240)
        if pendingThumbnailID == asset.id { pendingThumbnailID = nil }
        thumbnails[asset.id] = NSImage(cgImage: image, size: .zero)
        thumbnailFingerprints[asset.id] = fallback ? nil : thumbnailFingerprint(for: asset)
        touchThumbnail(asset.id)
        while thumbnailRecency.count > thumbnailCacheLimit {
            let evicted = thumbnailRecency.removeFirst()
            thumbnails.removeValue(forKey: evicted)
            thumbnailFingerprints.removeValue(forKey: evicted)
        }
    }

    private func touchThumbnail(_ assetID: UUID) {
        thumbnailRecency.removeAll { $0 == assetID }
        thumbnailRecency.append(assetID)
    }

    func thumbnailFingerprint(for asset: FilmAsset) -> ThumbnailRenderFingerprint {
        ThumbnailRenderFingerprint(
            url: asset.url,
            isConverted: asset.isConverted,
            adjustments: asset.adjustments.thumbnailAdjustments,
            analysis: asset.filmAnalysis,
            sourceCrop: asset.sourceCrop,
            rawSourceOrientation: asset.rawSourceOrientation,
            colorLookImportedAt: colorLook(for: asset)?.importedAt,
            flatFieldRenderRevision: thumbnailFlatFieldRevision(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset)
        )
    }

    /// `adoptingToneLevels` moves a photo edited before 0.22 to the current
    /// tone model in the same undo step, so the slider being dragged does
    /// what its name says.
    private func updateAdjustment<Value: Equatable>(
        _ keyPath: WritableKeyPath<FilmAdjustments, Value>,
        _ value: Value,
        actionName: String,
        adoptingToneLevels: Bool = false
    ) {
        guard let selectedAssetID,
              selectedAsset?.adjustments[keyPath: keyPath] != value else { return }
        guard registerUndo(actionName, coalescing: "\(keyPath)|\(selectedAssetID)") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments[keyPath: keyPath] = value
            if adoptingToneLevels {
                asset.adjustments.toneModel = .levelsV1
            }
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    private func updateColorGrading(
        _ mutation: (inout ThreeWayColorGrading) -> Void
    ) {
        guard let selectedAssetID, let current = selectedAsset?.adjustments.resolvedColorGrading else { return }
        var proposed = current
        mutation(&proposed)
        guard proposed != current else { return }
        guard registerUndo("三向调色", coalescing: "grading|\(selectedAssetID)") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            var grading = asset.adjustments.resolvedColorGrading
            mutation(&grading)
            asset.adjustments.colorGrading = grading.isNeutral ? nil : grading
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    /// `control` names the calling setter, so a drag of one control is one
    /// undo step and the next control starts its own, even right after.
    private func updateSelectedLocalAdjustment(
        control: String = #function,
        _ mutation: (inout RadialLocalAdjustment) -> Void
    ) {
        guard let selectedLocalAdjustmentID, let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedLocalAdjustments
                .first(where: { $0.id == selectedLocalAdjustmentID })
        else { return }
        var proposed = current
        mutation(&proposed)
        // A click on a mask handle without movement is not an edit.
        guard !proposed.clamped.isApproximatelyEqual(to: current.clamped) else { return }
        guard registerUndo(
            "调整径向蒙版",
            coalescing: "local|\(selectedAssetID)|\(selectedLocalAdjustmentID)|\(control)"
        ) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            var entries = asset.adjustments.resolvedLocalAdjustments
            guard let index = entries.firstIndex(where: { $0.id == selectedLocalAdjustmentID }) else {
                return
            }
            mutation(&entries[index])
            entries[index] = entries[index].clamped
            asset.adjustments.localAdjustments = entries
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    private func mutateSelectedAsset(_ mutation: (inout FilmAsset) -> Void) {
        guard let selectedAssetID else { return }
        mutateAsset(selectedAssetID, mutation)
    }

    /// Selected photos that are still visible. Actions never reach photos a
    /// search or filter has hidden; the previewed photo stays actionable even
    /// when an edit (e.g. a rating below the filter) just hid it.
    private var effectiveSelectionIDs: Set<UUID> {
        let base = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        guard !base.isEmpty else { return [] }
        let visible = Set(filteredAssets.map(\.id))
        let shown = base.intersection(visible)
        if !shown.isEmpty { return shown }
        return selectedAssetID.map { [$0] } ?? []
    }

    /// Drops selected photos that a new search or filter hides, and moves the
    /// preview to the first visible photo if the previewed one was hidden.
    private func trimSelectionToVisible() {
        let visible = filteredAssets
        let visibleIDs = Set(visible.map(\.id))
        let trimmed = selectedAssetIDs.intersection(visibleIDs)
        if trimmed != selectedAssetIDs { selectedAssetIDs = trimmed }
        // Keep a still-visible preview; otherwise (hidden, or nothing shown
        // after a search that matched nothing) show the first visible photo.
        if let primary = selectedAssetID, visibleIDs.contains(primary) { return }
        let next = visible.first(where: { trimmed.contains($0.id) }) ?? visible.first
        guard let next else {
            guard selectedAssetID != nil else { return }
            selectedAssetID = nil
            selectionAnchorID = nil
            clearPreview(message: "没有符合条件的照片")
            return
        }
        selectedAssetID = next.id
        if selectedAssetIDs.isEmpty { selectedAssetIDs = [next.id] }
        selectionAnchorID = next.id
        isShowingOriginal = false
        syncActiveDevelopmentPreset()
        // Debounced: typing in the search field must not decode a RAW per key.
        previewTask?.cancel()
        previewGeneration &+= 1
        let generation = previewGeneration
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            await self?.performSelectedPreview(generation: generation)
        }
    }

    private func updateSelectedAssets(_ mutation: (inout FilmAsset) -> Void) {
        for id in effectiveSelectionIDs {
            mutateAsset(id, mutation)
        }
    }

    private func refreshEditedSelection(message: String) {
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        saveLibrary()

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = ids.count > 1 ? "\(message)（\(ids.count) 张）" : message
        }
    }

    /// Moves the selection synchronously, so an immediate undo restores a
    /// selection the deferred render below will not overwrite.
    private func refreshCollectionSelection(completionMessage: String) {
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        statusMessage = completionMessage
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            guard selectedAssetID == firstID else { return }
            if let firstID {
                await previewAfterLoading(firstID)
            } else {
                clearPreview(message: selectedSection == .trash ? "回收站为空" : "这个相簿暂时没有照片")
            }
            statusMessage = completionMessage
        }
    }

    private func clearPreview(message: String) {
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        invalidatePreviewRendering()
        previewImage = nil
        previewAssetID = nil
        histogram = .empty
        metadata = ImageMetadata()
        filmAnalysis = nil
        showFilmAnalysisOverlay = false
        isEditingFilmAperture = false
        spatialEditingMode = .none
        selectedLocalAdjustmentID = nil
        selectedHealSpotID = nil
        isShowingOriginal = false
        isRendering = false
        activeDevelopmentPresetID = nil
        statusMessage = message
    }

    private func invalidateWhiteBalanceSampling() {
        whiteBalanceSampleGeneration &+= 1
        whiteBalanceTask?.cancel()
        whiteBalanceTask = nil
    }

    private func invalidateDensityReferenceSampling() {
        densityReferenceSampleGeneration &+= 1
        densityReferenceTask?.cancel()
        densityReferenceTask = nil
        isDensityReferencePreviewReady = false
    }

    private func invalidatePreviewRendering() {
        previewGeneration &+= 1
        previewTask?.cancel()
        previewTask = nil
        isRendering = false
    }

    private func isCurrentWhiteBalanceSample(
        _ generation: Int,
        snapshot: FilmAsset,
        expectedFlatFieldRevision: UUID?
    ) -> Bool {
        guard
            generation == whiteBalanceSampleGeneration,
            spatialEditingMode == .neutralWhiteBalance,
            selectedAssetID == snapshot.id,
            let current = asset(withID: snapshot.id),
            current.isConverted,
            current.url == snapshot.url,
            current.sourceCrop == snapshot.sourceCrop,
            current.adjustments.gamma == snapshot.adjustments.gamma,
            flatFieldProfile(for: current)?.effectiveRenderRevision
                == expectedFlatFieldRevision
        else { return false }
        return true
    }

    private func isCurrentDensityReferenceSample(
        _ generation: Int,
        mode: SpatialEditingMode,
        snapshot: FilmAsset,
        expectedFlatFieldRevision: UUID?
    ) -> Bool {
        guard
            generation == densityReferenceSampleGeneration,
            spatialEditingMode == mode,
            selectedAssetID == snapshot.id,
            let current = asset(withID: snapshot.id),
            current.isConverted,
            current.url == snapshot.url,
            current.sourceCrop == snapshot.sourceCrop,
            flatFieldProfile(for: current)?.effectiveRenderRevision
                == expectedFlatFieldRevision
        else { return false }
        return true
    }

    private func densityCalibrationIsPlausible(
        _ calibration: DensityCalibration,
        flatFieldRevision: UUID?
    ) -> Bool {
        guard let base = calibration.filmBaseReference(for: flatFieldRevision)?.linearRGB,
              let dense = calibration.maximumDensityReference(for: flatFieldRevision)?.linearRGB else {
            return true
        }
        return base.red > dense.red * 1.01
            && base.green > dense.green * 1.01
            && base.blue > dense.blue * 1.01
    }

    private var analysisStatusMessage: String {
        guard let filmAnalysis else { return "色罩已中和" }
        let frame = "画幅识别 \(Int((filmAnalysis.confidence * 100).rounded()))%"
        guard selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1,
              let profile = activeDensityProfile, profile.isValid else {
            return "\(frame) · 色罩已中和"
        }
        switch profile.filmBaseOrigin {
        case .frameHighlight:
            return "\(frame) · 未找到片边，建议取样 Dmin 片基"
        case .roll:
            return "\(frame) · 片基取自同卷 \(activeRollDensityReference?.contributingFrameCount ?? 0) 张"
        case .manual, .filmBorder:
            return "\(frame) · 色罩已中和"
        }
    }

    private func mutateAsset(_ id: UUID, _ mutation: (inout FilmAsset) -> Void) {
        guard let location = location(of: id) else { return }
        let contribution = Self.rollDensityContribution(of: rolls[location.roll].assets[location.asset])
        // Editing one asset in place never moves another, so the location
        // index stays valid; only derived collections are invalidated.
        isMutatingAssetInPlace = true
        mutation(&rolls[location.roll].assets[location.asset])
        isMutatingAssetInPlace = false
        if Self.rollDensityContribution(of: rolls[location.roll].assets[location.asset]) != contribution {
            refreshRollDensityReferences(in: [rolls[location.roll].id])
        }
    }

    private func asset(withID id: UUID) -> FilmAsset? {
        location(of: id).map { rolls[$0.roll].assets[$0.asset] }
    }

    private func location(of id: UUID) -> AssetLocation? {
        if !assetLocationsAreValid {
            var locations: [UUID: AssetLocation] = [:]
            locations.reserveCapacity(rolls.reduce(0) { $0 + $1.assets.count })
            for (rollIndex, roll) in rolls.enumerated() {
                for (assetIndex, asset) in roll.assets.enumerated() {
                    locations[asset.id] = AssetLocation(roll: rollIndex, asset: assetIndex)
                }
            }
            assetLocations = locations
            assetLocationsAreValid = true
        }
        guard let found = assetLocations[id] else { return nil }
        guard rolls.indices.contains(found.roll),
              rolls[found.roll].assets.indices.contains(found.asset),
              rolls[found.roll].assets[found.asset].id == id
        else {
            // Defensive: a structural edit slipped past invalidation.
            assetLocationsAreValid = false
            return self.location(of: id)
        }
        return found
    }

    private func libraryContentDidChange() {
        if !isMutatingAssetInPlace {
            assetLocationsAreValid = false
            // Structural edits (including undo) can replace the profile at
            // any index. Even corrupt payloads can share a revision UUID.
            if !flatFieldRevisions.isEmpty {
                flatFieldRevisions = flatFieldRevisions.filter { index, cached in
                    rolls.indices.contains(index) && rolls[index].flatFieldProfile == cached.profile
                }
            }
            // Imports, undo, trash, flat-field changes and the like can move
            // any roll base; in-place edits are checked in `mutateAsset`.
            refreshRollDensityReferences(in: nil)
        }
        invalidateVisibleAssets()
    }

    private func invalidateVisibleAssets() {
        cachedVisibleAssets = nil
        cachedCounts = nil
        visibleAssetsRevision &+= 1
    }

    private func filenameSortsBefore(_ left: FilmAsset, _ right: FilmAsset) -> Bool {
        let leftParent = left.sourceAssetID.flatMap { asset(withID: $0) } ?? left
        let rightParent = right.sourceAssetID.flatMap { asset(withID: $0) } ?? right
        if leftParent.id == rightParent.id {
            let leftIndex = left.isVirtualFrame ? (left.sourceFrameIndex ?? Int.max) : 0
            let rightIndex = right.isVirtualFrame ? (right.sourceFrameIndex ?? Int.max) : 0
            return leftIndex == rightIndex
                ? left.filename.localizedStandardCompare(right.filename) == .orderedAscending
                : leftIndex < rightIndex
        }

        let order = leftParent.filename.localizedStandardCompare(rightParent.filename)
        if order != .orderedSame { return order == .orderedAscending }
        if leftParent.importedAt != rightParent.importedAt {
            return leftParent.importedAt < rightParent.importedAt
        }
        return leftParent.id.uuidString < rightParent.id.uuidString
    }

    private func developmentPreset(withID id: UUID) -> DevelopmentPreset? {
        allDevelopmentPresets.first { $0.id == id }
    }

    private func colorLook(for asset: FilmAsset) -> ColorLook? {
        guard let id = asset.adjustments.colorLookID else { return nil }
        return customColorLooks.first { $0.id == id }
    }

    private func rollIndex(containing assetID: UUID) -> Int? {
        rolls.firstIndex { roll in
            roll.assets.contains { $0.id == assetID }
        }
    }

    private func flatFieldProfile(for asset: FilmAsset) -> FlatFieldProfile? {
        location(of: asset.id).flatMap { rolls[$0.roll].flatFieldProfile }
    }

    private func thumbnailFlatFieldRevision(for asset: FilmAsset) -> UUID? {
        guard let index = location(of: asset.id)?.roll else { return nil }
        if let cached = flatFieldRevisions[index] { return cached.revision }
        guard let profile = rolls[index].flatFieldProfile else { return nil }
        #if JNL_STORE_DIAGNOSTICS
        thumbnailFlatFieldChecks += 1
        #endif
        let revision = profile.effectiveRenderRevision
        flatFieldRevisions[index] = (profile, revision)
        return revision
    }

    /// Automatic film base shared from frames of the same roll and scan
    /// session whose own unexposed border was verified under the current flat
    /// field. Derived on demand and cached per roll; never stored.
    func rollDensityReference(for asset: FilmAsset) -> RollDensityReference? {
        guard let location = location(of: asset.id) else { return nil }
        return rollDensityReference(
            in: rolls[location.roll],
            session: asset.filmAnalysis?.densityStatistics?.scanSession
        )
    }

    /// The roll base a render of `asset` can use. It is nil for frames with
    /// their own border, a manual Dmin sample or a brighter scan, so a roll
    /// change leaves their thumbnails and exports untouched; a frame that is
    /// about to be (re)analysed receives it in case it turns out borderless.
    private func renderedRollDensityReference(for asset: FilmAsset) -> RollDensityReference? {
        guard asset.isConverted,
              asset.adjustments.resolvedNegativeConversionMethod == .densityV1,
              let reference = rollDensityReference(for: asset) else { return nil }
        let revision = reference.sourceFlatFieldRevision
        if asset.adjustments.densityCalibration?.filmBaseReference(for: revision) != nil { return nil }
        guard let analysis = asset.filmAnalysis,
              analysis.sourceFlatFieldRevision == revision,
              let statistics = analysis.densityStatistics else { return reference }
        return reference.applies(to: statistics, flatFieldRevision: revision) ? reference : nil
    }

    private func rollDensityReference(in roll: FilmRoll, session: DensityScanSession?) -> RollDensityReference? {
        let key = RollDensityKey(rollID: roll.id, session: session)
        if let cached = rollDensityReferenceCache[key] { return cached }
        let analyses = roll.assets.compactMap { sibling -> FilmAnalysis? in
            guard sibling.trashedAt == nil, sibling.isConverted else { return nil }
            return sibling.filmAnalysis
        }
        let reference = RollDensityReference.make(
            from: analyses,
            flatFieldRevision: roll.flatFieldProfile?.effectiveRenderRevision,
            scanSession: session
        )
        rollDensityReferenceCache[key] = reference
        return reference
    }

    /// What a frame contributes to its roll base.
    private static func rollDensityContribution(of asset: FilmAsset) -> RollDensityContribution? {
        guard asset.trashedAt == nil, asset.isConverted,
              let analysis = asset.filmAnalysis,
              let statistics = analysis.densityStatistics,
              statistics.filmBaseSource == .filmBorder else { return nil }
        return RollDensityContribution(
            base: statistics.filmBaseLinear,
            session: statistics.scanSession,
            flatFieldRevision: analysis.sourceFlatFieldRevision
        )
    }

    /// Recompute roll bases before cells compare fingerprints. A changed
    /// base can also require a fresh preview of the selected photo.
    private func refreshRollDensityReferences(in rollIDs: Set<UUID>?) {
        let previous = rollDensityReferenceCache.filter { rollIDs?.contains($0.key.rollID) ?? true }
        guard !previous.isEmpty else { return }
        for key in previous.keys { rollDensityReferenceCache.removeValue(forKey: key) }
        var changed = Set<UUID>()
        for (key, value) in previous {
            guard let roll = rolls.first(where: { $0.id == key.rollID }) else { continue }
            if rollDensityReference(in: roll, session: key.session) != value { changed.insert(key.rollID) }
        }
        guard !changed.isEmpty else { return }
        if let selectedAsset, let location = location(of: selectedAsset.id),
           changed.contains(rolls[location.roll].id),
           !isShowingOriginal,
           let base = activeDensityProfile?.baseLinear,
           base != previewDensityBase {
            schedulePreviewRender()
        }
    }

    /// Analyses converted density frames of a roll that have no current
    /// statistics, so the roll base an export snapshots does not depend on
    /// which photos were browsed.
    private func analyzeMissingRollDensity(forRollOf assetID: UUID) async {
        guard let location = location(of: assetID) else { return }
        let roll = rolls[location.roll]
        let revision = roll.flatFieldProfile?.effectiveRenderRevision
        let missing = roll.assets.filter { asset in
            asset.trashedAt == nil && asset.isConverted
                && asset.adjustments.resolvedNegativeConversionMethod == .densityV1
                && (asset.filmAnalysis?.densityStatistics == nil
                    || asset.filmAnalysis?.sourceFlatFieldRevision != revision)
                && !isSourceMissing(asset)
        }
        for asset in missing {
            if Task.isCancelled { return }
            guard let analysis = try? await exportPipeline.densityAnalysis(
                for: asset,
                flatFieldProfile: roll.flatFieldProfile
            ), let current = self.asset(withID: asset.id),
               current.filmAnalysis == asset.filmAnalysis,
               current.url == asset.url,
               current.sourceCrop == asset.sourceCrop,
               current.isConverted else { continue }
            mutateAsset(asset.id) { $0.filmAnalysis = analysis }
        }
        if !missing.isEmpty { saveLibrary() }
    }

    private func reportFlatFieldThumbnailError(_ error: Error, for asset: FilmAsset) {
        guard let pipelineError = error as? ImagePipelineError else { return }
        switch pipelineError {
        case .incompatibleFlatFieldReference,
             .invalidFlatFieldProfile,
             .flatFieldRendererUnavailable,
             .flatFieldRenderFailed:
            break
        default:
            return
        }
        guard let index = rollIndex(containing: asset.id),
              let profile = rolls[index].flatFieldProfile,
              profile.isEnabled else { return }
        let roll = rolls[index]
        guard reportedFlatFieldThumbnailErrors[roll.id] != profile.renderRevision else { return }
        statusMessage = "“\(roll.name)”的平场缩略图生成失败"
        // A later load retries a missing or stale thumbnail, so leave
        // unrelated alerts alone.
        guard showingError == nil else { return }
        reportedFlatFieldThumbnailErrors[roll.id] = profile.renderRevision
        showingError = "“\(roll.name)”平场校正失败：\(error.localizedDescription)"
    }

    private func refreshFlatFieldRendering(for rollID: UUID) async {
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard let roll = rolls.first(where: { $0.id == rollID }) else { return }
        let ids = Set(roll.assets.map(\.id))
        if let selectedAssetID, ids.contains(selectedAssetID) {
            filmAnalysis = nil
        }
        await loadThumbnails()
        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview(forceAnalysis: true)
        }
    }

    private func sortColorLooks() {
        customColorLooks.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    func saveFilmStripTemplate(
        named rawName: String,
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        now: Date = .now
    ) throws -> FilmStripTemplateSaveResult {
        guard canEditSideFile(.templates) else { return .rejected }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FilmStripTemplateStoreError.emptyName }
        guard !builtInFilmStripTemplates.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw FilmStripTemplateStoreError.reservedName(name)
        }

        let coordinates = filmStripSplitDraft?.previewRAWCoordinates
        let reusableFrames = FilmStripLayout.reindexed(frames, axis: axis, preservingNumbers: coordinates != nil).map {
            FilmStripFrame(index: $0.index, crop: $0.crop, confidence: 1)
        }
        guard FilmStripLayout.isUsable(reusableFrames, axis: axis) else {
            throw FilmStripTemplateStoreError.invalidLayout
        }

        var staged = pendingTemplates ?? customFilmStripTemplates
        let index = staged.firstIndex {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let existing = index.map { staged[$0] }
        let template = FilmStripTemplate(
            version: existing?.version ?? FilmStripTemplate.currentVersion,
            id: existing?.id ?? UUID(),
            name: name,
            summary: "用户自定义 \(reusableFrames.count) 格分帧边界",
            axis: axis,
            frames: reusableFrames,
            rawCoordinates: coordinates,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        if let index { staged[index] = template } else { staged.append(template) }
        if saveFilmStripTemplates(staged) { return .saved(template) }
        guard libraryLockMessage == nil else { return .rejected }
        // Preserve quit-time retry without advertising a template that is not on disk.
        pendingTemplates = staged
        if let showingError { reportSideFileFailure(showingError + " 下次保存或退出时会重试。") }
        unwrittenSideFiles.insert(.templates)
        return .pending(template.id)
    }

    private func suggestedFilmStripTemplateName(frameCount: Int) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "我的 \(frameCount) 格布局 \(formatter.string(from: .now))"
    }

    private func sortCustomFilmStripTemplates() {
        customFilmStripTemplates.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func syncActiveDevelopmentPreset() {
        guard let adjustments = selectedAsset?.adjustments else {
            activeDevelopmentPresetID = nil
            return
        }

        if let current = activeDevelopmentPreset {
            var applied = current.adjustments
            if partiallyAppliedPresetID != nil {
                if applied.removeUnavailableColorLook(in: customColorLooks),
                   adjustments.matchesPreset(applied) { return }
            } else if adjustments.matchesPreset(applied) {
                return
            }
        }

        activeDevelopmentPresetID = (customDevelopmentPresets + builtInDevelopmentPresets)
            .first { adjustments.matchesPreset($0.adjustments) }?.id
    }

    @discardableResult
    func saveDevelopmentPreset(
        named rawName: String,
        adjustments: FilmAdjustments,
        now: Date = .now
    ) throws -> DevelopmentPreset? {
        guard canEditSideFile(.presets) else { return nil }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DevelopmentPresetStoreError.emptyName }
        guard !builtInDevelopmentPresets.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw DevelopmentPresetStoreError.reservedName(name)
        }

        var staged = customDevelopmentPresets
        let index = staged.firstIndex {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let existing = index.map { staged[$0] }
        let preset = DevelopmentPreset(
            version: existing?.version ?? DevelopmentPreset.currentVersion,
            id: existing?.id ?? UUID(),
            name: name,
            summary: "用户自定义显影参数",
            adjustments: reusableAdjustments(from: adjustments),
            createdAt: existing?.createdAt ?? now,
            updatedAt: now
        )
        if let index { staged[index] = preset } else { staged.append(preset) }
        return saveDevelopmentPresets(staged) ? preset : nil
    }

    @discardableResult
    private func importDevelopmentPresetData(
        _ data: Data, into staged: inout [DevelopmentPreset], missingLooks: inout [String], now: Date = .now
    ) throws -> Int {
        let document = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data)
        guard document.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion else {
            throw DevelopmentPresetStoreError.unsupportedSchema(document.schemaVersion)
        }

        var importedCount = 0
        for source in document.presets {
            var name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }

            if builtInDevelopmentPresets.contains(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                name = uniqueCustomPresetName(base: "\(name)（自定义）", in: staged)
            }

            var reusable = reusableAdjustments(from: source.adjustments)
            if reusable.removeUnavailableColorLook(in: customColorLooks) {
                let filename = source.colorLookSourceFilename.map { "（\($0)）" } ?? ""
                missingLooks.append("“\(name)”\(filename)")
            }
            if let index = staged.firstIndex(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                staged[index].adjustments = reusable
                staged[index].colorLookSourceFilename = nil
                staged[index].summary = source.summary.isEmpty
                    ? "导入的显影预设"
                    : source.summary
                staged[index].updatedAt = now
            } else {
                let preset = DevelopmentPreset(
                    name: name,
                    summary: source.summary.isEmpty ? "导入的显影预设" : source.summary,
                    adjustments: reusable,
                    createdAt: source.createdAt,
                    updatedAt: now
                )
                staged.append(preset)
            }
            importedCount += 1
        }
        return importedCount
    }

    private var suggestedDevelopmentPresetName: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return "我的显影 \(formatter.string(from: .now))"
    }

    private func reusableAdjustments(from adjustments: FilmAdjustments) -> FilmAdjustments {
        adjustments.reusablePresetAdjustments
    }

    private func uniqueCustomPresetName(base: String, in presets: [DevelopmentPreset]) -> String {
        let existing = Set(presets.map { $0.name.lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)".lowercased()) {
            suffix += 1
        }
        return "\(base) \(suffix)"
    }

    private func sortCustomDevelopmentPresets() {
        customDevelopmentPresets.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    private func safePresetFilename(_ name: String) -> String {
        let invalid = CharacterSet.alphanumerics
            .union(CharacterSet(charactersIn: "-_ "))
            .inverted
        let sanitized = name.components(separatedBy: invalid).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? "JNL-Preset" : sanitized
    }

    private func uniqueExportDestinationURL(
        folder: URL,
        baseName: String,
        pathExtension: String,
        reserved: inout Set<URL>
    ) -> URL {
        let fileManager = FileManager.default
        var candidate = folder
            .appendingPathComponent(baseName)
            .appendingPathExtension(pathExtension)
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path)
            || reserved.contains(candidate.standardizedFileURL) {
            candidate = folder
                .appendingPathComponent("\(baseName)-\(suffix)")
                .appendingPathExtension(pathExtension)
            suffix += 1
        }
        reserved.insert(candidate.standardizedFileURL)
        return candidate
    }

    private func availableDestinationForProcessing(_ job: ExportJob, excluding collisions: Set<URL> = []) -> URL {
        guard !collisions.isEmpty || FileManager.default.fileExists(atPath: job.destinationURL.path) else {
            return job.destinationURL
        }
        var reserved = Set(
            exportJobs.compactMap { candidate in
                candidate.id == job.id ? nil : candidate.destinationURL.standardizedFileURL
            }
        )
        reserved.formUnion(collisions)
        return uniqueExportDestinationURL(
            folder: job.destinationURL.deletingLastPathComponent(),
            baseName: job.destinationURL.deletingPathExtension().lastPathComponent,
            pathExtension: job.recipe.fileExtension,
            reserved: &reserved
        )
    }

    private func expandURL(_ url: URL) -> [URL] {
        guard url.hasDirectoryPath else { return [url] }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }
        return enumerator.compactMap { $0 as? URL }
    }

    private func isSupported(_ url: URL) -> Bool {
        ImagePipeline.supportedExtensions.contains(url.pathExtension.lowercased())
    }

    private var presetEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func loadDevelopmentPresets() {
        let url = storage.developmentPresets
        guard FileManager.default.fileExists(atPath: url.path) else {
            customDevelopmentPresets = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data)
            guard document.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion else {
                throw DevelopmentPresetStoreError.unsupportedSchema(document.schemaVersion)
            }

            var seenIDs = Set(builtInDevelopmentPresets.map(\.id))
            customDevelopmentPresets = document.presets.compactMap { source in
                let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { return nil }
                var preset = source
                preset.name = name
                preset.isBuiltIn = false
                preset.adjustments = reusableAdjustments(from: source.adjustments)
                if seenIDs.contains(preset.id) {
                    preset.id = UUID()
                }
                seenIDs.insert(preset.id)
                return preset
            }
            sortCustomDevelopmentPresets()
        } catch {
            customDevelopmentPresets = []
            reportUnreadableSideFile(url, "显影预设读取失败：\(error.localizedDescription)")
        }
    }

    private func reportSideFileFailure(_ message: String) {
        showingError = message
        statusMessage = message
    }

    private func sideFileURL(_ file: SideFile) -> URL {
        switch file {
        case .presets: storage.developmentPresets
        case .looks: storage.colorLooks
        case .templates: storage.filmStripTemplates
        }
    }

    private func canEditSideFile(_ file: SideFile) -> Bool {
        guard libraryWriter.canWrite() else {
            reportSideFileFailure(libraryLockMessage ?? "图库只读")
            return false
        }
        if let reason = protectedSideFiles[sideFileURL(file)] {
            reportSideFileFailure(reason)
            return false
        }
        return true
    }

    @discardableResult
    private func saveSideFile(_ document: some Encodable, as file: SideFile) -> Bool {
        guard canEditSideFile(file) else { return false }
        do {
            try libraryWriter.writeSideFile(presetEncoder.encode(document), to: sideFileURL(file))
            unwrittenSideFiles.remove(file)
            return true
        } catch {
            reportSideFileFailure(libraryLockMessage ?? "\(file.rawValue)保存失败：\(error.localizedDescription)")
            return false
        }
    }

    private func saveDevelopmentPresets(_ staged: [DevelopmentPreset]) -> Bool {
        let sorted = staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(DevelopmentPresetDocument(presets: sorted), as: .presets) else { return false }
        customDevelopmentPresets = sorted
        return true
    }

    private func saveFilmStripTemplates(_ staged: [FilmStripTemplate]) -> Bool {
        let sorted = staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(FilmStripTemplateDocument(templates: sorted), as: .templates) else { return false }
        pendingTemplates = nil
        customFilmStripTemplates = sorted
        return true
    }

    private func retrySideFiles() {
        for file in unwrittenSideFiles {
            switch file {
            case .presets: saveSideFile(DevelopmentPresetDocument(presets: customDevelopmentPresets), as: file)
            case .looks: saveSideFile(ColorLookDocument(looks: customColorLooks), as: file)
            case .templates:
                if let pendingTemplates { _ = saveFilmStripTemplates(pendingTemplates) }
            }
        }
    }

    private func loadFilmStripTemplates() {
        let url = storage.filmStripTemplates
        guard FileManager.default.fileExists(atPath: url.path) else {
            customFilmStripTemplates = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: data)
            guard document.schemaVersion <= FilmStripTemplateDocument.currentSchemaVersion else {
                throw FilmStripTemplateStoreError.unsupportedSchema(document.schemaVersion)
            }

            var seenIDs = Set(builtInFilmStripTemplates.map(\.id))
            customFilmStripTemplates = document.templates.compactMap { source in
                let name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, FilmStripLayout.isUsable(source.frames, axis: source.axis) else {
                    return nil
                }
                var template = source
                template.name = name
                template.isBuiltIn = false
                template.frames = source.frames(for: source.rawCoordinates)
                if seenIDs.contains(template.id) { template.id = UUID() }
                seenIDs.insert(template.id)
                return template
            }
            sortCustomFilmStripTemplates()
        } catch {
            customFilmStripTemplates = []
            reportUnreadableSideFile(url, "分帧模板读取失败：\(error.localizedDescription)")
        }
    }

    private func loadColorLooks() {
        let url = storage.colorLooks
        guard FileManager.default.fileExists(atPath: url.path) else {
            customColorLooks = []
            return
        }

        do {
            let data = try Data(contentsOf: url)
            let document = try JSONDecoder().decode(ColorLookDocument.self, from: data)
            guard document.schemaVersion <= ColorLookDocument.currentSchemaVersion else {
                throw ColorLookStoreError.unsupportedSchema(document.schemaVersion)
            }
            var seen = Set<UUID>()
            customColorLooks = document.looks.compactMap { source in
                guard !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      seen.insert(source.id).inserted
                else { return nil }
                return source
            }
            sortColorLooks()
            if document.damagedLookCount > 0 {
                // The next catalog save drops the unreadable entries; keep
                // the file as it was.
                reportUnreadableSideFile(url, "LUT 目录中有 \(document.damagedLookCount) 个 LUT 已损坏，已跳过，其余 LUT 可正常使用。")
            }
        } catch {
            customColorLooks = []
            reportUnreadableSideFile(url, "LUT 目录读取失败：\(error.localizedDescription)")
        }
    }

    private func loadExportQueue() {
        isLoadingExportQueue = true
        defer { isLoadingExportQueue = false }
        let url = storage.exportQueue
        guard FileManager.default.fileExists(atPath: url.path) else {
            exportJobs = []
            exportRecipe = .standardJPEG
            return
        }

        do {
            let data = try Data(contentsOf: url)
            var document = try JSONDecoder().decode(ExportQueueDocument.self, from: data)
            guard document.schemaVersion <= ExportQueueDocument.currentSchemaVersion else {
                throw ExportQueueStoreError.unsupportedSchema(document.schemaVersion)
            }
            // The other writer's running jobs and temporary files are live.
            if !libraryWriter.canWrite() {
                exportJobs = document.jobs
                exportRecipe = document.lastRecipe.normalized
                return
            }
            ExportFile.removeStaleFiles(for: document.jobs)
            document.recoverInterruptedJobs(wasCommitted: ExportFile.wasCommitted)
            for index in document.jobs.indices {
                if document.jobs[index].asset.filmAnalysis?.version == -1 {
                    document.jobs[index].asset.filmAnalysis?.version = FilmAnalysis.pendingSourceVersion
                }
                guard let profile = document.jobs[index].flatFieldProfile else { continue }
                let upgraded = profile.upgradedFromMirroredRows()
                guard upgraded != profile else { continue }
                document.jobs[index].flatFieldProfile = upgraded
                // Measured through the old map; recomputed before export.
                if document.jobs[index].rollDensityReference?.sourceFlatFieldRevision == profile.renderRevision {
                    document.jobs[index].rollDensityReference = nil
                }
            }
            exportJobs = document.jobs
            exportRecipe = document.lastRecipe.normalized
            saveExportQueue()
        } catch {
            exportJobs = []
            exportRecipe = .standardJPEG
            reportUnreadableSideFile(url, "导出队列读取失败：\(error.localizedDescription)")
        }
    }

    @discardableResult
    private func saveExportQueue() -> Bool {
        guard canWriteExportQueue else { return false }
        exportRecipeSaveTask?.cancel()
        exportRecipeSaveTask = nil
        if isExportQueuePausedForSave && !exportJobs.contains(where: { $0.status == .queued }) {
            isExportQueuePausedForSave = false
        }
        do {
            let document = ExportQueueDocument(lastRecipe: exportRecipe, jobs: exportJobs)
            try libraryWriter.writeSideFile(JSONEncoder().encode(document), to: storage.exportQueue)
            hasUnwrittenExportChanges = false
            return true
        } catch {
            hasUnwrittenExportChanges = true
            let message = "导出队列保存失败：\(error.localizedDescription)"
            if isLoadingExportQueue, let previous = showingError {
                showingError = previous + "\n\n" + message
            } else {
                showingError = message
            }
            return false
        }
    }

    /// Loads the catalog. A missing file is a fresh install. An unreadable
    /// file (corrupt, written by a newer JNL, or a transient read error) is
    /// left exactly where it is and the session becomes write-protected until
    /// the user chooses how to recover; nothing can silently overwrite it.
    private func loadLibrary() {
        let url = storage.library
        guard FileManager.default.fileExists(atPath: url.path) else {
            rolls = []
            didReadLibraryIntact = true
            return
        }
        do {
            let data = try Data(contentsOf: url)
            var loaded = try JSONDecoder().decode([FilmRoll].self, from: data)
            didReadLibraryIntact = true
            // Analyses and flat-field maps saved before the Core Image
            // row-order fix are mirrored; the backup keeps the file as read.
            var upgradedAnything = false
            for index in loaded.indices {
                let upgraded = loaded[index].upgradeSavedData()
                upgradedAnything = upgradedAnything || upgraded.analyses || upgraded.flatField
                didUpgradeFlatFieldRows = didUpgradeFlatFieldRows || upgraded.flatField
            }
            // Keep offline originals in the catalog so users can relink a moved drive/folder
            // without losing ratings, conversion state or non-destructive adjustments.
            rolls = loaded.filter { !$0.assets.isEmpty }
            libraryWriter.backUpOriginal(data)
            if upgradedAnything { saveLibrary() }
        } catch {
            rolls = []
            guard libraryLockMessage == nil else { return }
            libraryRecoveryInfo = LibraryLoadFailure(
                message: "“\(url.lastPathComponent)”可能已损坏、由更新版本的 JNL 写入，或磁盘暂时无法读取。原文件保持原样，未做任何修改；在你选择之前，JNL 不会保存图库。原片不受影响。\n\n（\(error.localizedDescription)）",
                backupDate: decodableBackup()?.date
            )
            libraryLoadFailure = libraryRecoveryInfo
        }
    }

    private func decodableBackup() -> (rolls: [FilmRoll], date: Date, upgradedFlatFieldRows: Bool)? {
        let backup = libraryWriter.backupURL
        guard let data = try? Data(contentsOf: backup),
              var rolls = try? JSONDecoder().decode([FilmRoll].self, from: data) else { return nil }
        // The same upgrade as loading the library.
        var upgradedFlatFieldRows = false
        for index in rolls.indices {
            upgradedFlatFieldRows = rolls[index].upgradeSavedData().flatField || upgradedFlatFieldRows
        }
        let date = (try? FileManager.default.attributesOfItem(atPath: backup.path))?[.modificationDate] as? Date
        return (rolls, date ?? .distantPast, upgradedFlatFieldRows)
    }

    /// Copies a partly readable side file (e.g. the LUT catalog) beside
    /// itself before a save rewrites it without the damaged entries.
    private func preserveDamagedSideFile(_ url: URL) -> URL? {
        guard libraryLockMessage == nil else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let destination = url.deletingLastPathComponent().appendingPathComponent(
            "\(url.deletingPathExtension().lastPathComponent).damaged-\(formatter.string(from: .now)).\(url.pathExtension)"
        )
        do {
            guard libraryWriter.canWrite() else { return nil }
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    private func reportUnreadableSideFile(_ url: URL, _ message: String) {
        // Several files can fail during the same bootstrap.
        let note = libraryLockMessage == nil ? unreadableSideFileNote(url) : ""
        showingError = [showingError, message + note].compactMap { $0 }.joined(separator: "\n\n")
    }

    private func unreadableSideFileNote(_ url: URL) -> String {
        // One copy is enough while the same unreadable file stays in place.
        let folder = url.deletingLastPathComponent()
        let prefix = url.deletingPathExtension().lastPathComponent + ".damaged-"
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
        let existing = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasPrefix(prefix) }
            .first { name in
                let path = folder.appendingPathComponent(name).path
                return ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber) == size
                    && FileManager.default.contentsEqual(atPath: path, andPath: url.path)
            }
        guard let name = existing ?? preserveDamagedSideFile(url)?.lastPathComponent else {
            let reason = "“\(url.lastPathComponent)”无法完整读取，也未能保存副本。本次对该文件的修改不会保存。"
            protectedSideFiles[url] = reason
            return "\n" + reason
        }
        return "\n原文件已另存为“\(name)”，之后的保存不会覆盖它。"
    }

    /// Copies (never moves) the unreadable catalog beside itself.
    private func preserveUnreadableLibrary() -> URL? {
        let url = storage.library
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let destination = url.deletingLastPathComponent()
            .appendingPathComponent("library.unreadable-\(formatter.string(from: .now)).json")
        do {
            guard libraryWriter.canWrite() else { return nil }
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            return nil
        }
    }

    /// Coalesces bursts of edits (slider drags, batch updates) into a single
    /// atomic write instead of re-encoding the whole catalog on every tick.
    private func saveLibrary() {
        hasUnwrittenLibraryChanges = true
        lastLibraryChange = .now
        guard pendingSaveTask == nil else { return }
        // Continuous edits move the idle deadline, never the checkpoint.
        let checkpoint = lastLibraryChange + .seconds(2)
        pendingSaveTask = Task { [weak self] in
            while !Task.isCancelled, let lastChange = self?.lastLibraryChange {
                let deadline = min(lastChange + .milliseconds(450), checkpoint)
                if ContinuousClock.now >= deadline {
                    self?.retrySideFiles()
                    self?.writeLibrary(synchronously: false)
                    return
                }
                try? await Task.sleep(until: deadline, clock: .continuous)
            }
        }
    }

    /// Try every file, even when one of them still cannot be written.
    @discardableResult
    func flushPendingSave() -> Bool {
        retrySideFiles()
        if hasUnwrittenExportChanges { saveExportQueue() }
        if pendingSaveTask != nil || hasUnwrittenLibraryChanges {
            writeLibrary()
        } else {
            // A startup backup can still be running in an unedited library.
            libraryWriter.waitForPendingWrites()
        }
        return unwrittenSideFiles.isEmpty && !hasUnwrittenExportChanges
            && (!hasUnwrittenLibraryChanges || isLibraryWriteProtected)
    }

    private func writeLibrary(synchronously: Bool = true) {
        pendingSaveTask?.cancel()
        pendingSaveTask = nil
        hasUnwrittenLibraryChanges = true
        guard libraryWriter.canWrite(), !isLibraryWriteProtected else {
            hasUnsavedReadOnlyChanges = true
            return
        }

        librarySaveGeneration += 1
        let snapshot = LibraryWriter.Snapshot(
            generation: librarySaveGeneration, rolls: rolls, allowsBackup: didReadLibraryIntact
        )
        if synchronously {
            finishLibrarySave(libraryWriter.writeAndWait(snapshot))
        } else {
            let generation = snapshot.generation
            libraryWriter.submit(snapshot) { [weak self] result in
                guard let self, generation == librarySaveGeneration else { return }
                finishLibrarySave(result)
            }
        }
    }

    private func finishLibrarySave(_ result: Result<Void, Error>) {
        switch result {
        case .success:
            // A new debounce may already be collecting edits to the next snapshot.
            hasUnwrittenLibraryChanges = pendingSaveTask != nil
        case .failure(let error):
            hasUnwrittenLibraryChanges = true
            guard libraryWriter.canWrite() else {
                hasUnsavedReadOnlyChanges = true
                return
            }
            showingError = "图库保存失败：\(error.localizedDescription)"
        }
    }
}

private enum ColorLookStoreError: LocalizedError {
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            "LUT 目录版本 \(version) 新于当前 JNL，请先升级软件。"
        }
    }
}

private enum ExportQueueStoreError: LocalizedError {
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case let .unsupportedSchema(version):
            "导出队列版本 \(version) 新于当前 JNL，请先升级软件。"
        }
    }
}

private enum DevelopmentPresetStoreError: LocalizedError {
    case emptyName
    case reservedName(String)
    case noImportablePresets
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "显影预设名称不能为空。"
        case let .reservedName(name):
            "“\(name)”是内置显影预设名称，请换一个名称。"
        case .noImportablePresets:
            "文件中没有可导入的显影预设。"
        case let .unsupportedSchema(version):
            "预设文件版本 \(version) 新于当前 JNL，请先升级软件。"
        }
    }
}

private enum FilmStripTemplateStoreError: LocalizedError {
    case emptyName
    case reservedName(String)
    case invalidLayout
    case unsupportedSchema(Int)

    var errorDescription: String? {
        switch self {
        case .emptyName:
            "分帧模板名称不能为空。"
        case let .reservedName(name):
            "“\(name)”是内置分帧模板名称，请换一个名称。"
        case .invalidLayout:
            "分帧边界重叠或过小，无法存储为模板。"
        case let .unsupportedSchema(version):
            "分帧模板文件版本 \(version) 新于当前 JNL，请先升级软件。"
        }
    }
}

private struct LibraryCounts {
    var all = 0
    var favorites = 0
    var edited = 0
    var recentImports = 0
    var trash = 0
    var missing = 0
    var unconverted = 0
}

private struct AssetLocation: Hashable {
    var roll: Int
    var asset: Int
}

// MARK: - Undo and redo

extension LibraryStore {
    /// SwiftUI owns the session lifetime. Scope coalescing to this event so
    /// cancellation needs no callback, even when the view disappears.
    func updateDrag<Origin>(
        _ session: inout DragSession<Origin>?, startingAt origin: @autoclosure () -> Origin,
        _ update: (Origin) -> Void
    ) {
        let drag = session ?? DragSession(start: origin())
        if session == nil { session = drag }
        activeDragID = drag.id
        defer { activeDragID = nil }
        update(drag.start)
    }

    /// Records the library as it is *before* a user edit. Calls that share a
    /// coalescing key within a short window (one slider or handle drag) form
    /// a single undo step.
    /// Returns false — and the caller must not mutate — while a batch is
    /// running. Every undo step restores a whole-library snapshot, so an edit
    /// recorded mid-batch would later roll back frames the batch converted.
    @discardableResult
    func registerUndo(
        _ actionName: String,
        coalescing key: String? = nil,
        snapshotRolls: [FilmRoll]? = nil,
        remembersRAWPolicy: Bool = false
    ) -> Bool {
        if isBatchRunning {
            let message = "批量去色罩进行中，请在完成或取消后再修改。评分、色标和收藏不受影响。"
            statusMessage = message
            if showingError == nil { showingError = message }
            return false
        }
        guard !isApplyingUndoSnapshot, let undoManager else { return true }
        let now = Date.now
        let key = key.map { control in activeDragID.map { "\($0)|\(control)" } ?? control }
        if let key,
           key == lastUndoCoalescingKey,
           activeDragID != nil || now.timeIntervalSince(lastUndoRegistration) < 1.2 {
            lastUndoRegistration = now
            return true
        }
        lastUndoCoalescingKey = key
        lastUndoRegistration = now
        var snapshot = makeUndoSnapshot()
        if let snapshotRolls { snapshot.rolls = snapshotRolls }
        if remembersRAWPolicy { snapshot.lastRAWPolicy = .lastSelection }
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.applyUndoSnapshot(snapshot, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
        return true
    }

    private func makeUndoSnapshot() -> LibraryUndoSnapshot {
        LibraryUndoSnapshot(
            takenAt: .now,
            rolls: rolls,
            colorLooks: customColorLooks,
            presets: customDevelopmentPresets,
            selectedRollID: selectedRollID,
            selectedSection: selectedSection,
            selectedAssetID: selectedAssetID,
            selectedAssetIDs: selectedAssetIDs
        )
    }

    private func applyUndoSnapshot(_ snapshot: LibraryUndoSnapshot, actionName: String) {
        var current = makeUndoSnapshot()
        if let policy = snapshot.lastRAWPolicy {
            current.lastRAWPolicy = .lastSelection
            RAWOrientationPolicy.lastSelection = policy
        }
        let isUndoing = undoManager?.isUndoing == true
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.applyUndoSnapshot(current, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)

        isApplyingUndoSnapshot = true
        defer { isApplyingUndoSnapshot = false }
        lastUndoCoalescingKey = nil
        if isBatchRunning { cancelBatchOperation() }
        // A render started before the undo must not write its analysis back
        // over the restored state.
        invalidatePreviewRendering()
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        spatialEditingMode = .none
        selectedLocalAdjustmentID = nil
        selectedHealSpotID = nil
        cancelDustTasks()
        isEditingFilmAperture = false
        isShowingOriginal = false

        // LUT catalog: re-add looks the snapshot had (undo of 删除 LUT) and
        // drop looks that existed when the snapshot was taken but were absent
        // from it (redo of 删除 LUT). Looks imported later are never removed.
        let knownLookIDs = Set(customColorLooks.map(\.id))
        let snapshotLookIDs = Set(snapshot.colorLooks.map(\.id))
        let restoredLooks = snapshot.colorLooks.filter { !knownLookIDs.contains($0.id) }
        let deletedLookIDs = Set(customColorLooks.filter {
            !snapshotLookIDs.contains($0.id) && $0.importedAt <= snapshot.takenAt
        }.map(\.id))
        if !restoredLooks.isEmpty || !deletedLookIDs.isEmpty {
            guard canEditSideFile(.looks) else { return }
            customColorLooks.removeAll { deletedLookIDs.contains($0.id) }
            customColorLooks.append(contentsOf: restoredLooks)
            sortColorLooks()
            // Undo spans multiple files. Preserve failed writes for the next flush.
            unwrittenSideFiles.insert(.looks)
            if customDevelopmentPresets.reconcileColorLooks(
                deleting: deletedLookIDs, restoring: Set(restoredLooks.map(\.id)), from: snapshot.presets
            ) {
                unwrittenSideFiles.insert(.presets)
            }
            retrySideFiles()
        }
        let displayedURL = previewAssetID.flatMap { asset(withID: $0)?.url }
        rolls = snapshot.rolls
        if let previewAssetID, asset(withID: previewAssetID)?.url != displayedURL {
            clearPreview(message: actionName)
            isAwaitingRelinkPreview = previewAssetID == selectedAssetID
        }
        let liveIDs = Set(allAssets.map(\.id))
        thumbnails = thumbnails.filter { liveIDs.contains($0.key) }

        if let rollID = snapshot.selectedRollID, rolls.contains(where: { $0.id == rollID }) {
            selectedRollID = rollID
        } else if selectedRollID.map({ id in !rolls.contains(where: { $0.id == id }) }) ?? true {
            selectedRollID = rolls.first?.id
        }
        selectedSection = snapshot.selectedSection
        let visibleIDs = filteredAssets.map(\.id)
        let visibleSet = Set(visibleIDs)
        // Only restore what the current search and filters show.
        var selection = snapshot.selectedAssetIDs.intersection(liveIDs).intersection(visibleSet)
        let primary = snapshot.selectedAssetID.flatMap { visibleSet.contains($0) ? $0 : nil }
            ?? visibleIDs.first(where: selection.contains)
            ?? visibleIDs.first
        if selection.isEmpty, let primary { selection = [primary] }
        selectedAssetIDs = selection
        selectedAssetID = primary
        selectionAnchorID = primary
        filmAnalysis = selectedAsset?.filmAnalysis
        syncActiveDevelopmentPreset()
        saveLibrary()

        let message = (isUndoing ? "已撤销：" : "已重做：") + actionName
        statusMessage = message
        Task { [weak self] in
            guard let self else { return }
            if selectedAssetID != nil {
                await renderSelectedPreview()
            } else {
                clearPreview(message: message)
            }
            await loadThumbnails()
            statusMessage = message
        }
    }
}

// MARK: - Copy and paste development settings

extension LibraryStore {
    var canCopyAdjustments: Bool {
        selectedAsset != nil && selectedSection != .trash
    }

    var canPasteAdjustments: Bool {
        adjustmentClipboard != nil
            && selectedSection != .trash
            && !effectiveSelectionIDs.isEmpty
            && !isBatchRunning
    }

    func copyAdjustments() {
        guard canCopyAdjustments, let asset = selectedAsset else { return }
        adjustmentClipboard = AdjustmentClipboard(
            adjustments: asset.adjustments,
            sourceWasConverted: asset.isConverted,
            sourceFilename: asset.filename
        )
        statusMessage = "已拷贝“\(asset.filename)”的显影设置"
    }

    /// Pastes the copied settings onto every selected frame. `groups` defaults
    /// to the user's last selective-paste choice.
    func pasteAdjustments(groups requested: AdjustmentSyncGroups? = nil) {
        guard canPasteAdjustments, let clipboard = adjustmentClipboard else { return }
        let groups = (requested ?? pasteGroups).intersection(.all)
        guard !groups.isEmpty else { return }
        let ids = effectiveSelectionIDs
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        isShowingOriginal = false
        guard registerUndo(ids.count > 1 ? "粘贴显影设置到 \(ids.count) 张" : "粘贴显影设置") else { return }

        // Orientation and border-only pastes must not silently develop a
        // negative; any look group from a developed source does.
        let developsTarget = clipboard.sourceWasConverted
            && !groups.isSubset(of: [.orientation, .sprocketBorder, .crop, .healSpots])
        var source = clipboard.adjustments
        if groups.contains(.colorLook), source.removeUnavailableColorLook(in: customColorLooks) {
            showingError = "“\(clipboard.sourceFilename)”的显影设置引用的 LUT 不在此图库中，已按无 LUT 套用"
        }
        for id in ids {
            mutateAsset(id) { asset in
                let previousMethod = asset.adjustments.resolvedNegativeConversionMethod
                let previousCalibration = asset.adjustments.densityCalibration
                asset.adjustments = asset.adjustments.pasting(source, groups: groups)
                if asset.adjustments.resolvedNegativeConversionMethod != previousMethod
                    || asset.adjustments.densityCalibration != previousCalibration {
                    asset.filmAnalysis?.densityStatistics = nil
                }
                if developsTarget { asset.isConverted = true }
                asset.isEdited = true
            }
        }
        if let selectedAsset {
            filmAnalysis = selectedAsset.filmAnalysis ?? filmAnalysis
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: "已粘贴“\(clipboard.sourceFilename)”的显影设置")
    }

    func pasteAdjustmentsSelectively() {
        guard canPasteAdjustments else { return }
        isShowingSelectivePaste = true
    }
}

// MARK: - Flags, labels and keyboard navigation

extension LibraryStore {
    var selectionIsFavorite: Bool {
        let assets = selectedAssets
        return !assets.isEmpty && assets.allSatisfy(\.isFavorite)
    }

    var selectionColorLabel: FilmColorLabel? {
        let labels = Set(selectedAssets.map { FilmColorLabel(storedValue: $0.colorLabel) })
        return labels.count == 1 ? labels.first : nil
    }

    func toggleFavoriteForSelection() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let makeFavorite = !selectionIsFavorite
        registerMarksUndo(makeFavorite ? "收藏" : "取消收藏", ids: ids)
        for id in ids {
            mutateAsset(id) { $0.isFavorite = makeFavorite }
        }
        saveLibrary()
        statusMessage = makeFavorite ? "已收藏 \(ids.count) 张" : "已取消收藏 \(ids.count) 张"
    }

    /// Applies a color label to the selection; applying the label every
    /// selected frame already has clears it, like Finder tags.
    func setColorLabel(_ label: FilmColorLabel) {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        let target: FilmColorLabel = selectionColorLabel == label && label != .none ? .none : label
        registerMarksUndo(target == .none ? "清除色标" : "色标：\(target.title)", ids: ids)
        for id in ids {
            mutateAsset(id) { $0.colorLabel = target.rawValue }
        }
        saveLibrary()
        statusMessage = target == .none ? "已清除色标" : "已标记为\(target.title)"
    }

    /// The visible photo after the primary selection. Culling captures it
    /// before marking, since a mark can re-sort or filter the photo away.
    var nextVisibleAssetID: FilmAsset.ID? {
        let visible = filteredAssets
        guard let id = selectedAssetID,
              let index = visible.firstIndex(where: { $0.id == id }),
              index + 1 < visible.count
        else { return nil }
        return visible[index + 1].id
    }

    /// Moves the primary selection through the visible photos.
    func selectAdjacentAsset(offset: Int, extendingSelection: Bool = false) async {
        let visible = filteredAssets
        guard !visible.isEmpty else { return }
        let currentIndex = selectedAssetID.flatMap { id in visible.firstIndex(where: { $0.id == id }) }
        let targetIndex: Int
        if let currentIndex {
            targetIndex = min(visible.count - 1, max(0, currentIndex + offset))
            guard targetIndex != currentIndex else { return }
        } else {
            targetIndex = offset >= 0 ? 0 : visible.count - 1
        }
        await selectAsset(visible[targetIndex].id, mode: extendingSelection ? .range : .single)
    }

    func selectBoundaryAsset(last: Bool) async {
        let visible = filteredAssets
        guard let target = last ? visible.last : visible.first else { return }
        await selectAsset(target.id)
    }

    var hasPreviousAsset: Bool {
        guard let first = filteredAssets.first else { return false }
        return selectedAssetID != first.id
    }

    var hasNextAsset: Bool {
        guard let last = filteredAssets.last else { return false }
        return selectedAssetID != last.id
    }

    func clearLibraryFilter() {
        libraryFilter = LibraryFilter()
    }
}

// MARK: - Preferences

extension LibraryStore {
    /// Re-renders the large preview after the preview-quality preference changes.
    func previewQualityDidChange() {
        guard selectedAsset != nil else { return }
        Task { await renderSelectedPreview() }
    }

    var libraryFolderURL: URL {
        storage.library.deletingLastPathComponent()
    }
}

// MARK: - Dock feedback

extension LibraryStore {
    /// Shows queued, running and failed exports on the Dock icon so progress
    /// stays visible while JNL is in the background.
    fileprivate func updateDockBadge() {
        guard let app = NSApp as NSApplication? else { return }
        let attention = pendingExportCount + failedExportCount
        let label = attention > 0 ? "\(attention)" : nil
        if app.dockTile.badgeLabel != label {
            app.dockTile.badgeLabel = label
        }
    }

    fileprivate func requestAttentionIfInactive() {
        guard let app = NSApp as NSApplication?, !app.isActive else { return }
        app.requestUserAttention(.informationalRequest)
    }
}

// MARK: - Whole-roll actions

extension LibraryStore {
    /// Opens the roll, selects every visible photo and starts batch conversion.
    func convertRoll(_ id: UUID) async {
        guard !isBatchRunning else { return }
        clearLibraryFilter()
        await selectRoll(id)
        // The user may have opened another roll while this one loaded; the
        // action then no longer applies to what is on screen.
        guard isShowingRoll(id) else { return }
        selectAllVisible()
        startBatchConversion()
    }

    private func isShowingRoll(_ id: UUID) -> Bool {
        selectedSection == .roll && selectedRollID == id
    }

    /// Opens the roll, selects its developed, online photos and shows export
    /// settings. Undeveloped or offline frames are skipped and reported.
    func exportRoll(_ id: UUID) async {
        clearLibraryFilter()
        await selectRoll(id)
        guard isShowingRoll(id) else { return }
        let visible = filteredAssets
        let exportable = visible.filter { $0.isConverted && !isSourceMissing($0) }
        guard let first = exportable.first else {
            showingError = "这卷胶片还没有可导出的照片。请先批量去色罩，并确认原片在线。"
            return
        }
        await selectAsset(first.id)
        guard isShowingRoll(id) else { return }
        selectedAssetIDs = Set(exportable.map(\.id))
        let skipped = visible.count - exportable.count
        exportSelection()
        if skipped > 0 {
            statusMessage = "将导出 \(exportable.count) 张，已跳过 \(skipped) 张未去色罩或离线的照片"
        }
    }
}

// MARK: - Recovering from an unreadable library

extension LibraryStore {
    /// Loads the backup after keeping a copy of the unreadable file.
    func restoreLibraryFromBackup() {
        guard canRecoverLibrary, let backup = decodableBackup() else { return }
        guard preserveUnreadableLibrary() != nil else {
            showingError = "无法保留原图库文件的副本，已取消恢复以免覆盖它。"
            return
        }
        libraryLoadFailure = nil
        libraryRecoveryInfo = nil
        hasUnsavedReadOnlyChanges = false
        rolls = backup.rolls.filter { !$0.assets.isEmpty }
        writeLibrary()
        undoManager?.removeAllActions()
        Task { [weak self] in
            guard let self, let first = rolls.first?.id else { return }
            await selectRoll(first)
            statusMessage = "已从 \(backup.date.formatted(date: .abbreviated, time: .shortened)) 的备份恢复图库"
            let rowFix = await remeasureSamplesAfterFlatFieldRowFix()
            if backup.upgradedFlatFieldRows { announceFlatFieldRowFix(rowFix) }
        }
    }

    /// Starts an empty catalog after keeping a copy of the unreadable file.
    func startNewLibraryAfterLoadFailure() {
        guard canRecoverLibrary else { return }
        guard let preserved = preserveUnreadableLibrary() else {
            showingError = "无法保留原图库文件的副本，图库保持只读以免覆盖它。"
            return
        }
        libraryLoadFailure = nil
        libraryRecoveryInfo = nil
        hasUnsavedReadOnlyChanges = false
        // Persist now (including anything imported while read-only) so the
        // unreadable file is replaced and the alert does not return.
        writeLibrary()
        statusMessage = "已开始新的图库，原文件保留为“\(preserved.lastPathComponent)”"
    }

    /// Leaves the unreadable file untouched; edits this session are not saved.
    func keepLibraryReadOnly() {
        libraryLoadFailure = nil
        statusMessage = "图库只读：本次修改不会保存，原文件保持不变"
    }

    /// Reopens the recovery choices from the read-only banner or File menu.
    func presentLibraryRecovery() {
        guard canRecoverLibrary else { return }
        libraryLoadFailure = libraryRecoveryInfo
    }
}

// MARK: - Tolerant comparisons for drag gestures

private func nearlyEqual(_ lhs: Double, _ rhs: Double) -> Bool {
    abs(lhs - rhs) <= 1e-7
}

private extension NormalizedRect {
    func isApproximatelyEqual(to other: NormalizedRect) -> Bool {
        nearlyEqual(x, other.x) && nearlyEqual(y, other.y)
            && nearlyEqual(width, other.width) && nearlyEqual(height, other.height)
    }
}

private extension RadialLocalAdjustment {
    /// Geometry within float round-trip noise; tone and identity exact.
    func isApproximatelyEqual(to other: RadialLocalAdjustment) -> Bool {
        id == other.id && name == other.name && isEnabled == other.isEnabled && tone == other.tone
            && nearlyEqual(mask.center.x, other.mask.center.x)
            && nearlyEqual(mask.center.y, other.mask.center.y)
            && nearlyEqual(mask.radiusX, other.mask.radiusX)
            && nearlyEqual(mask.radiusY, other.mask.radiusY)
            && nearlyEqual(mask.feather, other.mask.feather)
    }
}

// MARK: - Sharper zoom

extension LibraryStore {
    static let detailPreviewLimit = RenderedDetailRegion.baseLimit

    var detailPixelSize: CGSize {
        guard let asset = selectedAsset else { return .zero }
        let variant = previewRenderVariant(of: asset).asset
        var tags = metadata
        // Metadata is for the edited photo even during original comparison.
        if FrameOrientation(asset.adjustments).quarterTurns % 2 != FrameOrientation(variant.adjustments).quarterTurns % 2 {
            let width = tags.orientedPixelWidth
            tags.orientedPixelWidth = tags.orientedPixelHeight
            tags.orientedPixelHeight = width
        }
        return ImagePipeline.detailPixelSize(metadata: tags, asset: variant)
    }

    var canRequestDetail: Bool {
        (!isSpatialEditing || spatialEditingMode == .healSpots) && !isEditingFilmAperture
    }

    func acceptsDetail(_ input: DetailRenderInput) -> Bool {
        canRequestDetail && previewImage === input.preview && selectedAssetID == input.selected.id
            && selectedAsset == input.selected && isShowingOriginal == input.original
            && detailFingerprint == thumbnailFingerprint(for: input.selected)
    }

    /// Pan requests can share an in-flight base even when they need different regions.
    func requestDetailPreview(targetLongEdge: CGFloat, visibleRect: CGRect = .zero) {
        guard let asset = selectedAsset, previewShowsSelectedPhoto,
              let preview = previewImage, preview !== supersededPreview,
              renderedPreviewGeometry.isOriginal == isShowingOriginal,
              isShowingOriginal || !previewAnalysisIsTemporary,
              !isSourceMissing(asset), canRequestDetail
        else { return }
        let nativeSize = detailPixelSize
        let native = max(nativeSize.width, nativeSize.height)
        var target = min(Self.detailPreviewLimit, (targetLongEdge / 256).rounded(.up) * 256)
        if native > 0 { target = min(target, native) }
        let base = max(preview.size.width, preview.size.height)
        let needsRegion = min(targetLongEdge, native) > Self.detailPreviewLimit && !visibleRect.isEmpty
        // At actual pixels even a small remaining gap (e.g. 3600 → 4000) matters.
        guard needsRegion || target > base * 1.15 || (native > base && target == native) else {
            clearDetailRegion()
            return
        }
        let renderAsset = previewRenderVariant(of: asset).asset
        let input = DetailRenderInput(
            preview: preview, selected: asset, original: isShowingOriginal,
            asset: renderAsset, look: colorLook(for: renderAsset),
            flat: isShowingOriginal ? nil : flatFieldProfile(for: asset),
            reference: isShowingOriginal ? nil : renderedRollDensityReference(for: asset)
        )
        detailFingerprint = thumbnailFingerprint(for: asset)
        if detailPreviewLongEdge < target {
            requestDetailBase(input, target: target)
        }
        if needsRegion {
            requestDetailRegion(input, visible: visibleRect, target: targetLongEdge, nativeSize: nativeSize)
        } else {
            clearDetailRegion()
        }
    }

    private func requestDetailBase(_ input: DetailRenderInput, target: CGFloat) {
        detailPreviewTask?.cancel()
        detailPreviewGeneration &+= 1
        let generation = detailPreviewGeneration
        detailPreviewLongEdge = target
        detailPreviewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if generation == detailPreviewGeneration {
                    detailPreviewTask = nil
                    let size = detailPreviewImage?.size ?? .zero
                    detailPreviewLongEdge = max(size.width, size.height)
                }
            }
            do {
                let image = try await detailPipeline.detailPreview(
                    for: input.asset, colorLook: input.look, flatFieldProfile: input.flat,
                    rollDensityReference: input.reference, maxDimension: target, allowFallback: false
                )
                guard !Task.isCancelled, generation == detailPreviewGeneration, acceptsDetail(input) else { return }
                detailPreviewImage = NSImage(cgImage: image, size: .zero)
            } catch {
                // The regular preview stays visible; nothing to report.
            }
        }
    }

    // A LUT or flat-field change can precede the next preview by a thumbnail pass.
    private func invalidateChangedDetail() {
        guard let detailFingerprint, let asset = selectedAsset,
              detailFingerprint != thumbnailFingerprint(for: asset) else { return }
        supersedeDetailPreview()
    }

    private func supersedeDetailPreview() {
        supersededPreview = previewImage
        clearDetailPreview()
    }

    func clearDetailPreview() {
        clearDetailRegion()
        detailFingerprint = nil
        detailPreviewTask?.cancel()
        detailPreviewTask = nil
        detailPreviewGeneration &+= 1
        detailPreviewLongEdge = 0
        if detailPreviewImage != nil { detailPreviewImage = nil }
    }
}

// MARK: - Field-scoped undo for culling marks

/// Rating, color label and favorite of one photo. Batch conversion never
/// writes these, so their undo can be scoped to just these fields and stays
/// safe — and allowed — while a batch is running.
private struct AssetMarks: Sendable, Equatable {
    var rating: Int
    var colorLabel: Int
    var isFavorite: Bool

    init(_ asset: FilmAsset) {
        rating = asset.rating
        colorLabel = asset.colorLabel
        isFavorite = asset.isFavorite
    }
}

extension LibraryStore {
    fileprivate func registerMarksUndo(_ actionName: String, ids: Set<UUID>) {
        guard !isApplyingUndoSnapshot, let undoManager else { return }
        lastUndoCoalescingKey = nil
        let before = currentMarks(for: ids)
        undoManager.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.applyMarks(before, actionName: actionName)
            }
        }
        undoManager.setActionName(actionName)
    }

    private func currentMarks(for ids: Set<UUID>) -> [UUID: AssetMarks] {
        var marks: [UUID: AssetMarks] = [:]
        for id in ids {
            if let asset = asset(withID: id) { marks[id] = AssetMarks(asset) }
        }
        return marks
    }

    private func applyMarks(_ marks: [UUID: AssetMarks], actionName: String) {
        let isUndoing = undoManager?.isUndoing == true
        let current = currentMarks(for: Set(marks.keys))
        undoManager?.registerUndo(withTarget: self) { store in
            MainActor.assumeIsolated {
                store.applyMarks(current, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
        lastUndoCoalescingKey = nil
        for (id, value) in marks {
            mutateAsset(id) { asset in
                asset.rating = value.rating
                asset.colorLabel = value.colorLabel
                asset.isFavorite = value.isFavorite
            }
        }
        saveLibrary()
        statusMessage = (isUndoing ? "已撤销：" : "已重做：") + actionName
    }
}

// MARK: - Straightening

extension LibraryStore {
    func setStraighten(_ degrees: Double) {
        let value = StraightenGeometry.clampedDegrees(degrees)
        let rounded = (value * 10).rounded() / 10
        updateAdjustment(\.straightenDegrees, rounded == 0 ? nil : rounded, actionName: "拉直")
    }

    /// Lets the user draw along a horizon or vertical edge on the preview.
    func beginStraightenLine() {
        guard selectedAsset != nil, selectedSection != .trash, previewImage != nil else { return }
        guard !refuseDuringBatch("拉直") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .straightenLine
        statusMessage = "沿地平线或垂直边缘拖一条线，松开即拉直"
    }

    /// Applies the angle that makes the drawn line level (or plumb). `dx`/`dy`
    /// are the line's extent on the displayed preview, y pointing down.
    func applyStraightenLine(dx: Double, dy: Double) {
        guard spatialEditingMode == .straightenLine, selectedAsset != nil else { return }
        spatialEditingMode = .none
        // The line was drawn on the preview as rendered; correct relative to
        // that, never to a stored angle that is not yet on screen.
        guard !renderedPreviewGeometry.isOriginal else {
            statusMessage = "预览尚未更新，请再画一次"
            return
        }
        guard hypot(dx, dy) >= 12,
              let degrees = StraightenGeometry.levelingDegrees(
                currentDegrees: renderedPreviewGeometry.straightenDegrees,
                dx: dx,
                dy: dy
              )
        else {
            statusMessage = "线段太短，未拉直"
            return
        }
        setStraighten(degrees)
        statusMessage = String(format: "已拉直 %+.1f°", (degrees * 10).rounded() / 10)
    }
}

extension LibraryStore {
    /// Re-renders when the on-screen preview's geometry no longer matches
    /// the current mode (original view, aperture editing or straightening).
    fileprivate func refreshPreviewIfGeometryStale() {
        guard previewImage != nil, let asset = selectedAsset else { return }
        let variant = previewRenderVariant(of: asset)
        let expected = PreviewRenderGeometry(
            isOriginal: isShowingOriginal,
            adjustments: isShowingOriginal ? nil : variant.asset.adjustments,
            isCropFrame: variant.isCropFrame
        )
        if !renderedPreviewGeometry.hasSameLayout(as: expected) { schedulePreviewRender() }
    }

    /// What the preview renders for the current mode: the original, the
    /// level frame while editing aperture edges, or the whole aperture-only
    /// picture while editing the crop.
    fileprivate func previewRenderVariant(of asset: FilmAsset) -> (asset: FilmAsset, isCropFrame: Bool) {
        if isShowingOriginal {
            var original = asset
            original.isConverted = false
            original.adjustments = .neutral
            if let index = location(of: asset.id)?.roll {
                original.resetOrientation(for: rolls[index].resolvedRAWOrientationPolicy)
            }
            return (original, false)
        }
        if isEditingFilmAperture {
            // Aperture edges are edited on the unwarped, level, unmasked frame.
            var level = asset
            level.adjustments.straightenDegrees = nil
            level.adjustments.keystoneVertical = nil
            level.adjustments.keystoneHorizontal = nil
            level.adjustments.crop = nil
            return (level, false)
        }
        if spatialEditingMode == .crop {
            var frame = asset
            frame.adjustments.crop = nil
            if frame.isConverted { frame.adjustments.preserveSprockets = false }
            return (frame, true)
        }
        return (asset, false)
    }
}

// MARK: - Export naming and metadata

extension LibraryStore {
    /// Token values for `ExportFilenameTemplate`; `seq` is the photo's
    /// position in this export batch.
    func exportTemplateValues(for asset: FilmAsset, sequence: Int, date: Date) -> [String: String] {
        let roll = location(of: asset.id).map { rolls[$0.roll] }
        return [
            "name": asset.filenameStem,
            "roll": roll?.name ?? "",
            "stock": roll?.filmStock ?? "",
            "seq": String(format: "%03d", sequence),
            "date": Self.exportDateFormatter.string(from: date),
            "rating": String(asset.rating)
        ]
    }

    /// Gregorian digits regardless of the user's calendar and locale.
    private static let exportDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    func exportBaseName(for asset: FilmAsset, sequence: Int, date: Date, recipe: ExportRecipe) -> String {
        guard let template = recipe.normalized.filenameTemplate else { return asset.filenameStem }
        return ExportFilenameTemplate.render(
            template,
            values: exportTemplateValues(for: asset, sequence: sequence, date: date)
        )
    }

    /// First filename the current recipe would produce, for the export sheet.
    var exportFilenamePreview: String {
        let recipe = exportRecipe.normalized
        guard let asset = exportDraftAssets.first ?? selectedAsset else { return "" }
        return exportBaseName(for: asset, sequence: 1, date: .now, recipe: recipe)
            + recipe.filenameSuffix + "." + recipe.fileExtension
    }

    fileprivate func exportMetadata(for asset: FilmAsset) -> ExportMetadata {
        let roll = location(of: asset.id).map { rolls[$0.roll] }
        return ExportMetadata(
            title: asset.filenameStem,
            rating: asset.rating,
            colorLabel: asset.colorLabel,
            filmStock: roll?.filmStock,
            rollName: roll?.name
        )
    }
}

// MARK: - Keystone

extension LibraryStore {
    func setKeystoneVertical(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        updateAdjustment(\.keystoneVertical, rounded == 0 ? nil : rounded, actionName: "垂直梯形校正")
    }

    func setKeystoneHorizontal(_ value: Double) {
        let rounded = (GeometryCorrection.clampedKeystone(value) * 100).rounded() / 100
        updateAdjustment(\.keystoneHorizontal, rounded == 0 ? nil : rounded, actionName: "水平梯形校正")
    }

    /// Clears straightening and keystone together.
    func resetGeometryCorrection() {
        guard let asset = selectedAsset, asset.adjustments.hasGeometryCorrection else { return }
        guard registerUndo("清除几何校正") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.straightenDegrees = nil
            asset.adjustments.keystoneVertical = nil
            asset.adjustments.keystoneHorizontal = nil
            asset.isEdited = true
        }
        schedulePreviewRender()
        statusMessage = "已清除拉直与梯形校正"
    }
}

// MARK: - ColorChecker calibration

extension LibraryStore {
    /// A centered placement that roughly matches a chart filling a third of
    /// the frame; the user drags each handle onto its patch.
    static let defaultColorCheckerCorners = [
        NormalizedPoint(x: 0.30, y: 0.32),
        NormalizedPoint(x: 0.70, y: 0.32),
        NormalizedPoint(x: 0.70, y: 0.66),
        NormalizedPoint(x: 0.30, y: 0.66)
    ]

    var canCalibrateColorChecker: Bool {
        guard let asset = selectedAsset else { return false }
        return asset.isConverted
            && asset.adjustments.resolvedNegativeConversionMethod == .densityV1
            && selectedSection != .trash
            && previewImage != nil
            && !isCalibratingColorChecker
    }

    func beginColorCheckerCalibration() {
        guard canCalibrateColorChecker else { return }
        guard !refuseDuringBatch("色卡校准") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        selectedLocalAdjustmentID = nil
        if colorCheckerCorners.count != 4 {
            colorCheckerCorners = Self.defaultColorCheckerCorners
        }
        spatialEditingMode = .colorChecker
        statusMessage = "把四个角对准色卡 1、6、24、19 号色块中心，然后点“校准”"
    }

    /// Turns the handle assignment by a quarter, for charts photographed
    /// sideways or upside down.
    func rotateColorCheckerCorners() {
        guard colorCheckerCorners.count == 4 else { return }
        let corners = colorCheckerCorners
        colorCheckerCorners = [corners[3], corners[0], corners[1], corners[2]]
    }

    /// Samples the 24 patches under the handles from the linear scan and
    /// stores the fitted calibration on the selected frame.
    func applyColorCheckerCalibration() {
        guard spatialEditingMode == .colorChecker,
              previewShowsSelectedPhoto,
              let asset = selectedAsset,
              colorCheckerCorners.count == 4,
              !isCalibratingColorChecker else { return }
        let displayCenters = ColorChecker.patchCenters(corners: colorCheckerCorners)
        guard displayCenters.allSatisfy({ (0...1).contains($0.x) && (0...1).contains($0.y) }) else {
            showingError = "有色块超出了画面，请把四个角都放在画面内对应色块的中心"
            return
        }
        let mapper = previewCoordinateMapper
        let sourceCenters = displayCenters.map { mapper.sourcePoint(forDisplayPoint: $0) }
        let flatField = flatFieldProfile(for: asset)
        let flatFieldRevision = flatField?.effectiveRenderRevision
        guard previewMissingStep == nil, let source = previewAnalysisSource,
              let analysis = filmAnalysis, analysis.densityStatistics != nil,
              analysis.sourceFlatFieldRevision == flatFieldRevision else {
            showingError = ImagePipelineError.colorCheckerPreviewChanged.localizedDescription
            return
        }
        guard let anchors = colorChartAnchors(for: asset, analysis: analysis) else {
            showingError = Self.colorCheckerMessage(for: ColorCheckerCalibrationError.invalidSamples)
            return
        }
        let grade = asset.adjustments.gamma
        colorCheckerTask?.cancel()
        colorCheckerGeneration &+= 1
        let generation = colorCheckerGeneration
        isCalibratingColorChecker = true
        statusMessage = "正在读取色卡 24 个色块…"
        let pipeline = pipeline
        colorCheckerTask = Task { [weak self] in
            do {
                let sampled = try await pipeline.sampleLinearPatches(
                    for: asset,
                    at: sourceCenters,
                    matching: source,
                    flatFieldProfile: flatField
                )
                guard sampled.flatFieldRevision == analysis.sourceFlatFieldRevision else {
                    throw ImagePipelineError.colorCheckerPreviewChanged
                }
                // About a thousand renders of 24 patches: keep it off the
                // main actor.
                let result = try await Task.detached(priority: .userInitiated) {
                    try ColorCheckerCalibrator.solve(
                        patchSignals: sampled.samples,
                        base: anchors.baseLinear,
                        dense: anchors.denseLinear,
                        grade: grade,
                        sourceAssetID: asset.id
                    )
                }.value
                guard let self, generation == colorCheckerGeneration else { return }
                isCalibratingColorChecker = false
                guard !Task.isCancelled,
                      spatialEditingMode == .colorChecker,
                      selectedAssetID == asset.id, let current = selectedAsset
                else { return }
                guard previewAnalysisSource == source, PreviewSourceIdentity(current) == source,
                      previewMissingStep == nil, filmAnalysis == analysis,
                      flatFieldProfile(for: current)?.effectiveRenderRevision == sampled.flatFieldRevision else {
                    throw ImagePipelineError.colorCheckerPreviewChanged
                }
                storeColorChart(result, for: asset.id)
                spatialEditingMode = .none
            } catch {
                guard let self, generation == colorCheckerGeneration else { return }
                isCalibratingColorChecker = false
                guard !(error is CancellationError), !Task.isCancelled, selectedAssetID == asset.id,
                      selectedAsset?.url == asset.url else { return }
                showingError = Self.colorCheckerMessage(for: error)
                statusMessage = "色卡校准未应用"
            }
        }
    }

    /// The Dmin/Dmax anchors a chart is fitted against: the frame's own,
    /// ignoring any existing chart calibration.
    private func colorChartAnchors(for asset: FilmAsset, analysis: FilmAnalysis) -> DensityDevelopmentProfile? {
        guard analysis.sourceFlatFieldRevision == flatFieldProfile(for: asset)?.effectiveRenderRevision else { return nil }
        let anchors = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: asset.adjustments.densityCalibration?.settingColorChart(
                matrix: nil, channelSlope: nil, strength: nil, fit: nil
            ),
            sourceFlatFieldRevision: analysis.sourceFlatFieldRevision,
            rollReference: rollDensityReference(for: asset)
        )
        return anchors.isValid ? anchors : nil
    }

    /// Solves and stores the calibration for `id` from 24 linear samples in
    /// chart order. Dmin/Dmax stay automatic or manual as they were.
    func applyColorCheckerSamples(_ samples: [RGBValue], to id: FilmAsset.ID) throws {
        guard let asset = asset(withID: id),
              let analysis = (id == selectedAssetID ? filmAnalysis : nil) ?? asset.filmAnalysis,
              let anchors = colorChartAnchors(for: asset, analysis: analysis) else {
            throw ColorCheckerCalibrationError.invalidSamples
        }
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: samples,
            base: anchors.baseLinear,
            dense: anchors.denseLinear,
            grade: asset.adjustments.gamma,
            sourceAssetID: id
        )
        storeColorChart(result, for: id)
    }

    private func storeColorChart(_ result: ColorCheckerCalibrator.Result, for id: FilmAsset.ID) {
        guard registerUndo("色卡校准") else { return }
        mutateAsset(id) { stored in
            stored.adjustments.negativeConversionMethod = .densityV1
            stored.adjustments.densityCalibration = (stored.adjustments.densityCalibration ?? DensityCalibration())
                .settingColorChart(
                    matrix: result.matrix,
                    channelSlope: result.channelSlope,
                    strength: 1,
                    fit: result.fit
                )
            stored.isEdited = true
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        schedulePreviewRender()
        statusMessage = String(
            format: "色卡校准完成：平均色差 ΔE %.1f → %.1f",
            result.fit.uncalibratedMeanDeltaE,
            result.fit.meanDeltaE
        )
    }

    func setColorChartStrength(_ value: Double) {
        guard let calibration = selectedAsset?.adjustments.densityCalibration,
              calibration.hasColorChartCalibration else { return }
        let rounded = (min(1, max(0, value.isFinite ? value : 1)) * 100).rounded() / 100
        updateAdjustment(
            \.densityCalibration,
            calibration.settingColorChart(
                matrix: calibration.crosstalkMatrix,
                channelSlope: calibration.channelSlope,
                strength: rounded,
                fit: calibration.colorChart
            ),
            actionName: "色卡校准强度"
        )
    }

    func clearColorChartCalibration() {
        guard let asset = selectedAsset,
              let calibration = asset.adjustments.densityCalibration,
              calibration.hasColorChartCalibration else { return }
        guard registerUndo("清除色卡校准") else { return }
        let cleared = calibration.settingColorChart(matrix: nil, channelSlope: nil, strength: nil, fit: nil)
        mutateSelectedAsset { stored in
            stored.adjustments.densityCalibration = cleared.isEmpty ? nil : cleared
            stored.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        statusMessage = "已清除色卡校准"
    }

    /// Copies only the chart calibration to every frame of the roll; each
    /// frame keeps its own Dmin/Dmax references.
    func synchronizeColorChartToCurrentRoll() {
        guard let source = selectedAsset,
              let calibration = source.adjustments.densityCalibration,
              calibration.hasColorChartCalibration,
              let rollIndex = rolls.firstIndex(where: { $0.assets.contains(where: { $0.id == source.id }) })
        else { return }
        let ids = rolls[rollIndex].assets.map(\.id).filter { $0 != source.id }
        guard !ids.isEmpty, registerUndo("同步色卡校准到整卷") else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.negativeConversionMethod = .densityV1
                asset.adjustments.densityCalibration = (asset.adjustments.densityCalibration ?? DensityCalibration())
                    .settingColorChart(
                        matrix: calibration.crosstalkMatrix,
                        channelSlope: calibration.channelSlope,
                        strength: calibration.crosstalkStrength,
                        fit: calibration.colorChart
                    )
                asset.isEdited = true
            }
        }
        saveLibrary()
        Task { [weak self] in await self?.loadThumbnails() }
        statusMessage = "已将色卡校准同步到本卷 \(ids.count + 1) 张（同一胶片、灯源与相机）"
    }

    static func colorCheckerMessage(for error: Error) -> String {
        switch error as? ColorCheckerCalibrationError {
        case .invalidSamples:
            return "色块读数无效：请确认照片已去色罩、色卡完整位于画面内"
        case .grayRampReversed:
            return "白色与黑色色块对调了：请把 19 号角放在白色块、24 号角放在黑色块上"
        case .grayRampNotMonotonic:
            return "灰阶色块读数不连续：四个角可能没有对准色块中心，或色卡方向不对（可点旋转按钮）"
        case .insufficientContrast:
            return "色卡反差太低，无法校准：请检查该帧是否严重过曝或欠曝"
        case .poorFit:
            return "校准没有改善色彩：请检查四个角是否对准、色卡是否被遮挡或反光"
        case nil:
            return error.localizedDescription
        }
    }
}

// MARK: - Dust and scratch removal

extension LibraryStore {
    static let healBrushRadiusDefaultsKey = "JNLHealBrushRadius"
    static let dustSensitivityDefaultsKey = "JNLDustSensitivity"

    static var storedHealBrushRadius: Double {
        let stored = AppDefaults.store.double(forKey: healBrushRadiusDefaultsKey)
        return stored > 0 ? HealSpot.clampedRadius(stored) : HealSpot.defaultRadius
    }

    static var storedDustSensitivity: Double {
        guard AppDefaults.store.object(forKey: dustSensitivityDefaultsKey) != nil else { return 0.5 }
        return min(1, max(0, AppDefaults.store.double(forKey: dustSensitivityDefaultsKey)))
    }

    var selectedHealSpot: HealSpot? {
        guard let selectedHealSpotID else { return nil }
        return selectedAsset?.adjustments.resolvedHealSpots.first { $0.id == selectedHealSpotID }
    }

    var canEditHealSpots: Bool {
        guard let asset = selectedAsset else { return false }
        return selectedSection != .trash && !isSourceMissing(asset) && previewImage != nil
    }

    /// Spots that can be repaired inside: the picture aperture of a
    /// converted frame, otherwise the whole scan.
    private var healSourceArea: NormalizedRect? {
        selectedAsset?.isConverted == true ? effectiveFilmAperture : nil
    }

    func beginHealSpotEditing() {
        guard canEditHealSpots, !refuseDuringBatch("除尘") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .healSpots
        refreshPreviewIfGeometryStale()
        statusMessage = "点按灰尘或拖动涂抹划痕；拖动取样圈可手动选源"
    }

    func toggleHealSpotEditing() {
        if spatialEditingMode == .healSpots {
            finishSpatialEditing()
        } else {
            beginHealSpotEditing()
        }
    }

    /// Adds a spot (one point) or brush stroke (several points, source
    /// coordinates) and picks its source from the surroundings.
    func addHealSpot(points: [NormalizedPoint]) {
        guard spatialEditingMode == .healSpots, previewShowsSelectedPhoto,
              let asset = selectedAsset, !points.isEmpty else { return }
        guard asset.adjustments.resolvedHealSpots.count + pendingHealSpots.count < HealSpot.maximumCount else {
            statusMessage = "每张最多 \(HealSpot.maximumCount) 处除尘"
            return
        }
        var spot = HealSpot(
            points: Self.thinnedStroke(points),
            radius: healBrushRadius,
            mode: healSpotMode
        )
        spot.source = fallbackHealSource(for: spot)
        pendingHealSpots.append(spot)
        let existing = asset.adjustments.resolvedHealSpots
        let flatField = flatFieldProfile(for: asset)
        let area = healSourceArea
        statusMessage = "正在寻找取样区域…"
        let request = UUID()
        healSourceTasks[request] = Task { [weak self] in
            guard let self else { return }
            defer { healSourceTasks[request] = nil }
            let suggested: NormalizedPoint?
            do {
                suggested = try await pipeline.suggestHealSource(
                    for: asset, spot: spot, otherSpots: existing, flatFieldProfile: flatField, allowedArea: area
                )
                try Task.checkCancellation()
            } catch {
                pendingHealSpots.removeAll { $0.id == spot.id }
                guard !(error is CancellationError), !Task.isCancelled,
                      selectedAssetID == asset.id, selectedAsset?.url == asset.url,
                      selectedAsset?.sourceCrop == asset.sourceCrop else { return }
                statusMessage = "除尘读取失败，请重试"
                return
            }
            // Undo/redo and switching photos clear pending clicks
            // (`cancelDustTasks`); such a click is gone and must not come
            // back, nor register an undo step that would clear Redo.
            guard pendingHealSpots.contains(where: { $0.id == spot.id }) else { return }
            pendingHealSpots.removeAll { $0.id == spot.id }
            // The photo or its source changed meanwhile. Leaving the tool
            // right after a click still keeps that click's repair.
            guard selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  current.url == asset.url,
                  current.sourceCrop == asset.sourceCrop
            else { return }
            if let suggested { spot.source = suggested }
            guard registerUndo(spot.isStroke ? "添加除尘笔刷" : "添加除尘点") else { return }
            mutateAsset(asset.id) { stored in
                var spots = stored.adjustments.resolvedHealSpots
                guard spots.count < HealSpot.maximumCount else { return }
                spots.append(spot)
                stored.adjustments.healSpots = spots
                stored.isEdited = true
            }
            selectedHealSpotID = spot.id
            schedulePreviewRender()
            statusMessage = suggested == nil
                ? "附近没有理想的取样区域，已就近取样；可拖动取样圈调整"
                : "已修复；拖动取样圈可手动更换来源"
        }
    }

    func selectHealSpot(_ id: UUID?) {
        guard let id else {
            selectedHealSpotID = nil
            return
        }
        guard selectedAsset?.adjustments.resolvedHealSpots.contains(where: { $0.id == id }) == true else { return }
        selectedHealSpotID = id
    }

    /// Moves a spot's target; its source keeps the same offset.
    func moveHealSpot(_ id: UUID, anchor: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateHealSpot(id, actionName: "移动除尘点") { spot in
            spot = spot.moved(dx: anchor.x - spot.anchor.x, dy: anchor.y - spot.anchor.y)
        }
    }

    /// Chooses the source by hand.
    func setHealSpotSource(_ id: UUID, source: NormalizedPoint) {
        guard previewShowsSelectedPhoto else { return }
        updateHealSpot(id, actionName: "更换除尘取样") { spot in
            spot.source = source.clamped()
            spot.isSourceManual = true
        }
    }

    func setSelectedHealSpotRadius(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘半径") { $0.radius = HealSpot.clampedRadius(value) }
    }

    func setSelectedHealSpotFeather(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘羽化") { $0.feather = min(1, max(0, value)) }
    }

    func setSelectedHealSpotOpacity(_ value: Double) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: "除尘不透明度") { $0.opacity = min(1, max(0, value)) }
    }

    func setSelectedHealSpotMode(_ mode: HealSpotMode) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: mode == .heal ? "除尘：修复" : "除尘：仿制") { $0.mode = mode }
    }

    /// Picks the selected spot's source automatically again.
    func repickSelectedHealSource() {
        guard let asset = selectedAsset, let spot = selectedHealSpot else { return }
        let others = asset.adjustments.resolvedHealSpots.filter { $0.id != spot.id }
        let flatField = flatFieldProfile(for: asset)
        let area = healSourceArea
        statusMessage = "正在重新寻找取样区域…"
        let request = UUID()
        healSourceTasks[request] = Task { [weak self] in
            guard let self else { return }
            defer { healSourceTasks[request] = nil }
            let suggested: NormalizedPoint?
            do {
                suggested = try await pipeline.suggestHealSource(
                    for: asset, spot: spot, otherSpots: others, flatFieldProfile: flatField, allowedArea: area
                )
            } catch {
                guard !(error is CancellationError), !Task.isCancelled,
                      selectedAssetID == asset.id, selectedAsset?.url == asset.url,
                      selectedAsset?.sourceCrop == asset.sourceCrop, selectedHealSpot == spot else { return }
                statusMessage = "除尘读取失败，请重试"
                return
            }
            guard !Task.isCancelled, selectedAssetID == asset.id,
                  selectedAsset?.url == asset.url, selectedAsset?.sourceCrop == asset.sourceCrop else { return }
            guard let suggested else {
                statusMessage = "附近没有更合适的取样区域"
                return
            }
            // The spot was moved, resized, given a source by hand, undone or
            // deleted while the search ran: the answer is for a spot that
            // no longer exists as asked.
            guard self.asset(withID: asset.id)?.adjustments.resolvedHealSpots
                .first(where: { $0.id == spot.id }) == spot else { return }
            updateHealSpot(spot.id, actionName: "自动选源") { stored in
                stored.source = suggested
                stored.isSourceManual = false
            }
            statusMessage = "已自动更换取样区域"
        }
    }

    func removeSelectedHealSpot() {
        guard let id = selectedHealSpotID, let asset = selectedAsset else { return }
        let spots = asset.adjustments.resolvedHealSpots
        guard let index = spots.firstIndex(where: { $0.id == id }) else { return }
        guard registerUndo("删除除尘点") else { return }
        mutateSelectedAsset { stored in
            var remaining = stored.adjustments.resolvedHealSpots
            remaining.removeAll { $0.id == id }
            stored.adjustments.healSpots = remaining.isEmpty ? nil : remaining
            stored.isEdited = true
        }
        let remaining = selectedAsset?.adjustments.resolvedHealSpots ?? []
        selectedHealSpotID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
        schedulePreviewRender()
        statusMessage = "已删除除尘点"
    }

    /// Removes all spots, or only the detected ones.
    func removeHealSpots(detectedOnly: Bool) {
        guard let asset = selectedAsset else { return }
        let spots = asset.adjustments.resolvedHealSpots
        let remaining = detectedOnly ? spots.filter { !$0.origin.isDetected } : []
        guard remaining.count != spots.count else { return }
        guard registerUndo(detectedOnly ? "清除自动检测的除尘点" : "清除全部除尘点") else { return }
        mutateSelectedAsset { stored in
            stored.adjustments.healSpots = remaining.isEmpty ? nil : remaining
            stored.isEdited = true
        }
        if let selectedHealSpotID, !remaining.contains(where: { $0.id == selectedHealSpotID }) {
            self.selectedHealSpotID = nil
        }
        schedulePreviewRender()
        statusMessage = detectedOnly
            ? "已清除 \(spots.count - remaining.count) 处自动检测的除尘点"
            : "已清除全部除尘点"
    }

    /// Detects dust automatically. With a trustworthy infrared channel the
    /// finds are repaired at once; visible-light finds are proposals to
    /// review and apply.
    func detectDust() {
        guard canEditHealSpots, let asset = selectedAsset, !isDetectingDust else { return }
        guard !refuseDuringBatch("自动除尘") else { return }
        let existing = asset.adjustments.resolvedHealSpots
        guard existing.count < HealSpot.maximumCount else {
            statusMessage = "每张最多 \(HealSpot.maximumCount) 处除尘"
            return
        }
        let flatField = flatFieldProfile(for: asset)
        let area = healSourceArea
        let sensitivity = dustDetectionSensitivity
        let sourceAspect = previewCoordinateMapper.sourceAspect
        isDetectingDust = true
        statusMessage = metadata.mayHaveInfraredChannel ? "正在读取红外通道检测灰尘…" : "正在检测灰尘与划痕…"
        dustDetectionTask?.cancel()
        dustDetectionGeneration &+= 1
        let generation = dustDetectionGeneration
        dustDetectionTask = Task { [weak self] in
            guard let self else { return }
            defer { if generation == dustDetectionGeneration { isDetectingDust = false } }
            do {
                let result = try await pipeline.detectDust(
                    for: asset,
                    flatFieldProfile: flatField,
                    sensitivity: sensitivity,
                    searchArea: area,
                    existing: existing
                )
                #if JNL_STORE_DIAGNOSTICS
                await beforeDustCommit?(result.spots.count)
                #endif
                guard !Task.isCancelled, generation == dustDetectionGeneration else { return }
                guard selectedAssetID == asset.id, let current = self.asset(withID: asset.id),
                      current.url == asset.url, current.sourceCrop == asset.sourceCrop else { return }
                // Spots added or removed meanwhile stay; finds they already
                // cover are skipped.
                let currentSpots = current.adjustments.resolvedHealSpots
                let fresh = result.spots.filter { find in
                    !currentSpots.contains { Self.healSpot($0, covers: find, sourceAspect: sourceAspect) }
                }
                let added = Array(fresh.prefix(max(0, HealSpot.maximumCount - currentSpots.count)))
                guard !added.isEmpty else {
                    statusMessage = result.infraredShowsPicture
                        ? "红外通道显示的是画面本身（黑白银盐胶片），可见光未发现明显灰尘"
                        : result.channel == .infrared ? "红外通道未发现新的灰尘" : "未发现明显灰尘"
                    return
                }
                let actionName = result.channel == .infrared ? "红外除尘" : "检测灰尘候选"
                guard registerUndo(actionName) else { return }
                mutateAsset(asset.id) { stored in
                    stored.adjustments.healSpots = stored.adjustments.resolvedHealSpots + added
                    stored.isEdited = true
                }
                // Show the finds in the heal tool, unless the user picked
                // another tool meanwhile (its sample would be dropped).
                if spatialEditingMode == .none { beginHealSpotEditing() }
                selectedHealSpotID = nil
                schedulePreviewRender()
                if result.channel == .infrared {
                    statusMessage = "红外通道检测并修复了 \(added.count) 处；可逐个检查或删除"
                } else if result.infraredShowsPicture {
                    statusMessage = "红外通道显示的是画面本身（黑白银盐胶片不透红外），已改用可见光检测：\(added.count) 处候选待确认"
                } else {
                    statusMessage = "可见光检测到 \(added.count) 处候选（橙色虚线，尚未修复）；检查后点“应用候选”"
                }
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                guard generation == dustDetectionGeneration, selectedAssetID == asset.id,
                      selectedAsset?.url == asset.url else { return }
                showingError = error.localizedDescription
                statusMessage = "自动除尘失败"
            }
        }
    }

    /// Proposed spots awaiting review on the selected photo.
    var healProposalCount: Int {
        selectedAsset?.adjustments.resolvedHealSpots.filter(\.needsReview).count ?? 0
    }

    /// Applies every proposed spot.
    func acceptHealProposals() {
        guard healProposalCount > 0, registerUndo("应用除尘候选") else { return }
        let count = healProposalCount
        mutateSelectedAsset { asset in
            asset.adjustments.healSpots = asset.adjustments.resolvedHealSpots.map { spot in
                guard spot.needsReview else { return spot }
                var accepted = spot
                accepted.isEnabled = true
                accepted.isPendingReview = false
                return accepted
            }
            asset.isEdited = true
        }
        schedulePreviewRender()
        statusMessage = "已应用 \(count) 处除尘候选"
    }

    /// Discards every proposed spot.
    func discardHealProposals() {
        guard healProposalCount > 0, registerUndo("丢弃除尘候选") else { return }
        let count = healProposalCount
        mutateSelectedAsset { asset in
            let kept = asset.adjustments.resolvedHealSpots.filter { !$0.needsReview }
            asset.adjustments.healSpots = kept.isEmpty ? nil : kept
            asset.isEdited = true
        }
        if let id = selectedHealSpotID, selectedAsset?.adjustments.resolvedHealSpots.contains(where: { $0.id == id }) != true {
            selectedHealSpotID = nil
        }
        schedulePreviewRender()
        statusMessage = "已丢弃 \(count) 处除尘候选"
    }

    /// Applies or withdraws the selected spot (proposals start withdrawn).
    func setSelectedHealSpotEnabled(_ enabled: Bool) {
        guard let id = selectedHealSpotID else { return }
        updateHealSpot(id, actionName: enabled ? "应用除尘点" : "停用除尘点") { spot in
            guard spot.isEnabled != enabled || spot.needsReview else { return }
            spot.isEnabled = enabled
            spot.isPendingReview = false
        }
    }

    /// Whether `spot` already repairs where `find` is, measured in pixels of
    /// a frame whose width / height is `sourceAspect`.
    private static func healSpot(_ spot: HealSpot, covers find: HealSpot, sourceAspect: Double) -> Bool {
        let width = 1_000 * max(1, sourceAspect)
        let height = width / max(0.000_1, sourceAspect)
        let repaired = spot.pixelSpot(imageWidth: Int(width), imageHeight: Int(height))
        let candidate = find.pixelSpot(imageWidth: Int(width), imageHeight: Int(height))
        return candidate.path.allSatisfy { repaired.distance(to: $0) <= repaired.radius }
    }

    func cancelDustTasks() {
        for task in healSourceTasks.values { task.cancel() }
        healSourceTasks.removeAll()
        dustDetectionTask?.cancel()
        dustDetectionTask = nil
        dustDetectionGeneration &+= 1
        isDetectingDust = false
        pendingHealSpots.removeAll()
    }

    /// The [ and ] keys size the brush for new spots (the selected spot
    /// keeps its own radius slider).
    func stepHealBrushRadius(larger: Bool) {
        healBrushRadius = HealSpot.clampedRadius(healBrushRadius * (larger ? 1.25 : 0.8))
    }

    private func updateHealSpot(_ id: UUID, actionName: String, _ mutation: (inout HealSpot) -> Void) {
        guard let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedHealSpots.first(where: { $0.id == id })
        else { return }
        var proposed = current
        mutation(&proposed)
        proposed = proposed.clamped
        guard proposed != current else { return }
        guard registerUndo(actionName, coalescing: "heal|\(selectedAssetID)|\(id)|\(actionName)") else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            var spots = asset.adjustments.resolvedHealSpots
            guard let index = spots.firstIndex(where: { $0.id == id }) else { return }
            spots[index] = proposed
            asset.adjustments.healSpots = spots
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    /// A source beside the target, toward the frame's center, until the
    /// automatic pick (or when none fits).
    private func fallbackHealSource(for spot: HealSpot) -> NormalizedPoint {
        let aspect = previewCoordinateMapper.sourceAspect
        let distance = 2.8 * spot.radius
        // Short side relative to width and height.
        let dx = aspect >= 1 ? distance / aspect : distance
        let dy = aspect >= 1 ? distance : distance * aspect
        let anchor = spot.anchor
        if abs(anchor.x - 0.5) >= abs(anchor.y - 0.5) {
            return NormalizedPoint(x: anchor.x + (anchor.x > 0.5 ? -dx : dx), y: anchor.y).clamped()
        }
        return NormalizedPoint(x: anchor.x, y: anchor.y + (anchor.y > 0.5 ? -dy : dy)).clamped()
    }

    /// Caps a brush stroke at `HealSpot.maximumPathPoints`, keeping its ends.
    static func thinnedStroke(_ points: [NormalizedPoint]) -> [NormalizedPoint] {
        let limit = HealSpot.maximumPathPoints
        guard points.count > limit, let last = points.last else { return points }
        let stride = Double(points.count - 1) / Double(limit - 1)
        return (0..<(limit - 1)).map { points[Int(Double($0) * stride)] } + [last]
    }
}

// MARK: - Crop

extension LibraryStore {
    var canEditCrop: Bool {
        guard let asset = selectedAsset else { return false }
        return asset.isConverted
            && selectedSection != .trash
            && !isSourceMissing(asset)
            && previewImage != nil
            && !isShowingOriginal
    }

    /// Width / height of the picture the crop applies to: the corrected
    /// aperture, as rendered while editing the crop.
    var cropFrameAspect: Double {
        if renderedPreviewGeometry.isCropFrame, let size = previewImage?.size, size.height > 0 {
            return Double(size.width / size.height)
        }
        guard let frame = cropFramePixelSize, frame.height > 0 else { return 1.5 }
        return Double(frame.width / frame.height)
    }

    /// Pixel size of that picture at full resolution, when known: the
    /// aperture of the oriented scan, then the straighten/keystone crop
    /// computed for the aperture's own aspect, as the export renders it.
    var cropFramePixelSize: CGSize? {
        let width = metadata.orientedPixelWidth > 0 ? metadata.orientedPixelWidth : metadata.pixelWidth
        let height = metadata.orientedPixelHeight > 0 ? metadata.orientedPixelHeight : metadata.pixelHeight
        guard width > 0, height > 0 else { return nil }
        let aperture = (selectedAsset?.isConverted == true ? effectiveFilmAperture : nil)
            ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let turns = ((selectedAsset?.adjustments.rotationQuarterTurns ?? 0) % 4 + 4) % 4
        // `metadata` is already oriented; the aperture is in source axes.
        let frameWidth = Double(width) * (turns % 2 == 0 ? aperture.width : aperture.height)
        let frameHeight = Double(height) * (turns % 2 == 0 ? aperture.height : aperture.width)
        guard frameWidth > 0, frameHeight > 0 else { return nil }
        let scale = selectedAsset?.adjustments.geometryCorrection(aspect: frameWidth / frameHeight).cropScale ?? 1
        return CGSize(
            width: (frameWidth * scale).rounded(.down),
            height: (frameHeight * scale).rounded(.down)
        )
    }

    var selectedCropIsEffective: Bool {
        selectedAsset?.adjustments.crop?.isEffective(frameAspect: cropFrameAspect) == true
    }

    func beginCropEditing() {
        guard canEditCrop, !refuseDuringBatch("裁剪") else { return }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isEditingFilmAperture = false
        selectedLocalAdjustmentID = nil
        spatialEditingMode = .crop
        statusMessage = "拖动四角或四边调整，拖动框内移动；⏎ 完成，X 切换横竖"
    }

    func toggleCropEditing() {
        if spatialEditingMode == .crop {
            finishSpatialEditing()
        } else {
            beginCropEditing()
        }
    }

    /// Chooses an aspect-ratio preset and shows the crop for editing.
    func setCropAspect(_ preset: CropAspectPreset) {
        guard canEditCrop else { return }
        let frameAspect = cropFrameAspect
        let updated: FrameCrop
        if let current = selectedAsset?.adjustments.crop {
            // From a free crop, keep the box's own landscape/portrait shape.
            let shape = current.aspect == .free
                ? CropOrientation.matching(aspect: current.rect.width * frameAspect / max(0.000_001, current.rect.height))
                : current.orientation
            updated = current.changing(aspect: preset, orientation: shape, frameAspect: frameAspect)
        } else {
            updated = FrameCrop.maximal(
                aspect: preset,
                orientation: .matching(aspect: frameAspect),
                frameAspect: frameAspect
            )
        }
        applyCrop(updated, actionName: "裁剪比例")
        if spatialEditingMode != .crop { beginCropEditing() }
    }

    func toggleCropOrientation() {
        guard canEditCrop, let crop = selectedAsset?.adjustments.crop,
              crop.aspect != .free, crop.aspect != .square else { return }
        applyCrop(
            crop.changing(orientation: crop.orientation.toggled, frameAspect: cropFrameAspect),
            actionName: "切换裁剪方向"
        )
    }

    /// Live update while dragging the crop on the preview.
    func setCrop(_ crop: FrameCrop) {
        guard spatialEditingMode == .crop, let selectedAssetID else { return }
        applyCrop(crop, actionName: "裁剪", coalescing: "crop|\(selectedAssetID)")
    }

    func resetCrop() {
        guard selectedAsset?.adjustments.crop != nil else { return }
        applyCrop(nil, actionName: "清除裁剪")
        statusMessage = "已清除裁剪"
    }

    private func applyCrop(_ crop: FrameCrop?, actionName: String, coalescing: String? = nil) {
        guard selectedAssetID != nil, selectedAsset?.adjustments.crop != crop else { return }
        guard registerUndo(actionName, coalescing: coalescing) else { return }
        mutateSelectedAsset { asset in
            asset.adjustments.crop = crop
            asset.isEdited = true
        }
        // The crop-editing preview shows the whole picture; only the
        // overlay moves until editing ends.
        if spatialEditingMode == .crop {
            saveLibrary()
        } else {
            schedulePreviewRender()
        }
    }
}

// MARK: - Flat-field maps turned upright

/// What re-measuring after a flat-field map was turned upright achieved.
struct FlatFieldRowFixSummary: Equatable {
    var remeasuredPhotoCount = 0
    var photosNeedingNewSamples = 0
}

extension LibraryStore {
    private enum DensityReferenceKind: CaseIterable {
        case filmBase
        case maximumDensity
    }

    /// The selected photo has a Dmin/Dmax or white-balance sample measured
    /// through its roll's flat-field map before that map was turned upright,
    /// which could not be re-measured. Renders ignore it.
    var flatFieldRowFixNeedsResampling: Bool {
        guard let asset = selectedAsset, let revision = activeFlatFieldRevision else { return false }
        return Self.hasSample(keyedTo: FlatFieldProfile.renderRevision(beforeRowFixOf: revision), in: asset)
    }

    /// Dmin/Dmax and white-balance samples measured through a flat-field map
    /// that loading turned upright (`FlatFieldProfile.upgradedFromMirroredRows`)
    /// are keyed to the map's old revision, so renders ignore them. A sample
    /// that remembers where it was taken is measured again through the
    /// upright map, keeping its point (and the white balance its strength);
    /// Dmin/Dmax copies synced from that frame follow it. Anything else keeps
    /// its old value and the inspector asks for a new sample. Cheap when
    /// there is nothing to do, so it runs on every launch.
    @discardableResult
    func remeasureSamplesAfterFlatFieldRowFix() async -> FlatFieldRowFixSummary {
        var summary = FlatFieldRowFixSummary()
        var changedIDs = Set<UUID>()
        for rollID in rolls.map(\.id) {
            guard let roll = rolls.first(where: { $0.id == rollID }),
                  let profile = roll.flatFieldProfile,
                  let revision = profile.effectiveRenderRevision else { continue }
            let oldRevision = FlatFieldProfile.renderRevision(beforeRowFixOf: revision)
            let assetIDs = roll.assets.filter { Self.hasSample(keyedTo: oldRevision, in: $0) }.map(\.id)
            guard !assetIDs.isEmpty else { continue }

            // Dmin/Dmax taken on the frame itself.
            var remeasured: [String: (old: DensityReference, new: DensityReference)] = [:]
            for assetID in assetIDs {
                for kind in DensityReferenceKind.allCases {
                    guard let asset = asset(withID: assetID), !isSourceMissing(asset),
                          let reference = Self.densityReference(kind, of: asset),
                          reference.sourceFlatFieldRevision == oldRevision,
                          let point = reference.point,
                          reference.sourceAssetID.map({ $0 == assetID }) ?? true,
                          let measured = try? await exportPipeline.sampleDensityReference(
                            for: asset,
                            at: point,
                            flatFieldProfile: profile
                          ),
                          measured.sourceFlatFieldRevision == revision,
                          self.asset(withID: assetID)?.url == asset.url
                    else { continue }
                    let updated = DensityReference(
                        linearRGB: measured.linearRGB,
                        point: point,
                        sourceAssetID: assetID,
                        sourceFlatFieldRevision: revision,
                        sampledAt: reference.sampledAt
                    )
                    guard replaceDensityReference(kind, of: assetID, ifStill: reference, with: updated) else { continue }
                    remeasured["\(assetID)|\(kind)"] = (reference, updated)
                    changedIDs.insert(assetID)
                }
            }
            // Copies synced to the roll (no point) follow their source frame.
            for assetID in assetIDs {
                for kind in DensityReferenceKind.allCases {
                    guard let asset = asset(withID: assetID),
                          let reference = Self.densityReference(kind, of: asset),
                          reference.sourceFlatFieldRevision == oldRevision,
                          reference.point == nil,
                          let source = reference.sourceAssetID,
                          let entry = remeasured["\(source)|\(kind)"],
                          entry.old.linearRGB == reference.linearRGB,
                          replaceDensityReference(kind, of: assetID, ifStill: reference, with: entry.new.withoutSpatialMarker())
                    else { continue }
                    changedIDs.insert(assetID)
                }
            }
            // White balance is read from the developed picture, so after Dmin/Dmax.
            for assetID in assetIDs {
                guard let asset = asset(withID: assetID), asset.isConverted, !isSourceMissing(asset),
                      let balance = asset.adjustments.neutralWhiteBalance,
                      balance.sourceFlatFieldRevision == oldRevision,
                      var measured = try? await exportPipeline.sampleNeutralWhiteBalance(
                        for: asset,
                        at: balance.point,
                        flatFieldProfile: profile,
                        rollDensityReference: renderedRollDensityReference(for: asset),
                        sampleRadius: balance.sampleRadius
                      ),
                      measured.sourceFlatFieldRevision == revision,
                      self.asset(withID: assetID)?.url == asset.url,
                      self.asset(withID: assetID)?.adjustments.neutralWhiteBalance == balance
                else { continue }
                measured.strength = balance.strength
                mutateAsset(assetID) { $0.adjustments.neutralWhiteBalance = measured }
                changedIDs.insert(assetID)
            }
            summary.photosNeedingNewSamples += (rolls.first { $0.id == rollID }?.assets ?? [])
                .filter { Self.hasSample(keyedTo: oldRevision, in: $0) }
                .count
        }
        summary.remeasuredPhotoCount = changedIDs.count
        guard !changedIDs.isEmpty else { return summary }
        saveLibrary()
        if let selectedAssetID, changedIDs.contains(selectedAssetID) { schedulePreviewRender() }
        return summary
    }

    /// Shown once, when loading turned a flat-field map upright.
    private func announceFlatFieldRowFix(_ summary: FlatFieldRowFixSummary) {
        var message = "旧版本生成的平场图上下颠倒，已自动更正。使用这些平场的照片渲染会有变化（更正后才是正确的校正）。"
        if summary.remeasuredPhotoCount > 0 {
            message += "已按更正后的平场重新测量 \(summary.remeasuredPhotoCount) 张照片的 Dmin/Dmax 或区域白平衡取样。"
        }
        if summary.photosNeedingNewSamples > 0 {
            message += "另有 \(summary.photosNeedingNewSamples) 张照片的取样无法自动重测（没有取样位置或原片离线），渲染暂不使用它们，请在检查器中重新取样。"
        }
        showingError = message
    }

    /// Before a queued job renders: samples in its snapshot that were keyed
    /// to its flat-field map's old revision take the library's re-measured
    /// value when it is the same sample. Returns whether any stale sample is
    /// left (it is ignored by the render; the job then warns).
    private func adoptRemeasuredSamples(forJobAt index: Int) -> Bool {
        guard let revision = exportJobs[index].flatFieldProfile?.effectiveRenderRevision else { return false }
        let oldRevision = FlatFieldProfile.renderRevision(beforeRowFixOf: revision)
        var snapshot = exportJobs[index].asset
        guard Self.hasSample(keyedTo: oldRevision, in: snapshot) else { return false }
        let library = asset(withID: snapshot.id)
        for kind in DensityReferenceKind.allCases {
            guard let reference = Self.densityReference(kind, of: snapshot),
                  reference.sourceFlatFieldRevision == oldRevision,
                  let current = library.flatMap({ Self.densityReference(kind, of: $0) }),
                  current.sourceFlatFieldRevision == revision,
                  current.point == reference.point,
                  current.sourceAssetID == reference.sourceAssetID
            else { continue }
            snapshot.adjustments.densityCalibration = Self.setting(kind, to: current, in: snapshot.adjustments.densityCalibration)
        }
        if let balance = snapshot.adjustments.neutralWhiteBalance,
           balance.sourceFlatFieldRevision == oldRevision,
           let current = library?.adjustments.neutralWhiteBalance,
           current.sourceFlatFieldRevision == revision,
           current.point == balance.point {
            snapshot.adjustments.neutralWhiteBalance = current
        }
        exportJobs[index].asset = snapshot
        return Self.hasSample(keyedTo: oldRevision, in: snapshot)
    }

    private static func hasSample(keyedTo revision: UUID, in asset: FilmAsset) -> Bool {
        let calibration = asset.adjustments.densityCalibration
        return calibration?.filmBase?.sourceFlatFieldRevision == revision
            || calibration?.maximumDensity?.sourceFlatFieldRevision == revision
            || asset.adjustments.neutralWhiteBalance?.sourceFlatFieldRevision == revision
    }

    private static func densityReference(_ kind: DensityReferenceKind, of asset: FilmAsset) -> DensityReference? {
        switch kind {
        case .filmBase: asset.adjustments.densityCalibration?.filmBase
        case .maximumDensity: asset.adjustments.densityCalibration?.maximumDensity
        }
    }

    private static func setting(
        _ kind: DensityReferenceKind,
        to reference: DensityReference,
        in calibration: DensityCalibration?
    ) -> DensityCalibration {
        var updated = calibration ?? DensityCalibration()
        switch kind {
        case .filmBase: updated.filmBase = reference
        case .maximumDensity: updated.maximumDensity = reference
        }
        return updated
    }

    /// Writes only if the user did not change that sample meanwhile.
    private func replaceDensityReference(
        _ kind: DensityReferenceKind,
        of assetID: UUID,
        ifStill expected: DensityReference,
        with replacement: DensityReference
    ) -> Bool {
        guard let asset = asset(withID: assetID), Self.densityReference(kind, of: asset) == expected else { return false }
        mutateAsset(assetID) { stored in
            stored.adjustments.densityCalibration = Self.setting(kind, to: replacement, in: stored.adjustments.densityCalibration)
        }
        return true
    }
}
