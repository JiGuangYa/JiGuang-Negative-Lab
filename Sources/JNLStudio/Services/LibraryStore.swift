import Observation
import Foundation
import JNLCore

extension FilmAsset {
    /// Preserve the old grouping on already developed negatives.
    var rollBaseKind: FilmKind? {
        guard let stats = filmAnalysis?.densityStatistics else { return filmKind }
        return stats.rollBaseRevision == DensityStatistics.currentRollBaseRevision ? filmKind : nil
    }
}

struct RollDensityKey: Hashable {
    var kind: FilmKind?
    var rollID: UUID
    var session: DensityScanSession?
    var rawDecodeRevision: RawDecodeRevision
}

private struct RollDensityContribution: Equatable {
    var kind: FilmKind
    var base: RGBValue
    var session: DensityScanSession?
    var flatFieldRevision: UUID?
    var rawDecodeRevision: RawDecodeRevision
}

package struct ThumbnailRenderFingerprint: Equatable {
    package var sourceIdentity: PreviewSourceIdentity? = nil
    package var url: URL
    package var isConverted: Bool
    package var isSlide: Bool?
    package var adjustments: FilmAdjustments
    package var analysis: FilmAnalysis?
    package var sourceCrop: NormalizedRect?
    package var rawSourceOrientation: RAWSourceOrientation?
    package var colorLookImportedAt: Date?
    package var flatFieldRenderRevision: UUID?
    package var rollDensityReference: RollDensityReference?
    /// The film edge of the roll, on photos that are shown in it.
    package var filmEdge: String?
}

/// Rendered contact-sheet thumbnails, kept apart from `LibraryStore` so that
/// each finished thumbnail refreshes only the thumbnail views instead of the
/// whole window (sidebar, inspector, toolbar and menus).
@MainActor
@Observable
package final class ThumbnailCache {
    package var images: [UUID: StudioImage] = [:]
}

/// How the on-screen preview was rendered.
package struct PreviewRenderGeometry: Equatable {
    package var isOriginal = false
    package var straightenDegrees = 0.0
    package var keystoneVertical = 0.0
    package var keystoneHorizontal = 0.0
    package var order: GeometryOrder?
    /// Only the picture aperture is shown (sprockets hidden).
    package var showsApertureOnly = false
    /// Rendered for crop editing: the whole picture, without its crop.
    package var isCropFrame = false
    /// The crop the preview was cut to (top-left, picture-normalized).
    package var crop: NormalizedRect?

    package init(
        isOriginal: Bool = false,
        adjustments: FilmAdjustments? = nil,
        isCropFrame: Bool = false,
        crop: NormalizedRect? = nil
    ) {
        self.isOriginal = isOriginal
        straightenDegrees = adjustments?.resolvedStraightenDegrees ?? 0
        keystoneVertical = adjustments?.resolvedKeystoneVertical ?? 0
        keystoneHorizontal = adjustments?.resolvedKeystoneHorizontal ?? 0
        order = adjustments?.hasGeometryCorrection == true || adjustments?.geometryOrder == .wholeScan
            ? adjustments?.geometryOrder : nil
        showsApertureOnly = adjustments?.preserveSprockets == false
        self.isCropFrame = isCropFrame
        self.crop = crop
    }

    /// Same framing apart from the crop, which the pipeline resolves at
    /// render time.
    package func hasSameLayout(as other: PreviewRenderGeometry) -> Bool {
        var lhs = self
        var rhs = other
        lhs.crop = nil
        rhs.crop = nil
        return lhs == rhs
    }
}

@MainActor
@Observable
package final class LibraryStore {
    package var rolls: [FilmRoll] = [] {
        didSet {
            checkGeneration &+= 1
            if libraryCheckPlan != nil {
                libraryCheckPlan = nil
                libraryCheck?.phase = .stale
                libraryCheck?.items = []
            }
            libraryContentDidChange()
        }
    }
    package var selectedRollID: UUID? {
        didSet {
            guard oldValue != selectedRollID else { return }
            invalidateVisibleAssets()
            scheduleRenamedFolderSearchAfterSelection()
            platform.defaults.set(selectedRollID?.uuidString, forKey: Self.selectedRollDefaultsKey)
            setNeedsConsistency()
        }
    }
    package var selectedAssetID: UUID? {
        didSet {
            guard oldValue != selectedAssetID else { return }
            if exportProof != nil { cancelExportProof() }
            cachedSelection = nil
            originalHold = nil
            speedEditSession = nil
            presetBlend = nil
            if printer?.changed != nil { printer = PrinterKeys() }
            pageDirection = travelDirection(from: oldValue)
            cancelTestStrip()
            presetPreview = nil
            presetPreviewTask?.cancel()
            presetPictures = []
            keepPageOfPhoto(oldValue)
            isAwaitingRelinkPreview = false
            refreshedDetailSource = nil
            refreshedDetailInput = nil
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
            setNeedsConsistency()
            lightboxDidShowPhoto()
            placeDidChange()
            scheduleRenamedFolderSearchAfterSelection()
        }
    }
    package var selectedAssetIDs: Set<UUID> = [] {
        didSet {
            guard oldValue != selectedAssetIDs else { return }
            if exportProof != nil { cancelExportProof() }
            cachedSelection = nil
            presetBlend = nil
        }
    }
    package var selectedSection: LibrarySection = .roll {
        didSet { if oldValue != selectedSection { invalidateVisibleAssets() } }
    }
    package var smartAlbums: [SmartAlbum] = [] {
        didSet { invalidateVisibleAssets() }
    }
    package var photoAlbums: [PhotoAlbum] = [] {
        didSet { invalidateVisibleAssets() }
    }
    /// An album opens in its own order. Another one can be looked at until then.
    package var usesAlbumOrder = true {
        didSet { if oldValue != usesAlbumOrder { invalidateVisibleAssets() } }
    }
    package var selectedAlbumID: UUID? {
        didSet { if oldValue != selectedAlbumID { invalidateVisibleAssets() } }
    }
    package var albumDraft: SmartAlbumDraft?
    /// Counted when it is opened. Nothing changes behind the panel.
    package var renameDraft: RenameDraft?
    @ObservationIgnored var renameMoves: [FileRename] = []
    @ObservationIgnored var renameDate = Date.now
    package var stockDraft: FilmStockDraft?
    /// Colour or black and white, for the films the owner typed in.
    var filmKinds: [String: FilmStockFamily] = [:]
    @ObservationIgnored var places: [LibraryPlace] = []
    @ObservationIgnored var placeTask: Task<Void, Never>?
    package var moveDraft: MoveDraft?
    package var newPhotosDraft: NewPhotosDraft?
    var threeLightReview: ThreeLightReview?
    var exposureBracketReview: ExposureBracketReview?
    package var archive = ArchiveStatus() { didSet { if archive.busy != oldValue.busy { updateActivity() } } }
    @ObservationIgnored var archiveTask: Task<Void, Never>?
    @ObservationIgnored var archiveTimer: Task<Void, Never>?
    @ObservationIgnored var archiveRetry: Date?
    @ObservationIgnored var archiveLocation: ArchiveLocation?
    package internal(set) var libraryCheck: LibraryCheckReport?
    @ObservationIgnored var checkGeneration: UInt64 = 0
    @ObservationIgnored var libraryCheckTask: Task<Void, Never>?
    @ObservationIgnored var libraryCheckPlan: LibraryCheckPlan?
    @ObservationIgnored var afterCheckBackup: (@Sendable (URL) throws -> Void)?
    package var rollHistory: RollHistory?
    @ObservationIgnored var historyTask: Task<Void, Never>?
    @ObservationIgnored var historyPreview: RollHistoryPreview?
    @ObservationIgnored package var newPhotosTask: Task<Void, Never>?
    @ObservationIgnored var moveIDs: Set<UUID> = []
    /// See `canSplitRoll`, which every menu asks.
    @ObservationIgnored var firstPhotos: [UUID: UUID] = [:]
    /// Several photos often go to the same roll one after the other.
    @ObservationIgnored var lastMoveTarget: UUID?
    package var yearbook: Yearbook?
    package internal(set) var shortcutOverrides: [String: ShortcutBinding] = [:]
    package internal(set) var shortcutIssue: StudioMessage?
    package internal(set) var currentRelease: ReleaseNotes?
    package var releaseNotes: ReleaseNotes?
    package var showsCommandPalette = false {
        didSet { if !showsCommandPalette { paletteText = "" } }
    }
    /// What the palette starts with, when the manual names a command.
    package var paletteText = ""
    /// The manual: where to open it, and what it wants to have shown.
    package var guideTopic: String?
    package internal(set) var guideRequest = 0
    package var guideReveal: GuideReveal?
    package var searchText = "" {
        didSet {
            guard oldValue != searchText else { return }
            invalidateVisibleAssets()
            trimSelectionToVisible()
        }
    }
    package var sortOrder: AssetSortOrder = .filenameAscending {
        didSet {
            guard oldValue != sortOrder else { return }
            invalidateVisibleAssets()
            platform.defaults.set(sortOrder.rawValue, forKey: Self.sortOrderDefaultsKey)
        }
    }
    /// What the rolls of the sidebar are filtered by, for this session.
    package var rollFilter = ""
    /// Set to put the cursor into the filter of the rolls, which takes it back.
    package var wantsRollFilter = false
    package var rollGrouping = RollGrouping.none {
        didSet { platform.defaults.set(rollGrouping.rawValue, forKey: Self.rollGroupingDefaultsKey) }
    }
    package var foldedRollGroups = Set<String>() {
        didSet { platform.defaults.set(foldedRollGroups.sorted(), forKey: Self.foldedRollGroupsDefaultsKey) }
    }
    package var libraryFilter = LibraryFilter() {
        didSet {
            guard oldValue != libraryFilter else { return }
            invalidateVisibleAssets()
            trimSelectionToVisible()
        }
    }
    package var adjustmentClipboard: AdjustmentClipboard?
    package var pasteGroups: AdjustmentSyncGroups = .standard {
        didSet { platform.defaults.set(pasteGroups.rawValue, forKey: Self.pasteGroupsDefaultsKey) }
    }
    package var isShowingSelectivePaste = false
    /// Not saved: the next session starts with nothing to follow.
    var lastDevelopedID: UUID?
    package var printer: PrinterKeys?
    package internal(set) var testStrip: TestStripState? {
        didSet { if (oldValue == nil) != (testStrip == nil) { renderPagesAhead() } }
    }
    /// Only the photo and its tools. Never stored; the panels keep their own state.
    package internal(set) var isPhotoOnly = false
    @ObservationIgnored internal var hasExplainedPhotoOnly = false
    package var presetPreview: PresetPreview?
    @ObservationIgnored var presetPreviewTask: Task<Void, Never>?
    @ObservationIgnored var presetPictures: [(key: ThumbnailRenderFingerprint, edge: CGFloat, image: StudioImage)] = []
    // What the last strip looked like, for this session.
    @ObservationIgnored var testStripPage = TestStripPage.color
    @ObservationIgnored var testStripStep = TestStripStep.medium
    @ObservationIgnored var testStripImages: [(key: ThumbnailRenderFingerprint, image: StudioImage)] = []
    /// One monotonic time source for key presses, repeats and releases.
    @ObservationIgnored var inputTime: () -> ContinuousClock.Instant = { .now }
    /// The key held down to change a value, see SpeedEdit.
    package internal(set) var speedEditHold: SpeedEditHold?
    /// The value that stands next to the picture for a moment.
    package internal(set) var speedEditReadout: SpeedEditControl?
    @ObservationIgnored var speedEditSession: SpeedEditSession?
    @ObservationIgnored var speedEditTap: (key: String, at: ContinuousClock.Instant)?
    @ObservationIgnored var speedEditTask: Task<Void, Never>?
    @ObservationIgnored package var printerHold: (key: String, id: UUID, last: ContinuousClock.Instant)?
    @ObservationIgnored var isReusingDevelopment = false
    package var libraryLoadFailure: LibraryLoadFailure?
    /// Incremented by the Z shortcut; the preview toggles fit / actual pixels.
    package var zoomToggleRequest = 0
    package var actualPixelsRequest = 0
    /// The same two for the photos of the survey: true asks for 100 %.
    package var surveyZoomRequest: (number: Int, toActualPixels: Bool) = (0, false)
    @ObservationIgnored let surveyDetails = SurveyDetailQueue()
    /// Observed only by thumbnail views; see `ThumbnailCache`.
    package let thumbnailCache = ThumbnailCache()
    package var thumbnails: [UUID: StudioImage] {
        get { thumbnailCache.images }
        set { thumbnailCache.images = newValue }
    }
    package var previewImage: StudioImage? {
        // Any new or cleared preview supersedes a sharper zoom render.
        didSet {
            if previewImage !== oldValue {
                if presetPreview?.isApplied == true { presetPreview = nil }
                previewFingerprint = nil
                clearDetailPreview()
                refreshDensitometer()
            }
            if previewImage == nil {
                detailPixelSize = CGSize()
                previewMissingStep = nil
                previewAnalysisSource = nil
            }
        }
    }
    package private(set) var previewMissingStep: String?
    package var previewAnalysisSource: PreviewSourceIdentity?
    /// The photo `previewImage` shows. After a selection change the previous
    /// photo's preview stays up until the new one has rendered.
    package private(set) var previewAssetID: UUID?
    // Inspector commands can create a mask even when the canvas is empty.
    package var isAwaitingRelinkPreview = false
    /// Quarter turns and flip the preview on screen was rendered with.
    @ObservationIgnored private var previewOrientation = FrameOrientation()
    /// False while the preview still shows the previously selected photo,
    /// or this photo before a rotation or flip that has not rendered yet.
    /// Clicks and drags on the picture then point at something else than
    /// the coordinates say and must not edit the photo.
    package var previewShowsSelectedPhoto: Bool {
        guard previewImage != nil, previewAssetID == selectedAssetID, let asset = selectedAsset else {
            return false
        }
        return previewOrientation == FrameOrientation(previewRenderVariant(of: asset).asset.adjustments)
    }
    /// Keep 1:1 tied to the displayed frame while the next edit renders.
    package private(set) var detailPixelSize: CGSize = CGSize()
    /// Higher-resolution render of `previewImage` for zoomed inspection.
    package private(set) var detailPreviewImage: StudioImage?
    package var detailRegion: StudioDetailRegion<StudioImage>?
    package var histogram: HistogramData = .empty
    package var metadata = ImageMetadata()
    package var filmBase = FilmBaseColor.fallback
    package var filmAnalysis: FilmAnalysis?
    /// For the inspector: the last analysis of the photo while it is measured
    /// again, so the controls below do not jump away from the pointer.
    package var shownFilmAnalysis: FilmAnalysis? {
        filmAnalysis ?? selectedAsset.flatMap { $0.isConverted ? $0.filmAnalysis : nil }
    }
    // Original comparison replaces the image but keeps the development analysis.
    private var previewAnalysisIsTemporary = false
    /// How the photo on screen is cut from its scan.
    package private(set) var renderedFraming: ScanFraming?
    package var showFilmAnalysisOverlay = false
    package var isEditingFilmAperture = false {
        // Aperture editing shows the level frame; entering or leaving it
        // must re-render whenever the photo is straightened.
        didSet {
            guard oldValue != isEditingFilmAperture else { return }
            refreshPreviewIfGeometryStale()
            renderPagesAhead()
        }
    }
    /// Geometry of the preview currently on screen. Overlays and tools map
    /// against what the user actually sees, even while a re-render is pending.
    package private(set) var renderedPreviewGeometry = PreviewRenderGeometry()
    package var spatialEditingMode: SpatialEditingMode = .none {
        didSet {
            if oldValue != spatialEditingMode { focusedCanvasHandle = nil }
            switch spatialEditingMode {
            case .radialMask, .neutralWhiteBalance: foldedSections.remove(.local)
            case .healSpots: foldedSections.remove(.dust)
            default: break
            }
            // Switching photos, undo or another tool can end chart mode
            // directly; an in-flight sample must not outlive it.
            if oldValue == .colorChecker, spatialEditingMode != .colorChecker {
                colorCheckerTask?.cancel()
                colorCheckerTask = nil
                colorCheckerGeneration &+= 1
                isCalibratingColorChecker = false
            }
            if oldValue == .greyPair, spatialEditingMode != .greyPair { closeGreyPair() }
            if oldValue == .fade, spatialEditingMode != .fade { closeFade() }
            if oldValue == .healSpots, spatialEditingMode != .healSpots {
                showsDustView = false
                selectedHealSpotID = nil
            }
            // Crop editing shows the whole picture; entering or leaving it
            // re-renders.
            if oldValue != spatialEditingMode { renderPagesAhead() }
            if (oldValue == .crop) != (spatialEditingMode == .crop) {
                perspectiveCorners = nil
                refreshPreviewIfGeometryStale()
            }
        }
    }
    package var perspectiveCorners: [NormalizedPoint]?
    @ObservationIgnored package var focusedCanvasHandle: CanvasHandle?
    package var cropBaseline: CropBaseline?
    /// Photos per row of the contact sheet on screen, for the up and down keys.
    package var contactColumns = 1
    package var lastExportedFile: URL?
    /// The roll whose film was named last.
    var lastStockRoll: UUID?
    /// The locked photos that the last command left out.
    var skippedLocked: [UUID] = []
    /// Incremented to put the cursor into the search field.
    package var searchRequest = 0
    /// Space is down: a drag moves the photo, whatever tool is open.
    package var isHandHeld = false
    @ObservationIgnored var originalHold: OriginalHold?
    package var selectedLocalAdjustmentID: UUID? {
        didSet { if oldValue != selectedLocalAdjustmentID { maskPartIndex = 0 } }
    }
    package var maskPartIndex = 0
    package var showsMaskOverlay = false
    package var selectedHealSpotID: UUID?
    /// Spots waiting for their automatic source, drawn as provisional.
    package var pendingHealSpots: [HealSpot] = []
    /// Brush radius for new heal spots (fraction of the short source side).
    package var healBrushRadius: Double {
        didSet {
            let clamped = HealSpot.clampedRadius(healBrushRadius)
            if clamped != healBrushRadius { healBrushRadius = clamped; return }
            platform.defaults.set(healBrushRadius, forKey: Self.healBrushRadiusDefaultsKey)
        }
    }
    package var healSpotMode: HealSpotMode = .heal
    package var showsDustView = false
    package var dustDetectionSensitivity: Double {
        didSet { platform.defaults.set(dustDetectionSensitivity, forKey: Self.dustSensitivityDefaultsKey) }
    }
    package var isDetectingDust = false
    @ObservationIgnored var dustDetectionTask: Task<Void, Never>?
    @ObservationIgnored var dustDetectionGeneration = 0
    @ObservationIgnored var healSourceTasks: [UUID: Task<Void, Never>] = [:]
    package var isRendering = false
    /// Reading the film edge of a frame for its roll.
    package internal(set) var filmEdgeMeasurement = FilmEdgeMeasurementStatus()
    @ObservationIgnored package var filmEdgeMeasurementTask: Task<Void, Never>?
    @ObservationIgnored var filmEdgeMeasurementID: UUID?
    package var statusNotice = StudioMessage("studio.ready", "准备就绪") {
        didSet {
            noticeTime = .now
            noticeAssetID = selectedAssetID
            if statusNotice != renderNotice, !statusNotice.isTransient {
                answerCount += 1
                if !isRepeatingAnswer { platform.announce(statusNotice.text) }
                lastAnswer = statusNotice
            }
        }
    }
    /// Grows with every answer to an action, also when it says the same as the
    /// one before. A host whose notices go away shows it again.
    package private(set) var answerCount = 0
    @ObservationIgnored private var noticeTime = ContinuousClock.now
    @ObservationIgnored private var noticeAssetID: UUID?
    /// What the last finished render said by itself.
    @ObservationIgnored private var renderNotice: StudioMessage?
    @ObservationIgnored private var lastAnswer: StudioMessage?
    @ObservationIgnored private var isRepeatingAnswer = false
    /// What the last batch could not do; LibraryStore+BatchFailures.
    package var batchFailures: BatchFailures?
    package var isShowingBatchFailures = false
    /// How long an answer stays before the state of the photo may replace it.
    @ObservationIgnored var answerHold: Duration = .seconds(3)
    package var alert: StudioMessage? {
        didSet { if let alert { recordFailure(alert) } }
    }
    package var statusMessage: String {
        get { statusNotice.text }
        set { statusNotice = .literal(newValue) }
    }
    package var showingError: String? {
        get { alert?.text }
        set { alert = newValue.map(StudioMessage.literal) }
    }
    package var showHistogram = false
    package var foldedSections = Set<DevelopmentSection>() {
        didSet {
            guard foldedSections != oldValue else { return }
            platform.defaults.set(foldedSections.map(\.rawValue), forKey: "JNLFoldedSections")
        }
    }
    /// Whether the section “底片” is open. See `LibraryStore+NegativeHealth.swift`.
    package var showsNegativeHealth = false {
        didSet {
            guard showsNegativeHealth != oldValue else { return }
            platform.defaults.set(showsNegativeHealth, forKey: "JNLShowsNegativeHealth")
        }
    }
    var negativeMeasurements = [UUID: NegativeMeasurement]()
    var negativeTask: Task<Void, Never>?
    var negativePending = 0
    package var photoScope = PhotoScope.histogram {
        didSet { platform.defaults.set(photoScope.rawValue, forKey: "JNLPhotoScope") }
    }
    /// Red and blue warnings over the parts of the preview at white or black.
    package var showsClippingOverlay = false
    /// Opt-in printer/paper proof for the visible preview only. This is a
    /// user preference and never enters a photo, recipe or export request.
    package var softProofSettings: SoftProofSettings {
        didSet {
            guard softProofSettings != oldValue else { return }
            if let data = try? JSONEncoder().encode(softProofSettings) {
                platform.defaults.set(data, forKey: Self.softProofDefaultsKey)
            }
            softProofError = nil
            if selectedAsset != nil { Task { await renderSelectedPreview() } }
        }
    }
    package var softProofError: SoftProofError?
    /// See `LibraryStore+CastView.swift`. Never saved.
    package var showsCastView = false
    @ObservationIgnored var castHold: CastHold?
    /// The lines over the crop.
    package internal(set) var cropGuide = CropGuide.thirds
    package var isShowingOriginal = false {
        didSet { if oldValue != isShowingOriginal { originalHold = nil } }
    }
    /// See `LibraryStore+Densitometer.swift`. Never saved.
    package var showsDensitometer = false
    package var densitometer = DensitometerSession()
    var densitometerMarks: [UUID: [DensitometerMark]] = [:]
    var densitometerPicture: DensitometerPicture?
    var densitometerScan: DensitometerScan?
    @ObservationIgnored var densitometerTask: Task<Void, Never>?
    @ObservationIgnored var densitometerScanTask: Task<Void, Never>?
    /// See `LibraryStore+Comparison.swift`. Never saved.
    package var comparison: PreviewComparison? {
        didSet {
            // Closing and reopening the same pair must not revive a held key.
            if oldValue != comparison { originalHold = nil }
            if (oldValue == nil) != (comparison == nil) { renderPagesAhead() }
        }
    }
    package var activeColorGradeRange: TonalRange = .midtones
    @ObservationIgnored package var focusedColorWheel: TonalRange?
    package var batchState = BatchOperationState.idle
    /// The rolls whose colours the running batch settles at its end.
    @ObservationIgnored var batchRolls = Set<UUID>()
    @ObservationIgnored var batchLog = BatchLog()
    /// The step that started the running batch was taken back.
    @ObservationIgnored var isBatchUndone = false
    package var exportJobs: [ExportJob] = [] {
        didSet { updateDockBadge() }
    }
    var exportPause: ExportPause?
    /// A live queue remembers the folders it reserved, even when a mount
    /// point is replaced with an ordinary local folder at the same path.
    @ObservationIgnored var exportDirectories: [UUID: ExportDirectory] = [:]
    @ObservationIgnored var previousExportDestination: ExportDestination?
    @ObservationIgnored var checkedExportDestination: ExportDestination?
    @ObservationIgnored var exportSettingsDestination: ExportDestination?
    @ObservationIgnored var isProposedExportFolder = false
    var previousExport: PreviousExport?
    package var exportSetupReason: StudioMessage?
    var quickExportSkipped = 0
    var pendingMasterSkips = 0
    var pendingDNGSkips = false
    /// Seconds that do not count while the computer sleeps. Tests set the clock.
    @ObservationIgnored var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    package var isExportQueuePausedForSave = false
    package var exportRecipe = ExportRecipe.standardJPEG {
        didSet {
            // Settings › 导出 edits must survive a quit without exporting.
            guard oldValue != exportRecipe, !isLoadingExportQueue else { return }
            if exportProofRecipe != nil, exportProofRecipe != exportRecipe.normalized { cancelExportProof() }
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
    /// See `LibraryStore+ExportPlans.swift`.
    package var exportPlans: ExportPlans {
        didSet {
            guard oldValue != exportPlans else { return }
            platform.defaults.set(try? JSONEncoder().encode(exportPlans), forKey: Self.exportPlansDefaultsKey)
            checkTetherPlan()
        }
    }
    package var exportDestinationFolder: URL? {
        get { exportDestination?.folder }
        set { exportDestination = newValue.map(ExportDestination.requested) }
    }
    var exportDestination: ExportDestination? {
        didSet {
            tetherDestinationChanged()
            // QA/diagnostic overrides must never leak into saved preferences.
            guard storage.exportDestination == nil else { return }
            platform.defaults.set(exportDestinationFolder?.path, forKey: Self.exportFolderDefaultsKey)
        }
    }
    package var isShowingExportSetup = false {
        didSet { if !isShowingExportSetup { cancelExportProof() } }
    }
    package var isShowingExportQueue = false
    /// See `LibraryStore+ContactSheet.swift`.
    package internal(set) var contactSheet: ContactSheetSession?
    package var contactSheetRecipe: ContactSheetRecipe {
        didSet {
            guard oldValue != contactSheetRecipe else { return }
            platform.defaults.set(try? JSONEncoder().encode(contactSheetRecipe), forKey: Self.contactSheetDefaultsKey)
        }
    }
    @ObservationIgnored var contactPictures: [UUID: ContactPicture] = [:]
    @ObservationIgnored var contactPreviewTask: Task<Void, Never>?
    @ObservationIgnored var contactPreviewKey: Set<String>?
    @ObservationIgnored var contactSheetTask: Task<Void, Never>? { didSet { updateActivity() } }
    /// See `LibraryStore+Printing.swift`.
    package internal(set) var photoPrint: PhotoPrintSession?
    @ObservationIgnored var sequencePictures: [UUID: PrintRaster] = [:]
    let sequencePreviewLane = ExportProofLane()
    package internal(set) var sequenceExportProgress: Double?
    package var photoPrintSettings: PhotoPrintSettings {
        didSet {
            guard oldValue != photoPrintSettings else { return }
            platform.defaults.set(try? JSONEncoder().encode(photoPrintSettings), forKey: Self.photoPrintDefaultsKey)
        }
    }
    @ObservationIgnored var photoPrintPicture: (id: UUID, film: String?, edge: Int, raster: PrintRaster)?
    @ObservationIgnored var photoPrintTask: Task<Void, Never>? { didSet { updateActivity() } }
    /// See `LibraryStore+PrintMap.swift`.
    package internal(set) var printMap: PrintMapSession?
    package internal(set) var printMapSettings: PrintMapSettings {
        didSet {
            guard oldValue != printMapSettings else { return }
            platform.defaults.set(try? JSONEncoder().encode(printMapSettings), forKey: Self.printMapDefaultsKey)
        }
    }
    @ObservationIgnored var printMapPicture: (asset: FilmAsset, raster: PrintRaster)?
    @ObservationIgnored var printMapTask: Task<Void, Never>?
    /// See `LibraryStore+WebAlbum.swift`.
    package internal(set) var webAlbum: WebAlbumSession?
    package var webAlbumRecipe: WebAlbumRecipe {
        didSet {
            guard oldValue != webAlbumRecipe else { return }
            platform.defaults.set(try? JSONEncoder().encode(webAlbumRecipe), forKey: Self.webAlbumDefaultsKey)
        }
    }
    @ObservationIgnored var webAlbumTask: Task<Void, Never>? { didSet { updateActivity() } }
    /// See `LibraryStore+Level.swift`.
    package internal(set) var level: LevelSession?
    /// See `LibraryStore+FixedDust.swift`.
    package internal(set) var fixedDust: FixedDustSession?
    @ObservationIgnored var fixedDustTask: Task<Void, Never>?
    /// See `LibraryStore+WhiteSource.swift`.
    package internal(set) var whiteSource: WhiteSourceSession?
    @ObservationIgnored var whiteSourceTask: Task<Void, Never>?
    /// See `LibraryStore+Match.swift`.
    package internal(set) var match: MatchSession?
    @ObservationIgnored var matchTask: Task<Void, Never>?
    package internal(set) var greyPair: GreyPairSession?
    @ObservationIgnored var greyPairInput: GreyPairInput?
    @ObservationIgnored var greyPairTask: Task<Void, Never>?
    /// See `LibraryStore+Fade.swift`.
    package internal(set) var fade: FadeSession?
    @ObservationIgnored var fadeTask: Task<Void, Never>?
    @ObservationIgnored var matchPictures: [UUID: [LookMatch.Values: StudioImage]] = [:]
    /// Width / height of the scans that were looked at.
    @ObservationIgnored var levelAspects: [UUID: Double] = [:]
    @ObservationIgnored var turnStart: TurnStart?
    @ObservationIgnored var frameSearchTask: Task<Void, Never>?
    @ObservationIgnored package var frameSearchDelay: Duration = .milliseconds(400)
    @ObservationIgnored var levelTask: Task<Void, Never>?
    package var retakes: RetakeSession?
    @ObservationIgnored var surveyedRetakes: RetakeSession?
    @ObservationIgnored var retakeTask: Task<Void, Never>?
    @ObservationIgnored var retakeSources = [UUID: URL]()
    package var copyCheck: CopyCheck?
    @ObservationIgnored var copyCheckTask: Task<Void, Never>?
    package var lightCheck: LightCheck?
    @ObservationIgnored var lightProfile: FlatFieldProfile?
    @ObservationIgnored var lightTask: Task<Void, Never>?
    package var scanRigs = ScanRigCatalog()
    package var scanRigPanel: ScanRigPanel?
    @ObservationIgnored var rigTask: Task<Void, Never>?
    /// See `LibraryStore+Tethering.swift`.
    package var tetherDraft: TetherDraft?
    package internal(set) var tether: TetherSession?
    package var tetherSettings: TetherSettings {
        didSet {
            guard oldValue != tetherSettings else { return }
            // Starter plans have fresh IDs until first saved.
            if tetherSettings.exportPlanID != nil, oldValue.exportPlanID != tetherSettings.exportPlanID {
                platform.defaults.set(try? JSONEncoder().encode(exportPlans), forKey: Self.exportPlansDefaultsKey)
            }
            platform.defaults.set(try? JSONEncoder().encode(tetherSettings), forKey: Self.tetherDefaultsKey)
        }
    }
    var tetherDestinationProblem: TetherExportProblem?
    @ObservationIgnored var tetherWatch = FolderWatch()
    @ObservationIgnored var tetherTask: Task<Void, Never>? { didSet { updateActivity() } }
    /// When photos came in that no undo step knows about.
    @ObservationIgnored var tetherArrivals: [UUID: Date] = [:]
    @ObservationIgnored var tetherInterval = Duration.seconds(1)
    /// See `LibraryStore+Recipes.swift`.
    package internal(set) var recipe: RecipeSession?
    @ObservationIgnored var recipePicture: ContactPicture?
    @ObservationIgnored var recipeTask: Task<Void, Never>?
    /// See `LibraryStore+Lightbox.swift`.
    package internal(set) var lightbox: LightboxSession? {
        didSet { if oldValue?.showsOriginal != lightbox?.showsOriginal { originalHold = nil } }
    }
    package var lightboxSettings: LightboxSettings {
        didSet { lightboxSettingsDidChange(from: oldValue) }
    }
    /// A video export is transient and is never written into the library.
    package internal(set) var videoExport: SlideshowVideoState?
    /// See `LibraryStore+SecondDisplay.swift`.
    package internal(set) var displays: [ConnectedDisplay] = []
    package internal(set) var secondDisplay: SecondDisplaySession?
    package var secondDisplaySettings: SecondDisplaySettings {
        didSet { secondDisplaySettingsDidChange(from: oldValue) }
    }
    /// See `LibraryStore+PreviewPages.swift`.
    var previewPages: [UUID: PreviewPage] = [:]
    @ObservationIgnored var pageTask: Task<Void, Never>?
    @ObservationIgnored var pagePauses = 0
    @ObservationIgnored var pageDirection = 1
    @ObservationIgnored var lastStep: ContinuousClock.Instant?
    /// Steps that follow each other within this time are a held arrow key.
    @ObservationIgnored var runStep: Duration = .milliseconds(150)
    /// When a step happens and how long the last one rests. Tests keep their own time.
    @ObservationIgnored var stepTime: () -> ContinuousClock.Instant = { .now }
    @ObservationIgnored var restAfterRun: @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    @ObservationIgnored var pageDelay: Duration = .milliseconds(250)
    /// Arrow key held down: thumbnails pass by and only the photo at the end
    /// is rendered.
    var isRunningThroughPhotos = false
    @ObservationIgnored var slideshowTask: Task<Void, Never>?
    @ObservationIgnored var videoExportTask: Task<Void, Never>? { didSet { updateActivity() } }
    /// Identifies the export that owns visible video state. A cancelled encoder
    /// may unwind after a replacement has started.
    @ObservationIgnored var videoExportToken: UUID?
    /// See `LibraryStore+Consistency.swift`.
    package internal(set) var showsConsistency = false
    /// Its other view, frames in similar light.
    var sortsByLight = false
    /// See `LibraryStore+FrameLog.swift`.
    package internal(set) var frameLog: FrameLogSession?
    @ObservationIgnored var frameImport: FrameImport?
    @ObservationIgnored package var frameImportTask: Task<Void, Never>?
    package internal(set) var consistency: ConsistencySession?
    @ObservationIgnored var consistencyMeasurements: [UUID: ConsistencyMeasurement] = [:]
    @ObservationIgnored var consistencyTask: Task<Void, Never>?
    @ObservationIgnored var consistencyIsStale = false
    /// By roll, with the scans each was made from.
    @ObservationIgnored var exposureHints: [UUID: (scans: [RollScan], hint: RollExposureHint?)] = [:]
    /// The rolls whose photos have not changed since.
    @ObservationIgnored var exposureHintsChecked = Set<UUID>()
    @ObservationIgnored package internal(set) var exposureHintRevision = 0
    /// See `LibraryStore+ScanCheck.swift`. By family.
    package internal(set) var scanWarnings: [UUID: [ScanWarning]] = [:]
    @ObservationIgnored var scanChecks: [UUID: MeasuredScan] = [:]
    @ObservationIgnored var scanCheckTask: Task<Void, Never>?
    /// Developed one at a time and not measured yet; see `takeAwaitedRollWhites`.
    @ObservationIgnored var photosAwaitingRollWhite = Set<UUID>()
    package var customDevelopmentPresets: [DevelopmentPreset] = []
    package var customFilmStripTemplates: [FilmStripTemplate] = []
    package var customColorLooks: [ColorLook] = []
    // A preset applied without its missing LUT is still the user's management
    // target. Keep its original ID and filename intact for export and recovery.
    package var partiallyAppliedPresetID: UUID?
    package var linkDevelopment = false {
        didSet { lastUndoCoalescingKey = nil }
    }
    var presetBlend: PresetBlend?
    @ObservationIgnored var selectionThumbnailTask: Task<Void, Never>?
    package var activeDevelopmentPresetID: UUID? {
        didSet { partiallyAppliedPresetID = nil }
    }
    package var filmStripSplitDraft: FilmStripSplitDraft?
    package var isAnalyzingFilmStrip = false
    package var isImportingFlatField = false

    package let platform: any StudioPlatformServices
    package let pipeline: any StudioImageEngine
    package let exportPipeline: any StudioImageEngine
    /// Separate actor so a slow full-quality zoom render never delays the
    /// interactive preview behind it.
    package let detailPipeline: any StudioImageEngine
    @ObservationIgnored var detailRegionTask: Task<Void, Never>?
    @ObservationIgnored var detailRegionGeneration = 0
    @ObservationIgnored var pendingRegion: DetailRegionPlan?
    #if JNL_STORE_DIAGNOSTICS
    @ObservationIgnored var beforePreviewCommit: (() async -> Void)?
    @ObservationIgnored var beforeDetailRegionCommit: (() async -> Void)?
    @ObservationIgnored var beforeThumbnailLoad: (() async -> Void)?
    @ObservationIgnored private(set) var assetLocationRebuilds = 0
    @ObservationIgnored var hasPendingDetailBase: Bool { detailPreviewTask != nil }
    @ObservationIgnored var hasPendingPreview: Bool { previewTask != nil }
    #endif
    @ObservationIgnored private var previewFingerprint: PreviewRenderFingerprint?
    @ObservationIgnored private var refreshedDetailSource: PreviewSourceIdentity?
    @ObservationIgnored private var refreshedDetailInput: PreviewRenderFingerprint?
    @ObservationIgnored private var previewAfterThumbnailsID: UUID?
    @ObservationIgnored private var detailPreviewTask: Task<Void, Never>?
    @ObservationIgnored private var detailPreviewGeneration = 0
    @ObservationIgnored private var detailPreviewLongEdge: CGFloat = 0

    @ObservationIgnored private(set) var previewTask: Task<Void, Never>?
    private enum PreviewDelay { case edit, search, run }
    @ObservationIgnored private var pendingPreviewDelay: PreviewDelay?
    /// On-demand clients can request both pixels and the companion tile
    /// after showingError has already been consumed. Keep the failure only
    /// for this render generation so neither request retries a broken scan.
    @ObservationIgnored package private(set) var reportedPreviewFailure: StudioMessage?
    @ObservationIgnored private var whiteBalanceTask: Task<Void, Never>?
    @ObservationIgnored private var densityReferenceTask: Task<Void, Never>?
    /// ColorChecker corner handles in displayed-preview coordinates, in
    /// handle order (dark skin, bluish green, black, white).
    package var colorCheckerCorners: [NormalizedPoint] = []
    package var isCalibratingColorChecker = false
    @ObservationIgnored var colorCheckerTask: Task<Void, Never>?
    /// Bumped whenever a calibration starts or is abandoned; only the
    /// current one may end `isCalibratingColorChecker`.
    @ObservationIgnored var colorCheckerGeneration = 0
    @ObservationIgnored private var thumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var cachedThumbnailTask: Task<Void, Never>?
    @ObservationIgnored private var pendingThumbnailID: UUID?
    @ObservationIgnored var batchTask: Task<Void, Never>? { didSet { updateActivity() } }
    @ObservationIgnored var exportQueueTask: Task<Void, Never>? { didSet { updateActivity() } }
    package var exportDraftAssets: [FilmAsset] = [] {
        didSet { if exportProof != nil { cancelExportProof() } }
    }
    package internal(set) var exportProof: ExportProofState?
    package internal(set) var exportProofImage: StudioImage?
    var exportProjection: ExportProjection?
    var exportProofRecipe: ExportRecipe?
    @ObservationIgnored var exportProofSample: ExportProofSample?
    @ObservationIgnored var exportProofTask: Task<Void, Never>?
    @ObservationIgnored var proofDelay = Duration.milliseconds(240)
    let proofLane = ExportProofLane()
    /// What was asked for as well but cannot be exported yet.
    package var exportDraftSkipped = ExportSkipped()
    /// See `LibraryStore+SameName.swift`.
    package var exportSameName = SameNamePolicy.rename {
        didSet { platform.defaults.set(exportSameName.rawValue, forKey: Self.sameNameDefaultsKey) }
    }
    package var exportPreflight: ExportPreflight?
    /// See `LibraryStore+Signature.swift`.
    package var exportAuthor = "" {
        didSet { if exportAuthor != oldValue { storeSignature(exportAuthor, forKey: Self.authorDefaultsKey) } }
    }
    package var exportCopyright = "" {
        didSet { if exportCopyright != oldValue { storeSignature(exportCopyright, forKey: Self.copyrightDefaultsKey) } }
    }
    /// See `LibraryStore+DragOut.swift`.
    /// The program finished photos are retouched in.
    package var externalEditor: URL? {
        didSet { platform.defaults.set(externalEditor?.path, forKey: Self.externalEditorDefaultsKey) }
    }
    @ObservationIgnored internal var retouchWatch = RetouchWatch()
    @ObservationIgnored internal var retouchInterval = Duration.seconds(2)
    package var dragOutFormat = DragOutFormat.share {
        didSet { platform.defaults.set(dragOutFormat.rawValue, forKey: Self.dragOutDefaultsKey) }
    }
    /// JNL's own photos are over the window or on their way out of it.
    package internal(set) var isDraggingOut = false
    @ObservationIgnored var dragOutLeft = StudioMessage.empty
    @ObservationIgnored var isDragHeld = false
    @ObservationIgnored var draggedOut = Set<URL>()
    @ObservationIgnored var draggedOutAt: Date?
    @ObservationIgnored var exportCheckTask: Task<Void, Never>?
    @ObservationIgnored var exportFreeSpace: @Sendable (URL) -> Int? = { ExportTargets.freeBytes(at: $0) }
    /// See `LibraryStore+ExportState.swift`.
    @ObservationIgnored var exportStates: [UUID: (input: ExportStateInput, state: ExportState)] = [:]
    @ObservationIgnored var selectionAnchorID: UUID?
    @ObservationIgnored private var previewGeneration = 0
    /// Bumped whenever a roll or album is opened; see `showOpenedCollection`.
    @ObservationIgnored var collectionNavigation = 0
    @ObservationIgnored private var whiteBalanceSampleGeneration = 0
    @ObservationIgnored private var densityReferenceSampleGeneration = 0
    private var isDensityReferencePreviewReady = false
    @ObservationIgnored private var thumbnailRequestsInFlight = Set<UUID>()
    @ObservationIgnored private var thumbnailRecency: [UUID] = []
    @ObservationIgnored private var thumbnailFingerprints: [UUID: ThumbnailRenderFingerprint] = [:]
    @ObservationIgnored private var flatFieldRevisions: [Int: (profile: FlatFieldProfile, revision: UUID?)] = [:]
    #if JNL_STORE_DIAGNOSTICS
    @ObservationIgnored private(set) var thumbnailFlatFieldChecks = 0
    #endif
    #if DEBUG || JNL_STORE_DIAGNOSTICS
    @ObservationIgnored var beforeExportCommit: ((URL) throws -> Void)?
    #endif
    #if JNL_STORE_DIAGNOSTICS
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
    @ObservationIgnored var reportedFlatFieldThumbnailErrors: [UUID: UUID] = [:]
    /// Must stay above the number of cells a dense contact sheet plus the
    /// filmstrip can show at once, otherwise visible cells evict each other.
    private let thumbnailCacheLimit = 384
    /// Edits are coalesced into one atomic library write shortly after the
    /// last change. `flushPendingSave()` runs before the app terminates.
    @ObservationIgnored var pendingSaveTask: Task<Void, Never>?
    @ObservationIgnored var librarySaveGeneration: UInt64 = 0
    package let libraryWriter: LibraryWriter
    @ObservationIgnored var lastLibraryChange = ContinuousClock.now
    @ObservationIgnored var exportRecipeSaveTask: Task<Void, Never>?
    @ObservationIgnored var hasUnwrittenExportChanges = false
    var exportWriteFailed = false
    @ObservationIgnored var pendingTemplates: [FilmStripTemplate]?
    var unwrittenSideFiles: Set<SideFile> = []
    // No safe copy exists. These files must never enter the retry set.
    @ObservationIgnored var protectedSideFiles: [URL: StudioMessage] = [:]
    /// Edits were made while write-protected and will be lost on quit.
    package var hasUnsavedReadOnlyChanges = false
    /// Edits not yet written to `library.json`: a save is pending, or the
    /// last write failed. Cleared only by a successful write.
    @ObservationIgnored var hasUnwrittenLibraryChanges = false
    var libraryWriteFailed = false

    /// A normal debounce is not a failure. Each writer clears its own
    /// failure only after its replacement snapshot is safely on disk.
    package var hasFailedWrites: Bool {
        libraryWriteFailed || exportWriteFailed || !unwrittenSideFiles.isEmpty
    }
    /// The catalog on disk was read (or there was none yet) when this
    /// session started. False for the whole session after a load failure.
    @ObservationIgnored var didReadLibraryIntact = false
    /// Kept while write-protected so the recovery alert can be reopened.
    package var libraryRecoveryInfo: LibraryLoadFailure?
    @ObservationIgnored var isLoadingExportQueue = false
    @ObservationIgnored private var assetLocations: [UUID: AssetLocation] = [:]
    @ObservationIgnored private var assetLocationsAreValid = false
    /// Members of every photo with virtual copies, rebuilt with the index.
    @ObservationIgnored private var copyFamilies: [UUID: [UUID]] = [:]
    @ObservationIgnored private var isMutatingAssetInPlace = false
    /// Lazily filled while views read `filteredAssets` and the sidebar counts,
    /// so the caches themselves are not observed (writing observed state
    /// during a view update would invalidate it again). Reading
    /// `visibleAssetsRevision` registers the dependency instead, even when
    /// the cached value is returned.
    @ObservationIgnored private var cachedVisibleAssets: [FilmAsset]?
    @ObservationIgnored private var cachedCounts: LibraryCounts?
    /// Commands repeatedly ask about the same selection. Keep only the current
    /// result, materializing photos in grid order when a caller needs them.
    @ObservationIgnored private var cachedSelection: (ids: Set<UUID>, assets: [FilmAsset]?)?
    private var visibleAssetsRevision = 0
    /// `fileExists` is a syscall that can stall on sleeping or disconnected
    /// volumes; views ask for it per cell, so answers are kept. They are
    /// checked off the main actor when the app reactivates or a volume
    /// mounts/unmounts, see `checkSources`.
    /// Filled during view updates like the caches above; views depend on
    /// `sourceAvailabilityRevision` instead.
    @ObservationIgnored internal var sourceAvailability: [URL: Bool] = [:]
    internal var sourceAvailabilityRevision = 0
    @ObservationIgnored internal var sourceCheck = SourceCheckState()
    /// A nearby renamed-folder check is deliberately separate from source
    /// availability. It may be cancelled without invalidating the quick
    /// online/offline answers used to draw the library.
    package var renamedFolderOffer: RenamedFolderOffer?
    @ObservationIgnored var renamedFolderSearchTask: Task<Void, Never>?
    /// Debounces selection changes before starting a nearby-folder search.
    /// Keeping this task on the store makes a quick A → B → A change cancel
    /// the earlier waits instead of letting all of them run.
    @ObservationIgnored var renamedFolderSelectionTask: Task<Void, Never>?
    @ObservationIgnored var renamedFolderSelectionDelay = Duration.milliseconds(450)
    @ObservationIgnored var renamedFolderSearchAttempted = Set<URL>()
    @ObservationIgnored internal var renderSources: [UUID: PreviewSourceIdentity] = [:]

    /// The catalog and side files this store reads and writes, resolved once
    /// from the JNL_* overrides when the store is created. A store therefore
    /// keeps saving the files it loaded even if the overrides change later
    /// (the diagnostics run several isolated stores in one process).
    package let storage: LibraryStorageLocations

    /// The key window's undo manager, provided by the root view.
    @ObservationIgnored package weak var undoManager: (any StudioUndoManaging)? {
        didSet { if oldValue !== undoManager { clearEditHistory() } }
    }
    package var editHistory: [EditStep] = []
    package var editPosition = 0
    /// The step that removed a roll last, for the button in its notice.
    var removalStep: UUID?
    @ObservationIgnored var isJumpingHistory = false
    @ObservationIgnored var isApplyingUndoSnapshot = false
    /// Set when loading turned an upside-down flat-field map upright, so the
    /// launch explains the changed renders once.
    @ObservationIgnored var didUpgradeFlatFieldRows = false
    @ObservationIgnored var activeDragID: UUID?
    /// The curve editor has the keyboard: arrows and Delete are for its points.
    @ObservationIgnored package var isEditingCurve = false
    package var curveTool: CurveChannel? {
        didSet { if curveTool != nil { foldedSections.remove(.curve) } }
    }
    @ObservationIgnored var lastUndoCoalescingKey: String?
    @ObservationIgnored var lastUndoRegistration = Date.distantPast

    package static let sortOrderDefaultsKey = "JNLSortOrder"
    package static let selectedRollDefaultsKey = "JNLSelectedRoll"
    package static let exportFolderDefaultsKey = "JNLExportFolder"
    package static let pasteGroupsDefaultsKey = "JNLPasteGroups"
    package static let cropGuideDefaultsKey = "JNLCropGuide"
    package static let softProofDefaultsKey = "JNLSoftProofSettings"

    @ObservationIgnored package var onStartupProgress: ((StartupProgress) -> Void)?

    package internal(set) var sharePreparation: SharePreparation?
    @ObservationIgnored var shareTask: Task<Void, Never>?
    @ObservationIgnored var shareNumber = 0
    @ObservationIgnored var shareCompleted = 0
    @ObservationIgnored var sharePreparationDelay = Duration.milliseconds(500)
    @ObservationIgnored var sharedPhotos: [SharedPhoto] = []
    package internal(set) var isImporting = false { didSet { updateActivity() } }
    /// Shown once an import takes longer than `importDelay`.
    package internal(set) var importProgress: ImportProgress? {
        didSet { if importProgress != oldValue { onImportProgress?(importProgress) } }
    }
    @ObservationIgnored package var onImportProgress: ((ImportProgress?) -> Void)?
    @ObservationIgnored package var importDelay: Duration = .milliseconds(400)
    /// Changes with every file, and is not observed for that reason.
    @ObservationIgnored var importState: ImportProgress?
    package internal(set) var interruptedImport: InterruptedImport?
    @ObservationIgnored var activeImportFile: ImportFile?
    @ObservationIgnored var keepImportRequest = false
    @ObservationIgnored var suspendImport = false
    @ObservationIgnored var offeredImportRevision: SourceFileRevision?
    @ObservationIgnored var stopImportAt: ((ImportCheckpoint) -> Bool)?
    @ObservationIgnored var importID: UUID?
    @ObservationIgnored var importTask: Task<Void, Never>?
    @ObservationIgnored var importPump: Task<Void, Never>?
    /// What the last import added, for the button in its notice.
    var importedPhotos: [UUID] = []
    var importedOneRoll = false
    /// Only a fresh import into an empty window can offer the next step.
    /// Closing the hint or the window forgets it without changing preferences.
    var firstRollID: UUID?
    @ObservationIgnored package private(set) var startup: Task<Void, Never>?
    // Virtualized clients request just their visible cells. Prefetching the
    // first 36 full scans would delay opening a roll on a cold decoder.
    @ObservationIgnored package var thumbnailsOnDemand = false
    @ObservationIgnored package var previewDebounce: Duration = .milliseconds(110)

    /// A transport can await the store's existing render instead of duplicating
    /// development, analysis and thumbnail generation for the same edit.
    package func awaitPreview(settlingEdit: Bool = false) async {
        // A full canvas request after a gesture is an explicit end to the
        // quiet period. Only replace a sleeping edit, never an active render
        // or the search delay that prevents decoding a RAW on each keystroke.
        if settlingEdit, !Task.isCancelled, pendingPreviewDelay == .edit {
            enqueuePreview()
        }
        while let task = previewTask, !Task.isCancelled { await task.value }
    }

    package init(platform: any StudioPlatformServices, makeEngine: () -> any StudioImageEngine) {
        self.platform = platform
        pipeline = makeEngine()
        exportPipeline = makeEngine()
        detailPipeline = makeEngine()
        storage = platform.storage
        let defaults = platform.defaults
        healBrushRadius = Self.storedHealBrushRadius(platform.defaults)
        dustDetectionSensitivity = Self.storedDustSensitivity(platform.defaults)
        contactSheetRecipe = Self.storedContactSheetRecipe(platform.defaults)
        photoPrintSettings = Self.storedPhotoPrintSettings(platform.defaults)
        printMapSettings = Self.storedPrintMapSettings(platform.defaults)
        webAlbumRecipe = Self.storedWebAlbumRecipe(platform.defaults)
        exportPlans = Self.storedExportPlans(platform.defaults)
        exportSameName = platform.defaults.string(forKey: Self.sameNameDefaultsKey).flatMap(SameNamePolicy.init) ?? .rename
        exportAuthor = platform.defaults.string(forKey: Self.authorDefaultsKey) ?? ""
        exportCopyright = platform.defaults.string(forKey: Self.copyrightDefaultsKey) ?? ""
        externalEditor = platform.defaults.string(forKey: Self.externalEditorDefaultsKey).map { URL(fileURLWithPath: $0) }
        dragOutFormat = platform.defaults.string(forKey: Self.dragOutDefaultsKey).flatMap(DragOutFormat.init) ?? .share
        lightboxSettings = Self.storedLightboxSettings(platform.defaults)
        secondDisplaySettings = Self.storedSecondDisplaySettings(platform.defaults)
        tetherSettings = Self.storedTetherSettings(platform.defaults)
        if let data = defaults.data(forKey: Self.softProofDefaultsKey),
           let saved = try? JSONDecoder().decode(SoftProofSettings.self, from: data) {
            softProofSettings = saved
        } else {
            softProofSettings = SoftProofSettings()
        }
        libraryWriter = LibraryWriter(url: storage.library)
        filmKinds = Self.filmKinds(in: defaults)
        places = Self.storedPlaces(defaults)
        if let raw = defaults.string(forKey: Self.sortOrderDefaultsKey),
           let order = AssetSortOrder(rawValue: raw) {
            sortOrder = order
        }
        rollGrouping = defaults.string(forKey: Self.rollGroupingDefaultsKey).flatMap(RollGrouping.init) ?? .none
        foldedRollGroups = Set(defaults.stringArray(forKey: Self.foldedRollGroupsDefaultsKey) ?? [])
        showsNegativeHealth = defaults.bool(forKey: "JNLShowsNegativeHealth")
        foldedSections = Set((defaults.stringArray(forKey: "JNLFoldedSections") ?? []).compactMap(DevelopmentSection.init(rawValue:)))
        photoScope = defaults.string(forKey: "JNLPhotoScope").flatMap(PhotoScope.init) ?? .histogram
        cropGuide = defaults.string(forKey: Self.cropGuideDefaultsKey).flatMap(CropGuide.init) ?? .thirds
        if defaults.object(forKey: Self.pasteGroupsDefaultsKey) != nil {
            let groups = AdjustmentSyncGroups(rawValue: defaults.integer(forKey: Self.pasteGroupsDefaultsKey))
                .intersection(.all)
            pasteGroups = groups.isEmpty ? .standard : groups
        }
        if storage.exportDestination == nil,
           let path = defaults.string(forKey: Self.exportFolderDefaultsKey) {
            // Do not wake a disconnected disk at startup. Bind its identity
            // on the first use of the remembered location.
            exportDestination = ExportDestination(folder: URL(fileURLWithPath: path, isDirectory: true))
        }
        restoreShortcuts()
        recordEvent(.started, detail: ProcessInfo.processInfo.operatingSystemVersionString)
        libraryWriter.observeLockLoss { [weak self] in
            self?.exportQueueTask?.cancel()
            self?.interruptExportProof(.locked)
            self?.updateDockBadge()
        }
        displays = platform.displays
        platform.observeDisplays { [weak self] in self?.displaysDidChange() }
        platform.observeSourceChanges { [weak self] in
            self?.checkSources()
            self?.verifyExportProofSource()
            self?.backupIfDue()
            Task { [weak self] in await self?.refreshRetouched() }
        }
        platform.observeMemoryPressure { [weak self] in
            self?.dropPages()
            self?.interruptExportProof(.busy)
        }
        startup = Task { [weak self] in await self?.bootstrap() }
    }

    deinit {
        renamedFolderSelectionTask?.cancel()
        renamedFolderSearchTask?.cancel()
    }

    /// The rolls to work with. A removed roll waits in the trash and takes no
    /// part in lists, suggestions and targets, but its photos still count as
    /// known originals.
    package var activeRolls: [FilmRoll] { rolls.filter { $0.removedAt == nil } }

    package func activeRoll(_ id: UUID?) -> FilmRoll? {
        rolls.first { $0.id == id && $0.removedAt == nil }
    }

    package var selectedRoll: FilmRoll? {
        rolls.first { $0.id == selectedRollID }
    }

    package var selectedAsset: FilmAsset? {
        guard let selectedAssetID else { return nil }
        return asset(withID: selectedAssetID)
    }

    /// The photos actions apply to, in display order. See `effectiveSelectionIDs`.
    package var selectedAssets: [FilmAsset] {
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return [] }
        if let assets = cachedSelection?.assets { return assets }
        let visible = filteredAssets
        let assets: [FilmAsset]
        if visible.count == ids.count, visible.allSatisfy({ ids.contains($0.id) }) {
            // Select All shares the grid's storage, even in a very large library.
            assets = visible
        } else {
            let shown = visible.filter { ids.contains($0.id) }
            assets = shown.count == ids.count ? shown : rolls.flatMap { $0.assets.filter { ids.contains($0.id) } }
        }
        cachedSelection?.assets = assets
        return assets
    }

    package var selectedAssetCount: Int { selectedAssets.count }

    /// Read-only lookup of any photo in the library by identity.
    package func asset(id: UUID) -> FilmAsset? {
        asset(withID: id)
    }

    /// The roll that owns the selected photo. In cross-roll collections such
    /// as 全部照片 this differs from the last roll opened in the sidebar.
    package var selectedAssetRoll: FilmRoll? {
        guard let selectedAssetID, let location = location(of: selectedAssetID) else {
            return selectedRoll
        }
        return rolls[location.roll]
    }

    /// Automatic film base shared from the selected photo's roll, if any.
    package var activeRollDensityReference: RollDensityReference? {
        guard let selectedAsset else { return nil }
        return rollDensityReference(for: selectedAsset)
    }

    /// The density anchors the selected photo renders with (manual samples,
    /// its own border, the roll base or a frame estimate); nil until the
    /// Float32 density analysis exists.
    package var activeDensityProfile: DensityDevelopmentProfile? {
        guard let selectedAsset, let filmAnalysis, filmAnalysis.densityStatistics != nil else { return nil }
        return DensityDevelopmentProfile(
            analysis: filmAnalysis,
            calibration: selectedAsset.adjustments.densityCalibration,
            sourceFlatFieldRevision: filmAnalysis.sourceFlatFieldRevision,
            rollReference: renderedRollDensityReference(for: selectedAsset)
        )
    }

    package var densityReferencesNeedFlatFieldResampling: Bool {
        guard let calibration = selectedAsset?.adjustments.densityCalibration else { return false }
        return calibration.hasAnyManualReference
            && !calibration.hasAnyManualReference(for: activeFlatFieldRevision)
    }

    package var neutralWhiteBalanceNeedsFlatFieldResampling: Bool {
        guard let correction = selectedAsset?.adjustments.neutralWhiteBalance, correction.isAutomatic != true else { return false }
        return correction.sourceFlatFieldRevision != activeFlatFieldRevision
    }

    /// The width of a photo's scan by its height, as the renderer reads it.
    package func scanAspect(of asset: FilmAsset) -> Double {
        if asset.id == previewAssetID, let aspect = metadata.scanAspect(of: asset) { return aspect }
        return levelAspects[asset.id] ?? asset.filmAnalysis?.apertureLevel?.aspect
            ?? asset.filmAnalysis?.manualApertureLevel?.aspect ?? 1.5
    }

    /// How the selected photo is cut from its scan, with the newest frame.
    package var selectedFraming: ScanFraming? {
        guard var asset = selectedAsset else { return nil }
        if asset.isConverted { asset.filmAnalysis = filmAnalysis }
        return asset.framing(aspect: scanAspect(of: asset))
    }

    package var isSpatialEditing: Bool { spatialEditingMode != .none }

    package var previewCoordinateMapper: PreviewCoordinateMapper {
        if renderedPreviewGeometry.isOriginal, renderedPreviewGeometry.order == nil {
            return PreviewCoordinateMapper(
                quarterTurns: previewOrientation.quarterTurns, horizontallyFlipped: previewOrientation.isFlipped
            )
        }
        let adjustments = selectedAsset?.adjustments ?? .neutral
        let geometry = renderedPreviewGeometry
        let isUpright = renderedFraming?.canvas != nil
        let size = previewImage?.size ?? CGSize()
        let renderedAspect = size.height > 0 ? Double(size.width / size.height) : 1
        return PreviewCoordinateMapper(
            sourceViewport: renderedFraming?.window ?? .wholeFrame,
            quarterTurns: adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true,
            straightenDegrees: isUpright ? 0 : geometry.straightenDegrees,
            // Geometry correction keeps the aspect ratio, so the picture's
            // aspect is the rendered preview's before its crop.
            displayAspect: PreviewCoordinateMapper.frameAspect(renderedAspect: renderedAspect, crop: geometry.crop),
            keystoneVertical: isUpright ? 0 : geometry.keystoneVertical,
            keystoneHorizontal: isUpright ? 0 : geometry.keystoneHorizontal,
            crop: geometry.crop,
            level: renderedFraming?.canvas?.level
        )
    }

    package var canDevelopSelection: Bool {
        selectedSection != .trash
            && selectedAsset.map { !isSourceMissing($0) } == true
    }

    /// True when more than one visible photo is selected; batch actions then
    /// apply to the selection instead of the whole collection.
    package var hasMultipleSelection: Bool {
        effectiveSelectionIDs.count > 1
    }

    @ObservationIgnored private var keepingAwake = false

    func updateActivity() {
        renderPagesAhead()
        let active = batchTask != nil || exportQueueTask != nil || contactSheetTask != nil || videoExportTask != nil
            || photoPrintTask != nil || webAlbumTask != nil || tetherTask != nil || isImporting || archive.busy
        guard active != keepingAwake else { return }
        keepingAwake = active
        platform.keepAwake(active)
    }

    /// Work a restart would cut short: an import, a batch conversion, queued or running
    /// exports, photos coming in from the camera, or edits a write-protected library would ask about on quit.
    package var blocksUpdateRestart: Bool {
        isBatchRunning
            || archive.busy
            || videoExportTask != nil
            || sharePreparation?.threeLight != nil || sharePreparation?.exposureBracket != nil
            || isImporting
            || (pendingExportCount > 0 && !isExportQueuePaused)
            || contactSheet?.isPrinting == true
            || photoPrint?.isPrinting == true
            || webAlbum?.isWriting == true
            || tether != nil
            || (isLibraryWriteProtected && hasUnsavedReadOnlyChanges)
    }

    /// The ordered photos shown in the contact sheet and filmstrip. Views read
    /// this many times per update, so the result is cached until the library,
    /// collection, search, filter or sort order changes.
    package var filteredAssets: [FilmAsset] {
        _ = visibleAssetsRevision
        if let cachedVisibleAssets { return cachedVisibleAssets }
        let assets = computeVisibleAssets()
        cachedVisibleAssets = assets
        return assets
    }

    /// Photos in the current collection before search and attribute filters,
    /// used to tell "empty collection" apart from "everything filtered out".
    package var unfilteredCollectionCount: Int {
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
            activeAssets.filter { !$0.isDeveloped }
        case .missingOriginals:
            activeAssets.filter(isSourceMissing)
        case .recentlyEdited:
            activeAssets.filter(\.isEdited)
        case .trash:
            allAssets.filter { $0.trashedAt != nil }
        case .smartAlbum:
            selectedAlbum.map(photos) ?? selectedPhotoAlbum.map(photos) ?? []
        }
    }

    private func computeVisibleAssets() -> [FilmAsset] {
        var assets = collectionAssets()

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            let search = LibrarySearch(query)
            let tests = rolls.map { search.matcher(in: $0, isMissing: isSourceMissing, exportState: exportState) }
            assets = assets.filter { asset in
                location(of: asset.id).map { tests[$0.roll](asset) } == true
            }
        }
        if libraryFilter.isActive {
            assets = assets.filter { libraryFilter.matches($0, exportState: exportState) }
        }
        return showsAlbumOrder ? assets : sorted(assets)
    }

    /// The order of the grid.
    func sorted(_ assets: [FilmAsset]) -> [FilmAsset] {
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
        case .frameNumber:
            return sortedByFrameNumber(assets)
        }
    }

    package var allAssetCount: Int { libraryCounts.all }
    package var favoriteCount: Int { libraryCounts.favorites }
    package var editedCount: Int { libraryCounts.edited }
    package var recentImportCount: Int { libraryCounts.recentImports }
    package var trashCount: Int { libraryCounts.trash }
    package var missingOriginalCount: Int { libraryCounts.missing }
    package var unconvertedCount: Int { libraryCounts.unconverted }
    package func photoCount(ofAlbum id: UUID) -> Int { libraryCounts.albums[id] ?? 0 }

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
                if !asset.isDeveloped { counts.unconverted += 1 }
                if asset.importedAt >= recentCutoff { counts.recentImports += 1 }
                if isSourceMissing(asset) { counts.missing += 1 }
            }
        }
        for album in smartAlbums {
            counts.albums[album.id] = rolls.reduce(0) { total, roll in
                let matches = album.matcher(in: roll, isMissing: isSourceMissing, exportState: exportState)
                return total + roll.assets.count { $0.trashedAt == nil && matches($0) }
            }
        }
        for album in photoAlbums { counts.albums[album.id] = photos(in: album).count }
        cachedCounts = counts
        return counts
    }

    package var selectedRollActiveCount: Int {
        selectedRoll?.assets.filter { $0.trashedAt == nil }.count ?? 0
    }

    package var collectionTitle: String {
        if activeRolls.isEmpty, selectedSection == .roll { return L10n.text("图库") }
        if let name = selectedAlbum?.name ?? selectedPhotoAlbum?.name { return name }
        return selectedSection == .roll ? (selectedRoll?.name ?? L10n.text("未选择胶卷")) : selectedSection.title
    }

    package var allAssets: [FilmAsset] {
        rolls.flatMap(\.assets)
    }

    private var activeAssets: [FilmAsset] {
        allAssets.filter { $0.trashedAt == nil }
    }

    /// Goes on with the last photo, or begins with the first for commands that
    /// treat the whole roll.
    package func selectRoll(_ id: UUID, showing photo: UUID? = nil, resuming: Bool = true) async {
        guard activeRoll(id) != nil else { return }
        rememberPlace()
        invalidateWhiteBalanceSampling()
        selectedRollID = id
        selectedSection = .roll
        searchText = ""
        // Resetting the search may have scheduled a debounced render.
        invalidatePreviewRendering()
        // A photo the grid shows. The roll's own first photo may be
        // hidden by the attribute filter or sorted elsewhere; selecting it
        // previewed, and let Delete trash, a photo that is not in the grid.
        let visible = filteredAssets
        let firstID = visible.first { $0.id == photo }?.id ?? (resuming ? startingPhoto() : visible.first?.id)
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        let hasPhotos = selectedRoll?.assets.contains { $0.trashedAt == nil } == true
        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: hasPhotos ? StudioMessage("studio.noneMatch", "没有符合条件的照片") : StudioMessage("studio.emptyRoll", "这个胶卷暂时没有照片")
        )
    }

    /// Loads the thumbnails of the collection just opened, then previews its
    /// first photo unless the user moved on meanwhile: another collection,
    /// another photo or a multiple selection made while thumbnails loaded
    /// stands, and has already rendered its own preview.
    func showOpenedCollection(firstID: UUID?, emptyMessage: StudioMessage) async {
        collectionNavigation &+= 1
        placeDidChange()
        let navigation = collectionNavigation
        await loadThumbnails(beforePreview: true)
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
    package func previewAfterLoading(_ firstID: UUID) async {
        guard selectedAssetID == firstID else { return }
        if selectedAssetIDs == [firstID] {
            await selectAsset(firstID)
        } else {
            syncActiveDevelopmentPreset()
            await renderSelectedPreview()
        }
    }

    package func selectSection(_ section: LibrarySection) async {
        rememberPlace()
        await openSection(section)
    }

    func openSection(_ section: LibrarySection) async {
        invalidateWhiteBalanceSampling()
        selectedSection = section
        searchText = ""
        invalidatePreviewRendering()
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)

        let firstID = startingPhoto()
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID

        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: section == .trash ? StudioMessage("studio.emptyBin", "回收站为空") : StudioMessage("studio.emptyAlbum", "这个相簿暂时没有照片")
        )
    }

    package func selectAsset(_ id: UUID, mode: AssetSelectionMode = .single) async {
        guard applySelection(id, mode: mode) else { return }
        await renderSelectedPreview()
    }

    /// Selects now and renders the preview in the background, for callers
    /// that act on the selection in the same turn (context menus).
    package func selectAssetWithoutWaiting(_ id: UUID, mode: AssetSelectionMode = .single) {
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
            clearPreview(message: StudioMessage("studio.noSelection", "未选择照片"))
            return false
        }
        syncActiveDevelopmentPreset()
        return true
    }

    /// Refuses whole-library edits up front while a batch runs, so no panel
    /// or dialog is filled in only to be discarded.
    package func refuseDuringBatch(_ action: String) -> Bool {
        guard isBatchRunning else { return false }
        alert = StudioMessage(native: L10n.text("批量去色罩进行中，请在完成或取消后再%@。", L10n.text(action)), key: "studio.busy")
        return true
    }

    package func importWithPanel(into rollID: UUID? = nil) {
        guard !refuseDuringBatch("导入"), !refuseDuringImport() else { return }
        let urls = platform.choose(.importPhotos)
        guard !urls.isEmpty else { return }
        Task { await importURLs(urls, into: rollID) }
    }

    /// The work behind `importURLs`. Until the photos are in the library it
    /// can be cancelled without a trace.
    func runImport(_ urls: [URL], into targetRollID: UUID?, id: UUID) async {
        func isCancelled() -> Bool { importCancelled(id) }
        let resumed = activeImportFile != nil
        do {
            let found = try await beginImport(urls, into: targetRollID)
            guard !isCancelled(), !interrupted(at: .prepared) else { return }
            try await importFiles(found, source: urls.first, into: targetRollID, id: id)
        } catch {
            guard !isCancelled(), !(error is CancellationError) else { return }
            if resumed { keepImportRequest = true }
            if case ImportRequest.Failure.source(let url) = error {
                alert = resumed ? .init("import.reconnect", "无法核对“%@”。请接回原磁盘并检查读取权限后继续。若文件已变动，请放弃这次导入，重新选择文件。", url.lastPathComponent) : .importUnavailable(url)
            } else {
                alert = requestError
            }
        }
    }

    private func importFiles(_ found: ImportFiles, source: URL?, into targetRollID: UUID?, id: UUID) async throws {
        func isCancelled() -> Bool { importCancelled(id) }
        if let failure = found.failure { alert = failure; return }
        let intake = await prepareCard(found.files, roll: targetRollID.flatMap(activeRoll))
        guard !isCancelled(), let intake else { return }
        let files = intake.files
        if files.isEmpty, intake.folder != nil {
            statusNotice = StudioMessage("studio.import", "已导入 %@ 张", 0) + intake.detail
            return
        }
        importState = ImportProgress()
        importState?.activity = "import.checking"
        let originals = allAssets.filter { $0.trashedAt == nil }.map(\.url)
        let trashed = allAssets.filter { $0.trashedAt != nil }.map(\.url)
        let lookup = Task.detached(priority: .userInitiated) {
            let duplicates = ImportDuplicates.matches(in: files, originals: originals)
            return (duplicates, ImportDuplicates.matches(in: files.filter { duplicates[$0] == nil }, originals: trashed))
        }
        let (linked, removed) = await withTaskCancellationHandler { await lookup.value } onCancel: { lookup.cancel() }
        let duplicates = Set(linked.keys), inTrash = Set(removed.keys)
        guard !isCancelled() else { return }
        guard !files.isEmpty else {
            alert = StudioMessage("studio.invalidImport", "没有找到支持的 RAW、JPEG、PNG、HEIC 或 TIFF 文件。")
            return
        }

        let sourceFolder = intake.folder ?? activeImportFile?.request.folder ?? source.flatMap { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
        let rollName = sourceFolder?.deletingPathExtension().lastPathComponent ?? L10n.text("新胶卷")
        var incoming = files
        let count = files.count { duplicates.contains($0) || inTrash.contains($0) }
        var restoring = Set<UUID>()
        if count > 0 {
            var prompt = StudioPrompt(kind: .duplicateImport,
                title: StudioMessage("studio.duplicates", "图库中已有 %@ 张照片", count),
                accept: StudioMessage("studio.importAnyway", "仍然导入"),
                cancel: StudioMessage("studio.skipDuplicates", "跳过重复照片"))
            prompt.candidates = files.compactMap { file in
                guard let existing = linked[file] ?? removed[file] else { return nil }
                return file.standardizedFileURL == existing.standardizedFileURL ? file.path : file.path + "\n↔ " + existing.path
            }
            let waiting = files.count(where: inTrash.contains)
            if waiting > 0 {
                prompt.message = StudioMessage("studio.duplicatesInTrash", "其中 %@ 张在回收站里。", waiting)
                prompt.alternative = StudioMessage("studio.restoreDuplicates", "从回收站恢复 %@ 张", waiting)
            }
            let answer = await askDuringImport(prompt)
            guard !isCancelled() else { return }
            if answer == StudioPrompt.cancelImportAnswer {
                cancelImport()
                return
            }
            // The question can stay up while either side is changed or disconnected.
            let compare = Task.detached(priority: .userInitiated) {
                for (incoming, original) in linked.merging(removed, uniquingKeysWith: { first, _ in first }) {
                    if Task.isCancelled { return false }
                    if incoming.standardizedFileURL == original.standardizedFileURL { continue }
                    guard let bytes = SourceFileRevision(incoming)?.size,
                          (try? CardCopy.identical(incoming, original, bytes: bytes)) == true else { return false }
                }
                return true
            }
            let valid = await withTaskCancellationHandler { await compare.value } onCancel: { compare.cancel() }
            guard !isCancelled() else { return }
            guard valid else { alert = .importChanged; return }
            if answer == StudioPrompt.alternativeAnswer { restoring = await photosInTrash(of: inTrash) }
            guard !isCancelled() else { return }
            if answer == nil || answer == StudioPrompt.alternativeAnswer {
                incoming.removeAll { duplicates.contains($0) || inTrash.contains($0) }
            }
        }
        if incoming.isEmpty, !restoring.isEmpty {
            activeImportFile?.request.restoredOnly = Array(restoring)
            try await checkpoint()
            if let request = activeImportFile?.request { try await checkOriginals(request) }
            guard !isCancelled(), publishImport(rolls, restoring: restoring) else { return }
            endImport(id)
            await restoreDuplicates(restoring)
            return
        }
        activeImportFile?.request.restoredOnly = nil
        let notice = StudioMessage("studio.import", "已导入 %@ 张", incoming.count)
        var detail = !restoring.isEmpty ? StudioMessage("studio.restoredDuplicates", "，从回收站恢复 %@ 张", restoring.count)
            : count == 0 ? .empty : incoming.count == files.count
            ? StudioMessage("studio.includingDuplicates", "，含重复照片 %@ 张", count)
            : StudioMessage("studio.skippedDuplicates", "，跳过重复照片 %@ 张", count)
        detail += intake.detail
        guard !incoming.isEmpty else { statusNotice = notice + detail; return }
        var groups = [ImportGroup(folder: sourceFolder ?? files[0].deletingLastPathComponent(), name: rollName, files: incoming)]
        if targetRollID == nil, case let folders = ImportGroup.groups(of: incoming), folders.count > 1 {
            var split = activeImportFile?.request.split
            if split == nil {
                let answer = await askDuringImport(StudioPrompt(kind: .importFolders,
                    title: StudioMessage("studio.folders", "找到 %@ 个文件夹，共 %@ 张", folders.count, incoming.count),
                    accept: StudioMessage("studio.rollPerFolder", "每个文件夹一卷"),
                    alternative: StudioMessage("studio.singleRoll", "全部放进一卷")))
                guard let answer, !isCancelled() else { return }
                split = answer != StudioPrompt.alternativeAnswer
                activeImportFile?.request.split = split
                try await checkpoint()
            }
            if split == true {
                groups = folders
                detail += StudioMessage("studio.intoRolls", "，分成 %@ 卷", folders.count)
            }
        } else if targetRollID == nil, incoming.count < files.count {
            // One folder is left of several once the known photos are gone.
            let all = ImportGroup.groups(of: files)
            if all.count > 1, let left = all.first(where: { $0.files.contains(incoming[0]) }) {
                groups = [ImportGroup(folder: left.folder, name: left.name, files: incoming)]
            }
        }
        let assets = try await readCheckedImport(groups.flatMap(\.files))
        guard !isCancelled() else { return }
        _ = try await finishImport(assets, groups: groups, id: id, source: incoming.first, into: targetRollID,
                                   restoring: restoring, undoNotice: intake.undoNotice, detail: detail,
                                   intake: intake, offline: found.offline)
    }

    private func importCancelled(_ id: UUID) -> Bool {
        guard Task.isCancelled else { return false }
        endImport(id)
        statusNotice = StudioMessage("studio.importCancelled", "已取消导入")
        return true
    }

    nonisolated static func filesForImport(_ urls: [URL]) async -> ImportFiles {
        let search = Task.detached(priority: .userInitiated) {
            var found = ImportFiles()
            for url in urls {
                if Task.isCancelled { break }
                // An explicitly linked offline photo is different from a file
                // that was just enumerated and disappeared during this import.
                if !url.hasDirectoryPath, !FileManager.default.fileExists(atPath: url.path) {
                    // Picker paths can lose their trailing slash once the
                    // folder is gone. Only supported photos can be linked.
                    guard StudioGeometry.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                        found.failure = .importUnavailable(url)
                        break
                    }
                    found.offline.insert(url)
                }
                let files = Self.expandURL(url) { found.failure = .importUnavailable($0) }
                if found.failure != nil { break }
                found.files += files.filter { !$0.hasDirectoryPath && StudioGeometry.supportedExtensions.contains($0.pathExtension.lowercased()) }
            }
            found.files.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            return found
        }
        return await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
    }

    /// Interactive import and Shortcuts share the rig, undo, selection and save steps.
    func finishImport(
        _ assets: [FilmAsset], groups: [ImportGroup], id: UUID, source: URL?, into targetRollID: UUID? = nil,
        restoring: Set<UUID> = [], undoNotice: StudioMessage? = nil, detail: StudioMessage = .empty, requiresWrite: Bool = false,
        intake: CardIntake? = nil, offline: Set<URL> = []
    ) async throws -> UUID? {
        let notice = StudioMessage("studio.import", "已导入 %@ 张", assets.count)
        var detail = detail
        func isCancelled() -> Bool { importCancelled(id) }
        // Flat-field validation and a batch can take minutes. Verify the
        // complete set, including both card copies, after those waits.
        func ready() async throws -> Bool {
            guard let intake else { return !isCancelled() }
            repeat {
                await awaitBatch()
                try Task.checkCancellation()
                let request = activeImportFile?.request
                let check = Task.detached(priority: .userInitiated) { () throws -> StudioMessage? in
                    if let failure = intake.failureAfterReading(assets, offline: offline) { return failure }
                    try request?.checkFiles()
                    return nil
                }
                let failure = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
                guard !isCancelled() else { return false }
                if let failure { alert = failure; return false }
            } while isBatchRunning
            return true
        }
        guard !isCancelled() else { return nil }
        await awaitBatch()
        let known = Set(targetRollID.flatMap(activeRoll)?.assets.map(\.id) ?? [])
        if let targetRollID {
            let profile = activeRoll(targetRollID)?.flatFieldProfile
            if let profile, profile.isEnabled {
                do {
                    try await pipeline.validateFlatFieldProfile(profile, for: Set(assets.map(FlatFieldSource.init)), materializationDimension: 96)
                } catch {
                    alert = .failure(error)
                    return nil
                }
                await awaitBatch()
            }
            guard try await ready() else { return nil }
            guard let index = rolls.firstIndex(where: { $0.id == targetRollID && $0.removedAt == nil }),
                  rolls[index].flatFieldProfile == profile else {
                alert = StudioMessage("studio.changed", "导入期间胶卷或平场已更改，请重新导入。")
                return nil
            }
            var proposal = rolls
            proposal[index].appendImportedSources(assets)
            guard publishImport(proposal, restoring: restoring),
                  registerUndo(.init(.importIntoRoll), undoNotice: undoNotice) else { return nil }
            rolls[index] = proposal[index]
            selectedRollID = targetRollID
            importedPhotos = rolls[index].assets.map(\.id).filter { !known.contains($0) }
            importedOneRoll = false
        } else {
            guard !isCancelled() else { return nil }
            var added: [FilmRoll] = [], rest = assets[...]
            let rig = scanRigs.current.map(preparedRig)
            var skipped = false
            for group in groups {
                var roll = FilmRoll(name: group.name, sourceFolder: group.folder, rawOrientationPolicy: rig?.policy ?? lastRAWPolicy)
                roll.appendImportedSources(Array(rest.prefix(group.files.count)))
                if let rig {
                    let offset = assets.count - rest.count
                    roll.flatFieldProfile = await checkedProfile(rig, photos: roll.assets) { i, name in
                        importState = ImportProgress(completed: offset + i, total: assets.count, filename: name)
                    }
                    guard !isCancelled() else { return nil }
                    skipped = skipped || (rig.profile != nil && roll.flatFieldProfile == nil)
                    for i in roll.assets.indices { rig.apply(to: &roll.assets[i]) }
                }
                rest = rest.dropFirst(group.files.count)
                added.append(roll)
            }
            if let rig {
                detail += rigNotice(rig, skipped: skipped)
                await awaitBatch()
                guard !isCancelled() else { return nil }
            }
            guard try await ready() else { return nil }
            guard !requiresWrite || (!isLibraryWriteProtected && libraryWriter.canWrite()) else { return nil }
            guard publishImport(rolls + added, restoring: restoring) else { return nil }
            guard registerUndo(.init(.importFilm), undoNotice: undoNotice) else { return nil }
            firstRollID = rolls.isEmpty && added.count == 1 && !requiresWrite ? added.first?.id : nil
            rolls += added
            selectedRollID = added.first?.id
            importedPhotos = added.flatMap { $0.assets.map(\.id) }
            importedOneRoll = added.count == 1
        }
        let importedID = selectedRollID
        let committed = activeImportFile != nil
        endImport(id)
        takeFromTrash(restoring)
        selectedSection = .roll
        // As in `selectRoll`: the first photo the grid shows.
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        if !committed { saveLibrary() }
        recordEvent(.imported, source: source)
        statusNotice = notice + detail
        await showOpenedCollection(
            firstID: firstID,
            emptyMessage: StudioMessage("studio.filtered", "已导入 %@ 张，当前筛选条件下没有可显示的照片", assets.count) + detail
        )
        // Developing the first photo of a large scan can outlast the notice.
        repeatAnswer(notice + detail)
        if convertsImports {
            await awaitBatch()
            convertImport()
        }
        return importedID
    }

    /// One photo at once; several as a batch of those that are not done yet.
    package func convertSelected() {
        guard !hasMultipleSelection || selectedSection == .trash else { return convertSelection() }
        guard selectedSection != .trash, let selectedAsset, selectedAsset.isSlide != true else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo(.init(.convert), changing: photoInView) else { return }
        mutateSelectedAsset { asset in
            asset.filmAnalysis?.densityStatistics = nil
            asset.adjustments.negativeConversionMethod = .densityV1
            asset.adjustments.removeAutomaticBalance()
            asset.isConverted = true
            asset.isEdited = true
        }
        photosAwaitingRollWhite.insert(selectedAsset.id)
        filmAnalysis?.densityStatistics = nil
        syncActiveDevelopmentPreset()
        statusNotice = StudioMessage("studio.analysis", "正在分析片基色罩…")
        schedulePreviewRender()
    }

    package func reanalyzeSelectedFilm() {
        guard let asset = selectedAsset, asset.isConverted, selectedSection != .trash else { return }
        invalidateWhiteBalanceSampling()
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        let photos = selectedAssets.filter { $0.isConverted && $0.isSlide != true && !isSourceMissing($0) }
        if hasMultipleSelection, photos.count > 1 { return measureAgain(photos.map(\.id)) }
        guard registerUndo("重新分析画幅与片基", changing: photoInView) else { return }
        mutateAsset(asset.id) {
            $0.filmAnalysis?.densityStatistics = nil
            $0.adjustments.removeAutomaticBalance()
        }
        photosAwaitingRollWhite.insert(asset.id)
        filmAnalysis?.densityStatistics = nil
        showFilmAnalysisOverlay = true
        saveLibrary()
        statusNotice = StudioMessage("studio.analyzing", "正在重新识别画幅与片基…")
        Task { [weak self] in
            await self?.renderSelectedPreview(forceAnalysis: true)
        }
    }

    package func resetSelected() {
        let selected = effectiveSelectionIDs, ids = changeable(selected, orSay: true)
        guard !ids.isEmpty else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo(ids.count > 1 ? .init(.resetMany, value: String(ids.count)) : "重置调整", changing: ids) else { return }

        for id in ids {
            guard let index = location(of: id)?.roll else { continue }
            let policy = rolls[index].resolvedRAWOrientationPolicy
            // Resetting one version must not undo the crop and the dust
            // repairs its virtual copies use as well.
            let shared = asset(withID: id).flatMap { copyFamily(of: $0).count > 1 ? $0 : nil }
            mutateAsset(id) { asset in
                asset.adjustments = asset.startingAdjustments
                asset.resetOrientation(for: policy)
                asset.filmAnalysis = nil
                asset.isConverted = false
                asset.isEdited = false
                if let shared { asset.shareFraming(of: shared) }
                asset.isEdited = false
            }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        let left = leftAlone(of: selected)
        statusNotice = left.parts.isEmpty
            ? ids.count > 1 ? StudioMessage("studio.resettingFrames", "正在重置 %@ 张…", ids.count) : StudioMessage("studio.resetting", "正在重置…")
            : StudioMessage("studio.resetSome", "已重置 %@ 张", ids.count) + left

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
        }
    }

    package func setMixer(_ bands: [MixerBand]) {
        var a = FilmAdjustments.neutral
        a.colorMixer = bands
        updateAdjustment(\.colorMixer, a.activeMixer, actionName: .init(.colorMixer))
    }

    package func toggleSection(_ section: DevelopmentSection) {
        guard let current = selectedAsset?.adjustments, registerUndo(.init(.pausedSections), changing: photoInView) else { return }
        let paused = DevelopmentSection.allCases.filter {
            (current.pausedSections?.contains($0) == true) != ($0 == section)
        }
        isShowingOriginal = false
        mutateSelectedAsset {
            $0.adjustments.pausedSections = paused.isEmpty ? nil : paused
            $0.isEdited = true
        }
        schedulePreviewRender()
    }

    package func setExposure(_ value: Double) { updateAdjustment(\.exposure, value, actionName: control(.exposure).editAction) }
    package func setContrast(_ value: Double) { updateAdjustment(\.contrast, value, actionName: control(.contrast).editAction) }
    package func setHighlights(_ value: Double) {
        // The legacy tone model cannot brighten highlights.
        updateAdjustment(\.highlights, value, actionName: control(.highlights).editAction, adoptingToneLevels: value > 0)
    }
    package func setShadows(_ value: Double) { updateAdjustment(\.shadows, value, actionName: control(.shadows).editAction) }
    package func setWhites(_ value: Double) {
        updateAdjustment(\.whites, value, actionName: control(.whites).editAction, adoptingToneLevels: true)
    }
    package func setBlacks(_ value: Double) {
        updateAdjustment(\.blacks, value, actionName: control(.blacks).editAction, adoptingToneLevels: true)
    }
    package func setSaturation(_ value: Double) { updateAdjustment(\.saturation, value, actionName: control(.saturation).editAction) }
    package func setTemperature(_ value: Double) { updateAdjustment(\.temperature, value, actionName: control(.temperature).editAction) }
    package func setTint(_ value: Double) { updateAdjustment(\.tint, value, actionName: control(.tint).editAction) }

    package func setPaperResponse(_ response: ColorPaperResponse) {
        updateAdjustment(\.paperResponse, response, actionName: .init(.paperResponse))
    }

    package func setNegativeConversionMethod(_ method: NegativeConversionMethod) {
        guard selectedSection != .trash, let selectedAsset else { return }
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        guard registerUndo(.init(.negativeConversionMethod), changing: photoInView) else { return }
        mutateSelectedAsset { asset in
            asset.adjustments.negativeConversionMethod = method
            asset.isEdited = true
        }
        filmAnalysis = selectedAsset.filmAnalysis
        saveLibrary()
        schedulePreviewRender()
        statusNotice = method == .densityV1 ? StudioMessage("studio.density", "已切换为 JNL 密度显影") : StudioMessage("studio.legacy", "已切换为 0.14 兼容显影")
    }

    package func beginDensityFilmBaseSampling() {
        beginDensityReferenceSampling(mode: .densityFilmBase)
    }

    package func beginDensityMaximumSampling() {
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
            alert = StudioMessage("studio.convertFirst", "请先选择并转换一张可用底片")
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
        statusNotice = mode == .densityFilmBase
            ? StudioMessage("studio.dmin", "点选未曝光、均匀的橙色透明片基（Dmin）")
            : StudioMessage("studio.dmax", "点选充分曝光的黑色片头或最密区域（Dmax）")
    }

    package func requestDensityReferenceSample(at point: NormalizedPoint) {
        guard
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash,
            isShowingOriginal,
            isDensityReferencePreviewReady,
            spatialEditingMode == .densityFilmBase || spatialEditingMode == .densityMaximum
        else {
            if spatialEditingMode == .densityFilmBase || spatialEditingMode == .densityMaximum {
                statusNotice = StudioMessage("studio.preparing", "正在准备未调整原片，请稍候再点取")
            }
            return
        }
        let mode = spatialEditingMode
        let flatFieldProfileSnapshot = flatFieldProfile(for: asset)
        let flatFieldRevision = flatFieldProfileSnapshot?.effectiveRenderRevision
        densityReferenceTask?.cancel()
        densityReferenceSampleGeneration &+= 1
        let generation = densityReferenceSampleGeneration
        statusNotice = StudioMessage("studio.reading", "正在读取线性密度参考…")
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
                flatFieldProfile: flatFieldProfileSnapshot, sampleRadius: 0.012, maxDimension: 2_400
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
            // A frame with a sample of its own no longer shares the range.
            if calibration.filmBase?.isRollWhite == true { calibration = calibration.withoutRollWhite }
            if mode == .densityFilmBase {
                calibration.filmBase = reference
            } else {
                calibration.maximumDensity = reference
            }
            guard densityCalibrationIsPlausible(
                calibration,
                flatFieldRevision: expectedFlatFieldRevision
            ) else {
                alert = StudioMessage("studio.invalidRange", "Dmin 必须比 Dmax 更透亮；请分别选择橙色透明片基和充分曝光的深色片头")
                statusNotice = StudioMessage("studio.noDensity", "密度参考未应用")
                return
            }
            guard registerUndo(mode == .densityFilmBase ? .init(.densityFilmBase) : .init(.maximumDensity), changing: [asset.id]) else {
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
            let saved = mode == .densityFilmBase ? StudioMessage("studio.savedMin", "Dmin 片基参考已保存") : StudioMessage("studio.savedMax", "Dmax 最大密度参考已保存")
            statusNotice = saved
            await renderSelectedPreview()
            guard generation == densityReferenceSampleGeneration,
                  selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  flatFieldProfile(for: current)?.effectiveRenderRevision
                    == expectedFlatFieldRevision else { return }
            repeatAnswer(saved)
        } catch {
            if error is CancellationError { return }
            guard isCurrentDensityReferenceSample(
                generation,
                mode: mode,
                snapshot: asset,
                expectedFlatFieldRevision: expectedFlatFieldRevision
            ) else { return }
            alert = .failure(error)
            statusNotice = StudioMessage("studio.retryDensity", "密度参考未应用，请重新取样")
        }
    }

    package func clearDensityCalibration() {
        guard selectedAsset?.adjustments.densityCalibration != nil else { return }
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        // For a frame that shares the range of its roll, automatic is its own.
        if selectedAsset.flatMap(sharedRangeRole) == .shared, !hasMultipleSelection { return toggleOwnRange() }
        guard registerUndo(.init(.densityCalibration), changing: photoInView) else { return }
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
        statusNotice = StudioMessage("studio.automatic", "已恢复自动密度参考")
    }

    package func synchronizeDensityCalibrationToCurrentRoll() {
        guard
            let source = selectedAsset,
            let calibration = source.adjustments.densityCalibration?.withoutRollWhite,
            calibration.hasAnyManualReference(for: activeFlatFieldRevision),
            let rollIndex = rolls.firstIndex(where: { $0.assets.contains(where: { $0.id == source.id }) })
        else { return }
        let sharedBase = calibration.filmBaseReference(for: activeFlatFieldRevision)?.withoutSpatialMarker()
        let sharedMaximum = calibration.maximumDensityReference(for: activeFlatFieldRevision)?.withoutSpatialMarker()
        let ids = changeable(rolls[rollIndex].assets.map(\.id))
        guard registerUndo(.init(.syncDensity), changing: ids) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.negativeConversionMethod = .densityV1
                // Keep the visible markers on the source frame; coordinates
                // are removed only from the other frames in the roll. Only
                // Dmin/Dmax travel: each frame keeps its own chart calibration.
                if id == source.id {
                    // Unchanged.
                } else {
                    var target = asset.adjustments.densityCalibration ?? DensityCalibration()
                    if target.filmBase?.isRollWhite == true { target = target.withoutRollWhite }
                    target.filmBase = sharedBase
                    if sharedMaximum != nil || target.maximumDensity?.isRollWhite != true { target.maximumDensity = sharedMaximum }
                    asset.adjustments.densityCalibration = target.isEmpty ? nil : target
                }
                asset.isEdited = true
            }
        }
        saveLibrary()
        answer(StudioMessage("studio.syncDensity", "已将密度参考同步到当前胶卷 %@ 张（同一灯源与相机曝光）", ids.count) + leftAlone(of: rolls[rollIndex].assets.map(\.id)))
    }

    package func beginNeutralWhiteBalanceSampling() {
        guard
            selectedSection != .trash,
            selectedAsset?.isDeveloped == true,
            selectedAsset.map({ !isSourceMissing($0) }) == true
        else {
            alert = StudioMessage("studio.convertFirst", "请先选择并转换一张可用底片")
            return
        }
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        refreshPreviewIfGeometryStale()
        spatialEditingMode = .neutralWhiteBalance
        statusNotice = StudioMessage("studio.neutral", "在主体画幅内点选有细节的中性灰或白色区域")
    }

    package func requestNeutralWhiteBalanceSample(at point: NormalizedPoint) {
        guard
            let asset = selectedAsset,
            asset.isDeveloped,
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
        statusNotice = StudioMessage("studio.analyzingNeutral", "正在分析中性区域…")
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
                rollDensityReference: rollDensityReferenceSnapshot, sampleRadius: 0.012, maxDimension: 1_800
            )
            guard correction.sourceFlatFieldRevision == expectedFlatFieldRevision,
                  isCurrentWhiteBalanceSample(
                    generation,
                    snapshot: asset,
                    expectedFlatFieldRevision: expectedFlatFieldRevision
                  ) else { return }
            guard registerUndo(.init(.sampleWhite), changing: [asset.id]) else {
                finishSpatialEditing(silent: true)
                return
            }
            mutateAsset(asset.id) { storedAsset in
                storedAsset.adjustments.neutralWhiteBalance = correction
                storedAsset.isEdited = true
            }
            spatialEditingMode = .none
            saveLibrary()
            let saved = StudioMessage("studio.neutralSaved", "区域白平衡已取样并保存")
            statusNotice = saved
            await renderSelectedPreview()
            guard generation == whiteBalanceSampleGeneration,
                  selectedAssetID == asset.id,
                  let current = self.asset(withID: asset.id),
                  flatFieldProfile(for: current)?.effectiveRenderRevision
                    == expectedFlatFieldRevision else { return }
            repeatAnswer(saved)
        } catch {
            if error is CancellationError { return }
            guard isCurrentWhiteBalanceSample(
                generation,
                snapshot: asset,
                expectedFlatFieldRevision: expectedFlatFieldRevision
            ) else { return }
            alert = .failure(error)
            statusNotice = StudioMessage("studio.retryNeutral", "取样未应用，请重新选择中性区域")
        }
    }

    package func sampleNeutralWhiteBalanceAtApertureCenter() {
        requestNeutralWhiteBalanceSample(at: selectedFraming?.scanCenter ?? .center)
    }

    package func setNeutralWhiteBalanceStrength(_ value: Double) {
        guard var correction = selectedAsset?.adjustments.neutralWhiteBalance else { return }
        let strength = min(1, max(0, value))
        guard abs(strength - correction.strength) > 0.000_001 else { return }
        correction.strength = strength
        if let selectedAssetID {
            guard registerUndo(.init(.neutralWhiteBalance), coalescing: "wb-strength|\(selectedAssetID)", changing: photoInView) else { return }
        }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.neutralWhiteBalance = correction
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    package func clearNeutralWhiteBalance() {
        guard selectedAsset?.adjustments.neutralWhiteBalance != nil else { return }
        isShowingOriginal = false
        let isAutomatic = selectedAsset?.adjustments.neutralWhiteBalance?.isAutomatic == true
        guard registerUndo(isAutomatic ? "移除自动白平衡" : "移除区域白平衡", changing: photoInView) else { return }
        mutateSelectedAsset { asset in
            asset.adjustments.neutralWhiteBalance = nil
            asset.isEdited = true
        }
        spatialEditingMode = .none
        schedulePreviewRender()
        statusNotice = isAutomatic ? StudioMessage("studio.removedBalance", "已移除自动白平衡") : StudioMessage("studio.removedNeutral", "已移除区域白平衡")
    }

    package func setSkinProtection(_ value: Double) {
        guard let selectedAssetID,
              let current = selectedAsset?.adjustments.resolvedSkinProtection,
              abs(min(1, max(0, value)) - current) > 0.000_001 else { return }
        guard registerUndo("肤色保护", coalescing: "skin|\(selectedAssetID)", changing: photoInView) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            let safe = min(1, max(0, value))
            asset.adjustments.skinProtection = safe == 0 ? nil : safe
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    package func setColorGradeHue(_ value: Double, range: TonalRange) {
        updateColorGrading { grading in
            grading[range].hueDegrees = value
        }
    }

    package func setColorGradeAmount(_ value: Double, range: TonalRange) {
        updateColorGrading { grading in
            grading[range].amount = value
        }
    }

    package func setColorGrade(_ adjustment: TonalColorAdjustment, range: TonalRange) {
        updateColorGrading { grading in
            grading[range] = adjustment.clamped
        }
    }

    package func resetColorGrading() {
        guard selectedAsset?.adjustments.resolvedColorGrading.isNeutral == false else { return }
        guard registerUndo(.init(.clearGrading), changing: photoInView) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.colorGrading = nil
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    package func setPreserveSprockets(_ value: Bool) {
        setFilmEdgeChoice(value ? .own : .none)
    }

    package func setBorderTone(_ value: BorderTone) {
        updateAdjustment(\.borderTone, value, actionName: .init(.borderTone))
    }

    // Keep user edits, never the measurements of a fallback preview.
    package func apertureAnalysisToSave(_ analysis: FilmAnalysis, for asset: FilmAsset) -> FilmAnalysis? {
        guard previewAnalysisIsTemporary, previewAssetID == asset.id else { return analysis }
        var saved = asset.filmAnalysis
        if saved == nil, analysis.manualAperture != nil {
            saved = .fallback
            saved?.version = FilmAnalysis.pendingSourceVersion
        }
        saved?.manualAperture = analysis.manualAperture
        saved?.manualApertureLevel = analysis.manualApertureLevel
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 { saved?.densityStatistics = nil }
        return saved
    }

    package func toggleOriginalPreview() {
        guard selectedAsset != nil else { return }
        if isComparing {
            comparison?.isSwapped.toggle()
            return
        }
        endCastView()
        if !isShowingOriginal {
            finishSpatialEditing(silent: true)
            isEditingFilmAperture = false
        }
        isShowingOriginal.toggle()
        statusNotice = isShowingOriginal ? StudioMessage("studio.showing", "正在显示未调整原片…") : StudioMessage("studio.returning", "正在返回显影效果…")
        // Retire the previous variant before it can commit or another key arrives.
        if isRendering { invalidatePreviewRendering() }
        enqueuePreview(delay: isRunningThroughPhotos ? .run : nil)
    }

    package func relinkRollWithPanel(_ id: UUID) {
        guard !refuseDuringBatch("重新定位原片"), !refuseDuringImport() else { return }
        guard let rollIndex = rolls.firstIndex(where: { $0.id == id }) else { return }

        guard let folder = platform.choose(.relink(rolls[rollIndex].name)).first else { return }

        Task { await relinkRoll(id, to: folder) }
    }

    package func relinkRoll(_ id: UUID, to folder: URL) async {
        await findOriginals(in: folder, rollID: id)
    }

    func finishRelink(_ result: SourceRelinking) async {
        renamedFolderOffer = nil
        renamedFolderSearchTask?.cancel()
        renamedFolderSearchTask = nil
        renamedFolderSearchAttempted.removeAll()
        if filmStripSplitDraft?.targetSourceAssetIDs.contains(where: { result.matches[$0] != nil }) == true {
            filmStripSplitDraft = nil
        }
        refreshSourceAvailability(of: allAssets.filter { result.matches[$0.id] != nil })
        scheduleRenamedFolderSearch()
        if let selectedAssetID, result.matches[selectedAssetID] != nil {
            // The ID and orientation can survive a change of pixels.
            cancelDustTasks()
            clearPreview(message: result.notice)
            isAwaitingRelinkPreview = true
            colorCheckerCorners = []
            syncActiveDevelopmentPreset()
        } else if let previewAssetID, result.matches[previewAssetID] != nil {
            // The previous photo may still be visible during a selection change.
            previewImage = nil
            self.previewAssetID = nil
        }
        saveLibrary()
        statusNotice = result.notice
        #if JNL_STORE_DIAGNOSTICS
        beforeRelinkPreview?()
        #endif
        await loadThumbnails()
        if let selectedAssetID, result.matches[selectedAssetID] != nil {
            await renderSelectedPreview()
        }
        repeatAnswer(result.notice)
    }

    package func revealSelectedOriginal() {
        guard let url = selectedAsset?.url else { return }
        platform.reveal(url)
    }

    package func relinkRollContainingAsset(_ assetID: UUID) {
        guard let rollID = rolls.first(where: { $0.assets.contains(where: { $0.id == assetID }) })?.id else { return }
        relinkRollWithPanel(rollID)
    }

    package func isSourceMissing(_ asset: FilmAsset) -> Bool {
        _ = sourceAvailabilityRevision
        if let available = sourceAvailability[asset.url] { return !available }
        // The check that is running will tell.
        if isAwaitingSources, !sourceCheck.overtaken.contains(asset.url) { return false }
        let available = platform.sourceProbe.exists(asset.url)
        sourceAvailability[asset.url] = available
        return !available
    }

    /// Forgets what is known about these files, or all, because a command has
    /// just moved them. They are looked at again when somebody asks.
    package func refreshSourceAvailability(of assets: [FilmAsset]? = nil) {
        if let assets {
            for asset in assets {
                sourceAvailability[asset.url] = nil
                renderSources[asset.id] = nil
                if sourceCheck.task != nil { sourceCheck.overtaken.insert(asset.url) }
            }
        } else {
            // The first check may still be running; its answers are out of date as well.
            guard !sourceAvailability.isEmpty || sourceCheck.task != nil else { return }
            sourceAvailability.removeAll(keepingCapacity: true)
            renderSources.removeAll(keepingCapacity: true)
            sourceCheck.isObsolete = true
        }
        sourceAvailabilityRevision &+= 1
        invalidateVisibleAssets()
    }

    package func selectAllVisible() {
        invalidateWhiteBalanceSampling()
        let ids = filteredAssets.map(\.id)
        guard !ids.isEmpty else {
            selectedAssetIDs.removeAll()
            selectedAssetID = nil
            selectionAnchorID = nil
            clearPreview(message: StudioMessage("studio.noPhotos", "没有可选择的照片"))
            return
        }
        let previousPrimaryID = selectedAssetID
        selectedAssetIDs = Set(ids)
        selectedAssetID = selectedAssetID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        selectionAnchorID = ids.first
        statusNotice = StudioMessage("studio.select", "已选择 %@ 张", ids.count)
        // After Deselect All there is no preview; a new primary photo needs one.
        if selectedAssetID != previousPrimaryID {
            syncActiveDevelopmentPreset()
            Task { [weak self] in await self?.renderSelectedPreview() }
        }
    }

    package func clearSelection() {
        invalidatePreviewRendering()
        selectedAssetIDs.removeAll()
        selectedAssetID = nil
        selectionAnchorID = nil
        clearPreview(message: StudioMessage("studio.deselect", "已取消选择"))
    }

    package func renderSelectedPreview(forceAnalysis: Bool = false) async {
        await enqueuePreview(forceAnalysis: forceAnalysis, delay: isRunningThroughPhotos ? .run : nil).value
    }

    /// Reserve the slot synchronously, including during an edit debounce.
    @discardableResult
    private func enqueuePreview(
        forceAnalysis: Bool = false, delay: PreviewDelay? = nil, refreshingDetail: Bool = false,
        caller: StaticString = #function
    ) -> Task<Void, Never> {
        if previewTask != nil { PreviewTrace.record("cancel \(previewGeneration)") }
        previewTask?.cancel()
        pageTask?.cancel()
        reportedPreviewFailure = nil
        previewGeneration &+= 1
        let generation = previewGeneration
        pendingPreviewDelay = delay
        let duration: Duration? = switch delay {
        case .edit: previewDebounce
        case .search: .milliseconds(220)
        case .run: runStep
        case nil: nil
        }
        PreviewTrace.record("enqueue \(generation) \(caller) delay=\(duration ?? .zero)")
        let rest = restAfterRun
        let task = Task { [weak self] in
            if let duration {
                PreviewTrace.record("sleep \(generation)")
                if delay == .run { await rest(duration) } else { try? await Task.sleep(for: duration) }
                PreviewTrace.record("wake \(generation) cancelled=\(Task.isCancelled)")
            }
            guard let self, generation == previewGeneration else { return }
            pendingPreviewDelay = nil
            PreviewTrace.record("start \(generation)")
            defer {
                PreviewTrace.record("end \(generation) cancelled=\(Task.isCancelled)")
                if generation == previewGeneration {
                    previewTask = nil
                    renderPagesAhead()
                }
            }
            await performSelectedPreview(forceAnalysis: forceAnalysis, generation: generation,
                                         refreshingDetail: refreshingDetail)
        }
        previewTask = task
        return task
    }

    private func performSelectedPreview(
        forceAnalysis: Bool, generation: Int, refreshingDetail: Bool
    ) async {
        guard !Task.isCancelled, generation == previewGeneration else { return }
        guard var asset = selectedAsset else {
            clearPreview(message: StudioMessage("studio.noSelection", "未选择照片"))
            return
        }

        // A zoom refresh can rely on the pipeline to open the file. Keep
        // the displayed frame if the volume disappears during the refresh.
        guard refreshingDetail || !isSourceMissing(asset) else {
            clearPreview(message: StudioMessage("studio.offline", "原片已离线，请重新定位胶卷"))
            return
        }

        var variant = previewRenderVariant(of: asset)
        var renderAsset = variant.asset
        let renderedAsOriginal = isShowingOriginal
        var renderedFingerprint = thumbnailFingerprint(for: renderAsset, original: renderedAsOriginal)

        isRendering = true
        defer {
            if generation == previewGeneration {
                isRendering = false
            }
        }
        do {
            let look = colorLook(for: renderAsset)
            let flatField = isShowingOriginal ? nil : flatFieldProfile(for: asset)
            let rollReference = forceAnalysis
                ? renderedRollDensityReference(for: renderAsset, rawDecodeRevision: .extendedHighlights)
                : renderedFingerprint.rollDensityReference
            let previewDimension = PreviewQuality.current(in: platform.defaults).maxDimension
            let first = renderAsset, source = asset
            async let rendered = pipeline.preview(
                for: first,
                colorLook: look,
                flatFieldProfile: flatField,
                rollDensityReference: rollReference,
                maxDimension: previewDimension,
                forceAnalysis: forceAnalysis
            )
            async let loadedMetadata = pipeline.metadata(for: source)
            var (frame, metadataValue) = try await (rendered, loadedMetadata)
            if let analysis = frame.analysisToSave, generation == previewGeneration,
               let aspect = metadataValue.scanAspect(of: asset),
               let framed = keepCrop(of: asset, on: analysis, aspect: aspect) {
                asset = framed
                variant = previewRenderVariant(of: framed)
                renderAsset = variant.asset
                renderedFingerprint = thumbnailFingerprint(for: renderAsset, original: renderedAsOriginal)
                if renderAsset.adjustments.crop != nil {
                    frame = try await pipeline.preview(
                        for: renderAsset, colorLook: look, flatFieldProfile: flatField, rollDensityReference: rollReference,
                        maxDimension: previewDimension, forceAnalysis: false)
                }
            }
            // Soft proofing is a presentation transform on the finished
            // preview. Keep the developed pixels, thumbnails and export
            // queue untouched, and leave the normal preview visible when a
            // profile is moved or malformed.
            if !renderedAsOriginal, softProofSettings.enabled {
                do {
                    frame.image = try softProof(frame.image, for: asset)
                    softProofError = nil
                } catch let error as SoftProofError {
                    softProofError = error
                } catch {
                    softProofError = .transformUnavailable
                }
            } else {
                softProofError = nil
            }
            PreviewTrace.record("rendered \(generation)")
            #if JNL_STORE_DIAGNOSTICS
            await beforePreviewCommit?()
            #endif
            guard asset.id == selectedAssetID, generation == previewGeneration else { return }
            // A mode left while rendering (original comparison, aperture or
            // crop editing) needs the other variant. Mode switches compare
            // only against the preview on screen, so render again here.
            if let current = selectedAsset {
                let now = previewRenderVariant(of: current)
                let expected = PreviewRenderGeometry(
                    isOriginal: isShowingOriginal,
                    adjustments: now.asset.adjustments,
                    isCropFrame: now.isCropFrame
                )
                if PreviewRenderGeometry(
                    isOriginal: renderedAsOriginal,
                    adjustments: renderAsset.adjustments,
                    isCropFrame: variant.isCropFrame
                ).hasSameLayout(as: expected) == false {
                    schedulePreviewRender()
                    return
                }
            }
            if let analysis = frame.analysisToSave { renderedFingerprint.analysis = analysis }
            previewImage = frame.image
            previewFingerprint = frame.sourceIdentity.map {
                PreviewRenderFingerprint(source: $0, render: renderedFingerprint)
            }
            previewAssetID = asset.id
            isRunningThroughPhotos = false
            previewPages[asset.id] = nil
            previewMissingStep = frame.missingStep
            previewAnalysisSource = renderAsset.isConverted ? frame.sourceIdentity : nil
            isAwaitingRelinkPreview = false
            previewOrientation = FrameOrientation(renderAsset.adjustments)
            renderedPreviewGeometry = PreviewRenderGeometry(
                isOriginal: isShowingOriginal,
                adjustments: renderAsset.adjustments,
                isCropFrame: variant.isCropFrame,
                crop: frame.crop
            )
            var shown = renderAsset
            shown.filmAnalysis = frame.analysis
            renderedFraming = shown.framing(aspect: metadataValue.scanAspect(of: renderAsset) ?? 1.5)
            histogram = frame.histogram
            filmBase = frame.filmBase
            metadata = metadataValue
            var measured = renderAsset
            measured.filmAnalysis = frame.analysis
            detailPixelSize = Self.detailPixelSize(metadata: metadataValue, asset: asset, variant: measured)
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
                   // The frame tool shows a photo of the old order the new
                   // way before anything has been changed.
                   renderAsset.filmAnalysis == asset.filmAnalysis,
                   let current = self.asset(withID: asset.id),
                   current.filmAnalysis == asset.filmAnalysis,
                   current.url == asset.url,
                   current.sourceCrop == asset.sourceCrop,
                   current.isConverted == asset.isConverted, current.isSlide == asset.isSlide,
                   current.adjustments.resolvedNegativeConversionMethod
                    == asset.adjustments.resolvedNegativeConversionMethod {
                    mutateAsset(asset.id) { $0.filmAnalysis = analysis }
                    // First analysis learns the EXIF settings. The render
                    // started without them, so its Dmax may need a second
                    // pass against the newly identifiable roll base.
                    if asset.filmAnalysis?.densityStatistics == nil,
                       let measured = self.asset(withID: asset.id),
                       let base = renderedRollDensityReference(for: measured),
                       base.filmBaseLinear != analysis.densityStatistics?.maximumDensityBaseLinear {
                        schedulePreviewRender()
                    }
                    takeAwaitedRollWhites()
                    exportMeasuredArrival(asset.id, isFinal: asset.filmAnalysis?.densityStatistics != nil)
                    saveLibrary()
                }
                // A temporary editing variant or a changed input must never
                // label the wrong pixels with the current fingerprint.
                if let step = frame.missingStep {
                    statusNotice = StudioMessage("studio.missingStep", "预览未应用%@，请恢复后重试", L10n.text(step))
                    return
                }
                if renderAsset == asset, let current = self.asset(withID: asset.id), filmEdge(around: current) == nil,
                   renderedFingerprint == thumbnailFingerprint(for: current) {
                    cacheThumbnail(frame.thumbnail, for: current)
                } else {
                    refreshThumbnailIfNeeded(asset.id)
                }
            } else if spatialEditingMode == .densityFilmBase
                        || spatialEditingMode == .densityMaximum {
                isDensityReferencePreviewReady = true
            }
            reportRender(isShowingOriginal
                ? StudioMessage("studio.comparing", "正在对比未调整原片")
                : (asset.isSlide == true ? StudioMessage("studio.slide", "显示反转片")
                    : asset.isConverted ? analysisStatusMessage : StudioMessage("studio.original", "显示原始负片")))
        } catch {
            if refreshingDetail || error is CancellationError { return }
            guard generation == previewGeneration, asset.id == selectedAssetID else { return }
            let failure = await readFailure(error, for: asset)
            guard !Task.isCancelled, generation == previewGeneration, asset.id == selectedAssetID else { return }
            // The list of failed photos already says why.
            if !isShowingBatchFailures || !openBatchFailures.contains(where: { $0.id == asset.id }) { alert = failure }
            if thumbnailsOnDemand { reportedPreviewFailure = failure }
            previewImage = nil
            previewAssetID = nil
        }
    }

    /// A render that ends just after an action must not take away its answer
    /// before it can be read.
    private func reportRender(_ message: StudioMessage) {
        let isAnswer = statusNotice != renderNotice && !statusNotice.isTransient && noticeAssetID == selectedAssetID
        guard !isAnswer || noticeTime.duration(to: .now) > answerHold else { return }
        renderNotice = message
        statusNotice = message
    }

    /// Answers an action at once, then redraws what it changed.
    func answer(_ message: StudioMessage) {
        statusNotice = message
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails(beforePreview: true)
            await renderSelectedPreview()
            repeatAnswer(message)
        }
    }

    /// Says an answer again when the redraw after the action took it away. A
    /// newer answer stays, and an older one does not come back after it.
    func repeatAnswer(_ message: StudioMessage) {
        guard lastAnswer == message else { return }
        guard statusNotice != message, statusNotice == renderNotice || statusNotice.isTransient else { return }
        isRepeatingAnswer = true
        defer { isRepeatingAnswer = false }
        statusNotice = message
    }

    package func previewIsCurrent(for asset: FilmAsset) -> Bool {
        guard previewAssetID == asset.id, let previewFingerprint, let source = PreviewSourceIdentity(asset) else {
            return false
        }
        return previewFingerprint == PreviewRenderFingerprint(source: source, render: thumbnailFingerprint(for: asset))
    }

    package func thumbnailIsCurrent(for asset: FilmAsset) -> Bool {
        thumbnails[asset.id] != nil && thumbnailFingerprints[asset.id] == thumbnailFingerprint(for: asset)
    }

    func refreshThumbnailIfNeeded(_ id: UUID) {
        guard let asset = asset(withID: id), asset.trashedAt == nil, !thumbnailIsCurrent(for: asset) else { return }
        Task { [weak self] in await self?.loadThumbnail(for: asset) }
    }

    package func loadThumbnails(beforePreview: Bool = false) async {
        if thumbnailsOnDemand { return }
        thumbnailTask?.cancel()
        previewAfterThumbnailsID = beforePreview ? selectedAssetID : nil
        cachedThumbnailTask?.cancel()
        let first = Array(filteredAssets.prefix(36))
        let task = Task { [weak self] in
            guard let self else { return }
            #if JNL_STORE_DIAGNOSTICS
            await beforeThumbnailLoad?()
            #endif
            for asset in first {
                if Task.isCancelled { return }
                await loadThumbnail(for: asset)
            }
        }
        thumbnailTask = task
        await task.value
        if !task.isCancelled {
            previewAfterThumbnailsID = nil
            refreshCachedThumbnails(excluding: Set(first.map(\.id)))
        }
    }

    /// Undo and multi-photo edits can reach beyond the first screen. Don't
    /// hold up the selected preview or bring evicted entries back.
    package func refreshCachedThumbnails(excluding prefetched: Set<UUID> = []) {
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

    package func loadThumbnail(for asset: FilmAsset) async {
        // Background prefetch and SwiftUI use the existing flat-field
        // warning below. A bridge pixel request also needs the decoder's
        // original failure so it cannot overwrite a specific preview error.
        try? await loadThumbnailReportingFailure(for: asset)
    }

    package func loadThumbnailReportingFailure(for asset: FilmAsset) async throws {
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
                let frame = try await pipeline.mounting(filmEdge(around: currentAsset)) {
                    try await pipeline.thumbnailFrame(
                        for: currentAsset,
                        colorLook: colorLook(for: currentAsset),
                        flatFieldProfile: flatFieldProfile(for: currentAsset),
                        rollDensityReference: renderedRollDensityReference(for: currentAsset), maxDimension: 240
                    )
                }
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
                   latestAsset.isConverted == currentAsset.isConverted, latestAsset.isSlide == currentAsset.isSlide,
                   latestAsset.adjustments.resolvedNegativeConversionMethod
                    == currentAsset.adjustments.resolvedNegativeConversionMethod {
                    if let aspect = levelAspects[assetID] ?? analysis.apertureLevel?.aspect,
                       keepCrop(of: currentAsset, on: analysis, aspect: aspect) != nil {
                        renderAttempts += 1
                        continue
                    }
                    mutateAsset(assetID) { $0.filmAnalysis = analysis }
                    takeAwaitedRollWhites()
                    exportMeasuredArrival(asset.id)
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
                // an unbounded chain of retained StudioImages.
                renderAttempts += 1
            } catch {
                thumbnailRequestsInFlight.remove(assetID)
                reportFlatFieldThumbnailError(error, for: currentAsset)
                throw error
            }
        }
    }

    package func schedulePreviewRender(caller: StaticString = #function) {
        pendingThumbnailID = selectedAssetID
        saveLibrary()
        enqueuePreview(delay: .edit, caller: caller)
    }

    package func cacheThumbnail(_ image: StudioImage, for asset: FilmAsset, fallback: Bool = false) {
        // Display a fallback until the next request, but never displace a complete render.
        if fallback && thumbnailIsCurrent(for: asset) { return }
        assert(max(image.width, image.height) <= 240)
        if pendingThumbnailID == asset.id { pendingThumbnailID = nil }
        thumbnails[asset.id] = image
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

    // The on-demand bridge snapshots every frame, including offline rolls.
    // Recheck linked files with availability, not once per slider tick.
    private func renderSource(for asset: FilmAsset) -> PreviewSourceIdentity? {
        guard thumbnailsOnDemand, !isSourceMissing(asset) else { return nil }
        if let cached = renderSources[asset.id], cached.url == asset.url,
           cached.orientation == asset.rawSourceOrientation, cached.crop == asset.sourceCrop {
            return cached
        }
        if isAwaitingSources, sourceAvailability[asset.url] == nil { return nil }
        let source = platform.sourceProbe.identity(asset)
        renderSources[asset.id] = source
        return source
    }

    package func thumbnailFingerprint(for asset: FilmAsset, original: Bool = false) -> ThumbnailRenderFingerprint {
        ThumbnailRenderFingerprint(
            sourceIdentity: renderSource(for: asset),
            url: asset.url,
            isConverted: asset.isConverted,
            isSlide: asset.isSlide,
            adjustments: asset.adjustments.thumbnailAdjustments,
            analysis: asset.filmAnalysis,
            sourceCrop: asset.sourceCrop,
            rawSourceOrientation: asset.rawSourceOrientation,
            colorLookImportedAt: colorLook(for: asset)?.importedAt,
            flatFieldRenderRevision: original ? nil : thumbnailFlatFieldRevision(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            filmEdge: filmEdge(around: asset)?.identity
        )
    }

    /// `adoptingToneLevels` moves a photo edited before 0.22 to the current
    /// tone model in the same undo step, so the slider being dragged does
    /// what its name says.
    package func updateAdjustment<Value: Equatable>(
        _ keyPath: WritableKeyPath<FilmAdjustments, Value>,
        _ value: Value,
        actionName: EditAction,
        adoptingToneLevels: Bool = false
    ) {
        guard selectedSection != .trash, let selectedAssetID,
              selectedAsset?.adjustments[keyPath: keyPath] != value else { return }
        guard registerUndo(actionName, coalescing: "\(keyPath)|\(selectedAssetID)", changing: photoInView) else { return }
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
        guard registerUndo(.init(.colorGrading), coalescing: "grading|\(selectedAssetID)", changing: photoInView) else { return }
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

    package func mutateSelectedAsset(_ mutation: (inout FilmAsset) -> Void) {
        guard let selectedAssetID else { return }
        let before = linkDevelopment && selectedAssetIDs.count > 1 ? selectedAsset?.adjustments : nil
        mutateAsset(selectedAssetID, mutation)
        guard let before, let after = selectedAsset?.adjustments, before != after else { return }
        var changed = false
        for id in changeable(effectiveSelectionIDs) where id != selectedAssetID {
            guard let current = asset(withID: id)?.adjustments else { continue }
            let next = current.matchingChanges(from: before, to: after)
            guard next != current else { continue }
            mutateAsset(id) {
                $0.adjustments = next
                $0.isEdited = true
            }
            changed = true
        }
        if changed { scheduleSelectionThumbnails() }
    }

    /// Selected photos that are still visible. Actions never reach photos a
    /// search or filter has hidden; the previewed photo stays actionable even
    /// when an edit (e.g. a rating below the filter) just hid it.
    package var effectiveSelectionIDs: Set<UUID> {
        // Observe all three inputs even when the previous reader did the work.
        let selected = selectedAssetIDs, primary = selectedAssetID
        _ = visibleAssetsRevision
        if let cachedSelection { return cachedSelection.ids }
        var ids = selected
        // A lone primary is actionable whether or not it is still visible.
        if !selected.isEmpty, selected.count != 1 || selected.first != primary {
            // Intersect in one pass, keeping at most the selected IDs.
            let visible = filteredAssets
            ids = []
            ids.reserveCapacity(min(visible.count, selected.count))
            for photo in visible where selected.contains(photo.id) {
                ids.insert(photo.id)
                if ids.count == selected.count { break }
            }
        }
        if ids.isEmpty, let primary { ids.insert(primary) }
        cachedSelection = (ids, nil)
        return ids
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
            clearPreview(message: StudioMessage("studio.noneMatch", "没有符合条件的照片"))
            return
        }
        selectedAssetID = next.id
        if selectedAssetIDs.isEmpty { selectedAssetIDs = [next.id] }
        selectionAnchorID = next.id
        isShowingOriginal = false
        syncActiveDevelopmentPreset()
        // Debounced: typing in the search field must not decode a RAW per key.
        enqueuePreview(delay: .search)
    }

    package func refreshEditedSelection(
        message: StudioMessage, of targets: Set<UUID>? = nil, counting: Bool = true, framing: Bool = false, left: StudioMessage? = nil
    ) {
        let selected = targets ?? effectiveSelectionIDs, ids = changeable(selected, framing: framing)
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        saveLibrary()

        answer((counting && ids.count > 1 ? message + StudioMessage("studio.count", "（%@ 张）", ids.count) : message) + (left ?? leftAlone(of: selected, framing: framing)))
    }

    package func clearPreview(message: StudioMessage) {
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
        statusNotice = message
    }

    package func invalidateWhiteBalanceSampling() {
        whiteBalanceSampleGeneration &+= 1
        whiteBalanceTask?.cancel()
        whiteBalanceTask = nil
    }

    package func invalidateDensityReferenceSampling() {
        densityReferenceSampleGeneration &+= 1
        densityReferenceTask?.cancel()
        densityReferenceTask = nil
        isDensityReferencePreviewReady = false
    }

    package func invalidatePreviewRendering() {
        if previewTask != nil { PreviewTrace.record("invalidate \(previewGeneration)") }
        reportedPreviewFailure = nil
        previewGeneration &+= 1
        previewTask?.cancel()
        previewTask = nil
        pendingPreviewDelay = nil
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
            current.isDeveloped, current.isSlide == snapshot.isSlide,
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

    private var analysisStatusMessage: StudioMessage {
        guard let filmAnalysis else { return StudioMessage("studio.neutralized", "色罩已中和") }
        let confidence = Int((filmAnalysis.confidence * 100).rounded())
        guard selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1,
              let profile = activeDensityProfile, profile.isValid else {
            return StudioMessage("studio.border", "画幅识别 %@% · 色罩已中和", confidence)
        }
        switch profile.filmBaseOrigin {
        case .frameHighlight:
            return StudioMessage("studio.estimate", "画幅识别 %@% · 未找到片边，建议取样 Dmin 片基", confidence)
        case .roll:
            return StudioMessage("studio.roll", "画幅识别 %@% · 片基取自同卷 %@ 张", confidence, activeRollDensityReference?.contributingFrameCount ?? 0)
        case .manual, .filmBorder:
            return StudioMessage("studio.border", "画幅识别 %@% · 色罩已中和", confidence)
        }
    }

    package func mutateAsset(_ id: UUID, keepsLook: Bool = false, _ mutation: (inout FilmAsset) -> Void) {
        guard let location = location(of: id) else { return }
        let family = copyFamilies.isEmpty ? nil : copyFamilies[rolls[location.roll].assets[location.asset].familyID]
        let rollID = rolls[location.roll].id
        let beforeHint = ExposureHintInput(rolls[location.roll].assets[location.asset])
        let before = family == nil ? nil : rolls[location.roll].assets[location.asset]
        let contribution = Self.rollDensityContribution(of: rolls[location.roll].assets[location.asset])
        let compared = showsConsistency ? rolls[location.roll].assets[location.asset] : nil
        let development = id == selectedAssetID ? rolls[location.roll].assets[location.asset].adjustments : nil
        // The commands leave locked photos out. Whatever gets here all the
        // same must not change them.
        let isLocked = rolls[location.roll].assets[location.asset].isLocked == true
        let lockedCopies = family?.filter { $0 != id && self.asset(withID: $0)?.isLocked == true } ?? []
        let original = !keepsLook && (isLocked || !lockedCopies.isEmpty) ? rolls[location.roll].assets[location.asset] : nil
        // Editing one asset in place never moves another, so the location
        // index stays valid; only derived collections are invalidated.
        isMutatingAssetInPlace = true
        mutation(&rolls[location.roll].assets[location.asset])
        if let original {
            if isLocked, rolls[location.roll].assets[location.asset].isLocked == true {
                rolls[location.roll].assets[location.asset].keepDevelopment(of: original)
            } else if !lockedCopies.isEmpty, !rolls[location.roll].assets[location.asset].keepsFraming(of: original) {
                rolls[location.roll].assets[location.asset].shareFraming(of: original)
            }
        }
        isMutatingAssetInPlace = false
        let afterHint = ExposureHintInput(rolls[location.roll].assets[location.asset])
        if beforeHint != afterHint {
            // The shots of a panorama count again once it is in the trash,
            // whichever roll they are in.
            recheckExposureHints(of: beforeHint.isTrashed == afterHint.isTrashed ? rollID : nil)
        }
        if let development { noteDevelopment(of: id, from: development, to: rolls[location.roll].assets[location.asset].adjustments) }
        if let family, let before {
            let asset = rolls[location.roll].assets[location.asset]
            // Virtual copies differ in development only.
            if !before.sharesFraming(with: asset) {
                for member in family where member != id && (keepsLook || !lockedCopies.contains(member)) {
                    mutateCopy(member) { $0.shareFraming(of: asset) }
                }
            }
        }
        if Self.rollDensityContribution(of: rolls[location.roll].assets[location.asset]) != contribution {
            refreshRollDensityReferences(in: [rolls[location.roll].id])
        }
        if let compared {
            let asset = rolls[location.roll].assets[location.asset]
            if asset.filmAnalysis != compared.filmAnalysis || asset.trashedAt != compared.trashedAt || asset.url != compared.url
                || asset.filmKind != compared.filmKind {
                setNeedsConsistency()
            }
        }
    }

    private func mutateCopy(_ id: UUID, _ mutation: (inout FilmAsset) -> Void) {
        guard let location = location(of: id) else { return }
        isMutatingAssetInPlace = true
        mutation(&rolls[location.roll].assets[location.asset])
        isMutatingAssetInPlace = false
        refreshRollDensityReferences(in: [rolls[location.roll].id])
    }

    /// A photo and its virtual copies, in the order they were made.
    package func copyFamily(of asset: FilmAsset) -> [FilmAsset] {
        _ = location(of: asset.id)
        guard let ids = copyFamilies[asset.familyID] else { return [asset] }
        return ids.compactMap(self.asset(withID:)).sorted { ($0.copyIndex ?? 0) < ($1.copyIndex ?? 0) }
    }

    package func asset(withID id: UUID) -> FilmAsset? {
        location(of: id).map { rolls[$0.roll].assets[$0.asset] }
    }

    package func location(of id: UUID) -> AssetLocation? {
        if !assetLocationsAreValid {
            #if JNL_STORE_DIAGNOSTICS
            assetLocationRebuilds += 1
            #endif
            var locations: [UUID: AssetLocation] = [:]
            locations.reserveCapacity(rolls.reduce(0) { $0 + $1.assets.count })
            var families: [UUID: [UUID]] = [:]
            for (rollIndex, roll) in rolls.enumerated() {
                for (assetIndex, asset) in roll.assets.enumerated() {
                    locations[asset.id] = AssetLocation(roll: rollIndex, asset: assetIndex)
                    if let master = asset.copyOf { families[master, default: []].append(asset.id) }
                }
            }
            for master in families.keys where locations[master] != nil { families[master]?.insert(master, at: 0) }
            copyFamilies = families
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
            recheckExposureHints()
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
            setNeedsConsistency()
        }
        invalidateVisibleAssets()
    }

    internal func invalidateVisibleAssets() {
        cachedVisibleAssets = nil
        cachedSelection = nil
        cachedCounts = nil
        firstPhotos = [:]
        visibleAssetsRevision &+= 1
    }

    func filenameSortsBefore(_ left: FilmAsset, _ right: FilmAsset) -> Bool {
        // A virtual copy sorts as the photo it belongs to, right behind it.
        let leftMaster = left.copyOf.flatMap { asset(withID: $0) } ?? left
        let rightMaster = right.copyOf.flatMap { asset(withID: $0) } ?? right
        let leftParent = leftMaster.sourceAssetID.flatMap { asset(withID: $0) } ?? leftMaster
        let rightParent = rightMaster.sourceAssetID.flatMap { asset(withID: $0) } ?? rightMaster
        if leftParent.id == rightParent.id {
            let leftIndex = left.isVirtualFrame ? (left.sourceFrameIndex ?? Int.max) : 0
            let rightIndex = right.isVirtualFrame ? (right.sourceFrameIndex ?? Int.max) : 0
            if left.familyID == right.familyID { return (left.copyIndex ?? 0) < (right.copyIndex ?? 0) }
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

    package func colorLook(for asset: FilmAsset) -> ColorLook? {
        guard let id = asset.adjustments.colorLookID else { return nil }
        return customColorLooks.first { $0.id == id }
    }

    package func flatFieldProfile(for asset: FilmAsset) -> FlatFieldProfile? {
        // A file that was made for retouching has been evened out already.
        asset.isEvenAlready ? nil : location(of: asset.id).flatMap { rolls[$0.roll].flatFieldProfile }
    }

    func thumbnailFlatFieldRevision(for asset: FilmAsset) -> UUID? {
        guard !asset.isEvenAlready, let index = location(of: asset.id)?.roll else { return nil }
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
    package func rollDensityReference(for asset: FilmAsset) -> RollDensityReference? {
        guard let location = location(of: asset.id) else { return nil }
        return rollDensityReference(
            in: rolls[location.roll], kind: asset.rollBaseKind,
            session: asset.filmAnalysis?.densityStatistics?.scanSession,
            rawDecodeRevision: asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights
        )
    }

    /// The roll base a render of `asset` can use. It is nil for frames with
    /// their own border, a manual Dmin sample or a brighter scan, so a roll
    /// change leaves their thumbnails and exports untouched; a frame that is
    /// about to be (re)analysed receives it in case it turns out borderless.
    package func renderedRollDensityReference(
        for asset: FilmAsset, rawDecodeRevision: RawDecodeRevision? = nil
    ) -> RollDensityReference? {
        let reference: RollDensityReference?
        if let rawDecodeRevision, let location = location(of: asset.id) {
            reference = rollDensityReference(
                in: rolls[location.roll], kind: asset.filmKind,
                session: asset.filmAnalysis?.densityStatistics?.scanSession,
                rawDecodeRevision: rawDecodeRevision
            )
        } else {
            reference = rollDensityReference(for: asset)
        }
        return Self.renderedReference(reference, for: asset, rawDecodeRevision: rawDecodeRevision)
    }

    static func renderedReference(
        _ reference: RollDensityReference?, for asset: FilmAsset,
        rawDecodeRevision: RawDecodeRevision? = nil,
        decoder: RawDecodeEngine = .platform
    ) -> RollDensityReference? {
        guard asset.isConverted,
              asset.adjustments.resolvedNegativeConversionMethod == .densityV1,
              let reference, reference.exposureVerified != false else { return nil }
        let revision = reference.sourceFlatFieldRevision
        if asset.adjustments.densityCalibration?.filmBaseReference(for: revision) != nil { return nil }
        if let analysis = asset.filmAnalysis {
            guard analysis.sourceFlatFieldRevision == revision,
                  (reference.rawDecodeRevision ?? .legacy).isEquivalent(
                    to: rawDecodeRevision ?? analysis.effectiveRawDecodeRevision, engine: decoder
                  ) else { return nil }
            if let rawDecodeRevision,
               !analysis.effectiveRawDecodeRevision.isEquivalent(to: rawDecodeRevision, engine: decoder) {
                // The caller will immediately measure with this decoder. Old
                // statistics cannot veto the matching roll base.
                return reference
            }
            guard let statistics = analysis.densityStatistics else { return reference }
            return reference.applies(to: statistics, flatFieldRevision: revision, decoder: decoder) ? reference : nil
        }
        // A new borderless photo has no analysis yet, but can use the roll
        // base matching the decoder that will measure it.
        let expected = rawDecodeRevision ?? reference.rawDecodeRevision ?? .extendedHighlights
        return (reference.rawDecodeRevision ?? .legacy).isEquivalent(to: expected, engine: decoder) ? reference : nil
    }

    private func rollDensityReference(
        in roll: FilmRoll, kind: FilmKind?,
        session: DensityScanSession?,
        rawDecodeRevision: RawDecodeRevision
    ) -> RollDensityReference? {
        let key = RollDensityKey(kind: kind, rollID: roll.id, session: session, rawDecodeRevision: rawDecodeRevision)
        if let cached = rollDensityReferenceCache[key] { return cached }
        let reference = Self.makeRollDensityReference(
            in: roll, revision: roll.flatFieldProfile?.effectiveRenderRevision,
            session: session, rawDecodeRevision: rawDecodeRevision, kind: kind
        )
        rollDensityReferenceCache[key] = reference
        return reference
    }

    /// Below this level the first macOS decoder did not clip, and its film
    /// base agrees with today's within 0.05 EV on camera scans of three rolls.
    private static let legacyBaseCeiling = 0.98

    static func makeRollDensityReference(
        in roll: FilmRoll, revision: UUID?, session: DensityScanSession?,
        rawDecodeRevision: RawDecodeRevision? = nil,
        decoder: RawDecodeEngine = .platform, kind: FilmKind? = nil
    ) -> RollDensityReference? {
        // Virtual copies measure the same border and count once.
        var measured = Set<UUID>()
        let analyses = roll.assets.compactMap { sibling -> FilmAnalysis? in
            guard sibling.trashedAt == nil, sibling.isConverted, kind == nil || sibling.filmKind == kind,
                  var analysis = sibling.filmAnalysis else { return nil }
            if let rawDecodeRevision,
               !analysis.effectiveRawDecodeRevision.isEquivalent(to: rawDecodeRevision, engine: decoder) {
                // A roll that was developed before the update and is scanned
                // on, or of which one frame is analysed again, keeps its base
                // as long as the old decoder had not clipped it. The other way
                // round never: a developed photo must not change by itself.
                guard rawDecodeRevision == .extendedHighlights, let base = analysis.densityStatistics?.filmBaseLinear,
                      max(base.red, base.green, base.blue) < legacyBaseCeiling else { return nil }
                analysis.rawDecodeRevision = rawDecodeRevision
            }
            if analysis.densityStatistics?.filmBaseSource == .filmBorder,
               !measured.insert(sibling.familyID).inserted { return nil }
            return analysis
        }
        return RollDensityReference.make(
            from: analyses, flatFieldRevision: revision, scanSession: session, decoder: decoder,
            rawDecodeRevision: rawDecodeRevision
        )
    }

    /// What a frame contributes to its roll base.
    private static func rollDensityContribution(of asset: FilmAsset) -> RollDensityContribution? {
        guard asset.trashedAt == nil, asset.isConverted,
              let analysis = asset.filmAnalysis,
              let statistics = analysis.densityStatistics,
              statistics.filmBaseSource == .filmBorder else { return nil }
        return RollDensityContribution(
            kind: asset.filmKind, base: statistics.filmBaseLinear,
            session: statistics.scanSession,
            flatFieldRevision: analysis.sourceFlatFieldRevision,
            rawDecodeRevision: analysis.effectiveRawDecodeRevision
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
            if rollDensityReference(in: roll, kind: key.kind, session: key.session, rawDecodeRevision: key.rawDecodeRevision) != value {
                changed.insert(key.rollID)
            }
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

    nonisolated static func expandURL(_ url: URL, unavailable: ((URL) -> Void)? = nil) -> [URL] {
        guard url.hasDirectoryPath else { return [url] }
        if let unavailable, !FileManager.default.isReadableFile(atPath: url.path) {
            unavailable(url)
            return []
        }
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { file, _ in unavailable?(file); return unavailable == nil }
        ) else { unavailable?(url); return [] }
        // Windows does not hide the "._DSC0001.NEF" a Mac leaves on a drive.
        var files: [URL] = []
        while !Task.isCancelled, let next = enumerator.nextObject() {
            if let file = next as? URL, !file.lastPathComponent.hasPrefix(".") { files.append(file) }
        }
        return files
    }

    package func isSupported(_ url: URL) -> Bool {
        StudioGeometry.supportedExtensions.contains(url.pathExtension.lowercased())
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
    var albums: [UUID: Int] = [:]
}

package struct AssetLocation: Hashable {
    package var roll: Int
    package var asset: Int
}

// MARK: - Sharper zoom

package extension LibraryStore {
    static let detailPreviewLimit = StudioDetailRegion<StudioImage>.baseLimit

    private static func detailPixelSize(metadata: ImageMetadata, asset: FilmAsset, variant: FilmAsset) -> CGSize {
        var tags = metadata
        // Metadata is for the edited photo even during original comparison.
        if FrameOrientation(asset.adjustments).quarterTurns % 2 != FrameOrientation(variant.adjustments).quarterTurns % 2 {
            let width = tags.orientedPixelWidth
            tags.orientedPixelWidth = tags.orientedPixelHeight
            tags.orientedPixelHeight = width
        }
        return StudioGeometry.detailPixelSize(metadata: tags, asset: variant)
    }

    var canRequestDetail: Bool {
        (!isSpatialEditing || spatialEditingMode == .healSpots) && !isEditingFilmAperture
    }

    private var canRefreshForDetail: Bool {
        previewTask == nil && !isRendering && previewAfterThumbnailsID != selectedAssetID
    }

    private func currentDetailInput() -> DetailRenderInput? {
        guard canRequestDetail, let asset = selectedAsset, previewAssetID == asset.id,
              let preview = previewImage, let previewFingerprint,
              renderedPreviewGeometry.isOriginal == isShowingOriginal,
              isShowingOriginal || !previewAnalysisIsTemporary else { return nil }
        let variant = previewRenderVariant(of: asset).asset
        let render = thumbnailFingerprint(for: variant, original: isShowingOriginal)
        let source = previewFingerprint.source
        guard source.url == render.url, source.crop == render.sourceCrop,
              source.orientation == render.rawSourceOrientation else { return nil }
        let current = PreviewRenderFingerprint(source: source, render: render)
        guard current == previewFingerprint else {
            // The first analysis can reveal a scan session, or an export
            // can have saved its own analysis while the preview was in flight.
            if canRefreshForDetail, refreshedDetailInput != current {
                refreshedDetailInput = current
                enqueuePreview(refreshingDetail: true)
            }
            return nil
        }
        return DetailRenderInput(
            preview: preview, original: isShowingOriginal,
            asset: variant, look: colorLook(for: variant),
            flat: isShowingOriginal ? nil : flatFieldProfile(for: asset),
            reference: render.rollDensityReference
        )
    }

    func acceptsDetail(_ input: DetailRenderInput, source: PreviewSourceIdentity?) -> Bool {
        guard previewImage === input.preview, selectedAssetID == input.asset.id,
              isShowingOriginal == input.original, let committed = previewFingerprint?.source else { return false }
        guard source == committed else {
            clearDetailPreview()
            // A different file identity invalidates the overlay only. Never
            // relink or invalidate the measurements of other virtual frames.
            if canRefreshForDetail, refreshedDetailSource != committed {
                refreshedDetailSource = committed
                enqueuePreview(refreshingDetail: true)
            }
            return false
        }
        return currentDetailInput() != nil
    }

    /// Pan requests can share an in-flight base even when they need different regions.
    func requestDetailPreview(targetLongEdge: CGFloat, visibleRect: CGRect = CGRect()) {
        guard let input = currentDetailInput() else { return }
        let preview = input.preview
        let nativeSize = detailPixelSize
        let native = max(nativeSize.width, nativeSize.height)
        var target = min(Self.detailPreviewLimit, (targetLongEdge / 256).rounded(.up) * 256)
        if native > 0 { target = min(target, native) }
        let base = max(preview.size.width, preview.size.height)
        let needsRegion = min(targetLongEdge, native) > Self.detailPreviewLimit && !visibleRect.hasNoArea
        // At actual pixels even a small remaining gap (e.g. 3600 → 4000) matters.
        guard needsRegion || target > base * 1.15 || (native > base && target == native) else {
            clearDetailRegion()
            return
        }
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
        pagePauses += 1
        pageTask?.cancel()
        detailPreviewTask = Task { [weak self] in
            guard let self else { return }
            defer {
                resumePages()
                if generation == detailPreviewGeneration {
                    detailPreviewTask = nil
                    let size = detailPreviewImage?.size ?? CGSize()
                    detailPreviewLongEdge = max(size.width, size.height)
                }
            }
            do {
                let base = try await detailPipeline.detailRegion(
                    for: input.asset, colorLook: input.look, flatFieldProfile: input.flat,
                    rollDensityReference: input.reference, maxDimension: target, rect: nil, allowFallback: false
                )
                guard !Task.isCancelled, generation == detailPreviewGeneration,
                      acceptsDetail(input, source: base.sourceIdentity) else { return }
                if !input.original, softProofSettings.enabled,
                   let url = softProofSettings.profileURL,
                   let profile = try? SoftProofProfile.read(url),
                   let proofed = try? detailPipeline.softProof(
                       base.image, profile: profile, intent: softProofSettings.intent,
                       gamutWarning: softProofSettings.gamutWarning
                   ) {
                    detailPreviewImage = proofed
                } else {
                    detailPreviewImage = base.image
                }
            } catch {
                // The regular preview stays visible; nothing to report.
            }
        }
    }

    func clearDetailPreview() {
        clearDetailRegion()
        detailPreviewTask?.cancel()
        detailPreviewTask = nil
        detailPreviewGeneration &+= 1
        detailPreviewLongEdge = 0
        if detailPreviewImage != nil { detailPreviewImage = nil }
    }
}

