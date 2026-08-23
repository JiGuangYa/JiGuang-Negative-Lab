import AppKit
import Combine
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
    var replacingFrameCount: Int

    var id: UUID { sourceAssetID }

    var targetCount: Int { targetSourceAssetIDs.count }

    var isBatch: Bool { targetCount > 1 }

    var suggestedFrameCount: Int {
        if automaticSegmentation.hasUsableFrames {
            return automaticSegmentation.frames.count
        }
        let long = max(previewPixelSize.width, previewPixelSize.height)
        let short = max(1, min(previewPixelSize.width, previewPixelSize.height))
        return min(24, max(2, Int((long / short / 1.45).rounded())))
    }
}

private struct ThumbnailRenderFingerprint: Hashable {
    var url: URL
    var isConverted: Bool
    var adjustments: FilmAdjustments
    var analysis: FilmAnalysis?
    var sourceCrop: NormalizedRect?
    var colorLookImportedAt: Date?
    var flatFieldRenderRevision: UUID?
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published var rolls: [FilmRoll] = []
    @Published var selectedRollID: UUID?
    @Published var selectedAssetID: UUID? {
        didSet {
            guard oldValue != selectedAssetID else { return }
            invalidateWhiteBalanceSampling()
            invalidateDensityReferenceSampling()
            invalidatePreviewRendering()
            // Spatial coordinates and active mask IDs belong to one frame.
            // Clear them immediately, before selection-driven thumbnail awaits.
            spatialEditingMode = .none
            selectedLocalAdjustmentID = nil
            isEditingFilmAperture = false
        }
    }
    @Published var selectedAssetIDs: Set<UUID> = []
    @Published var selectedSection: LibrarySection = .roll
    @Published var searchText = ""
    @Published var sortOrder: AssetSortOrder = .filenameAscending
    @Published var thumbnails: [UUID: NSImage] = [:]
    @Published var previewImage: NSImage?
    @Published var histogram: HistogramData = .empty
    @Published var metadata = ImageMetadata()
    @Published var filmBase = FilmBaseColor.fallback
    @Published var filmAnalysis: FilmAnalysis?
    @Published var showFilmAnalysisOverlay = false
    @Published var isEditingFilmAperture = false
    @Published var spatialEditingMode: SpatialEditingMode = .none
    @Published var selectedLocalAdjustmentID: UUID?
    @Published var isRendering = false
    @Published var statusMessage = "准备就绪"
    @Published var showingError: String?
    @Published var showHistogram = false
    @Published var isShowingOriginal = false
    @Published var activeColorGradeRange: TonalRange = .midtones
    @Published private(set) var batchState = BatchOperationState.idle
    @Published private(set) var exportJobs: [ExportJob] = []
    @Published var exportRecipe = ExportRecipe.standardJPEG
    @Published var exportDestinationFolder: URL?
    @Published var isShowingExportSetup = false
    @Published var isShowingExportQueue = false
    @Published private(set) var customDevelopmentPresets: [DevelopmentPreset] = []
    @Published private(set) var customFilmStripTemplates: [FilmStripTemplate] = []
    @Published private(set) var customColorLooks: [ColorLook] = []
    @Published var activeDevelopmentPresetID: UUID?
    @Published var filmStripSplitDraft: FilmStripSplitDraft?
    @Published private(set) var isAnalyzingFilmStrip = false
    @Published private(set) var isImportingFlatField = false

    let pipeline = ImagePipeline()
    private let exportPipeline = ImagePipeline()

    private var previewTask: Task<Void, Never>?
    private var whiteBalanceTask: Task<Void, Never>?
    private var densityReferenceTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?
    private var exportQueueTask: Task<Void, Never>?
    private var exportDraftAssets: [FilmAsset] = []
    private var selectionAnchorID: UUID?
    private var previewGeneration = 0
    private var whiteBalanceSampleGeneration = 0
    private var densityReferenceSampleGeneration = 0
    private var isDensityReferencePreviewReady = false
    private var thumbnailRequestsInFlight = Set<UUID>()
    private var thumbnailRecency: [UUID] = []
    private var thumbnailFingerprints: [UUID: ThumbnailRenderFingerprint] = [:]
    /// One visible report per roll/profile revision prevents a broken flat
    /// field from failing every thumbnail silently without producing an alert
    /// storm for the rest of the contact sheet.
    private var reportedFlatFieldThumbnailErrors: [UUID: UUID] = [:]
    private let thumbnailCacheLimit = 96

    init() {
        Task { await bootstrap() }
    }

    var selectedRoll: FilmRoll? {
        rolls.first { $0.id == selectedRollID }
    }

    var selectedAsset: FilmAsset? {
        guard let selectedAssetID else { return nil }
        return asset(withID: selectedAssetID)
    }

    var selectedAssets: [FilmAsset] {
        let ids = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        return allAssets.filter { ids.contains($0.id) }
    }

    var selectedAssetCount: Int { selectedAssets.count }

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
        guard let activeDevelopmentPresetID else { return nil }
        return developmentPreset(withID: activeDevelopmentPresetID)
    }

    var activeColorLook: ColorLook? {
        guard let id = selectedAsset?.adjustments.colorLookID else { return nil }
        return customColorLooks.first { $0.id == id }
    }

    var selectedFilmStockProfile: FilmStockProfile? {
        guard let name = selectedRoll?.filmStock else { return nil }
        return FilmStockProfileCatalog.profile(named: name)
    }

    var activeFlatFieldProfile: FlatFieldProfile? {
        guard let selectedAsset else { return nil }
        return flatFieldProfile(for: selectedAsset)
    }

    var activeFlatFieldRevision: UUID? {
        activeFlatFieldProfile?.effectiveRenderRevision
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
        if isShowingOriginal {
            return PreviewCoordinateMapper()
        }
        let adjustments = selectedAsset?.adjustments ?? .neutral
        let viewport: NormalizedRect
        if adjustments.preserveSprockets == false, let aperture = effectiveFilmAperture {
            viewport = aperture
        } else {
            viewport = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        }
        return PreviewCoordinateMapper(
            sourceViewport: viewport,
            quarterTurns: adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true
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
        if selectedAssetIDs.count > 1 {
            return selectedAssets.filter { !$0.isConverted && !isSourceMissing($0) }
        }
        return filteredAssets.filter { !$0.isConverted && !isSourceMissing($0) }
    }

    var isBatchRunning: Bool { batchState.isRunning }

    var activeExportJob: ExportJob? {
        exportJobs.first { $0.status == .running }
    }

    var pendingExportCount: Int {
        exportJobs.filter { $0.status == .queued || $0.status == .running }.count
    }

    var failedExportCount: Int {
        exportJobs.filter { $0.status == .failed }.count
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

    var filteredAssets: [FilmAsset] {
        var assets: [FilmAsset]

        switch selectedSection {
        case .roll:
            assets = selectedRoll?.assets.filter { $0.trashedAt == nil } ?? []
        case .allPhotos:
            assets = activeAssets
        case .recentImports:
            assets = activeAssets
                .filter { $0.importedAt >= Date.now.addingTimeInterval(-7 * 24 * 60 * 60) }
                .sorted { $0.importedAt > $1.importedAt }
        case .favorites:
            assets = activeAssets.filter(\.isFavorite)
        case .unconverted:
            assets = activeAssets.filter { !$0.isConverted }
        case .missingOriginals:
            assets = activeAssets.filter(isSourceMissing)
        case .recentlyEdited:
            assets = activeAssets.filter(\.isEdited)
        case .trash:
            assets = allAssets.filter { $0.trashedAt != nil }
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !query.isEmpty {
            assets = assets.filter { $0.filename.localizedCaseInsensitiveContains(query) }
        }

        switch sortOrder {
        case .filenameAscending:
            return assets.sorted(by: filenameSortsBefore)
        case .importNewest:
            return assets.sorted { $0.importedAt > $1.importedAt }
        case .ratingDescending:
            return assets.sorted {
                $0.rating == $1.rating
                    ? filenameSortsBefore($0, $1)
                    : $0.rating > $1.rating
            }
        }
    }

    var allAssetCount: Int {
        activeAssets.count
    }

    var favoriteCount: Int {
        activeAssets.filter(\.isFavorite).count
    }

    var editedCount: Int {
        activeAssets.filter(\.isEdited).count
    }

    var recentImportCount: Int {
        activeAssets.filter { $0.importedAt >= Date.now.addingTimeInterval(-7 * 24 * 60 * 60) }.count
    }

    var trashCount: Int {
        allAssets.filter { $0.trashedAt != nil }.count
    }

    var missingOriginalCount: Int {
        activeAssets.filter(isSourceMissing).count
    }

    var unconvertedCount: Int {
        activeAssets.filter { !$0.isConverted }.count
    }

    var selectedRollActiveCount: Int {
        selectedRoll?.assets.filter { $0.trashedAt == nil }.count ?? 0
    }

    var collectionTitle: String {
        selectedSection == .roll ? (selectedRoll?.name ?? "未选择胶卷") : selectedSection.title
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
        if loadLibrary() {
            if !rolls.isEmpty {
                selectedRollID = selectedRollID ?? rolls.first?.id
                selectedAssetID = selectedAssetID
                    ?? selectedRoll?.assets.first(where: { $0.trashedAt == nil })?.id
            } else {
                selectedRollID = nil
                selectedAssetID = nil
            }
        } else {
            seedPersonalRollIfAvailable()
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
        startExportQueueIfNeeded()
    }

    func selectRoll(_ id: UUID) async {
        guard rolls.contains(where: { $0.id == id }) else { return }
        invalidateWhiteBalanceSampling()
        selectedRollID = id
        selectedSection = .roll
        searchText = ""
        selectedAssetID = selectedRoll?.assets.first(where: { $0.trashedAt == nil })?.id
        selectedAssetIDs = Set(selectedAssetID.map { [$0] } ?? [])
        selectionAnchorID = selectedAssetID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        await loadThumbnails()
        if let selectedAssetID {
            await selectAsset(selectedAssetID)
        } else {
            clearPreview(message: "这个胶卷暂时没有照片")
        }
    }

    func selectSection(_ section: LibrarySection) async {
        invalidateWhiteBalanceSampling()
        selectedSection = section
        searchText = ""
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)

        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID

        await loadThumbnails()
        if let firstID {
            await selectAsset(firstID)
        } else {
            clearPreview(message: section == .trash ? "回收站为空" : "这个相簿暂时没有照片")
        }
    }

    func selectAsset(_ id: UUID, mode: AssetSelectionMode = .single) async {
        guard asset(withID: id) != nil else { return }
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
                    selectedAssetID = selectedAssets.first?.id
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
            return
        }
        syncActiveDevelopmentPreset()
        await renderSelectedPreview()
    }

    func importWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "导入胶片翻拍文件"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.resolvesAliases = true

        guard panel.runModal() == .OK else { return }
        Task { await importURLs(panel.urls) }
    }

    func importFlatFieldWithPanel() {
        guard !isImportingFlatField, let asset = selectedAsset,
              let rollIndex = rollIndex(containing: asset.id) else {
            showingError = "请先选择一个胶卷中的照片"
            return
        }
        let panel = NSOpenPanel()
        panel.title = "导入空白灯箱平场图"
        panel.prompt = "生成平场"
        panel.message = "请使用无胶片、同一相机、镜头、光圈、焦距、方向和灯箱拍摄的均匀参考图。"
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
        let sourceURLs = Array(Set(rolls[rollIndex].assets.map(\.url)))
            .sorted { $0.path < $1.path }
        isImportingFlatField = true
        statusMessage = "正在分析线性平场…"
        Task { [weak self] in
            guard let self else { return }
            defer { isImportingFlatField = false }
            do {
                let profile = try await pipeline.makeFlatFieldProfile(from: referenceURL)
                var urlsToValidate = sourceURLs
                var didCommit = false
                for attempt in 0..<2 {
                    // This call forces decoder + flat kernel evaluation for
                    // every original. Nothing is persisted before it succeeds.
                    try await pipeline.validateFlatFieldProfile(
                        profile,
                        for: urlsToValidate
                    )
                    guard let currentIndex = rolls.firstIndex(where: { $0.id == targetRollID }) else {
                        throw ImagePipelineError.flatFieldSourceSetChanged
                    }
                    let currentURLs = Array(Set(rolls[currentIndex].assets.map(\.url)))
                        .sorted { $0.path < $1.path }
                    if currentURLs != urlsToValidate {
                        guard attempt == 0 else {
                            throw ImagePipelineError.flatFieldSourceSetChanged
                        }
                        urlsToValidate = currentURLs
                        continue
                    }
                    invalidateDensityReferenceSampling()
                    invalidateWhiteBalanceSampling()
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
        rolls[index].flatFieldProfile?.setEnabled(enabled)
        reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await refreshFlatFieldRendering(for: rollID)
            statusMessage = enabled ? "已启用本卷平场校正" : "已暂停本卷平场校正"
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
        rolls[index].flatFieldProfile = nil
        reportedFlatFieldThumbnailErrors.removeValue(forKey: rollID)
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await refreshFlatFieldRendering(for: rollID)
            statusMessage = "已移除本卷平场校正"
        }
    }

    func importURLs(_ urls: [URL]) async {
        let files = urls.flatMap(expandURL).filter(isSupported)
        guard !files.isEmpty else {
            showingError = "没有找到支持的 RAW、JPEG、PNG、HEIC 或 TIFF 文件。"
            return
        }

        let sourceFolder = urls.first.flatMap { $0.hasDirectoryPath ? $0 : $0.deletingLastPathComponent() }
        let rollName = sourceFolder?.deletingPathExtension().lastPathComponent ?? "新胶卷"
        let assets = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { FilmAsset(url: $0) }
        let roll = FilmRoll(name: rollName, sourceFolder: sourceFolder, assets: assets)
        rolls.append(roll)
        selectedRollID = roll.id
        selectedSection = .roll
        selectedAssetID = roll.assets.first?.id
        selectedAssetIDs = Set(selectedAssetID.map { [$0] } ?? [])
        selectionAnchorID = selectedAssetID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        saveLibrary()
        statusMessage = "已导入 \(assets.count) 张"
        await loadThumbnails()
        if let selectedAssetID { await selectAsset(selectedAssetID) }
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
                    flatFieldProfile: flatFieldProfile(for: asset)
                )
                guard self.asset(withID: asset.id) != nil else { return }
                filmStripSplitDraft = FilmStripSplitDraft(
                    sourceAssetID: asset.id,
                    targetSourceAssetIDs: sourceIDs,
                    sourceFilename: asset.filename,
                    previewImage: NSImage(cgImage: analyzed.image, size: .zero),
                    previewPixelSize: CGSize(width: analyzed.image.width, height: analyzed.image.height),
                    automaticSegmentation: analyzed.segmentation,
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
        frames: [FilmStripFrame]
    ) {
        let safeFrames = FilmStripLayout.reindexed(frames, axis: axis)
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
            let children = safeFrames.enumerated().map { offset, frame in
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
                    sourceFrameIndex: frameNumber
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
        selectedAssetID = createdChildren.first?.id
        selectedAssetIDs = childIDs
        selectionAnchorID = createdChildren.first?.id
        filmStripSplitDraft = nil
        isShowingOriginal = false
        saveLibrary()
        let completion = uniqueSourceIDs.count > 1
            ? "已将 \(uniqueSourceIDs.count) 张长条创建为 \(createdChildren.count) 个无损画格"
            : "已创建 \(createdChildren.count) 个无损虚拟画格"
        statusMessage = completion

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = completion
        }
    }

    @discardableResult
    func saveFilmStripTemplateWithPrompt(
        axis: FilmStripAxis,
        frames: [FilmStripFrame]
    ) -> FilmStripTemplate? {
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
            let template = try saveFilmStripTemplate(
                named: field.stringValue,
                axis: axis,
                frames: frames
            )
            statusMessage = "已存储分帧模板“\(template.name)”"
            return template
        } catch {
            showingError = error.localizedDescription
            return nil
        }
    }

    func deleteFilmStripTemplateWithConfirmation(_ id: UUID) {
        guard let template = customFilmStripTemplates.first(where: { $0.id == id }) else { return }
        let alert = NSAlert()
        alert.messageText = "删除分帧模板“\(template.name)”？"
        alert.informativeText = "已使用该模板创建的虚拟画格不会改变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除模板")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        customFilmStripTemplates.removeAll { $0.id == id }
        saveFilmStripTemplates()
        statusMessage = "已删除分帧模板“\(template.name)”"
    }

    func convertSelected() {
        guard selectedSection != .trash else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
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
        let ids = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        guard !ids.isEmpty else { return }
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)

        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments = FilmAdjustments()
                asset.filmAnalysis = nil
                asset.isConverted = false
                asset.isEdited = false
            }
            thumbnails.removeValue(forKey: id)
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

    func setExposure(_ value: Double) { updateAdjustment(\.exposure, value) }
    func setContrast(_ value: Double) { updateAdjustment(\.contrast, value) }
    func setHighlights(_ value: Double) { updateAdjustment(\.highlights, value) }
    func setShadows(_ value: Double) { updateAdjustment(\.shadows, value) }
    func setWhites(_ value: Double) { updateAdjustment(\.whites, value) }
    func setBlacks(_ value: Double) { updateAdjustment(\.blacks, value) }
    func setTemperature(_ value: Double) { updateAdjustment(\.temperature, value) }
    func setTint(_ value: Double) { updateAdjustment(\.tint, value) }

    func setNegativeConversionMethod(_ method: NegativeConversionMethod) {
        guard selectedSection != .trash, let selectedAsset else { return }
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        isShowingOriginal = false
        finishSpatialEditing(silent: true)
        mutateAsset(selectedAsset.id) { asset in
            asset.adjustments.negativeConversionMethod = method
            asset.isEdited = true
        }
        filmAnalysis = selectedAsset.filmAnalysis
        thumbnails.removeValue(forKey: selectedAsset.id)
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
                  ) else { return }
            var calibration = asset.adjustments.densityCalibration ?? DensityCalibration()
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
            mutateAsset(asset.id) { storedAsset in
                storedAsset.adjustments.negativeConversionMethod = .densityV1
                storedAsset.adjustments.densityCalibration = calibration
                storedAsset.isEdited = true
            }
            thumbnails.removeValue(forKey: asset.id)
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
        mutateSelectedAsset { asset in
            asset.adjustments.densityCalibration = nil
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
        let effectiveCalibration = DensityCalibration(
            filmBase: calibration.filmBaseReference(for: activeFlatFieldRevision),
            maximumDensity: calibration.maximumDensityReference(for: activeFlatFieldRevision),
            crosstalkMatrix: calibration.crosstalkMatrix,
            crosstalkStrength: calibration.crosstalkStrength
        )
        let shared = effectiveCalibration.withoutSpatialMarkers
        let ids = rolls[rollIndex].assets.map(\.id)
        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments.negativeConversionMethod = .densityV1
                // Keep the visible markers on the source frame; coordinates
                // are removed only from the other frames in the roll.
                asset.adjustments.densityCalibration = id == source.id ? calibration : shared
                asset.isEdited = true
            }
            thumbnails.removeValue(forKey: id)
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
        spatialEditingMode = .neutralWhiteBalance
        statusMessage = "在主体画幅内点选有细节的中性灰或白色区域"
    }

    func requestNeutralWhiteBalanceSample(at point: NormalizedPoint) {
        guard
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash,
            spatialEditingMode == .neutralWhiteBalance
        else { return }
        whiteBalanceTask?.cancel()
        whiteBalanceSampleGeneration &+= 1
        let generation = whiteBalanceSampleGeneration
        let flatFieldProfileSnapshot = flatFieldProfile(for: asset)
        let flatFieldRevision = flatFieldProfileSnapshot?.effectiveRenderRevision
        statusMessage = "正在分析中性区域…"
        whiteBalanceTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.sampleNeutralWhiteBalance(
                at: point,
                generation: generation,
                snapshot: asset,
                flatFieldProfileSnapshot: flatFieldProfileSnapshot,
                expectedFlatFieldRevision: flatFieldRevision
            )
        }
    }

    private func sampleNeutralWhiteBalance(
        at point: NormalizedPoint,
        generation: Int,
        snapshot asset: FilmAsset,
        flatFieldProfileSnapshot: FlatFieldProfile?,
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
                flatFieldProfile: flatFieldProfileSnapshot
            )
            guard correction.sourceFlatFieldRevision == expectedFlatFieldRevision,
                  isCurrentWhiteBalanceSample(
                    generation,
                    snapshot: asset,
                    expectedFlatFieldRevision: expectedFlatFieldRevision
                  ) else { return }
            mutateAsset(asset.id) { storedAsset in
                storedAsset.adjustments.neutralWhiteBalance = correction
                storedAsset.isEdited = true
            }
            thumbnails.removeValue(forKey: asset.id)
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
        correction.strength = min(1, max(0, value))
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
        guard selectedAsset?.adjustments.resolvedLocalAdjustments.contains(where: { $0.id == id }) == true else {
            return
        }
        selectedLocalAdjustmentID = id
        spatialEditingMode = .radialMask
        isEditingFilmAperture = false
        isShowingOriginal = false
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
            statusMessage = finishedMode == .densityFilmBase || finishedMode == .densityMaximum
                ? "已取消密度取样"
                : "局部校正已保存"
        }
    }

    func removeSelectedLocalAdjustment() {
        guard let id = selectedLocalAdjustmentID else { return }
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
        updateSelectedLocalAdjustment { $0.mask.center = point.clamped() }
    }

    func setLocalMaskCenterX(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.x = min(1, max(0, value)) }
    }

    func setLocalMaskCenterY(_ value: Double) {
        updateSelectedLocalAdjustment { $0.mask.center.y = min(1, max(0, value)) }
    }

    func setLocalMaskRadii(_ radii: NormalizedPoint) {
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
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.colorGrading = nil
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    func setSelectedFilmStock(_ profileID: String) {
        guard
            let profile = FilmStockProfileCatalog.profile(id: profileID),
            let selectedRollID,
            let index = rolls.firstIndex(where: { $0.id == selectedRollID })
        else { return }
        rolls[index].filmStock = profile.name
        saveLibrary()
        statusMessage = "当前胶卷已标记为 \(profile.name)"
    }

    func applySelectedFilmStockRecommendation() {
        guard selectedSection != .trash, let profile = selectedFilmStockProfile else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        isShowingOriginal = false
        for id in ids {
            mutateAsset(id) { asset in
                let currentLookID = asset.adjustments.colorLookID
                asset.adjustments = asset.adjustments.applyingPreset(profile.recommendedAdjustments)
                asset.adjustments.colorLookID = currentLookID
                asset.isConverted = true
                asset.isEdited = true
            }
            thumbnails.removeValue(forKey: id)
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

    func applyColorLook(_ id: UUID?) {
        guard selectedSection != .trash else { return }
        if let id, !customColorLooks.contains(where: { $0.id == id }) { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments.colorLookID = id
                asset.isEdited = true
            }
            thumbnails.removeValue(forKey: assetID)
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
        let panel = NSOpenPanel()
        panel.title = "导入 3D Cube LUT"
        panel.prompt = "导入"
        panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }

        let originalLooks = customColorLooks
        do {
            var imported: [ColorLook] = []
            for url in panel.urls {
                let cube = try CubeLUT.parse(
                    data: Data(contentsOf: url),
                    fallbackTitle: url.deletingPathExtension().lastPathComponent
                )
                let look = ColorLook(
                    name: uniqueColorLookName(base: cube.title),
                    sourceFilename: url.lastPathComponent,
                    cube: cube
                )
                customColorLooks.append(look)
                imported.append(look)
            }
            sortColorLooks()
            saveColorLooks()
            if let last = imported.last { applyColorLook(last.id) }
            statusMessage = "已导入 \(imported.count) 个 Cube LUT"
        } catch {
            customColorLooks = originalLooks
            showingError = "LUT 导入失败：\(error.localizedDescription)"
        }
    }

    func deleteActiveColorLookWithConfirmation() {
        guard let look = activeColorLook else { return }
        let affectedCount = allAssets.filter { $0.adjustments.colorLookID == look.id }.count
        let alert = NSAlert()
        alert.messageText = "删除 LUT“\(look.name)”？"
        alert.informativeText = affectedCount > 0
            ? "该 LUT 正用于 \(affectedCount) 张照片；删除后这些照片会恢复为无 LUT，其他显影参数保持不变。"
            : "这不会修改任何原片文件。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除 LUT")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        customColorLooks.removeAll { $0.id == look.id }
        for rollIndex in rolls.indices {
            for assetIndex in rolls[rollIndex].assets.indices
            where rolls[rollIndex].assets[assetIndex].adjustments.colorLookID == look.id {
                rolls[rollIndex].assets[assetIndex].adjustments.colorLookID = nil
            }
        }
        thumbnails.removeAll(keepingCapacity: true)
        saveColorLooks()
        saveLibrary()
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = "已删除 LUT“\(look.name)”"
        }
    }

    func setPreserveSprockets(_ value: Bool) {
        updateAdjustment(\.preserveSprockets, value)
    }

    func setBorderTone(_ value: BorderTone) {
        updateAdjustment(\.borderTone, value)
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
        for assetID in ids {
            mutateAsset(assetID) { asset in
                asset.adjustments = asset.adjustments.applyingPreset(preset.adjustments)
                asset.isConverted = true
                asset.isEdited = true
            }
            thumbnails.removeValue(forKey: assetID)
        }
        activeDevelopmentPresetID = id
        saveLibrary()

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = ids.count > 1
                ? "已对 \(ids.count) 张应用“\(preset.name)”"
                : "已应用“\(preset.name)”"
        }
    }

    func saveCurrentDevelopmentPresetWithPrompt() {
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
            let preset = try saveDevelopmentPreset(
                named: field.stringValue,
                adjustments: asset.adjustments
            )
            activeDevelopmentPresetID = preset.id
            statusMessage = "已存储显影预设“\(preset.name)”"
        } catch {
            showingError = error.localizedDescription
        }
    }

    func importDevelopmentPresetWithPanel() {
        let panel = NSOpenPanel()
        panel.title = "导入 JNL 显影预设"
        panel.prompt = "导入"
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }

        do {
            var importedCount = 0
            for url in panel.urls {
                let data = try Data(contentsOf: url)
                importedCount += try importDevelopmentPresetData(data)
            }
            guard importedCount > 0 else {
                throw DevelopmentPresetStoreError.noImportablePresets
            }
            saveDevelopmentPresets()
            statusMessage = "已导入 \(importedCount) 个显影预设"
        } catch {
            showingError = "显影预设导入失败：\(error.localizedDescription)"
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

        do {
            var portable = preset
            portable.isBuiltIn = false
            portable.adjustments = reusableAdjustments(from: portable.adjustments)
            let document = DevelopmentPresetDocument(presets: [portable])
            try presetEncoder.encode(document).write(to: url, options: .atomic)
            statusMessage = "已导出显影预设“\(preset.name)”"
        } catch {
            showingError = "显影预设导出失败：\(error.localizedDescription)"
        }
    }

    func deleteActiveDevelopmentPresetWithConfirmation() {
        guard let preset = activeDevelopmentPreset, !preset.isBuiltIn else { return }

        let alert = NSAlert()
        alert.messageText = "删除显影预设“\(preset.name)”？"
        alert.informativeText = "已套用到照片上的非破坏性参数不会改变。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "删除预设")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        customDevelopmentPresets.removeAll { $0.id == preset.id }
        activeDevelopmentPresetID = nil
        syncActiveDevelopmentPreset()
        saveDevelopmentPresets()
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
        statusMessage = "拖动画幅边界，或使用右侧四边滑杆"
    }

    func finishManualApertureEditing() {
        guard isEditingFilmAperture else { return }
        isEditingFilmAperture = false
        statusMessage = filmAnalysis?.isManuallyAdjusted == true ? "手动画幅已保存" : "保持自动画幅"
    }

    func setManualAperture(_ aperture: NormalizedRect) {
        guard
            var analysis = filmAnalysis,
            let asset = selectedAsset,
            asset.isConverted,
            selectedSection != .trash
        else { return }

        invalidateWhiteBalanceSampling()
        analysis.setManualAperture(aperture)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isShowingOriginal = false
        showFilmAnalysisOverlay = true
        isEditingFilmAperture = true
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = analysis
            storedAsset.isEdited = true
        }
        thumbnails.removeValue(forKey: asset.id)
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
        analysis.setManualAperture(nil)
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            analysis.densityStatistics = nil
        }
        filmAnalysis = analysis
        isEditingFilmAperture = false
        showFilmAnalysisOverlay = true
        mutateAsset(asset.id) { storedAsset in
            storedAsset.filmAnalysis = analysis
            storedAsset.isEdited = true
        }
        thumbnails.removeValue(forKey: asset.id)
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
        let delta = clockwise ? 1 : -1
        updateSelectedAssets { asset in
            let current = asset.adjustments.rotationQuarterTurns ?? 0
            asset.adjustments.rotationQuarterTurns = ((current + delta) % 4 + 4) % 4
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: clockwise ? "已顺时针旋转" : "已逆时针旋转")
    }

    func flipSelectionHorizontally() {
        updateSelectedAssets { asset in
            asset.adjustments.isHorizontallyFlipped = !(asset.adjustments.isHorizontallyFlipped ?? false)
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        refreshEditedSelection(message: "已水平翻转")
    }

    func moveSelectionToTrash() {
        guard selectedSection != .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        for id in ids {
            mutateAsset(id) { $0.trashedAt = .now }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        Task { [weak self] in
            await self?.refreshCollectionSelection(completionMessage: "已将 \(ids.count) 张移到回收站")
        }
    }

    func restoreSelectionFromTrash() {
        guard selectedSection == .trash else { return }
        let ids = effectiveSelectionIDs
        guard !ids.isEmpty else { return }

        for id in ids {
            mutateAsset(id) { $0.trashedAt = nil }
            thumbnails.removeValue(forKey: id)
        }
        saveLibrary()
        Task { [weak self] in
            await self?.refreshCollectionSelection(completionMessage: "已恢复 \(ids.count) 张")
        }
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
        rolls[index].name = name
        saveLibrary()
        statusMessage = "胶卷已重命名为 \(name)"
    }

    func relinkRollWithPanel(_ id: UUID) {
        guard let rollIndex = rolls.firstIndex(where: { $0.id == id }) else { return }

        let panel = NSOpenPanel()
        panel.title = "重新定位“\(rolls[rollIndex].name)”的原片文件夹"
        panel.prompt = "重新定位"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let files = expandURL(folder).filter(isSupported)
        let filesByName = Dictionary(grouping: files, by: { $0.lastPathComponent.lowercased() })
        var nextCandidateByName: [String: Int] = [:]
        var replacementByAssetID: [UUID: URL] = [:]
        var matched = 0
        let assetIDs = rolls[rollIndex].assets.map(\.id)

        for assetIndex in rolls[rollIndex].assets.indices {
            let asset = rolls[rollIndex].assets[assetIndex]
            let key = asset.sourceFilename.lowercased()
            let replacement: URL?
            if let sourceAssetID = asset.sourceAssetID,
               let sourceReplacement = replacementByAssetID[sourceAssetID] {
                replacement = sourceReplacement
            } else if let candidates = filesByName[key], !candidates.isEmpty {
                let candidateIndex = min(nextCandidateByName[key, default: 0], candidates.count - 1)
                replacement = candidates[candidateIndex]
                if !asset.isVirtualFrame {
                    nextCandidateByName[key] = candidateIndex + 1
                }
            } else {
                replacement = nil
            }
            guard let replacement else { continue }
            rolls[rollIndex].assets[assetIndex].url = replacement
            replacementByAssetID[asset.id] = replacement
            matched += 1
        }

        guard matched > 0 else {
            showingError = "新文件夹中没有找到与这卷胶片同名的原片。"
            return
        }

        rolls[rollIndex].sourceFolder = folder
        for id in assetIDs { thumbnails.removeValue(forKey: id) }
        saveLibrary()
        statusMessage = "已重新定位 \(matched)/\(assetIDs.count) 张原片"
        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            if let selectedAssetID, assetIDs.contains(selectedAssetID) {
                await renderSelectedPreview()
            }
            statusMessage = "已重新定位 \(matched)/\(assetIDs.count) 张原片"
        }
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
        !FileManager.default.fileExists(atPath: asset.url.path)
    }

    func toggleFavorite(_ id: UUID) {
        mutateAsset(id) { $0.isFavorite.toggle() }
        saveLibrary()
    }

    func setRating(_ value: Int) {
        let ids = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        for id in ids {
            mutateAsset(id) { $0.rating = value }
        }
        saveLibrary()
    }

    func selectAllVisible() {
        invalidateWhiteBalanceSampling()
        let ids = filteredAssets.map(\.id)
        selectedAssetIDs = Set(ids)
        selectedAssetID = selectedAssetID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        selectionAnchorID = ids.first
        statusMessage = "已选择 \(ids.count) 张"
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
        let jobs = exportDraftAssets.map { asset -> ExportJob in
            let destination = uniqueExportDestinationURL(
                folder: folder,
                baseName: asset.filenameStem + recipe.filenameSuffix,
                pathExtension: recipe.fileExtension,
                reserved: &reserved
            )
            return ExportJob(
                asset: asset,
                colorLook: colorLook(for: asset),
                flatFieldProfile: flatFieldProfile(for: asset),
                destinationURL: destination,
                recipe: recipe
            )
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
                    flatFieldProfile: flatFieldProfile(for: asset)
                )
                if Task.isCancelled { break }
                mutateAsset(id) { storedAsset in
                    storedAsset.isConverted = true
                    storedAsset.isEdited = true
                    storedAsset.adjustments.negativeConversionMethod = .densityV1
                    storedAsset.filmAnalysis = frame.analysis
                }
                if let storedAsset = self.asset(withID: id) {
                    var renderedAsset = asset
                    renderedAsset.isConverted = true
                    renderedAsset.isEdited = true
                    renderedAsset.filmAnalysis = frame.analysis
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
            completionMessage = "批量处理完成，\(failures) 张失败"
        } else {
            completionMessage = "已批量去色罩 \(completed) 张"
        }

        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview()
        }
        statusMessage = completionMessage
    }

    func cancelExportJob(_ id: UUID) {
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
        guard
            let index = exportJobs.firstIndex(where: { $0.id == id }),
            exportJobs[index].status == .failed || exportJobs[index].status == .cancelled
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
        saveExportQueue()
        startExportQueueIfNeeded()
    }

    func clearFinishedExports() {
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

    private func startExportQueueIfNeeded() {
        guard exportQueueTask == nil, exportJobs.contains(where: { $0.status == .queued }) else { return }
        exportQueueTask = Task { [weak self] in
            await self?.runExportQueue()
        }
    }

    private func runExportQueue() async {
        while let index = exportJobs.firstIndex(where: { $0.status == .queued }) {
            var job = exportJobs[index]
            let availableDestination = availableDestinationForProcessing(job)
            job.destinationURL = availableDestination
            job.status = .running
            job.startedAt = .now
            job.finishedAt = nil
            job.failureMessage = nil
            job.cancellationRequested = false
            exportJobs[index] = job
            saveExportQueue()
            statusMessage = "正在导出 \(job.asset.filename)…"

            do {
                try FileManager.default.createDirectory(
                    at: job.destinationURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try await exportPipeline.export(
                    asset: job.asset,
                    colorLook: job.colorLook,
                    flatFieldProfile: job.flatFieldProfile,
                    to: job.destinationURL,
                    recipe: job.recipe
                )
                guard let current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                if exportJobs[current].cancellationRequested || Task.isCancelled {
                    try? FileManager.default.removeItem(at: job.destinationURL)
                    exportJobs[current].status = .cancelled
                } else {
                    exportJobs[current].status = .completed
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
            } catch {
                guard let current = exportJobs.firstIndex(where: { $0.id == job.id }) else { continue }
                if exportJobs[current].cancellationRequested || Task.isCancelled {
                    try? FileManager.default.removeItem(at: job.destinationURL)
                    exportJobs[current].status = .cancelled
                } else {
                    try? FileManager.default.removeItem(at: job.destinationURL)
                    exportJobs[current].status = .failed
                    exportJobs[current].failureMessage = error.localizedDescription
                }
                exportJobs[current].finishedAt = .now
                exportJobs[current].cancellationRequested = false
            }
            saveExportQueue()
            if Task.isCancelled { break }
        }

        let completed = exportJobs.filter { $0.status == .completed }.count
        let failed = exportJobs.filter { $0.status == .failed }.count
        exportQueueTask = nil
        if exportJobs.contains(where: { $0.status == .queued }) {
            startExportQueueIfNeeded()
        } else if failed > 0 {
            statusMessage = "导出队列完成，\(failed) 项失败"
        } else if completed > 0 {
            statusMessage = "导出队列完成，共 \(completed) 项"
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

        var renderAsset = asset
        if isShowingOriginal {
            renderAsset.isConverted = false
            renderAsset.adjustments = .neutral
        }

        isRendering = true
        defer {
            if generation == previewGeneration {
                isRendering = false
            }
        }
        do {
            let look = colorLook(for: renderAsset)
            let flatField = isShowingOriginal ? nil : flatFieldProfile(for: asset)
            async let rendered = pipeline.preview(
                for: renderAsset,
                colorLook: look,
                flatFieldProfile: flatField,
                forceAnalysis: forceAnalysis
            )
            async let loadedMetadata = pipeline.metadata(for: asset)
            let (frame, metadataValue) = try await (rendered, loadedMetadata)
            guard asset.id == selectedAssetID, generation == previewGeneration else { return }
            previewImage = NSImage(cgImage: frame.image, size: .zero)
            histogram = frame.histogram
            filmBase = frame.filmBase
            metadata = metadataValue
            if !isShowingOriginal {
                filmAnalysis = frame.analysis
                if let analysis = frame.analysis,
                   asset.filmAnalysis != analysis {
                    mutateAsset(asset.id) { $0.filmAnalysis = analysis }
                    saveLibrary()
                }
                if let currentAsset = self.asset(withID: asset.id) {
                    cacheThumbnail(frame.thumbnail, for: currentAsset)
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
        }
    }

    func loadThumbnails() async {
        thumbnailTask?.cancel()
        let assets = Array(filteredAssets.prefix(36))
        thumbnailTask = Task { [weak self] in
            guard let self else { return }
            for asset in assets where self.thumbnails[asset.id] == nil {
                if Task.isCancelled { return }
                await self.loadThumbnail(for: asset)
            }
        }
        await thumbnailTask?.value
    }

    func loadThumbnail(for asset: FilmAsset) async {
        let assetID = asset.id
        var renderAttempts = 0

        while !Task.isCancelled, renderAttempts < 2 {
            guard let currentAsset = self.asset(withID: assetID), !isSourceMissing(currentAsset) else {
                return
            }
            let fingerprint = thumbnailFingerprint(for: currentAsset)
            if thumbnails[assetID] != nil,
               thumbnailFingerprints[assetID] == fingerprint {
                touchThumbnail(assetID)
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
                let cgImage = try await pipeline.thumbnail(
                    for: currentAsset,
                    colorLook: colorLook(for: currentAsset),
                    flatFieldProfile: flatFieldProfile(for: currentAsset)
                )
                thumbnailRequestsInFlight.remove(assetID)
                guard !Task.isCancelled, let latestAsset = self.asset(withID: assetID) else { return }
                if thumbnailFingerprint(for: latestAsset) == fingerprint {
                    cacheThumbnail(cgImage, for: latestAsset)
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

    private func cacheThumbnail(_ image: CGImage, for asset: FilmAsset) {
        assert(max(image.width, image.height) <= 240)
        thumbnails[asset.id] = NSImage(cgImage: image, size: .zero)
        thumbnailFingerprints[asset.id] = thumbnailFingerprint(for: asset)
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

    private func thumbnailFingerprint(for asset: FilmAsset) -> ThumbnailRenderFingerprint {
        ThumbnailRenderFingerprint(
            url: asset.url,
            isConverted: asset.isConverted,
            adjustments: asset.adjustments,
            analysis: asset.filmAnalysis,
            sourceCrop: asset.sourceCrop,
            colorLookImportedAt: colorLook(for: asset)?.importedAt,
            flatFieldRenderRevision: flatFieldProfile(for: asset)?.effectiveRenderRevision
        )
    }

    private func updateAdjustment<Value>(
        _ keyPath: WritableKeyPath<FilmAdjustments, Value>,
        _ value: Value
    ) {
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments[keyPath: keyPath] = value
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }

    private func updateColorGrading(
        _ mutation: (inout ThreeWayColorGrading) -> Void
    ) {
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

    private func updateSelectedLocalAdjustment(
        _ mutation: (inout RadialLocalAdjustment) -> Void
    ) {
        guard let selectedLocalAdjustmentID else { return }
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

    private var effectiveSelectionIDs: Set<UUID> {
        selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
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
        for id in ids { thumbnails.removeValue(forKey: id) }
        saveLibrary()

        Task { [weak self] in
            guard let self else { return }
            await loadThumbnails()
            await renderSelectedPreview()
            statusMessage = ids.count > 1 ? "\(message)（\(ids.count) 张）" : message
        }
    }

    private func refreshCollectionSelection(completionMessage: String) async {
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        await loadThumbnails()
        if let firstID {
            await selectAsset(firstID)
        } else {
            clearPreview(message: selectedSection == .trash ? "回收站为空" : "这个相簿暂时没有照片")
        }
        statusMessage = completionMessage
    }

    private func clearPreview(message: String) {
        invalidateWhiteBalanceSampling()
        invalidateDensityReferenceSampling()
        invalidatePreviewRendering()
        previewImage = nil
        histogram = .empty
        metadata = ImageMetadata()
        filmAnalysis = nil
        showFilmAnalysisOverlay = false
        isEditingFilmAperture = false
        spatialEditingMode = .none
        selectedLocalAdjustmentID = nil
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
        return "画幅识别 \(Int((filmAnalysis.confidence * 100).rounded()))% · 色罩已中和"
    }

    private func mutateAsset(_ id: UUID, _ mutation: (inout FilmAsset) -> Void) {
        guard
            let rollIndex = rolls.firstIndex(where: { roll in
                roll.assets.contains(where: { $0.id == id })
            }),
            let assetIndex = rolls[rollIndex].assets.firstIndex(where: { $0.id == id })
        else { return }
        mutation(&rolls[rollIndex].assets[assetIndex])
    }

    private func asset(withID id: UUID) -> FilmAsset? {
        rolls.lazy.compactMap { roll in
            roll.assets.first { $0.id == id }
        }.first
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
        guard let index = rollIndex(containing: asset.id) else { return nil }
        return rolls[index].flatFieldProfile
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
        // Do not overwrite an unrelated alert. Because the thumbnail remains
        // absent, a later load will retry and surface this once the alert clears.
        guard showingError == nil else { return }
        reportedFlatFieldThumbnailErrors[roll.id] = profile.renderRevision
        showingError = "“\(roll.name)”平场校正失败：\(error.localizedDescription)"
    }

    private func refreshFlatFieldRendering(for rollID: UUID) async {
        invalidateDensityReferenceSampling()
        invalidateWhiteBalanceSampling()
        guard let roll = rolls.first(where: { $0.id == rollID }) else { return }
        let ids = Set(roll.assets.map(\.id))
        for id in ids {
            thumbnails.removeValue(forKey: id)
            thumbnailFingerprints.removeValue(forKey: id)
            thumbnailRecency.removeAll { $0 == id }
        }
        if let selectedAssetID, ids.contains(selectedAssetID) {
            filmAnalysis = nil
        }
        await loadThumbnails()
        if let selectedAssetID, ids.contains(selectedAssetID) {
            await renderSelectedPreview(forceAnalysis: true)
        }
    }

    private func uniqueColorLookName(base rawBase: String) -> String {
        let base = rawBase.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Imported LUT"
            : rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        let existing = Set(customColorLooks.map { $0.name.lowercased() })
        guard existing.contains(base.lowercased()) else { return base }
        var suffix = 2
        while existing.contains("\(base) \(suffix)".lowercased()) { suffix += 1 }
        return "\(base) \(suffix)"
    }

    private func sortColorLooks() {
        customColorLooks.sort {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    @discardableResult
    private func saveFilmStripTemplate(
        named rawName: String,
        axis: FilmStripAxis,
        frames: [FilmStripFrame],
        now: Date = .now
    ) throws -> FilmStripTemplate {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw FilmStripTemplateStoreError.emptyName }
        guard !builtInFilmStripTemplates.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw FilmStripTemplateStoreError.reservedName(name)
        }

        let reusableFrames = FilmStripLayout.reindexed(frames, axis: axis).map {
            FilmStripFrame(index: $0.index, crop: $0.crop, confidence: 1)
        }
        guard FilmStripLayout.isUsable(reusableFrames, axis: axis) else {
            throw FilmStripTemplateStoreError.invalidLayout
        }

        if let index = customFilmStripTemplates.firstIndex(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            customFilmStripTemplates[index].name = name
            customFilmStripTemplates[index].axis = axis
            customFilmStripTemplates[index].frames = reusableFrames
            customFilmStripTemplates[index].summary = "用户自定义 \(reusableFrames.count) 格分帧边界"
            customFilmStripTemplates[index].updatedAt = now
            let updated = customFilmStripTemplates[index]
            saveFilmStripTemplates()
            return updated
        }

        let template = FilmStripTemplate(
            name: name,
            summary: "用户自定义 \(reusableFrames.count) 格分帧边界",
            axis: axis,
            frames: reusableFrames,
            createdAt: now,
            updatedAt: now
        )
        customFilmStripTemplates.append(template)
        sortCustomFilmStripTemplates()
        saveFilmStripTemplates()
        return template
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

        if let current = activeDevelopmentPreset,
           adjustments.matchesPreset(current.adjustments) {
            return
        }

        activeDevelopmentPresetID = (customDevelopmentPresets + builtInDevelopmentPresets)
            .first { adjustments.matchesPreset($0.adjustments) }?.id
    }

    @discardableResult
    private func saveDevelopmentPreset(
        named rawName: String,
        adjustments: FilmAdjustments,
        now: Date = .now
    ) throws -> DevelopmentPreset {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw DevelopmentPresetStoreError.emptyName }
        guard !builtInDevelopmentPresets.contains(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else {
            throw DevelopmentPresetStoreError.reservedName(name)
        }

        let reusable = reusableAdjustments(from: adjustments)
        if let index = customDevelopmentPresets.firstIndex(where: {
            $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) {
            customDevelopmentPresets[index].name = name
            customDevelopmentPresets[index].adjustments = reusable
            customDevelopmentPresets[index].updatedAt = now
            customDevelopmentPresets[index].summary = "用户自定义显影参数"
            let updated = customDevelopmentPresets[index]
            saveDevelopmentPresets()
            return updated
        }

        let preset = DevelopmentPreset(
            name: name,
            summary: "用户自定义显影参数",
            adjustments: reusable,
            createdAt: now,
            updatedAt: now
        )
        customDevelopmentPresets.append(preset)
        sortCustomDevelopmentPresets()
        saveDevelopmentPresets()
        return preset
    }

    @discardableResult
    private func importDevelopmentPresetData(_ data: Data, now: Date = .now) throws -> Int {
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
                name = uniqueCustomPresetName(base: "\(name)（自定义）")
            }

            let reusable = reusableAdjustments(from: source.adjustments)
            if let index = customDevelopmentPresets.firstIndex(where: {
                $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }) {
                customDevelopmentPresets[index].adjustments = reusable
                customDevelopmentPresets[index].summary = source.summary.isEmpty
                    ? "导入的显影预设"
                    : source.summary
                customDevelopmentPresets[index].updatedAt = now
                activeDevelopmentPresetID = customDevelopmentPresets[index].id
            } else {
                let preset = DevelopmentPreset(
                    name: name,
                    summary: source.summary.isEmpty ? "导入的显影预设" : source.summary,
                    adjustments: reusable,
                    createdAt: source.createdAt,
                    updatedAt: now
                )
                customDevelopmentPresets.append(preset)
                activeDevelopmentPresetID = preset.id
            }
            importedCount += 1
        }
        sortCustomDevelopmentPresets()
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

    private func uniqueCustomPresetName(base: String) -> String {
        let existing = Set(customDevelopmentPresets.map { $0.name.lowercased() })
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

    private func availableDestinationForProcessing(_ job: ExportJob) -> URL {
        guard FileManager.default.fileExists(atPath: job.destinationURL.path) else {
            return job.destinationURL
        }
        var reserved = Set(
            exportJobs.compactMap { candidate in
                candidate.id == job.id ? nil : candidate.destinationURL.standardizedFileURL
            }
        )
        return uniqueExportDestinationURL(
            folder: job.destinationURL.deletingLastPathComponent(),
            baseName: job.destinationURL.deletingPathExtension().lastPathComponent,
            pathExtension: job.recipe.fileExtension,
            reserved: &reserved
        )
    }

    private func seedPersonalRollIfAvailable() {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("ShareDesktop/胶卷翻拍/胶卷 001/00_原片", isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return }

        let files = expandURL(folder).filter(isSupported)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !files.isEmpty else { return }

        var assets = files.map { FilmAsset(url: $0) }
        if !assets.isEmpty {
            assets[0].isConverted = true
            assets[0].isEdited = true
            assets[0].rating = 5
            assets[0].isFavorite = true
        }
        let roll = FilmRoll(
            name: "胶卷 001",
            sourceFolder: folder,
            filmStock: "Kodak Gold 200",
            assets: assets
        )
        rolls = [roll]
        selectedRollID = roll.id
        selectedSection = .roll
        selectedAssetID = roll.assets.first?.id
        saveLibrary()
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

    private var libraryURL: URL {
        if let override = ProcessInfo.processInfo.environment["JNL_LIBRARY_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return url
        }

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("JiGuang Negative Lab", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("library.json")
    }

    private var developmentPresetsURL: URL {
        if let override = ProcessInfo.processInfo.environment["JNL_PRESETS_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return url
        }

        return libraryURL.deletingLastPathComponent().appendingPathComponent("presets.json")
    }

    private var filmStripTemplatesURL: URL {
        if let override = ProcessInfo.processInfo.environment["JNL_FILM_STRIP_TEMPLATES_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return url
        }

        return libraryURL.deletingLastPathComponent()
            .appendingPathComponent("film-strip-templates.json")
    }

    private var colorLooksURL: URL {
        if let override = ProcessInfo.processInfo.environment["JNL_COLOR_LOOKS_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return url
        }

        return libraryURL.deletingLastPathComponent()
            .appendingPathComponent("color-looks.json")
    }

    private var exportQueueURL: URL {
        if let override = ProcessInfo.processInfo.environment["JNL_EXPORT_QUEUE_PATH"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: override).standardizedFileURL
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            return url
        }

        return libraryURL.deletingLastPathComponent()
            .appendingPathComponent("export-queue.json")
    }

    private var presetEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private func loadDevelopmentPresets() {
        let url = developmentPresetsURL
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
            showingError = "显影预设读取失败：\(error.localizedDescription)"
        }
    }

    private func saveDevelopmentPresets() {
        do {
            let document = DevelopmentPresetDocument(presets: customDevelopmentPresets)
            try presetEncoder.encode(document).write(to: developmentPresetsURL, options: .atomic)
        } catch {
            showingError = "显影预设保存失败：\(error.localizedDescription)"
        }
    }

    private func loadFilmStripTemplates() {
        let url = filmStripTemplatesURL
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
                template.frames = FilmStripLayout.reindexed(source.frames, axis: source.axis)
                if seenIDs.contains(template.id) { template.id = UUID() }
                seenIDs.insert(template.id)
                return template
            }
            sortCustomFilmStripTemplates()
        } catch {
            customFilmStripTemplates = []
            showingError = "分帧模板读取失败：\(error.localizedDescription)"
        }
    }

    private func saveFilmStripTemplates() {
        do {
            let document = FilmStripTemplateDocument(templates: customFilmStripTemplates)
            try presetEncoder.encode(document).write(to: filmStripTemplatesURL, options: .atomic)
        } catch {
            showingError = "分帧模板保存失败：\(error.localizedDescription)"
        }
    }

    private func loadColorLooks() {
        let url = colorLooksURL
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
        } catch {
            customColorLooks = []
            showingError = "LUT 目录读取失败：\(error.localizedDescription)"
        }
    }

    private func saveColorLooks() {
        do {
            let document = ColorLookDocument(looks: customColorLooks)
            try presetEncoder.encode(document).write(to: colorLooksURL, options: .atomic)
        } catch {
            showingError = "LUT 目录保存失败：\(error.localizedDescription)"
        }
    }

    private func loadExportQueue() {
        let url = exportQueueURL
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
            document.recoverInterruptedJobs()
            exportJobs = document.jobs
            exportRecipe = document.lastRecipe.normalized
            saveExportQueue()
        } catch {
            exportJobs = []
            exportRecipe = .standardJPEG
            showingError = "导出队列读取失败：\(error.localizedDescription)"
        }
    }

    private func saveExportQueue() {
        do {
            let document = ExportQueueDocument(
                lastRecipe: exportRecipe,
                jobs: exportJobs
            )
            try presetEncoder.encode(document).write(to: exportQueueURL, options: .atomic)
        } catch {
            showingError = "导出队列保存失败：\(error.localizedDescription)"
        }
    }

    @discardableResult
    private func loadLibrary() -> Bool {
        do {
            let data = try Data(contentsOf: libraryURL)
            let loaded = try JSONDecoder().decode([FilmRoll].self, from: data)
            // Keep offline originals in the catalog so users can relink a moved drive/folder
            // without losing ratings, conversion state or non-destructive adjustments.
            rolls = loaded.filter { !$0.assets.isEmpty }
            return true
        } catch {
            return false
        }
    }

    private func saveLibrary() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rolls).write(to: libraryURL, options: .atomic)
        } catch {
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
