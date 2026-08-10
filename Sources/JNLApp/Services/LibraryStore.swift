import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class LibraryStore: ObservableObject {
    @Published var rolls: [FilmRoll] = []
    @Published var selectedRollID: UUID?
    @Published var selectedAssetID: UUID?
    @Published var selectedAssetIDs: Set<UUID> = []
    @Published var selectedSection: LibrarySection = .allPhotos
    @Published var searchText = ""
    @Published var thumbnails: [UUID: NSImage] = [:]
    @Published var previewImage: NSImage?
    @Published var histogram: HistogramData = .empty
    @Published var metadata = ImageMetadata()
    @Published var filmBase = FilmBaseColor.fallback
    @Published var isRendering = false
    @Published var statusMessage = "准备就绪"
    @Published var showingError: String?
    @Published var showHistogram = false
    @Published private(set) var batchState = BatchOperationState.idle

    let pipeline = ImagePipeline()

    private var previewTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var batchTask: Task<Void, Never>?
    private var selectionAnchorID: UUID?
    private var previewGeneration = 0

    init() {
        Task { await bootstrap() }
    }

    var selectedRoll: FilmRoll? {
        rolls.first { $0.id == selectedRollID }
    }

    var selectedAsset: FilmAsset? {
        guard let selectedAssetID else { return nil }
        return selectedRoll?.assets.first { $0.id == selectedAssetID }
    }

    var selectedAssets: [FilmAsset] {
        guard let roll = selectedRoll else { return [] }
        let ids = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        return roll.assets.filter { ids.contains($0.id) }
    }

    var selectedAssetCount: Int { selectedAssets.count }

    var batchConversionCandidates: [FilmAsset] {
        if selectedAssetIDs.count > 1 {
            return selectedAssets.filter { !$0.isConverted }
        }
        return filteredAssets.filter { !$0.isConverted }
    }

    var isBatchRunning: Bool { batchState.isRunning }

    var filteredAssets: [FilmAsset] {
        guard let roll = selectedRoll else { return [] }
        var assets = roll.assets

        switch selectedSection {
        case .favorites:
            assets = assets.filter(\.isFavorite)
        case .recentlyEdited:
            assets = assets.filter(\.isEdited)
        default:
            break
        }

        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return assets }
        return assets.filter { $0.filename.localizedCaseInsensitiveContains(query) }
    }

    var allAssetCount: Int {
        rolls.reduce(0) { $0 + $1.assets.count }
    }

    var favoriteCount: Int {
        rolls.flatMap(\.assets).filter(\.isFavorite).count
    }

    var editedCount: Int {
        rolls.flatMap(\.assets).filter(\.isEdited).count
    }

    func bootstrap() async {
        searchText = ""
        if loadLibrary(), !rolls.isEmpty {
            selectedRollID = selectedRollID ?? rolls.first?.id
            selectedAssetID = selectedAssetID ?? selectedRoll?.assets.first?.id
        } else {
            seedPersonalRollIfAvailable()
        }

        if let selectedAssetID {
            selectedAssetIDs = [selectedAssetID]
            selectionAnchorID = selectedAssetID
        }

        if let firstID = selectedAssetID {
            await selectAsset(firstID)
        }
        await loadThumbnails()
    }

    func selectRoll(_ id: UUID) async {
        selectedRollID = id
        selectedAssetID = selectedRoll?.assets.first?.id
        selectedAssetIDs = Set(selectedAssetID.map { [$0] } ?? [])
        selectionAnchorID = selectedAssetID
        thumbnails.removeAll(keepingCapacity: true)
        await loadThumbnails()
        if let selectedAssetID { await selectAsset(selectedAssetID) }
    }

    func selectAsset(_ id: UUID, mode: AssetSelectionMode = .single) async {
        guard selectedRoll?.assets.contains(where: { $0.id == id }) == true else { return }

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

        guard selectedAssetID != nil else {
            previewImage = nil
            histogram = .empty
            metadata = ImageMetadata()
            statusMessage = "未选择照片"
            return
        }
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
        selectedAssetID = roll.assets.first?.id
        selectedAssetIDs = Set(selectedAssetID.map { [$0] } ?? [])
        selectionAnchorID = selectedAssetID
        saveLibrary()
        statusMessage = "已导入 \(assets.count) 张"
        await loadThumbnails()
        if let selectedAssetID { await selectAsset(selectedAssetID) }
    }

    func convertSelected() {
        mutateSelectedAsset { asset in
            asset.isConverted = true
            asset.isEdited = true
        }
        statusMessage = "正在分析片基色罩…"
        schedulePreviewRender()
    }

    func resetSelected() {
        let ids = selectedAssetIDs.isEmpty
            ? Set(selectedAssetID.map { [$0] } ?? [])
            : selectedAssetIDs
        guard !ids.isEmpty else { return }

        for id in ids {
            mutateAsset(id) { asset in
                asset.adjustments = FilmAdjustments()
                asset.isConverted = false
                asset.isEdited = false
            }
            thumbnails.removeValue(forKey: id)
        }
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

    func setPreserveSprockets(_ value: Bool) {
        updateAdjustment(\.preserveSprockets, value)
    }

    func setBorderTone(_ value: BorderTone) {
        updateAdjustment(\.borderTone, value)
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
        let ids = filteredAssets.map(\.id)
        selectedAssetIDs = Set(ids)
        selectedAssetID = selectedAssetID.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        selectionAnchorID = ids.first
        statusMessage = "已选择 \(ids.count) 张"
    }

    func clearSelection() {
        previewGeneration += 1
        previewTask?.cancel()
        selectedAssetIDs.removeAll()
        selectedAssetID = nil
        selectionAnchorID = nil
        previewImage = nil
        histogram = .empty
        metadata = ImageMetadata()
        statusMessage = "已取消选择"
    }

    func exportSelected() {
        guard let asset = selectedAsset else { return }
        let panel = NSSavePanel()
        panel.title = "导出正片"
        panel.nameFieldStringValue = asset.url.deletingPathExtension().lastPathComponent + "-JNL.jpg"
        panel.allowedContentTypes = [.jpeg, .tiff]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let type: UTType = url.pathExtension.lowercased().hasPrefix("tif") ? .tiff : .jpeg
        statusMessage = "正在导出…"

        Task {
            do {
                try await pipeline.export(asset: asset, to: url, format: type)
                statusMessage = "已导出 \(url.lastPathComponent)"
            } catch {
                showingError = error.localizedDescription
                statusMessage = "导出失败"
            }
        }
    }

    func exportSelection() {
        if selectedAssetIDs.count <= 1 {
            exportSelected()
            return
        }
        exportBatchWithPanel(assets: selectedAssets)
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

    private func exportBatchWithPanel(assets: [FilmAsset]) {
        guard !batchState.isRunning, !assets.isEmpty else { return }

        let unconverted = assets.filter { !$0.isConverted }
        guard unconverted.isEmpty else {
            showingError = "所选照片中有 \(unconverted.count) 张尚未去色罩。请先运行批量处理。"
            return
        }

        let panel = NSOpenPanel()
        panel.title = "选择批量导出文件夹"
        panel.prompt = "导出 \(assets.count) 张"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        let formatPicker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 150, height: 26))
        formatPicker.addItems(withTitles: ["JPEG（95%）", "TIFF"])
        let accessory = NSStackView(views: [NSTextField(labelWithString: "格式"), formatPicker])
        accessory.orientation = .horizontal
        accessory.spacing = 10
        accessory.edgeInsets = NSEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        panel.accessoryView = accessory

        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let format: UTType = formatPicker.indexOfSelectedItem == 1 ? .tiff : .jpeg

        batchState = BatchOperationState(kind: .export, total: assets.count)
        statusMessage = "正在导出 \(assets.count) 张正片…"
        batchTask = Task { [weak self] in
            await self?.runBatchExport(assets: assets, folder: folder, format: format)
        }
    }

    private func runBatchConversion(ids: [UUID]) async {
        var failures = 0

        for (index, id) in ids.enumerated() {
            if Task.isCancelled { break }

            guard var asset = asset(withID: id) else { continue }
            asset.isConverted = true
            asset.isEdited = true
            batchState.currentFilename = asset.filename

            do {
                let image = try await pipeline.thumbnail(for: asset)
                if Task.isCancelled { break }
                mutateAsset(id) { storedAsset in
                    storedAsset.isConverted = true
                    storedAsset.isEdited = true
                }
                thumbnails[id] = NSImage(cgImage: image, size: .zero)
            } catch {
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

    private func runBatchExport(assets: [FilmAsset], folder: URL, format: UTType) async {
        var failures = 0
        let pathExtension = format == .tiff ? "tif" : "jpg"

        for (index, asset) in assets.enumerated() {
            if Task.isCancelled { break }
            batchState.currentFilename = asset.filename

            let destination = uniqueDestinationURL(
                folder: folder,
                baseName: asset.url.deletingPathExtension().lastPathComponent + "-JNL",
                pathExtension: pathExtension
            )

            do {
                try await pipeline.export(asset: asset, to: destination, format: format)
            } catch {
                failures += 1
            }

            batchState.completed = index + 1
            batchState.failed = failures
        }

        let wasCancelled = Task.isCancelled || batchState.isCancelling
        let completed = batchState.completed
        batchState = .idle
        batchTask = nil

        if wasCancelled {
            statusMessage = "已取消导出，已完成 \(completed) 张"
        } else if failures > 0 {
            statusMessage = "批量导出完成，\(failures) 张失败"
        } else {
            statusMessage = "已导出 \(completed) 张到 \(folder.lastPathComponent)"
        }
    }

    func renderSelectedPreview() async {
        guard let asset = selectedAsset else {
            previewImage = nil
            return
        }

        previewGeneration += 1
        let generation = previewGeneration
        isRendering = true
        defer {
            if generation == previewGeneration {
                isRendering = false
            }
        }
        do {
            async let rendered = pipeline.preview(for: asset)
            async let loadedMetadata = pipeline.metadata(for: asset.url)
            let (frame, metadataValue) = try await (rendered, loadedMetadata)
            guard asset.id == selectedAssetID, generation == previewGeneration else { return }
            previewImage = NSImage(cgImage: frame.image, size: .zero)
            histogram = frame.histogram
            filmBase = frame.filmBase
            metadata = metadataValue
            thumbnails[asset.id] = NSImage(cgImage: frame.image, size: .zero)
            statusMessage = asset.isConverted ? "色罩已中和" : "显示原始负片"
        } catch {
            showingError = error.localizedDescription
            previewImage = nil
        }
    }

    func loadThumbnails() async {
        thumbnailTask?.cancel()
        let assets = Array(filteredAssets.prefix(36))
        thumbnailTask = Task { [weak self] in
            guard let self else { return }
            for asset in assets where thumbnails[asset.id] == nil {
                if Task.isCancelled { return }
                do {
                    let cgImage = try await pipeline.thumbnail(for: asset)
                    thumbnails[asset.id] = NSImage(cgImage: cgImage, size: .zero)
                } catch {
                    continue
                }
            }
        }
        await thumbnailTask?.value
    }

    private func schedulePreviewRender() {
        saveLibrary()
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(110))
            guard !Task.isCancelled else { return }
            await self?.renderSelectedPreview()
        }
    }

    private func updateAdjustment<Value>(
        _ keyPath: WritableKeyPath<FilmAdjustments, Value>,
        _ value: Value
    ) {
        mutateSelectedAsset { asset in
            asset.adjustments[keyPath: keyPath] = value
            asset.isEdited = true
        }
        schedulePreviewRender()
    }

    private func mutateSelectedAsset(_ mutation: (inout FilmAsset) -> Void) {
        guard let selectedAssetID else { return }
        mutateAsset(selectedAssetID, mutation)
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

    private func uniqueDestinationURL(
        folder: URL,
        baseName: String,
        pathExtension: String
    ) -> URL {
        let fileManager = FileManager.default
        var candidate = folder
            .appendingPathComponent(baseName)
            .appendingPathExtension(pathExtension)
        var suffix = 2

        while fileManager.fileExists(atPath: candidate.path) {
            candidate = folder
                .appendingPathComponent("\(baseName)-\(suffix)")
                .appendingPathExtension(pathExtension)
            suffix += 1
        }
        return candidate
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
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("JiGuang Negative Lab", isDirectory: true)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return support.appendingPathComponent("library.json")
    }

    @discardableResult
    private func loadLibrary() -> Bool {
        do {
            let data = try Data(contentsOf: libraryURL)
            let loaded = try JSONDecoder().decode([FilmRoll].self, from: data)
            rolls = loaded.map { roll in
                var copy = roll
                copy.assets = roll.assets.filter { FileManager.default.fileExists(atPath: $0.url.path) }
                return copy
            }.filter { !$0.assets.isEmpty }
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
