import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class LibraryStore: ObservableObject {
    @Published var rolls: [FilmRoll] = []
    @Published var selectedRollID: UUID?
    @Published var selectedAssetID: UUID?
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

    let pipeline = ImagePipeline()

    private var previewTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?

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

        if let firstID = selectedAssetID {
            await selectAsset(firstID)
        }
        await loadThumbnails()
    }

    func selectRoll(_ id: UUID) async {
        selectedRollID = id
        selectedAssetID = selectedRoll?.assets.first?.id
        thumbnails.removeAll(keepingCapacity: true)
        await loadThumbnails()
        if let selectedAssetID { await selectAsset(selectedAssetID) }
    }

    func selectAsset(_ id: UUID) async {
        selectedAssetID = id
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
        mutateSelectedAsset { asset in
            asset.adjustments = FilmAdjustments()
            asset.isConverted = false
            asset.isEdited = false
        }
        schedulePreviewRender()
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
        mutateSelectedAsset { $0.rating = value }
        saveLibrary()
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

    func renderSelectedPreview() async {
        guard let asset = selectedAsset else {
            previewImage = nil
            return
        }

        isRendering = true
        do {
            async let rendered = pipeline.preview(for: asset)
            async let loadedMetadata = pipeline.metadata(for: asset.url)
            let (frame, metadataValue) = try await (rendered, loadedMetadata)
            guard asset.id == selectedAssetID else { return }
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
        isRendering = false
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
            let rollIndex = rolls.firstIndex(where: { $0.id == selectedRollID }),
            let assetIndex = rolls[rollIndex].assets.firstIndex(where: { $0.id == id })
        else { return }
        mutation(&rolls[rollIndex].assets[assetIndex])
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
