import Foundation
import JNLCore
import Observation
import Testing
@testable import JNLStudio

private enum StoreDiagnosticFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): message
        }
    }
}

@Suite(.serialized)
@MainActor
final class LibraryStoreTests {
    private let pipeline = TestEngine()
    private let root: URL
    private let suite: String
    private var environment: [String: String] = [:]

    init() throws {
        root = try temporaryFolder()
        #if os(macOS)
        suite = root.appendingPathComponent("test-defaults").path
        #else
        suite = "JNLStudioTests." + UUID().uuidString
        #endif
        configureEnvironment(root: root, library: root.appendingPathComponent("library.json"))
    }

    deinit {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func configureEnvironment(root: URL, library: URL) {
        environment = [
            "JNL_LIBRARY_PATH": library.path,
            "JNL_PRESETS_PATH": root.appendingPathComponent("presets.json").path,
            "JNL_FILM_STRIP_TEMPLATES_PATH": root.appendingPathComponent("templates.json").path,
            "JNL_COLOR_LOOKS_PATH": root.appendingPathComponent("looks.json").path,
            "JNL_EXPORT_QUEUE_PATH": root.appendingPathComponent("queue.json").path,
            "JNL_EXPORT_DESTINATION_PATH": root.appendingPathComponent("exports").path,
            "JNL_DEFAULTS_SUITE": suite
        ]
    }

    private func makeStore() -> LibraryStore {
        LibraryStore(platform: TestPlatform(environment: environment), makeEngine: { [pipeline] in pipeline })
    }

    @discardableResult
    private func writeSampleNegative(
        to url: URL, width: Int = 96, height: Int = 64, shadeOffset: Int = 0
    ) throws -> URL {
        try Data("fixture \(width)×\(height) +\(shadeOffset)".utf8).write(to: url)
        return url
    }

    private func requireLibraryLocked(_ library: URL) throws {
        try require(!LibraryWriter(url: library).canWrite(), "替换图库后不应丢锁")
    }

    // Directories at a file path reject atomic writes even under a privileged
    // account. Move the original aside and restore it to simulate recovery.
    private func blockWrites(to url: URL) throws {
        let manager = FileManager.default
        try manager.moveItem(at: url, to: url.appendingPathExtension("original"))
        try manager.createDirectory(at: url, withIntermediateDirectories: false)
    }

    private func restoreWrites(to url: URL) throws {
        let manager = FileManager.default
        try manager.removeItem(at: url)
        try manager.moveItem(at: url.appendingPathExtension("original"), to: url)
    }

    private final class ChangeFlag: @unchecked Sendable {
        var fired = false
    }

    private func openLibrary(
        at folder: URL, assets: [FilmAsset], looks: [ColorLook] = [], presets: [DevelopmentPreset] = [],
        presetFolder: URL? = nil
    ) async throws -> LibraryStore {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = folder.appendingPathComponent("library.json")
        configureEnvironment(root: folder, library: library)
        let encoder = JSONEncoder()
        try encoder.encode([FilmRoll(name: "测试", sourceFolder: folder, assets: assets)]).write(to: library)
        try encoder.encode(ColorLookDocument(looks: looks)).write(to: folder.appendingPathComponent("looks.json"))
        let presetsURL = (presetFolder ?? folder).appendingPathComponent("presets.json")
        environment["JNL_PRESETS_PATH"] = presetsURL.path
        try encoder.encode(DevelopmentPresetDocument(presets: presets)).write(to: presetsURL)
        let store = makeStore()
        try await waitUntil("载入 \(folder.lastPathComponent)") { store.selectedAssetID != nil }
        return store
    }

    private func savedAssets(in folder: URL) throws -> [FilmAsset] {
        let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        return try JSONDecoder().decode([FilmRoll].self, from: data).flatMap(\.assets)
    }

    private func savedPresets(in folder: URL) throws -> [DevelopmentPreset] {
        let data = try Data(contentsOf: folder.appendingPathComponent("presets.json"))
        return try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data).presets
    }

    private func sampleLook() throws -> ColorLook {
        let cube = try CubeLUT(
            title: "A", size: 2, values: Array(repeating: RGBValue(red: 0.5, green: 0.4, blue: 0.2), count: 8)
        )
        return ColorLook(name: "暖调", sourceFilename: "warm.cube", cube: cube)
    }

    private func closeForRestart(_ store: inout LibraryStore?) async throws {
        let closed: @MainActor @Sendable () -> Bool = { [weak store] in store == nil }
        store = nil
        try await waitUntil("重启前关闭原图库", closed)
    }

    private func syntheticChartSamples(base: RGBValue, dense: RGBValue) -> [RGBValue] {
        let rawRange = [
            log10(base.red / dense.red),
            log10(base.green / dense.green),
            log10(base.blue / dense.blue)
        ]
        let dyes = [[1.0, 0.1, 0.03], [0.08, 1.0, 0.14], [0.02, 0.12, 1.0]]
        let layerGamma = [0.58, 0.64, 0.70]
        let chartDensities = ColorChecker.referenceLinear.map { reference -> [Double] in
            let logs = [reference.red, reference.green, reference.blue].enumerated().map { channel, value in
                layerGamma[channel] * max(0, log10(value / 0.18) + 1.5)
            }
            return dyes.map { $0[0] * logs[0] + $0[1] * logs[1] + $0[2] * logs[2] }
        }
        let densest = chartDensities[18].max() ?? 1
        let scale = 0.9 * (rawRange.min() ?? 1) / densest
        return chartDensities.map { density in
            RGBValue(
                red: base.red * pow(10, -scale * density[0]),
                green: base.green * pow(10, -scale * density[1]),
                blue: base.blue * pow(10, -scale * density[2])
            )
        }
    }

    private func queueOnDisk(_ root: URL) throws -> ExportQueueDocument {
        try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: root.appendingPathComponent("queue.json")))
    }

    private func exportStore(
        in folder: URL, look: ColorLook? = nil, profile: FlatFieldProfile? = nil
    ) async throws -> LibraryStore {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = try writeSampleNegative(to: folder.appendingPathComponent("photo.png"))
        var asset = FilmAsset(url: url, rating: 4, isConverted: true)
        if let look {
            asset.adjustments.colorLookID = look.id
            try JSONEncoder().encode(ColorLookDocument(looks: [look])).write(to: folder.appendingPathComponent("looks.json"))
        }
        let library = folder.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "导出", flatFieldProfile: profile, assets: [asset])]).write(to: library)
        configureEnvironment(root: folder, library: library)
        let store = makeStore()
        try await waitUntil("导出图库载入") {
            store.selectedAssetID == asset.id && store.previewImage != nil && !store.isRendering
        }
        return store
    }

    private func runningExport(_ store: LibraryStore) async throws -> ExportJob {
        for _ in 0..<100_000 {
            if let job = store.activeExportJob { return job }
            if store.exportJobs.last?.status.isFinished == true { break }
            await Task.yield()
        }
        throw StoreDiagnosticFailure.failed("没有观察到正在导出的任务")
    }

    private func checkNoExportFragments(_ folder: URL) throws {
        // A library in the same folder is saved in the background, for a moment
        // as a `.jnl-….part` of its own. Exports stage as `.jnl-export-…`.
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path)
        where !name.hasSuffix(".part") || name.hasPrefix(".jnl-export-") {
            try require(!name.hasPrefix(".jnl-") && !name.hasPrefix("._"), "导出目录残留文件：\(name)")
        }
    }

    private func checkObservationGranularity(_ store: LibraryStore, ids: [UUID], undo: StudioUndoHistory) throws {
        let contactSheetAndSidebar = {
            _ = store.filteredAssets
            _ = store.allAssetCount
            _ = store.favoriteCount
            _ = store.missingOriginalCount
        }
        // Warm the caches so every tracked read below is a cache hit.
        contactSheetAndSidebar()
        try require(
            !invalidates(contactSheetAndSidebar) { store.statusMessage = "诊断 \(UUID().uuidString)" },
            "状态文字不应让接触印样与侧栏重绘"
        )
        try require(
            !invalidates(contactSheetAndSidebar) { store.showHistogram.toggle() },
            "直方图开关不应让接触印样与侧栏重绘"
        )
        store.showHistogram.toggle()
        try require(
            !invalidates(contactSheetAndSidebar) { store.zoomToggleRequest += 1 },
            "预览缩放不应让接触印样与侧栏重绘"
        )
        try require(
            !invalidates(contactSheetAndSidebar) { store.colorCheckerCorners = [NormalizedPoint(x: 0.5, y: 0.5)] },
            "预览叠加层不应让接触印样与侧栏重绘"
        )
        store.colorCheckerCorners = []

        let thumbnailID = ids[0]
        let previousThumbnail = store.thumbnails[thumbnailID]
        try require(
            !invalidates(contactSheetAndSidebar) {
                store.thumbnails[thumbnailID] = StudioImage(width: 1, height: 1, storage: Data())
            },
            "缩略图完成不应让接触印样与侧栏重绘"
        )
        try require(
            invalidates({ _ = store.thumbnailCache.images[thumbnailID] }) { store.thumbnails[thumbnailID] = previousThumbnail },
            "缩略图视图应随缩略图更新"
        )

        _ = store.filteredAssets
        try require(invalidates({ _ = store.filteredAssets }) { store.searchText = "frame-02" }, "搜索应刷新已缓存的可见照片")
        store.searchText = ""
        _ = store.filteredAssets
        try require(invalidates({ _ = store.filteredAssets }) { store.sortOrder = .filenameDescending }, "排序应刷新已缓存的可见照片")
        store.sortOrder = .filenameAscending
        _ = store.filteredAssets
        try require(
            invalidates({ _ = store.filteredAssets }) { store.libraryFilter.minimumRating = 3 },
            "筛选应刷新已缓存的可见照片"
        )
        store.clearLibraryFilter()

        _ = store.favoriteCount
        try require(
            invalidates({ _ = store.favoriteCount }) { step(undo) { store.toggleFavoriteForSelection() } },
            "收藏应刷新已缓存的侧栏计数"
        )
        undo.undo()

        let asset = try requireValue(store.asset(id: ids[0]), "缺少测试照片")
        _ = store.isSourceMissing(asset)
        try require(
            invalidates({ _ = store.isSourceMissing(asset) }) { store.refreshSourceAvailability() },
            "原片在线状态刷新应重绘离线标记"
        )
    }

    private func invalidates(_ read: () -> Void, _ mutate: () -> Void) -> Bool {
        let flag = ChangeFlag()
        withObservationTracking(read) { flag.fired = true }
        mutate()
        return flag.fired
    }

    private func step(_ undo: StudioUndoHistory, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    private func waitUntil(
        _ label: String,
        // Only stops a hang. A build machine that runs every suite at once can starve one test for over a minute.
        timeout: Duration = .seconds(240),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else { throw StoreDiagnosticFailure.failed("等待超时：\(label)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw StoreDiagnosticFailure.failed(message) }
    }

    private func requireValue<Value>(_ value: Value?, _ message: String) throws -> Value {
        guard let value else { throw StoreDiagnosticFailure.failed(message) }
        return value
    }

    private func editingStore(_ undo: StudioUndoHistory) async throws -> LibraryStore {
        let assets = try (1...3).map {
            FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("photo-\($0).png")))
        }
        let roll = FilmRoll(name: "胶卷", sourceFolder: root, assets: assets)
        try JSONEncoder().encode([roll]).write(to: root.appendingPathComponent("library.json"))
        let store = makeStore()
        try await waitUntil("图库载入") { store.selectedAssetID != nil }
        store.undoManager = undo
        return store
    }

    @Test func rawDecodeRevisionUndoRestoresLegacyPhoto() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        let id = try #require(store.selectedAssetID)
        store.mutateAsset(id) { asset in
            asset.isConverted = true
            asset.filmAnalysis = .fallback
        }
        let before = store.selectedAsset?.filmAnalysis?.rawDecodeRevision
        #expect(before == nil)
        try #require(store.registerUndo("重新分析片基", changing: [id]))
        store.mutateAsset(id) { asset in
            asset.filmAnalysis?.rawDecodeRevision = .extendedHighlights
        }
        #expect(store.selectedAsset?.filmAnalysis?.rawDecodeRevision == .extendedHighlights)
        undo.undo()
        #expect(store.selectedAsset?.filmAnalysis?.rawDecodeRevision == nil)
    }

    @Test func mixerEdits() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        store.selectAllVisible()
        store.linkDevelopment = true
        let bands = [MixerBand(hue: 2, saturation: -0.25)]
        store.setMixer(bands)
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.activeMixer?.first?.hue == 1 })
        let copied = FilmAdjustments.neutral.pasting(store.filteredAssets[0].adjustments, groups: .colorGrading)
        #expect(copied.activeMixer?.first?.saturation == -0.25)
        store.toggleSection(.mixer)
        #expect(store.selectedAsset?.adjustments.rendered.activeMixer == nil)
        undo.undo()
        #expect(store.selectedAsset?.adjustments.rendered.activeMixer?.count == 8)
    }

    @Test func targetedCurve() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        let start = ToneCurve(red: CurveStyle.strong.points)
        store.setToneCurve(start)
        let pick = await store.curveTarget(at: .init(x: 0.5, y: 0.5), channel: .red)
        let target = try #require(pick)
        #expect(abs(target.points[target.index].x - 0.2) < 0.001)
        let group = UUID().uuidString
        for delta in [0.05, 0.1, 0.2] {
            store.withBridgeGesture(group) { store.setCurvePoints(target.moving(by: delta), channel: .red) }
        }
        #expect(store.toneCurve.master == ToneCurve.line && store.toneCurve.red.count == 5)
        undo.undo()
        #expect(store.toneCurve == start)
    }

    @Test func linkedDevelopment() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        store.setContrast(0.35)
        store.selectAllVisible()
        let initial = store.filteredAssets.map(\.adjustments)
        store.linkDevelopment = true
        store.setExposure(1.5)
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.exposure == 1.5 })
        #expect(store.filteredAssets.map(\.adjustments.contrast) == initial.map(\.contrast))
        undo.undo()
        #expect(store.filteredAssets.map(\.adjustments) == initial)
        var target = FilmAdjustments(straightenDegrees: 1)
        target.toneCurve = ToneCurve(red: CurveStyle.soft.points)
        var edited = FilmAdjustments(straightenDegrees: 5)
        edited.toneCurve = ToneCurve(master: CurveStyle.strong.points)
        edited.pausedSections = [.local, .dust, .grading]
        let result = target.matchingChanges(from: FilmAdjustments(), to: edited)
        #expect(result.straightenDegrees == 1 && result.pausedSections == [.grading])
        #expect(result.toneCurve?.red == target.toneCurve?.red && result.toneCurve?.master == edited.toneCurve?.master)
    }

    @Test func presetAmount() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        store.setExposure(-1.8)
        store.selectAllVisible()
        let originals = store.filteredAssets.map(\.adjustments)
        let preset = store.builtInDevelopmentPresets[1]
        store.applyDevelopmentPreset(preset.id)
        let group = UUID().uuidString
        store.withBridgeGesture(group) {
            store.setPresetAmount(0)
            #expect(store.filteredAssets.map(\.adjustments) == originals)
            store.setPresetAmount(200)
        }
        #expect(store.filteredAssets.first?.adjustments.exposure == 2)
        undo.undo()
        #expect(store.presetAmount == 100)
        #expect(store.filteredAssets.allSatisfy { $0.adjustments.matchesPreset(preset.adjustments) })
        store.setContrast(0.3)
        #expect(store.presetAmount == nil)
        undo.undo()
        #expect(store.presetAmount == 100)
        store.setRating(4)
        #expect(store.presetAmount == nil)
        var look = FilmAdjustments.neutral
        look.toneCurve = ToneCurve(master: CurveStyle.strong.points)
        look.colorGrading = ThreeWayColorGrading(shadows: .init(hueDegrees: 270, amount: 0.6))
        look.colorLookID = UUID()
        let half = FilmAdjustments.neutral.applyingPreset(look, amount: 50)
        #expect(half.colorLookID == look.colorLookID && half.colorGrading?.shadows.amount == 0.3)
        #expect(abs((half.toneCurve?.master[1].y ?? 0) - 0.21) < 1e-6)
    }

    @Test func historyJumps() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        step(undo) { store.setRating(3) }
        step(undo) {
            store.setExposure(0.8)
            store.setExposure(1.2)
        }
        step(undo) { store.setTemperature(-600) }
        #expect(store.editHistory.count == 3)
        let first = store.editHistory[0], last = store.editHistory[2]
        #expect(first.date <= last.date && last.name == "色温")
        store.jumpToStep(first.id)
        #expect(store.editPosition == 1 && store.selectedAsset?.adjustments.exposure != 1.2)
        store.jumpToStep(last.id)
        #expect(store.editPosition == 3 && store.selectedAsset?.adjustments.temperature == -600)
        undo.undo()
        store.setRating(2)
        #expect(!undo.canRedo && store.editHistory.last?.id != last.id)
        for i in 0...200 { store.setRating(i % 5) }
        #expect(store.editHistory.count == 200)
        undo.removeAllActions()
        #expect(store.editHistory.isEmpty && store.editPosition == 0)
    }

    @Test func pausedSections() async throws {
        let undo = StudioUndoHistory()
        let store = try await editingStore(undo)
        let original = try #require(store.selectedAsset?.adjustments)
        store.toggleSection(.tone)
        let paused = try #require(store.selectedAsset?.adjustments)
        #expect(paused.rendered.exposure == 0 && paused.rendered.gamma == 1)
        #expect(paused.exposure == original.exposure && paused.matchesPreset(original))
        #expect(paused.reusablePresetAdjustments.pausedSections == nil)
        store.copyAdjustments()
        #expect(store.adjustmentClipboard?.adjustments.pausedSections == nil)
        undo.undo()
        #expect(store.selectedAsset?.adjustments == original)
        var all = FilmAdjustments(colorLookID: UUID(), toneCurve: ToneCurve(master: CurveStyle.soft.points))
        all.pausedSections = DevelopmentSection.allCases
        #expect(all.rendered == .neutral)
        #expect(all.applyingPreset(original).pausedSections == all.pausedSections)
    }

    @Test func editingAndObservation() async throws {
        let images = try (1...4).map { index in
            try writeSampleNegative(to: root.appendingPathComponent(String(format: "frame-%02d.png", index)))
        }
        let library = root.appendingPathComponent("library.json")
        let assets = images.map { FilmAsset(url: $0) }
        let roll = FilmRoll(name: "诊断胶卷", sourceFolder: root, assets: assets)
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: root, library: library)

        let store = makeStore()
        try await waitUntil("图库载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        let undo = StudioUndoHistory()
        store.undoManager = undo

        let ids = assets.map(\.id)
        try require(store.filteredAssets.map(\.id) == ids, "可见照片顺序应按文件名")
        try checkObservationGranularity(store, ids: ids, undo: undo)

        // Rating, undo and redo.
        await store.selectAsset(ids[0])
        step(undo) { store.setRating(4) }
        try require(store.selectedAsset?.rating == 4, "评分未写入")
        undo.undo()
        try require(store.selectedAsset?.rating == 0, "撤销评分失败")
        undo.redo()
        try require(store.selectedAsset?.rating == 4, "重做评分失败")

        // One slider drag is one undo step; a different control starts another.
        let originalExposure = store.selectedAsset!.adjustments.exposure
        step(undo) {
            store.setExposure(0.5)
            store.setExposure(0.9)
            store.setExposure(1.2)
        }
        step(undo) { store.setTemperature(-600) }
        try require(store.selectedAsset?.adjustments.exposure == 1.2, "曝光未写入")
        undo.undo()
        try require(store.selectedAsset?.adjustments.temperature == FilmAdjustments().temperature, "撤销色温失败")
        try require(store.selectedAsset?.adjustments.exposure == 1.2, "撤销色温不应影响曝光")
        undo.undo()
        try require(store.selectedAsset?.adjustments.exposure == originalExposure, "连续拖动应合并为一步撤销")

        // Straightening is clamped, rounded to 0.1°, coalesced and undoable.
        step(undo) {
            store.setStraighten(1.23)
            store.setStraighten(2.46)
        }
        try require(store.selectedAsset?.adjustments.straightenDegrees == 2.5, "拉直角度未按 0.1° 保存")
        undo.undo()
        try require(store.selectedAsset?.adjustments.straightenDegrees == nil, "撤销拉直失败")
        undo.redo()
        step(undo) { store.setStraighten(0) }
        try require(store.selectedAsset?.adjustments.straightenDegrees == nil, "拉直归零应清除字段")
        undo.undo()
        try require(store.selectedAsset?.adjustments.straightenDegrees == 2.5, "撤销清除拉直失败")

        // The level line corrects relative to the angle on screen, and a
        // horizontal flip mirrors the straighten direction.
        try await waitUntil("拉直预览") { store.renderedPreviewGeometry.straightenDegrees == 2.5 }
        store.beginStraightenLine()
        step(undo) {
            store.applyStraightenLine(dx: 200, dy: 200 * tan(2 * Double.pi / 180))
        }
        try require(store.selectedAsset?.adjustments.straightenDegrees == 0.5, "画线拉直应相对屏幕上的角度校正")
        step(undo) { store.flipSelectionHorizontally() }
        try require(store.selectedAsset?.adjustments.straightenDegrees == -0.5, "水平翻转应镜像拉直方向")
        undo.undo()
        undo.undo()
        try require(store.selectedAsset?.adjustments.straightenDegrees == 2.5, "撤销画线拉直失败")

        // Keystone follows the content through quarter turns and flips.
        step(undo) {
            store.setKeystoneVertical(0.3)
            store.setKeystoneVertical(0.4)
        }
        step(undo) { store.setKeystoneHorizontal(-0.2) }
        step(undo) { store.rotateSelection(clockwise: true) }
        var geometry = store.selectedAsset!.adjustments
        try require(geometry.keystoneVertical == -0.2 && geometry.keystoneHorizontal == -0.4, "顺时针旋转后梯形方向错误")
        step(undo) { store.flipSelectionHorizontally() }
        geometry = store.selectedAsset!.adjustments
        try require(geometry.keystoneVertical == -0.2 && geometry.keystoneHorizontal == 0.4, "水平翻转应镜像水平梯形")
        // A mirrored frame still turns clockwise on screen: the quarter turn
        // runs before the mirror, so the stored turn goes the other way.
        step(undo) { store.rotateSelection(clockwise: true) }
        geometry = store.selectedAsset!.adjustments
        try require((geometry.rotationQuarterTurns ?? 0) == 0, "镜像画格顺时针旋转方向错误")
        try require(geometry.keystoneVertical == 0.4 && geometry.keystoneHorizontal == 0.2, "镜像画格旋转后梯形方向错误")
        undo.undo()
        undo.undo()
        undo.undo()
        undo.undo()
        try require(store.selectedAsset?.adjustments.keystoneHorizontal == nil, "撤销水平梯形失败")
        undo.undo()
        try require(store.selectedAsset?.adjustments.keystoneVertical == nil, "连续拖动梯形应合并为一步撤销")

        // Copy settings from frame 1 and paste the standard groups onto frame 2.
        step(undo) {
            store.setExposure(1.1)
            store.setTint(33)
            store.rotateSelection(clockwise: true)
        }
        store.copyAdjustments()
        try require(store.adjustmentClipboard != nil, "拷贝显影设置失败")
        await store.selectAsset(ids[1])
        let beforePaste = store.selectedAsset!
        step(undo) { store.pasteAdjustments() }
        let pasted = store.selectedAsset!
        try require(pasted.adjustments.exposure == 1.1, "粘贴未复制曝光")
        try require(pasted.adjustments.tint == 33, "粘贴未复制色调")
        try require(pasted.adjustments.rotationQuarterTurns == beforePaste.adjustments.rotationQuarterTurns, "默认粘贴不应改变方向")
        try require(pasted.isEdited, "粘贴后应标记为已编辑")
        undo.undo()
        try require(store.selectedAsset?.adjustments == beforePaste.adjustments, "撤销粘贴失败")

        // Selective paste of orientation only never develops a negative.
        step(undo) { store.pasteAdjustments(groups: [.orientation]) }
        try require(store.selectedAsset?.adjustments.rotationQuarterTurns == 1, "选择性粘贴方向失败")
        try require(store.selectedAsset?.adjustments.exposure == beforePaste.adjustments.exposure, "仅粘贴方向不应改变曝光")

        // Labels toggle like Finder tags, filters hide non-matching frames.
        step(undo) { store.setColorLabel(.red) }
        try require(store.selectedAsset?.colorLabel == FilmColorLabel.red.rawValue, "色标未写入")
        store.libraryFilter.colorLabel = .red
        try require(store.filteredAssets.map(\.id) == [ids[1]], "色标筛选结果错误")
        try require(store.unfilteredCollectionCount == ids.count, "筛选不应改变相簿总数")
        store.clearLibraryFilter()
        step(undo) { store.setColorLabel(.red) }
        try require(store.selectedAsset?.colorLabel == FilmColorLabel.none.rawValue, "重复应用相同色标应清除")
        undo.undo()

        store.libraryFilter.minimumRating = 4
        try require(store.filteredAssets.map(\.id) == [ids[0]], "评分筛选结果错误")
        store.clearLibraryFilter()

        store.sortOrder = .colorLabel
        try require(store.filteredAssets.first?.id == ids[1], "按色标排序应把有色标的照片放在前面")
        store.sortOrder = .filenameAscending

        // Favorites toggle across a multi-selection.
        await store.selectAsset(ids[2])
        await store.selectAsset(ids[3], mode: .toggle)
        step(undo) { store.toggleFavoriteForSelection() }
        try require(store.selectedAssets.allSatisfy(\.isFavorite), "批量收藏失败")
        step(undo) { store.toggleFavoriteForSelection() }
        try require(store.selectedAssets.allSatisfy { !$0.isFavorite }, "批量取消收藏失败")

        // Keyboard navigation clamps at the ends.
        await store.selectAsset(ids[0])
        await store.selectAdjacentAsset(offset: 1)
        try require(store.selectedAssetID == ids[1], "下一张失败")
        try require(store.selectedAssetIDs == [ids[1]], "单选导航应只保留一张")
        await store.selectAdjacentAsset(offset: 1, extendingSelection: true)
        try require(store.selectedAssetIDs == [ids[1], ids[2]], "Shift 导航应扩展选择")
        await store.selectBoundaryAsset(last: true)
        await store.selectAdjacentAsset(offset: 1)
        try require(store.selectedAssetID == ids[3], "最后一张后不应越界")
        try require(!store.hasNextAsset && store.hasPreviousAsset, "首尾状态错误")

        // Trash is undoable and restores the selection.
        step(undo) { store.moveSelectionToTrash() }
        try await waitUntil("移到回收站") { store.trashCount == 1 }
        try require(store.filteredAssets.count == 3, "回收站照片仍在胶卷中显示")
        undo.undo()
        try await waitUntil("撤销回收站") { store.trashCount == 0 }
        try require(store.filteredAssets.count == 4, "撤销后照片未恢复")
        try require(store.selectedAssetID == ids[3], "撤销后应恢复原选择")

        // No-op edits do not create undo steps.
        await store.selectAsset(ids[0])
        let lastRealAction = undo.undoActionName
        store.setRating(4)
        store.setSkinProtection(0)
        store.resetColorGrading()
        try require(undo.undoActionName == lastRealAction, "未变化的编辑不应产生撤销步骤")

        // Search/filter changes drop hidden photos from the selection, and
        // actions never reach photos the user cannot see.
        store.selectAllVisible()
        try require(store.selectedAssetIDs.count == 4, "全选失败")
        store.searchText = "frame-02"
        try require(store.selectedAssetIDs == [ids[1]], "搜索后应只保留可见的已选照片")
        try require(store.selectedAssetID == ids[1], "预览应移到仍可见的已选照片")
        store.searchText = ""
        store.selectAllVisible()
        store.libraryFilter.minimumRating = 4
        step(undo) { store.setRating(2) }
        try require(store.asset(id: ids[1])?.rating != 2, "隐藏的照片不应被评分")
        undo.undo()
        store.clearLibraryFilter()

        // Export defaults persist without exporting anything.
        store.exportRecipe.maxLongEdge = 2_048
        store.flushPendingSave()
        let queueData = try Data(contentsOf: root.appendingPathComponent("queue.json"))
        let queue = try JSONDecoder().decode(ExportQueueDocument.self, from: queueData)
        try require(queue.lastRecipe.maxLongEdge == 2_048, "默认导出尺寸未保存")
        store.exportRecipe.maxLongEdge = nil

        // While a batch runs, culling marks still work with their own
        // field-scoped undo; whole-library edits are refused visibly; one
        // undo later reverts the whole batch without touching the marks.
        await store.selectSection(.allPhotos)
        try await waitUntil("全部照片") { store.filteredAssets.count == 4 }
        let unconvertedBefore = store.unconvertedCount
        store.selectAllVisible()
        step(undo) { store.startBatchConversion() }
        try require(store.isBatchRunning, "批处理未启动")
        await store.selectAsset(ids[2])
        let ratingBeforeBatchEdit = store.asset(id: ids[2])?.rating
        step(undo) { store.setRating(5) }
        try require(store.asset(id: ids[2])?.rating == 5, "批处理中应允许评分")
        let policy = store.rolls[0].resolvedRAWOrientationPolicy
        store.setRAWOrientationPolicy(policy == .camera ? .ignore : .camera, for: store.rolls[0].id)
        try require(store.rolls[0].resolvedRAWOrientationPolicy == policy, "批处理中不应接受整库可撤销编辑")
        try require(store.showingError != nil, "批处理中拒绝编辑时应明确提示")
        store.showingError = nil
        try await waitUntil("批处理完成", timeout: .seconds(60)) { !store.isBatchRunning }
        let unconvertedAfterBatch = store.unconvertedCount
        try require(unconvertedAfterBatch < unconvertedBefore, "批处理未转换任何照片")
        undo.undo()
        try require(store.asset(id: ids[2])?.rating == ratingBeforeBatchEdit, "撤销评分失败")
        try require(store.unconvertedCount == unconvertedAfterBatch, "撤销评分不应还原批处理结果")
        undo.undo()
        try await waitUntil("撤销批处理") { store.unconvertedCount == unconvertedBefore }
        await store.selectRoll(store.rolls[0].id)

        // Export names follow the template with roll and batch sequence.
        let namedRecipe = ExportRecipe(filenameSuffix: "", filenameTemplate: "{roll}-{seq}-{name}")
        let firstAsset = try requireValue(store.asset(id: ids[0]), "缺少测试照片")
        let named = store.exportBaseName(for: firstAsset, sequence: 7, date: .now, recipe: namedRecipe)
        try require(named == "诊断胶卷-007-frame-01", "导出命名模板结果异常：\(named)")
        try require(
            store.exportBaseName(for: firstAsset, sequence: 1, date: .now, recipe: ExportRecipe()) == "frame-01",
            "未设置模板时应沿用原文件名"
        )

        // Debounced saves reach disk when flushed.
        store.flushPendingSave()
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        try require(saved.first?.assets.first(where: { $0.id == ids[0] })?.rating == 4, "图库未持久化评分")
        try require(
            saved.first?.assets.first(where: { $0.id == ids[1] })?.colorLabel == FilmColorLabel.red.rawValue,
            "图库未持久化色标"
        )
    }

    @Test func spotAndCropEditing() async throws {
        let images = try (1...4).map { index in
            try writeSampleNegative(to: root.appendingPathComponent(String(format: "frame-%02d.png", index)))
        }
        let library = root.appendingPathComponent("library.json")
        let assets = images.map { FilmAsset(url: $0) }
        let roll = FilmRoll(name: "诊断胶卷", sourceFolder: root, assets: assets)
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: root, library: library)

        let store = makeStore()
        try await waitUntil("图库载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        let undo = StudioUndoHistory()
        store.undoManager = undo

        let ids = assets.map(\.id)
        // Dust spots: one undo step per spot (registered once its source is
        // picked), drags coalesce, the source can be chosen by hand, and spots
        // stay per-frame unless a paste explicitly asks for them.
        await store.selectAsset(ids[2])
        try await waitUntil("除尘预览") { store.previewImage != nil && !store.isRendering }
        store.beginHealSpotEditing()
        try require(store.spatialEditingMode == .healSpots, "未进入除尘模式")
        undo.beginUndoGrouping()
        store.addHealSpot(points: [NormalizedPoint(x: 0.42, y: 0.55)])
        try await waitUntil("添加除尘点") { store.selectedAsset?.adjustments.resolvedHealSpots.count == 1 }
        undo.endUndoGrouping()
        let firstSpot = try requireValue(store.selectedAsset?.adjustments.resolvedHealSpots.first, "除尘点未写入")
        try require(store.selectedHealSpotID == firstSpot.id, "新除尘点应被选中")
        try require(firstSpot.source != firstSpot.anchor, "除尘点应取样自附近区域")
        try require(firstSpot.origin == .manual && !firstSpot.isSourceManual, "手动除尘点来源标记错误")
        try require(undo.undoActionName == "添加除尘点", "添加除尘点应为一步撤销")
        undo.beginUndoGrouping()
        store.addHealSpot(points: [NormalizedPoint(x: 0.2, y: 0.3), NormalizedPoint(x: 0.35, y: 0.32), NormalizedPoint(x: 0.5, y: 0.36)])
        try await waitUntil("添加除尘笔刷") { store.selectedAsset?.adjustments.resolvedHealSpots.count == 2 }
        undo.endUndoGrouping()
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.last?.isStroke == true, "拖动应生成笔刷除尘")

        // Undo while a click still waits for its source drops that click:
        // it must not reappear afterwards (and its late undo registration
        // would clear Redo).
        store.addHealSpot(points: [NormalizedPoint(x: 0.6, y: 0.4)])
        try require(store.pendingHealSpots.count == 1, "新点击应先显示为待取样")
        undo.undo() // the stroke
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.count == 1, "撤销笔刷失败")
        // Detached so a late commit shows up as a spot instead of raising
        // for a registration outside an undo group.
        store.undoManager = nil
        _ = try? await waitUntil("迟到的除尘点", timeout: .seconds(2)) {
            (store.selectedAsset?.adjustments.resolvedHealSpots.count ?? 0) > 1
        }
        try require(
            store.selectedAsset?.adjustments.resolvedHealSpots.count == 1 && store.pendingHealSpots.isEmpty,
            "撤销后不应再提交仍在取样的除尘点"
        )
        store.undoManager = undo
        try require(undo.canRedo, "撤销后应能重做")
        undo.redo()
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.count == 2, "重做笔刷失败")
        try await waitUntil("重做后预览") { !store.isRendering }

        step(undo) {
            store.moveHealSpot(firstSpot.id, anchor: NormalizedPoint(x: 0.45, y: 0.55))
            store.moveHealSpot(firstSpot.id, anchor: NormalizedPoint(x: 0.5, y: 0.6))
        }
        let movedSpot = try requireValue(store.selectedAsset?.adjustments.resolvedHealSpots.first, "移动后缺少除尘点")
        try require(abs(movedSpot.anchor.x - 0.5) < 1e-9 && abs(movedSpot.anchor.y - 0.6) < 1e-9, "移动除尘点失败")
        try require(
            abs(movedSpot.sourceOffset.x - firstSpot.sourceOffset.x) < 1e-9,
            "移动除尘点应保持取样偏移"
        )
        undo.undo()
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.first?.anchor == firstSpot.anchor, "连续拖动除尘点应合并为一步撤销")

        // [ and ] size the brush, never the spot just added.
        store.selectHealSpot(firstSpot.id)
        let brushBefore = store.healBrushRadius
        store.stepHealBrushRadius(larger: true)
        try require(store.healBrushRadius > brushBefore, "] 应放大画笔")
        try require(
            store.selectedAsset?.adjustments.resolvedHealSpots.first?.radius == firstSpot.radius,
            "[ ] 不应改变所选除尘点"
        )
        store.stepHealBrushRadius(larger: false)

        // Disabling a manual repair does not submit it for review.
        step(undo) { store.setSelectedHealSpotEnabled(false) }
        try require(store.healProposalCount == 0, "停用的手工除尘点不应成为候选")
        store.discardHealProposals()
        try require(store.selectedHealSpot?.isEnabled == false, "丢弃候选应保留停用的手工点")
        undo.undo()
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.first?.isEnabled == true, "撤销停用除尘点失败")

        step(undo) { store.setHealSpotSource(firstSpot.id, source: NormalizedPoint(x: 0.7, y: 0.4)) }
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.first?.isSourceManual == true, "手动选源应被记录")
        store.selectHealSpot(firstSpot.id)
        step(undo) { store.removeSelectedHealSpot() }
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.count == 1, "删除除尘点失败")
        undo.undo()
        try require(store.selectedAsset?.adjustments.resolvedHealSpots.count == 2, "撤销删除除尘点失败")

        store.copyAdjustments()
        await store.selectAsset(ids[3])
        try require(store.spatialEditingMode == .none, "切换照片应结束除尘模式")
        step(undo) { store.pasteAdjustments(groups: .standard) }
        try require(store.selectedAsset?.adjustments.healSpots == nil, "常规粘贴不应复制除尘点")
        step(undo) { store.pasteAdjustments(groups: [.healSpots]) }
        let pastedSpots = store.selectedAsset?.adjustments.resolvedHealSpots ?? []
        try require(pastedSpots.count == 2, "选择性粘贴除尘点失败")
        try require(Set(pastedSpots.map(\.id)).isDisjoint(with: [firstSpot.id]), "粘贴的除尘点应使用新标识")
        try require(store.selectedAsset?.isConverted == false, "仅粘贴除尘点不应显影负片")
        undo.undo()
        undo.undo()

        // Crop: presets open the editor on the whole aperture-only picture,
        // drags coalesce, the crop follows rotation, and with sprockets kept
        // the output is masked rather than cut.
        await store.selectAsset(ids[2])
        step(undo) { store.convertSelected() }
        try await waitUntil("裁剪前显影") { store.filmAnalysis != nil && !store.isRendering && store.previewImage != nil }
        step(undo) { store.setCropAspect(.square) }
        try require(store.spatialEditingMode == .crop, "选择比例应进入裁剪")
        try await waitUntil("裁剪编辑预览") { store.renderedPreviewGeometry.isCropFrame && !store.isRendering }
        try require(store.renderedPreviewGeometry.showsApertureOnly, "裁剪编辑应只显示画幅")
        let frameAspect = store.cropFrameAspect
        let square = try requireValue(store.selectedAsset?.adjustments.crop, "未写入裁剪")
        let squareRect = square.resolvedRect(frameAspect: frameAspect)
        try require(
            abs(squareRect.width * frameAspect - squareRect.height) < 1e-6,
            "1:1 裁剪比例错误：\(square.rect) / \(frameAspect) / 预览 \(String(describing: store.previewImage?.size))"
        )
        step(undo) {
            store.setCrop(square.moved(dx: 0.05, dy: 0))
            store.setCrop(square.moved(dx: 0.1, dy: 0))
        }
        undo.undo()
        try require(store.selectedAsset?.adjustments.crop == square, "连续拖动裁剪应合并为一步撤销")
        let undoNameBeforeToggle = undo.undoActionName
        store.toggleCropOrientation() // square: no change, no undo step
        try require(undo.undoActionName == undoNameBeforeToggle, "1:1 切换方向不应产生撤销步骤")
        step(undo) { store.setCropAspect(.ratio3x2) }
        step(undo) { store.toggleCropOrientation() }
        let portrait = try requireValue(store.selectedAsset?.adjustments.crop, "缺少 3:2 裁剪")
        try require(portrait.orientation == .portrait, "切换裁剪方向失败")
        let portraitRect = portrait.resolvedRect(frameAspect: frameAspect)
        try require(abs(portraitRect.width * frameAspect / portraitRect.height - 2.0 / 3.0) < 1e-6, "竖向 3:2 比例错误")

        store.finishSpatialEditing()
        try await waitUntil("保留齿孔裁剪预览") { !store.renderedPreviewGeometry.isCropFrame && !store.isRendering }
        try require(store.renderedPreviewGeometry.crop == nil, "保留齿孔时应遮挡而非裁切")
        step(undo) { store.setPreserveSprockets(false) }
        try await waitUntil("裁切预览") { store.renderedPreviewGeometry.crop != nil && !store.isRendering }
        let previewSize = try requireValue(store.previewImage?.size, "缺少裁切预览")
        try require(abs(previewSize.width / previewSize.height - 2.0 / 3.0) < 0.05, "裁切预览比例错误：\(previewSize)")
        try require(store.previewCoordinateMapper.crop != nil, "坐标映射应包含裁剪")

        step(undo) { store.rotateSelection(clockwise: true) }
        let rotated = try requireValue(store.selectedAsset?.adjustments.crop, "旋转后缺少裁剪")
        try require(rotated.orientation == .landscape, "旋转 90° 后裁剪应变为横向")
        try require(abs(rotated.rect.width - portrait.rect.height) < 1e-9, "旋转后裁剪框应随画面转动")
        undo.undo()
        step(undo) { store.resetCrop() }
        try require(store.selectedAsset?.adjustments.crop == nil, "清除裁剪失败")
        undo.undo()
        try require(store.selectedAsset?.adjustments.crop == portrait, "撤销清除裁剪失败")
        undo.undo() // sprockets
        undo.undo() // orientation
        undo.undo() // 3:2
        undo.undo() // 1:1
        try require(store.selectedAsset?.adjustments.crop == nil, "撤销裁剪比例失败")
        undo.undo() // conversion
        try require(store.selectedAsset?.isConverted == false, "撤销去色罩失败")

        // A preview rendered for a mode the user has already left must not
        // land: \ starts the original, white-balance picking ends it while
        // that render is in flight, and the developed picture must follow.
        await store.selectAsset(ids[2])
        step(undo) { store.convertSelected() }
        try await waitUntil("对比原片前显影") {
            store.filmAnalysis != nil && !store.isRendering && store.previewImage != nil
        }
        let original = RenderPause()
        defer { original.resume() }
        TestEngine.$beforePreview.withValue({ await original.pause() }) { store.toggleOriginalPreview() }
        var yields = 0
        while !store.isRendering || !original.isWaiting {
            yields += 1
            try require(yields < 100_000, "对比原片的渲染未开始")
            await Task.yield()
        }
        // Same main-actor turn: the original render is still in flight.
        let rendering = store.previewTask
        store.beginNeutralWhiteBalanceSampling()
        try require(!store.isShowingOriginal && store.spatialEditingMode == .neutralWhiteBalance, "区域白平衡应结束原片对比")
        original.resume()
        await rendering?.value
        try await waitUntil("离开对比后的显影预览", timeout: .seconds(5)) {
            !store.isRendering && store.filmAnalysis != nil && !store.renderedPreviewGeometry.isOriginal
        }
        store.finishSpatialEditing()
        undo.undo() // conversion
        try require(store.selectedAsset?.isConverted == false, "撤销去色罩失败")
    }

    @Test func densityReferencesAndCalibration() async throws {
        // A borderless frame reuses the verified borders of two agreeing
        // siblings on the same roll; trashed frames and frame estimates never
        // contribute, and the cached roll base follows trash and undo.
        let rollRoot = root.appendingPathComponent("roll-base", isDirectory: true)
        try FileManager.default.createDirectory(at: rollRoot, withIntermediateDirectories: true)
        let rollImages = try (1...5).map { index in
            try writeSampleNegative(to: rollRoot.appendingPathComponent(String(format: "roll-%02d.png", index)))
        }
        func analysed(
            _ url: URL,
            source: DensityFilmBaseSource?,
            base: RGBValue,
            maximumDensityBase: RGBValue? = nil,
            trashed: Bool = false
        ) -> FilmAsset {
            var asset = FilmAsset(url: url)
            asset.isConverted = true
            asset.adjustments.negativeConversionMethod = .densityV1
            if let source {
                asset.filmAnalysis = FilmAnalysis(
                    aperture: NormalizedRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8),
                    low: RGBValue(red: 0.2, green: 0.1, blue: 0.1),
                    high: RGBValue(red: 0.9, green: 0.7, blue: 0.6),
                    channelGamma: RGBValue(red: 1, green: 1, blue: 1),
                    filmBase: .fallback,
                    confidence: 0.8,
                    apertureSampleCount: 1_000,
                    filmBaseSampleCount: source == .filmBorder ? 400 : 0,
                    densityStatistics: DensityStatistics(
                        filmBaseLinear: base,
                        maximumDensityLinear: RGBValue(red: 0.02, green: 0.012, blue: 0.008),
                        apertureSampleCount: 1_000,
                        filmBaseSampleCount: source == .filmBorder ? 400 : 0,
                        filmBaseSource: source,
                        apertureHighlightLinear: RGBValue(red: 0.3, green: 0.18, blue: 0.1),
                        maximumDensityBaseLinear: maximumDensityBase ?? (source == .filmBorder ? base : nil)
                    )
                )
            }
            if trashed { asset.trashedAt = .now }
            return asset
        }
        let rollBase = RGBValue(red: 0.80, green: 0.52, blue: 0.33)
        let bordered = analysed(rollImages[0], source: .filmBorder, base: rollBase)
        let secondBordered = analysed(rollImages[1], source: .filmBorder, base: RGBValue(red: 0.81, green: 0.52, blue: 0.33))
        // Stored as if its Dmax had already been checked against the roll
        // base, so rendering does not re-analyse the synthetic image.
        let expectedRoll = try requireValue(
            RollDensityReference.make(
                from: [bordered, secondBordered].compactMap(\.filmAnalysis),
                flatFieldRevision: nil
            ),
            "两张一致的片边画格应构成同卷片基"
        )
        let borderless = analysed(
            rollImages[2],
            source: .frameHighlight,
            base: RGBValue(red: 0.30, green: 0.18, blue: 0.10),
            maximumDensityBase: expectedRoll.filmBaseLinear
        )
        let trashedBorder = analysed(
            rollImages[3],
            source: .filmBorder,
            base: RGBValue(red: 1.2, green: 0.8, blue: 0.5),
            trashed: true
        )
        let unanalysed = analysed(rollImages[4], source: nil, base: rollBase)
        let rollLibrary = rollRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([
            FilmRoll(
                name: "片基共享",
                sourceFolder: rollRoot,
                assets: [bordered, secondBordered, borderless, trashedBorder, unanalysed]
            )
        ]).write(to: rollLibrary)
        configureEnvironment(root: rollRoot, library: rollLibrary)
        let rollStore = makeStore()
        let rollUndo = StudioUndoHistory()
        rollStore.undoManager = rollUndo
        try await waitUntil("片基共享图库载入") { rollStore.rolls.count == 1 && rollStore.selectedAssetID != nil }
        let shared = try requireValue(rollStore.rollDensityReference(for: borderless), "无片边画格应得到同卷片基")
        try require(
            shared.contributingFrameCount == 2 && abs(shared.filmBaseLinear.red - 0.805) < 0.000_1,
            "同卷片基应只来自未删除、已校验片边的画格"
        )
        await rollStore.selectAsset(borderless.id)
        try await waitUntil("无片边画格分析") { rollStore.filmAnalysis?.densityStatistics?.filmBaseSource == .frameHighlight }
        try require(rollStore.activeDensityProfile?.filmBaseOrigin == .roll, "无片边画格应使用同卷片基")
        #expect(rollStore.densityInspector.baseTitle == "Dmin 同卷")
        #expect(rollStore.densityInspector.notes.first?.contains("同卷 2 张") == true)
        #expect(rollStore.densityInspector.rangeDescription != nil)
        await rollStore.selectAsset(bordered.id)
        try await waitUntil("片边画格分析") { rollStore.filmAnalysis?.densityStatistics?.filmBaseSource == .filmBorder }
        try require(rollStore.activeDensityProfile?.filmBaseOrigin == .filmBorder, "有片边的画格应使用自身片边")

        #expect(rollStore.densityInspector.baseTitle == "Dmin 片边")
        #expect(rollStore.densityInspector.baseWarning == nil)

        // A ColorChecker calibration is stored, coalesces its strength,
        // syncs to the roll without touching Dmin/Dmax, and undoes cleanly.
        let anchors = try requireValue(rollStore.activeDensityProfile, "色卡校准需要密度参数")
        let chartSamples = syntheticChartSamples(base: anchors.baseLinear, dense: anchors.denseLinear)
        var chartError: Error?
        step(rollUndo) {
            do { try rollStore.applyColorCheckerSamples(chartSamples, to: bordered.id) } catch { chartError = error }
        }
        try require(chartError == nil, "色卡校准失败：\(String(describing: chartError))")
        let chart = try requireValue(rollStore.selectedAsset?.adjustments.densityCalibration, "色卡校准未写入")
        try require(chart.hasColorChartCalibration && chart.crosstalkStrength == 1, "色卡校准应写入矩阵、斜率与强度")
        try require(
            (chart.colorChart?.meanDeltaE ?? .infinity) < (chart.colorChart?.uncalibratedMeanDeltaE ?? 0),
            "色卡校准应降低色差"
        )
        try require(rollStore.activeDensityProfile?.channelSlope != nil, "当前画格应使用色卡校准显影")
        step(rollUndo) {
            rollStore.setColorChartStrength(0.6)
            rollStore.setColorChartStrength(0.4)
        }
        try require(rollStore.selectedAsset?.adjustments.densityCalibration?.crosstalkStrength == 0.4, "校准强度未写入")
        rollUndo.undo()
        try require(rollStore.selectedAsset?.adjustments.densityCalibration?.crosstalkStrength == 1, "连续拖动校准强度应合并为一步撤销")

        // A Dmin sample builds on the calibration as it is when the sample
        // lands: a chart-strength change made while it was read survives.
        rollStore.beginDensityFilmBaseSampling()
        try await waitUntil("Dmin 取样预览") {
            rollStore.spatialEditingMode == .densityFilmBase
                && rollStore.renderedPreviewGeometry.isOriginal && !rollStore.isRendering
        }
        rollUndo.beginUndoGrouping()
        rollStore.requestDensityReferenceSample(at: NormalizedPoint(x: 0.5, y: 0.5))
        rollStore.setColorChartStrength(0.5)
        try await waitUntil("Dmin 取样写入") {
            rollStore.selectedAsset?.adjustments.densityCalibration?.filmBase != nil && !rollStore.isRendering
        }
        rollUndo.endUndoGrouping()
        try require(
            rollStore.selectedAsset?.adjustments.densityCalibration?.crosstalkStrength == 0.5,
            "Dmin 取样不应覆盖取样期间修改的色卡强度"
        )
        rollUndo.undo()
        try require(
            rollStore.selectedAsset?.adjustments.densityCalibration?.crosstalkStrength == 1
                && rollStore.selectedAsset?.adjustments.densityCalibration?.filmBase == nil,
            "撤销 Dmin 取样与色卡强度失败"
        )
        step(rollUndo) { rollStore.synchronizeColorChartToCurrentRoll() }
        let synced = rollStore.rolls[0].assets.first { $0.id == borderless.id }?.adjustments.densityCalibration
        try require(synced?.hasColorChartCalibration == true && synced?.filmBase == nil, "同步色卡校准不应带上 Dmin/Dmax")
        rollUndo.undo()
        try require(
            rollStore.rolls[0].assets.first { $0.id == borderless.id }?.adjustments.densityCalibration == nil,
            "撤销同步色卡校准失败"
        )
        step(rollUndo) { rollStore.clearDensityCalibration() }
        try require(rollStore.selectedAsset?.adjustments.densityCalibration?.hasColorChartCalibration == true, "恢复自动 Dmin/Dmax 不应清除色卡校准")
        step(rollUndo) { rollStore.clearColorChartCalibration() }
        try require(rollStore.selectedAsset?.adjustments.densityCalibration == nil, "清除色卡校准后不应留下空标定")
        rollUndo.undo()
        rollUndo.undo()
        rollUndo.undo()
        try require(rollStore.selectedAsset?.adjustments.densityCalibration == nil, "撤销色卡校准失败")

        // A thumbnail keeps the analysis it had to compute, so the roll base
        // does not depend on which photos were opened.
        await rollStore.loadThumbnail(for: unanalysed)
        try require(
            rollStore.rolls[0].assets.first { $0.id == unanalysed.id }?.filmAnalysis?.densityStatistics != nil,
            "缩略图生成的分析应写回图库"
        )

        // Trashing one of the two agreeing borders withdraws the roll base;
        // undo brings it back.
        step(rollUndo) { rollStore.moveSelectionToTrash() }
        try require(rollStore.rollDensityReference(for: borderless) == nil, "删除片边画格后同卷片基应失效")
        await rollStore.selectAsset(borderless.id)
        // With the roll base gone the frame is measured again: its Dmax was
        // chosen against that base and must not outlive it. (The synthetic
        // file shows a border of its own, which the fresh analysis finds.)
        try await waitUntil("回收后重新分析") {
            guard let statistics = rollStore.filmAnalysis?.densityStatistics else { return false }
            return statistics.maximumDensityBaseLinear != expectedRoll.filmBaseLinear
        }
        try require(
            rollStore.activeDensityProfile?.filmBaseOrigin != .roll,
            "同卷片基失效后不应再按同卷片基显影"
        )
        rollUndo.undo()
        try require(rollStore.rollDensityReference(for: borderless)?.contributingFrameCount == 2, "撤销回收后同卷片基应恢复")
        rollStore.flushPendingSave()
    }

    @Test func corruptedLibraryRecovery() async throws {
        let images = try (1...4).map { index in
            try writeSampleNegative(to: root.appendingPathComponent(String(format: "frame-%02d.png", index)))
        }
        let rollLibrary = root.appendingPathComponent("library.json")
        let assets = images.map { FilmAsset(url: $0) }
        let roll = FilmRoll(name: "诊断胶卷", sourceFolder: root, assets: assets)
        try JSONEncoder().encode([roll]).write(to: rollLibrary)
        configureEnvironment(root: root, library: rollLibrary)

        let rollStore = makeStore()
        try await waitUntil("图库载入") { rollStore.rolls.count == 1 && rollStore.selectedAssetID != nil }
        let undo = StudioUndoHistory()
        rollStore.undoManager = undo

        let ids = assets.map(\.id)
        // An unreadable catalog is never moved or overwritten: the session is
        // write-protected until the user restores the backup or starts fresh.
        let brokenRoot = root.appendingPathComponent("broken", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenRoot, withIntermediateDirectories: true)
        let brokenLibrary = brokenRoot.appendingPathComponent("library.json")
        let brokenBytes = Data("{ not json".utf8)
        try brokenBytes.write(to: brokenLibrary)
        try JSONEncoder().encode([roll]).write(to: brokenRoot.appendingPathComponent("library.backup.json"))
        configureEnvironment(root: brokenRoot, library: brokenLibrary)
        // A store keeps saving the catalog it opened after the overrides
        // point elsewhere; a late save must never reach another library.
        let lateEditID = rollStore.filteredAssets[0].id
        await rollStore.selectAsset(lateEditID)
        rollStore.undoManager = nil
        rollStore.setRating(3)
        rollStore.flushPendingSave()
        let brokenAfterLateSave = try Data(contentsOf: brokenLibrary)
        try require(brokenAfterLateSave == brokenBytes, "先前打开的图库不应写入后来指定的图库路径")
        let rollSaved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: rollLibrary))
        try require(
            rollSaved.first?.assets.first(where: { $0.id == lateEditID })?.rating == 3,
            "图库应继续保存到自己打开的文件"
        )
        let recovering = makeStore()
        let recoveringUndo = StudioUndoHistory()
        recovering.undoManager = recoveringUndo
        try await waitUntil("损坏图库处理") { recovering.libraryLoadFailure != nil }
        try require(recovering.rolls.isEmpty, "损坏图库应先以空图库打开")
        try require(recovering.isLibraryWriteProtected, "损坏图库应进入写保护")
        try require(recovering.libraryLoadFailure?.backupDate != nil, "应识别可用的图库备份")
        recovering.keepLibraryReadOnly()
        try require(recovering.libraryLoadFailure == nil && recovering.isLibraryWriteProtected, "只读后应保持写保护")
        recovering.sortOrder = .importNewest
        recovering.libraryFilter.favoritesOnly = true
        recovering.clearLibraryFilter()
        await recovering.importURLs(images)
        recovering.flushPendingSave()
        let bytesAfterFlush = try Data(contentsOf: brokenLibrary)
        try require(bytesAfterFlush == brokenBytes, "写保护期间不应覆盖原图库")
        try require(recovering.hasUnsavedReadOnlyChanges, "只读期间的修改应被标记为未保存")
        recovering.presentLibraryRecovery()
        try require(recovering.libraryLoadFailure != nil, "应能从只读状态重新打开恢复选项")
        recovering.restoreLibraryFromBackup()
        try await waitUntil("从备份恢复") { recovering.rolls.count == 1 }
        try require(!recovering.isLibraryWriteProtected, "恢复后应允许保存")
        let preserved = try FileManager.default.contentsOfDirectory(atPath: brokenRoot.path)
            .filter { $0.hasPrefix("library.unreadable-") }
        try require(preserved.count == 1, "恢复前应保留原图库副本")
        let restored = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: brokenLibrary))
        try require(restored.first?.assets.count == ids.count, "恢复的图库未写回")
        try requireLibraryLocked(brokenLibrary)
        try require(!recoveringUndo.canUndo, "从备份恢复后不应保留旧图库的撤销记录")
    }

    @Test func damagedLookRecovery() async throws {
        // One damaged LUT keeps the others usable, is reported, and the
        // original catalog is copied aside before a save drops it.
        let looksRoot = root.appendingPathComponent("looks", isDirectory: true)
        try FileManager.default.createDirectory(at: looksRoot, withIntermediateDirectories: true)
        configureEnvironment(root: looksRoot, library: looksRoot.appendingPathComponent("library.json"))
        let identity = try sampleLook().cube
        let goodLook = ColorLook(name: "Good", sourceFilename: "good.cube", cube: identity)
        var catalog = try JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ColorLookDocument(looks: [goodLook, ColorLook(name: "Bad", sourceFilename: "bad.cube", cube: identity)]))
        ) as! [String: Any]
        var catalogLooks = catalog["looks"] as! [[String: Any]]
        var damagedCube = catalogLooks[1]["cube"] as! [String: Any]
        damagedCube["values"] = []
        catalogLooks[1]["cube"] = damagedCube
        catalog["looks"] = catalogLooks
        try JSONSerialization.data(withJSONObject: catalog).write(to: looksRoot.appendingPathComponent("looks.json"))
        let looksStore = makeStore()
        try await waitUntil("LUT 目录载入") { looksStore.showingError != nil }
        try require(looksStore.customColorLooks.map(\.id) == [goodLook.id], "损坏的 LUT 应跳过，其余 LUT 保留")
        try require(looksStore.showingError?.contains("1 个") == true, "应提示有 LUT 已损坏")
        let damagedCopies = try FileManager.default.contentsOfDirectory(atPath: looksRoot.path)
            .filter { $0.hasPrefix("looks.damaged-") }
        try require(damagedCopies.count == 1, "覆盖前应另存原 LUT 目录")
    }

    @Test func rawOrientationPolicy() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("raw-policy")
        let missing = folder.appendingPathComponent("offline.ARW")
        let legacy = FilmAsset(url: missing, adjustments: FilmAdjustments(rotationQuarterTurns: 1))
        let png = FilmAsset(url: image)
        var photos = [png, legacy]
        for flag in 1...8 {
            var photo = FilmAsset(
                url: folder.appendingPathComponent("frame-\(flag).ARW"),
                rawSourceOrientation: .sensor, rawEXIFOrientation: flag
            )
            photo.resetOrientation(for: .camera)
            if flag == 7 { photo.trashedAt = .now }
            photo.adjustments.applyOrientation(FrameOrientation(turns: 1, flipped: true))
            photo.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0.11, y: 0.23, width: 0.51, height: 0.64))
            photo.adjustments.keystoneVertical = 0.4
            photo.adjustments.keystoneHorizontal = -0.2
            photo.adjustments.straightenDegrees = 2.5
            photo.adjustments.healSpots = [HealSpot(points: [.center], radius: 0.04)]
            photos.append(photo)
        }
        let store = try await openLibrary(at: folder, assets: photos)
        let undo = StudioUndoHistory()
        store.undoManager = undo
        func disk() throws -> FilmRoll {
            try require(store.flushPendingSave(), "胶卷方向保存失败")
            let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
            return try requireValue(JSONDecoder().decode([FilmRoll].self, from: data).first, "胶卷丢失")
        }
        let initial = try disk()
        try require(initial.rawOrientationPolicy == nil && initial.resolvedRAWOrientationPolicy == .camera
                    && initial.containsLegacyRAW, "旧胶卷应按相机标记处理新照片并保留旧记录")
        let id = initial.id
        step(undo) { store.setRAWOrientationPolicy(.ignore, for: id) }
        let ignored = try disk()
        try require(ignored.rawOrientationPolicy == .ignore && store.lastRAWPolicy == .ignore,
                    "翻拍台选项未保存到图库和偏好设置")
        try require(ignored.assets.prefix(2) == initial.assets.prefix(2), "旧 RAW 或普通图像被修改")
        var reloaded = ignored
        reloaded.setRAWOrientationPolicy(.camera)
        try require(reloaded.assets == initial.assets, "重新读取图库后裁剪未精确恢复")
        var recropped = ignored
        let index = recropped.assets.count - 1
        let revised = FrameCrop(rect: NormalizedRect(x: 0.125, y: 0.25, width: 0.5, height: 0.625))
        recropped.assets[index].adjustments.crop = revised
        recropped.setRAWOrientationPolicy(.camera)
        recropped.setRAWOrientationPolicy(.ignore)
        try require(recropped.assets[index].adjustments.crop == revised, "切换期间新做的裁剪被旧值覆盖")
        for (old, changed) in zip(initial.assets.dropFirst(2), ignored.assets.dropFirst(2)) {
            let a = old.adjustments, b = changed.adjustments
            let camera = old.defaultOrientation(for: .camera)
            if old.rawEXIFOrientation == 1 {
                try require(changed == old, "EXIF 1 不应发生任何变化")
                continue
            }
            let expected = FrameOrientation(turns: 1, flipped: true)
            try require(FrameOrientation(b) == expected && b.crop == a.crop?.reoriented(
                fromQuarterTurns: a.rotationQuarterTurns ?? 0, flipped: a.isHorizontallyFlipped == true,
                toQuarterTurns: expected.quarterTurns, flipped: expected.isFlipped
            ), "EXIF \(old.rawEXIFOrientation!) 切换方向未保留手动旋转、镜像和裁剪")
            try require(old.sourceCrop == changed.sourceCrop && a.healSpots == b.healSpots,
                        "虚拟画格或除尘点离开原坐标")
            try require(b.straightenDegrees == (camera.isFlipped ? -2.5 : 2.5), "镜像后的拉直方向错误")
            if old.rawEXIFOrientation == 8 {
                try require(b.keystoneVertical == 0.2 && b.keystoneHorizontal == 0.4, "梯形未随画面转动")
            }
        }
        undo.undo()
        let restored = try disk()
        try require(restored == initial && !undo.canUndo && store.lastRAWPolicy == .camera,
                    "一步撤销没有复原整卷及默认选项")
        undo.redo()
        let redone = try disk()
        try require(redone == ignored, "重做方向切换错误")
        step(undo) { store.setRAWOrientationPolicy(.camera, for: id) }
        let roundTrip = try disk()
        try require(roundTrip.assets == initial.assets, "方向切换往返后几何或源坐标发生变化")
        let last = photos.last!
        await store.selectAsset(last.id)
        step(undo) { store.resetSelected() }
        let reset = try disk().assets.last!
        try require(FrameOrientation(reset.adjustments) == FrameOrientation(exif: 8)
                    && reset.adjustments.crop == nil && reset.sourceCrop == last.sourceCrop, "重置未恢复相机方向")
        step(undo) { store.setRAWOrientationPolicy(.ignore, for: id) }
        step(undo) { store.rotateSelection(clockwise: true) }
        step(undo) { store.resetSelected() }
        let neutral = try disk().assets.last!
        try require(FrameOrientation(neutral.adjustments) == FrameOrientation(), "翻拍台重置没有恢复传感器方向")
        store.undoManager = nil
        (store.platform as? TestPlatform)?.answers = [""] // Import this same file into a new roll.
        await store.importURLs([image])
        try require(store.flushPendingSave(), "新胶卷未保存")
        let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        let roll = try requireValue(JSONDecoder().decode([FilmRoll].self, from: data).last, "缺少新胶卷")
        try require(roll.id != id && roll.rawOrientationPolicy == .ignore && !roll.containsLegacyRAW
                    && roll.assets.first?.rawSourceOrientation == nil && roll.assets.first?.rawEXIFOrientation == nil,
                    "新胶卷未沿用偏好设置，或非 RAW 资产被写入方向模型")
        store.lastRAWPolicy = .camera
    }

    @Test func legacyRollArchiveAndQueueCompatibility() throws {
        let legacy = Data(#"{"id":"461C5713-17AD-4042-BC07-33A139892314","name":"Trip","createdAt":0,"filmStock":"Gold","assets":[]}"#.utf8)
        let roll = try JSONDecoder().decode(FilmRoll.self, from: legacy)
        #expect(roll.filmCamera == nil && roll.filmLens == nil && roll.ratedISO == nil && roll.rollNotes == nil)
        let tags = Data(#"{"title":"f","rating":4,"colorLabel":1,"filmStock":"Gold","rollName":"Trip"}"#.utf8)
        var metadata = try JSONDecoder().decode(ExportMetadata.self, from: tags)
        #expect(metadata.filmCamera == nil && metadata.filmLens == nil && metadata.ratedISO == nil && metadata.rollNotes == nil)
        #expect(metadata.keywords == ["胶片扫描", "film scan", "Gold", "Trip"])
        #expect(metadata.summary == "Gold · Trip")
        metadata.filmCamera = "  "
        metadata.filmLens = ""
        metadata.rollNotes = "\n\t"
        #expect(metadata.keywords == ["胶片扫描", "film scan", "Gold", "Trip"])
        #expect(metadata.summary == "Gold · Trip")
        metadata.filmStock = nil
        metadata.rollName = ""
        #expect(metadata.keywords == ["胶片扫描", "film scan"])
        #expect(metadata.summary.isEmpty)
    }

    @Test func rollArchiveValidationAndProtection() async throws {
        let photo = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("f.png")))
        let store = try await openLibrary(at: root, assets: [photo])
        let id = try #require(store.selectedRollID)
        let undo = StudioUndoHistory()
        store.undoManager = undo
        for iso in [-1, 0, 102_401] {
            store.updateRollArchive(for: id, filmCamera: " \n", filmLens: "", ratedISO: iso, rollNotes: "\t")
        }
        store.updateRollArchive(for: UUID(), filmCamera: "unknown")
        store.selectedSection = .trash
        store.updateRollArchive(for: id, filmCamera: "trash")
        store.selectedSection = .roll
        store.batchState.kind = .conversion
        store.updateRollArchive(for: id, filmCamera: "batch")
        store.batchState = .idle
        #expect(!undo.canUndo && store.selectedRoll?.filmCamera == nil && store.selectedRoll?.ratedISO == nil)
        let long = String(repeating: "胶", count: 1_200)
        store.updateRollArchive(for: id, filmCamera: long, filmLens: long, ratedISO: 102_400, rollNotes: long)
        let roll = try #require(store.selectedRoll)
        #expect(roll.filmCamera?.count == 120 && roll.filmLens?.count == 120)
        #expect(roll.rollNotes?.count == 1_000 && roll.ratedISO == 102_400)
        store.updateRollArchive(for: id, ratedISO: 1, field: .ratedISO)
        #expect(store.selectedRoll?.ratedISO == 1 && store.selectedRoll?.filmLens == roll.filmLens)
        store.updateRollArchive(for: id, ratedISO: nil, field: .ratedISO)
        #expect(store.selectedRoll?.ratedISO == nil)
        #expect(store.flushPendingSave())
        let reader = makeStore()
        try await waitUntil("只读档案") { reader.selectedRollID == id }
        let history = StudioUndoHistory()
        reader.undoManager = history
        #expect(reader.isLibraryWriteProtected)
        reader.updateRollArchive(for: id, filmCamera: "locked")
        #expect(!history.canUndo && reader.selectedRoll?.filmCamera == roll.filmCamera)
    }

    @Test func rollArchiveHistorySearchAndExport() async throws {
        let photos = try ["a", "b", "c"].map {
            FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent($0 + ".png")), isConverted: true)
        }
        let store = try await openLibrary(at: root, assets: Array(photos.prefix(2)))
        let id = try #require(store.selectedRollID)
        store.rolls.append(FilmRoll(name: "Other", assets: [photos[2]]))
        store.rolls[0].filmStock = "Gold"
        store.selectedSection = .allPhotos
        let undo = StudioUndoHistory()
        store.undoManager = undo
        let notes = "Paris & Lyon\n\"Night\" <2026>"
        store.updateRollArchive(for: id, filmCamera: "  Leica / M6 ", filmLens: " Summicron 35mm f/2 \n",
                                ratedISO: 400, rollNotes: "\u{1}\n" + notes + "  ")
        let roll = try #require(store.selectedAssetRoll)
        #expect(roll.filmCamera == "Leica / M6" && roll.filmLens == "Summicron 35mm f/2")
        #expect(roll.ratedISO == 400 && roll.rollNotes == notes)
        store.updateRollArchive(for: id, filmCamera: "Leica / M6 ", field: .filmCamera)
        undo.undo()
        #expect(!undo.canUndo && undo.canRedo)
        #expect(store.selectedRoll?.filmCamera == nil && store.selectedRoll?.rollNotes == nil)
        undo.redo()
        #expect(store.selectedRoll?.archive == roll.archive)
        #expect(store.flushPendingSave())
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: root.appendingPathComponent("library.json")))
        #expect(saved.first?.archive == roll.archive)
        for query in ["leICA", "summicron", "ISO 400", "400", "lyON", "Night"] {
            store.searchText = query
            #expect(store.filteredAssets.map(\.id) == [photos[0].id, photos[1].id])
        }
        store.searchText = ""
        store.exportRecipe = .standardJPEG
        store.exportRecipe.filenameTemplate = "{camera}-{iso}-{name}"
        store.exportSelection()
        #expect(store.exportFilenamePreview == "Leica M6-ISO400-a-JNL.jpg")
        store.enqueueExportDraft()
        let job = try #require(store.exportJobs.first)
        #expect(job.filename == "Leica M6-ISO400-a-JNL.jpg")
        let metadata = try #require(job.metadata)
        #expect(metadata.keywords == ["胶片扫描", "film scan", "Gold", "测试", "Leica / M6", "Summicron 35mm f/2", "ISO 400"])
        #expect(metadata.summary == "Gold · Leica / M6 · Summicron 35mm f/2 · ISO 400 · 测试 · " + notes)
        store.updateRollArchive(for: id)
        #expect(store.exportJobs.first?.metadata == metadata)
        #expect(store.exportTemplateValues(for: photos[0], sequence: 1, date: .now)["camera"] == "")
        #expect(store.exportTemplateValues(for: photos[0], sequence: 1, date: .now)["iso"] == "")
        try await waitUntil("档案导出完成") { store.pendingExportCount == 0 }
    }

    @Test func libraryLock() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("single-writer")
        let manager = FileManager.default
        let asset = FilmAsset(url: image)
        let look = try sampleLook()
        let preset = DevelopmentPreset(name: "原预设", adjustments: asset.adjustments.reusablePresetAdjustments)
        var owner: LibraryStore? = try await openLibrary(at: folder, assets: [asset], looks: [look], presets: [preset])
        try await waitUntil("首个图库打开") { owner?.previewImage != nil && owner?.isRendering == false }
        try require(owner?.flushPendingSave() == true, "首个图库应能保存")
        let backup = folder.appendingPathComponent("library.backup.json")
        try manager.removeItem(at: backup)
        let queue = folder.appendingPathComponent("queue.json")
        let destination = folder.appendingPathComponent("queued.jpg")
        let job = ExportJob(asset: asset, destinationURL: destination, recipe: .standardJPEG)
        let running = ExportJob(
            asset: asset, destinationURL: folder.appendingPathComponent("running.jpg"), recipe: .standardJPEG,
            status: .running, startedAt: .now
        )
        let staging = folder.appendingPathComponent(".jnl-export-\(running.id.uuidString)-image.jpg")
        let incomplete = Data("still rendering".utf8)
        try incomplete.write(to: staging)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job, running])).write(to: queue)
        try JSONEncoder().encode(FilmStripTemplateDocument(templates: []))
            .write(to: folder.appendingPathComponent("templates.json"))
        let input = folder.appendingPathComponent("incoming.json")
        var imported = preset
        imported.name = "新预设"
        try JSONEncoder().encode(DevelopmentPresetDocument(presets: [imported])).write(to: input)
        let names = ["library.json", "presets.json", "templates.json", "looks.json", "queue.json"]
        let original = try names.map { try Data(contentsOf: folder.appendingPathComponent($0)) }

        let reader = makeStore()
        try await waitUntil("第二个图库打开") { reader.previewImage != nil && !reader.isRendering }
        try require(reader.exportJobs.first?.id == job.id && reader.customColorLooks.first == look, "只读仍应加载侧文件")
        reader.presentLibraryRecovery()
        reader.startNewLibraryAfterLoadFailure()
        reader.restoreLibraryFromBackup()
        reader.setRating(5)
        reader.deleteColorLook(look)
        reader.deleteDevelopmentPreset(preset)
        reader.importDevelopmentPresets(from: [input])
        let layout = folder.appendingPathComponent("portable.jnltemplate.json")
        reader.exportFilmStripTemplate(FilmStripTemplateCatalog.builtIn[0], to: layout)
        try require(manager.fileExists(atPath: layout.path), "只读图库应能导出内置模板")
        reader.importFilmStripTemplates(from: [layout])
        try require(reader.customFilmStripTemplates.isEmpty && reader.showingError != nil, "只读图库不可导入分帧模板")
        try reader.saveFilmStripTemplate(
            named: "只读", axis: .horizontal, frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        )
        reader.exportRecipe = .archivalTIFF
        try require(reader.flushPendingSave(), "只读侧文件不应触发补写失败")
        for (name, bytes) in zip(names, original) {
            let saved = try Data(contentsOf: folder.appendingPathComponent(name))
            try require(saved == bytes, "第二个窗口改写了 \(name)")
        }
        try require(reader.isLibraryWriteProtected && reader.libraryLockMessage?.contains("另一个 JNL") == true
                    && !reader.canRecoverLibrary && reader.libraryLoadFailure == nil
                    && reader.hasUnsavedReadOnlyChanges, "锁冲突不应进入损坏图库的恢复流程")
        let untouched = try Data(contentsOf: staging)
        try require(reader.exportQueueWriteProtection != nil && reader.exportJobs.last?.status == .running
                    && untouched == incomplete, "只读窗口不应恢复另一进程的任务或删除其临时文件")
        try require(reader.exportJobs.first?.status == .queued && !manager.fileExists(atPath: destination.path)
                    && !manager.fileExists(atPath: backup.path), "只读窗口不应启动导出或刷新备份")
        owner?.setRating(3)
        try require(owner?.flushPendingSave() == true, "首个窗口保存失败")
        let written = try savedAssets(in: folder)
        try require(written.first?.rating == 3, "首个窗口的评分未写入")
        try await closeForRestart(&owner)
        try manager.removeItem(at: queue)
        let reopened = makeStore()
        try await waitUntil("释放锁后重开") { reopened.selectedAssetID == asset.id }
        reopened.setRating(4)
        try require(!reopened.isLibraryWriteProtected && reopened.flushPendingSave(), "释放锁后应可写")
        let updated = try savedAssets(in: folder)
        try require(updated.first?.rating == 4, "重开后修改未写入")
    }

    @Test func backupWarning() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("backup-warning")
        let manager = FileManager.default
        let backup = folder.appendingPathComponent("library.backup.json")
        // A directory with a fresh mtime is neither a backup nor a writable file.
        try manager.createDirectory(at: backup, withIntermediateDirectories: true)
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image)])
        try require(store.flushPendingSave(), "备份失败不应阻断打开图库")
        try await waitUntil("启动时报告备份失败", timeout: .seconds(2)) { store.backupStatus.warning != nil }
        try require(store.backupStatus.warning?.contains("备份") == true && store.backupStatus.date == nil,
                    "备份失败应提示且不能把目录日期当作最近备份")
        store.backupStatus.warning = nil
        store.setRating(2)
        try require(store.flushPendingSave(), "备份失败不应阻断图库写入")
        let saved = try savedAssets(in: folder)
        try require(saved.first?.rating == 2, "备份失败时评分仍应落盘")
        try manager.removeItem(at: backup)
        store.setRating(4)
        try await waitUntil("后台重试备份并更新日期") { store.backupStatus.date != nil }
        let written = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        let copy = try Data(contentsOf: backup)
        let modified = try manager.attributesOfItem(atPath: backup.path)[.modificationDate] as? Date
        try require(copy == written && store.backupStatus.date == modified && store.backupStatus.warning == nil,
                    "备份恢复后应显示实际修改日期，同一会话不重复提示")
        try manager.removeItem(at: backup)
        try manager.createDirectory(at: backup, withIntermediateDirectories: false)
        store.setRating(5)
        try require(store.flushPendingSave(), "再次备份失败不应阻断退出")
        try await waitUntil("备份消失后清空日期") { store.backupStatus.date == nil }
        try require(store.backupStatus.warning == nil, "同一会话再次备份失败不应重复提示")
    }

    @Test func portableTemplateImport() async throws {
        let file = try writeSampleNegative(to: root.appendingPathComponent("strip.png"))
        let store = try await openLibrary(at: root, assets: [FilmAsset(url: file)])
        let first = root.appendingPathComponent("built-in.jnltemplate.json")
        let second = root.appendingPathComponent("rig.jnltemplate.json")
        let builtIn = store.builtInFilmStripTemplates[0]
        store.exportFilmStripTemplate(builtIn, to: first)
        let data = try Data(contentsOf: first)
        let exported = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: data)
        let portable = try builtIn.portable()
        #expect(exported.templates == [portable])
        #expect(String(decoding: data, as: UTF8.self).contains("\n  \"schemaVersion\""))
        let frames = FilmStripLayout.mapped(builtIn.frames, from: .sensor, to: .sensorRotated180)
        var rig = FilmStripTemplate(id: builtIn.id, name: "  Ríg  ", axis: .horizontal,
                                    frames: frames, rawCoordinates: .sensorRotated180)
        store.exportFilmStripTemplate(rig, to: second)
        store.importFilmStripTemplates(from: [first, second, first])
        let imported = store.customFilmStripTemplates
        #expect(imported.count == 3)
        #expect(imported.allSatisfy { !$0.isBuiltIn && $0.name != builtIn.name })
        #expect(Set(imported.map(\.name)).count == 3)
        #expect(Set(store.allFilmStripTemplates.map(\.id)).count == store.allFilmStripTemplates.count)
        let saved = try #require(imported.first { $0.name == "Ríg" })
        #expect(saved.frames == frames && saved.rawCoordinates == .sensorRotated180)
        #expect(store.perform(.split))
        try await waitUntil("长条分析") { store.filmStripSplitDraft != nil }
        let draft = try #require(store.filmStripSplitDraft)
        let state = FilmStripSplitState(draft: draft)
        state.apply(saved, to: draft)
        let preview = state.frames
        rig.name = "RIG"
        rig.frames = FilmStripLayout.equalFrames(axis: .vertical, count: 4)
        rig.axis = .vertical
        rig.rawCoordinates = .sensor
        store.exportFilmStripTemplate(rig, to: second)
        store.importFilmStripTemplates(from: [second])
        let updated = try #require(store.customFilmStripTemplates.first { $0.id == saved.id })
        #expect(updated.createdAt == saved.createdAt && updated.name == saved.name)
        #expect(updated.axis == rig.axis && updated.frames == rig.frames && updated.rawCoordinates == .sensor)
        #expect(state.activeTemplate(in: store.allFilmStripTemplates) == nil && state.frames == preview)
        let catalog = try Data(contentsOf: root.appendingPathComponent("templates.json"))
        let disk = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: catalog)
        #expect(disk.templates == store.customFilmStripTemplates && disk.templates.count == 3)
    }

    @Test func rejectPartialTemplateImport() async throws {
        let file = try writeSampleNegative(to: root.appendingPathComponent("strip.png"))
        let store = try await openLibrary(at: root, assets: [FilmAsset(url: file)])
        let catalog = root.appendingPathComponent("templates.json")
        try store.saveFilmStripTemplate(named: "Rig", axis: .horizontal, frames: store.builtInFilmStripTemplates[0].frames)
        let original = store.customFilmStripTemplates
        let bytes = try Data(contentsOf: catalog)
        let change = root.appendingPathComponent("change.json")
        let bad = root.appendingPathComponent("invalid.json")
        var replacement = original[0]
        replacement.frames = store.builtInFilmStripTemplates[1].frames
        store.exportFilmStripTemplate(replacement, to: change)
        var broken = replacement
        broken.frames = []
        let encoder = JSONEncoder()
        for input in try [
            Data("{".utf8),
            encoder.encode(FilmStripTemplateDocument(schemaVersion: 2, templates: [replacement])),
            encoder.encode(FilmStripTemplateDocument(templates: [])),
            encoder.encode(FilmStripTemplateDocument(templates: [replacement, broken]))
        ] {
            store.showingError = nil
            try input.write(to: bad)
            store.importFilmStripTemplates(from: [change, bad])
            #expect(store.alert?.parts.first?.arguments == [bad.lastPathComponent])
            #expect(store.customFilmStripTemplates == original)
            #expect(try Data(contentsOf: catalog) == bytes)
        }
        try blockWrites(to: catalog)
        store.importFilmStripTemplates(from: [change])
        #expect(store.customFilmStripTemplates == original)
        try restoreWrites(to: catalog)
        #expect(store.flushPendingSave())
        #expect(try Data(contentsOf: catalog) == bytes)
    }

    @Test func presetImport() async throws {
        let input = try writeSampleNegative(to: root.appendingPathComponent("look.png"))
        let look = try sampleLook()
        let adjustments = FilmAdjustments(exposure: 1.23, colorLookID: look.id)
        let preset = DevelopmentPreset(name: "暖色", adjustments: adjustments.reusablePresetAdjustments)
        let photo = FilmAsset(url: input, isConverted: true, adjustments: adjustments)
        let folder = root.appendingPathComponent("source")
        let store = try await openLibrary(at: folder, assets: [photo], looks: [look], presets: [preset])
        let portable = root.appendingPathComponent("warm.jnlpreset.json")
        store.exportDevelopmentPreset(preset, to: portable)
        let other = root.appendingPathComponent("other")
        let target = try await openLibrary(at: other, assets: [FilmAsset(url: input)])
        let legacy = root.appendingPathComponent("legacy.jnlpreset.json")
        var older = preset
        older.name = "旧格式"
        try JSONEncoder().encode(DevelopmentPresetDocument(presets: [older])).write(to: legacy)
        target.importDevelopmentPresets(from: [portable, legacy])
        let presets = try savedPresets(in: other)
        let imported = try requireValue(presets.first { $0.name == preset.name }, "没有保存导入的预设")
        try require(presets.count == 2 && presets.allSatisfy { $0.adjustments.colorLookID == nil }
                    && target.statusMessage.contains(older.name), "没有文件名的旧预设也应移除失效引用并点名")
        try require(imported.adjustments.colorLookID == nil && imported.adjustments.exposure == 1.23,
                    "跨图库导入时应仅去掉缺失的 LUT")
        try require(target.statusMessage.contains("暖色") && target.statusMessage.contains("warm.cube"),
                    "导入提示应点名预设与缺失的 LUT 文件")
        store.importDevelopmentPresets(from: [portable])
        let local = try savedPresets(in: folder)
        try require(local.first?.adjustments.colorLookID == look.id, "导回原图库时应保留可用的 LUT")
    }

    @Test func presetImportRollback() async throws {
        let folder = root.appendingPathComponent("preset-rollback")
        let input = try writeSampleNegative(to: root.appendingPathComponent("rollback.png"))
        let original = DevelopmentPreset(name: "同名", adjustments: FilmAdjustments(exposure: 1.3))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input)], presets: [original])
        let before = store.customDevelopmentPresets
        let file = folder.appendingPathComponent("presets.json")
        let bytes = try Data(contentsOf: file)
        let incoming = folder.appendingPathComponent("incoming.json")
        let preset = DevelopmentPreset(name: original.name, adjustments: FilmAdjustments(exposure: 1.8, colorLookID: UUID()))
        store.exportDevelopmentPreset(preset, to: incoming)
        let invalid = folder.appendingPathComponent("library.json")
        store.importDevelopmentPresets(from: [incoming, invalid])
        let after = try Data(contentsOf: file)
        try require(after == bytes && store.customDevelopmentPresets == before, "批量导入中途失败后同名预设被覆盖")
        try require(store.showingError?.contains(invalid.lastPathComponent) == true, "导入失败应指出无法读取的文件")
        let originalFile = folder.appendingPathComponent("before-import.json")
        try FileManager.default.moveItem(at: file, to: originalFile)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.importDevelopmentPresets(from: [incoming])
        try require(store.customDevelopmentPresets == before, "目标文件不可写时导入不能发布到内存")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: originalFile, to: file)
        store.applyDevelopmentPreset(original.id)
        try require(store.flushPendingSave(), "导入失败后无法保存照片")
        let unchanged = try Data(contentsOf: file)
        try require(unchanged == bytes, "退出时不应补写已回滚的导入")
        let saved = try savedAssets(in: folder)
        try require(saved.first?.adjustments.exposure == 1.3, "批量失败后应仍能套用原预设")
    }

    @Test func sideFileRetries() async throws {
        let folder = root.appendingPathComponent("side-retry")
        let input = try writeSampleNegative(to: root.appendingPathComponent("side.png"))
        let look = try sampleLook()
        let settings = FilmAdjustments(exposure: 1.2, colorLookID: look.id)
        let preset = DevelopmentPreset(name: "补写", adjustments: settings.reusablePresetAdjustments)
        let photo = FilmAsset(url: input, isConverted: true, adjustments: settings)
        let manager = FileManager.default
        let presetFolder = folder.appendingPathComponent("custom")
        try manager.createDirectory(at: presetFolder, withIntermediateDirectories: true)
        let store = try await openLibrary(
            at: folder, assets: [photo], looks: [look], presets: [preset], presetFolder: presetFolder
        )
        let undo = StudioUndoHistory()
        store.undoManager = undo
        step(undo) { store.deleteColorLook(look) }
        try require(store.flushPendingSave(), "删除 LUT 后未保存")
        try blockWrites(to: presetFolder.appendingPathComponent("presets.json"))
        undo.undo()
        try require(store.showingError?.contains("显影预设保存失败") == true, "撤销时未报告预设写入失败")
        let rejected = !store.flushPendingSave()
        let looks = folder.appendingPathComponent("looks.json")
        let catalog = try JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: looks))
        try restoreWrites(to: presetFolder.appendingPathComponent("presets.json"))
        let blocked = try savedPresets(in: presetFolder)
        let photos = try savedAssets(in: folder)
        try require(blocked.first?.adjustments.colorLookID == nil && photos.first?.adjustments.colorLookID == look.id
                    && catalog.looks.first?.id == look.id, "预设目录只读时应保留旧预设，其他文件应照常写入")
        try require(store.flushPendingSave(), "恢复写入权限后退出未能补写")
        let restored = try savedPresets(in: presetFolder)
        try require(restored.first?.adjustments.colorLookID == look.id, "撤销后退出未补写预设的 LUT")
        try require(rejected, "预设仍不可写时退出应报告失败")

        let previous = folder.appendingPathComponent("previous.json")
        try manager.moveItem(at: looks, to: previous)
        try manager.createDirectory(at: looks, withIntermediateDirectories: false)
        undo.redo()
        try require(!store.flushPendingSave(), "LUT 目录不可写时退出应报告失败")
        try manager.removeItem(at: looks)
        try manager.moveItem(at: previous, to: looks)
        step(undo) { store.setRating(3) }
        try await waitUntil("下次保存重试 LUT 目录") {
            guard let data = try? Data(contentsOf: looks) else { return false }
            return (try? JSONDecoder().decode(ColorLookDocument.self, from: data))?.looks.isEmpty == true
        }

        let templates = folder.appendingPathComponent("templates.json")
        try manager.createDirectory(at: templates, withIntermediateDirectories: false)
        let template = try store.saveFilmStripTemplate(
            named: "重试模板", axis: .horizontal, frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        )
        try require(!store.flushPendingSave(), "模板不可写时退出应报告失败")
        try manager.removeItem(at: templates)
        try require(store.flushPendingSave(), "退出前应补写模板")
        let saved = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: Data(contentsOf: templates))
        try require(saved.templates.map(\.id) == [template.id], "模板补写内容不一致")
    }

    @Test func lookDeletion() async throws {
        let folder = root.appendingPathComponent("delete-look")
        let input = try writeSampleNegative(to: root.appendingPathComponent("delete-look.png"))
        let look = try sampleLook()
        let settings = FilmAdjustments(exposure: 1.23, colorLookID: look.id)
        let preset = DevelopmentPreset(name: "旧预设", adjustments: settings.reusablePresetAdjustments)
        let photo = FilmAsset(url: input, isConverted: true, adjustments: settings)
        let store = try await openLibrary(at: folder, assets: [photo], looks: [look], presets: [preset])
        let undo = StudioUndoHistory()
        store.undoManager = undo
        func checkFiles(_ expected: UUID?) throws {
            try require(store.flushPendingSave(), "删除或恢复 LUT 后图库保存失败")
            let photos = try savedAssets(in: folder)
            let presets = try savedPresets(in: folder)
            let catalog = try JSONDecoder().decode(
                ColorLookDocument.self, from: Data(contentsOf: folder.appendingPathComponent("looks.json"))
            )
            try require(photos.count == 1 && photos.first?.adjustments.colorLookID == expected, "照片 LUT 引用错误")
            try require(presets.count == 1 && presets.first?.adjustments.colorLookID == expected, "预设 LUT 引用错误")
            try require(catalog.looks.first?.id == expected, "LUT 目录未同步")
        }
        store.copyAdjustments()
        step(undo) { store.deleteColorLook(look) }
        try checkFiles(nil)
        undo.undo()
        try checkFiles(look.id)
        undo.redo()
        try checkFiles(nil)
        step(undo) { store.resetSelected() }
        step(undo) { store.applyDevelopmentPreset(preset.id) }
        try checkFiles(nil)
        try require(store.selectedAsset?.adjustments.exposure == 1.23 && store.activeDevelopmentPresetID == preset.id,
                    "删除后套用旧预设应保留其他设置并正确匹配")
        step(undo) { store.pasteAdjustments(groups: [.tone]) }
        try require(store.showingError == nil, "未粘贴 LUT 时不应提示缺失")
        step(undo) { store.pasteAdjustments(groups: [.colorLook]) }
        try checkFiles(nil)
        try require(store.showingError?.contains("无 LUT") == true, "粘贴已删除的 LUT 应提示")
    }

    @Test func unavailableLook() async throws {
        let folder = root.appendingPathComponent("missing-look")
        let input = try writeSampleNegative(to: root.appendingPathComponent("missing.png"))
        let settings = FilmAdjustments(exposure: 1.37, colorLookID: UUID())
        let preset = DevelopmentPreset(name: "旧预设", adjustments: settings.reusablePresetAdjustments)
        let photos = [FilmAsset(url: input), FilmAsset(url: input, filename: "second.png")]
        let store = try await openLibrary(at: folder, assets: photos, presets: [preset])
        store.selectAllVisible()
        store.applyDevelopmentPreset(preset.id)
        try require(store.flushPendingSave(), "套用预设后保存失败")
        let applied = try savedAssets(in: folder)
        try require(applied.count == 2 && applied.allSatisfy {
            $0.isConverted && $0.adjustments.colorLookID == nil && $0.adjustments.exposure == 1.37
        }, "多选套用旧预设不应写入失效的 LUT")
        try require(store.activeDevelopmentPresetID != preset.id, "无 LUT 时不应仍显示带 LUT 的预设")
        try require(store.showingError == "预设“旧预设”引用的 LUT 不在此图库中，已按无 LUT 套用", "缺少套用提示")
        try require(store.canDeleteActiveDevelopmentPreset && store.canExportActiveDevelopmentPreset,
                    "引用失效 LUT 的预设仍应能管理")
        let selected = try requireValue(store.activeDevelopmentPreset, "缺少选中的管理对象")
        let file = folder.appendingPathComponent("exported.json")
        store.exportDevelopmentPreset(selected, to: file)
        let exported = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: Data(contentsOf: file))
        try require(exported.presets.first?.adjustments.colorLookID == settings.colorLookID, "导出时不应丢掉原始 LUT ID")
        store.renameDevelopmentPreset(selected.id, to: "保留引用")
        let renamed = try savedPresets(in: folder)
        try require(renamed.first?.name == "保留引用" && renamed.first?.adjustments.colorLookID == settings.colorLookID
                    && store.activeDevelopmentPreset?.id == preset.id, "重命名应保留原引用和管理对象")
        store.deleteDevelopmentPreset(selected)
        let removed = try savedPresets(in: folder)
        try require(removed.isEmpty && store.partiallyAppliedPresetID == nil, "删除后预设仍存在")
    }

    @Test func lookExportWarning() async throws {
        let folder = root.appendingPathComponent("export-look")
        let input = try writeSampleNegative(to: root.appendingPathComponent("unavailable.png"))
        let photo = FilmAsset(url: input, isConverted: true, adjustments: FilmAdjustments(colorLookID: UUID()))
        let store = try await openLibrary(at: folder, assets: [photo])
        func jobOnDisk() throws -> ExportJob {
            let data = try Data(contentsOf: folder.appendingPathComponent("queue.json"))
            return try requireValue(JSONDecoder().decode(ExportQueueDocument.self, from: data).jobs.first, "没有导出任务")
        }
        store.exportSelection()
        store.enqueueExportDraft()
        let queued = try jobOnDisk()
        try require(store.selectedColorLookUnavailable, "已有悬空引用时检查器应显示 LUT 不可用")
        try require(queued.failureMessage?.contains("LUT 不可用") == true, "入队时应保存 LUT 缺失警告")
        store.removeUnavailableColorLook()
        try require(!store.selectedColorLookUnavailable, "移除引用后应显示关闭")
        try require(store.flushPendingSave(), "移除缺失引用后应保存")
        let saved = try savedAssets(in: folder)
        try require(saved[0].adjustments.colorLookID == nil, "一键移除缺失引用失败")
        let queue = folder.appendingPathComponent("queue.json")
        let backup = folder.appendingPathComponent("queued.json")
        let manager = FileManager.default
        try manager.moveItem(at: queue, to: backup)
        try manager.createDirectory(at: queue, withIntermediateDirectories: false)
        try await waitUntil("带警告任务保存失败") { store.isExportQueuePausedForSave }
        try manager.removeItem(at: queue)
        try manager.moveItem(at: backup, to: queue)
        try require(store.flushPendingSave(), "带警告的暂停任务未补写")
        let paused = try jobOnDisk()
        try require(paused.id == queued.id && paused.status == .queued && paused.failureMessage == queued.failureMessage,
                    "保存失败后补写的排队任务丢失了入队时的 LUT 警告")
        // An older queue may have already lost the warning before shutdown.
        var recovered = try queueOnDisk(folder)
        recovered.jobs[0].failureMessage = nil
        recovered.recoverInterruptedJobs()
        try JSONEncoder().encode(recovered).write(to: backup)
        let restored = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: backup))
        try require(restored.jobs.first?.failureMessage == queued.failureMessage, "旧排队任务应从快照补回 LUT 警告")
        store.resumeExportQueue()
        try await waitUntil("带警告的导出", timeout: .seconds(60)) { store.exportJobs.first?.status.isFinished == true }
        let completed = try jobOnDisk()
        try require(completed.status == .completed && completed.failureMessage?.contains("LUT 不可用") == true,
                    "导出完成后应保留入队快照的警告（\(completed.status.rawValue)，\(completed.failureMessage ?? "")）")
        try require((try? Data(contentsOf: completed.destinationURL)) == (try? Data(contentsOf: completed.asset.url)), "缺失 LUT 时仍应导出图像")
    }

    private func batchDraft(existing: Bool = false) async throws -> (LibraryStore, FilmStripSplitDraft) {
        let sources = try ["A", "B"].map {
            FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("\($0).png")))
        }
        let children = existing ? sources.map {
            FilmAsset(url: $0.url, rating: 5, sourceCrop: .init(x: 0, y: 0, width: 0.3, height: 1),
                      sourceAssetID: $0.id, sourceFrameIndex: 1)
        } : []
        let store = try await openLibrary(at: root, assets: sources + children)
        await store.selectAsset(sources[1].id)
        await store.selectAsset(sources[0].id, mode: .toggle)
        if existing { (store.platform as? TestPlatform)?.answers = [""] }
        store.beginFilmStripSplit()
        try await waitUntil("批量分析") { !store.isAnalyzingFilmStrip }
        let draft = try #require(store.filmStripSplitDraft)
        try #require(draft.sourceAssetID == sources[0].id && draft.targetCount == 2)
        return (store, draft)
    }

    @Test func automaticBatchUsesIndependentFramesAndOneUndo() async throws {
        let (store, original) = try await batchDraft()
        let undo = StudioUndoHistory()
        store.undoManager = undo
        let before = store.rolls
        var draft = original
        let second = try #require(draft.targetSourceAssetIDs.first { $0 != draft.sourceAssetID })
        draft.targetSourceAssetIDs = [second, draft.sourceAssetID, second]
        let state = FilmStripSplitState(draft: draft)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        let vertical = FilmStripLayout.equalFrames(axis: .vertical, count: 6)
        var analyzed: [UUID] = []
        TestEngine.$stripAnalysis.withValue({ asset in
            analyzed.append(asset.id)
            return .init(axis: .vertical, frames: vertical.reversed(), confidence: 0.9)
        }) {
            state.commit(draft, in: store)
        }
        #expect(store.isAnalyzingFilmStrip && store.filmStripSplitDraft == nil)
        #expect(!store.canSplitSelectedFilmStrip)
        store.beginFilmStripSplit()
        try await waitUntil("逐条识别") { !store.isAnalyzingFilmStrip }
        #expect(analyzed == [second])
        #expect(store.selectedAssets.count == 10 && store.selectedAsset?.sourceAssetID == second)
        let children = store.allAssets.filter(\.isVirtualFrame)
        #expect(children.filter { $0.sourceAssetID == draft.sourceAssetID }.count == 4)
        let tail = children.filter { $0.sourceAssetID == second }
        #expect(tail.compactMap(\.sourceCrop) == vertical.map(\.crop))
        #expect(tail.compactMap(\.sourceFrameIndex) == Array(1...6))
        #expect(store.selectedAssetIDs == Set(children.map(\.id)))
        #expect(store.flushPendingSave())
        #expect(try savedAssets(in: root).filter(\.isVirtualFrame).count == 10)
        try await waitUntil("逐条识别结果") { store.statusNotice.parts.last?.key == "studio.batchAutoDone" }
        #expect(store.statusNotice.parts.last?.arguments == ["2", "10"])
        undo.undo()
        #expect(!undo.canUndo && undo.canRedo)
        #expect(store.rolls == before && store.selectedAssetIDs == Set(original.targetSourceAssetIDs))
    }

    @Test func automaticBatchPreservesUnreadableStripAndItsEdits() async throws {
        let (store, draft) = try await batchDraft(existing: true)
        let undo = StudioUndoHistory()
        store.undoManager = undo
        let before = store.rolls
        let failed = try #require(draft.targetSourceAssetIDs.first { $0 != draft.sourceAssetID })
        let kept = store.allAssets.filter { $0.id == failed || $0.sourceAssetID == failed }
        #expect(kept.count == 2)
        TestEngine.$stripAnalysis.withValue({ throw ImagePipelineError.unsupportedImage($0.url) }) {
            store.commitAutomaticBatchFilmStrips(from: draft)
        }
        try await waitUntil("部分成功") { !store.isAnalyzingFilmStrip }
        #expect(store.allAssets.filter { $0.id == failed || $0.sourceAssetID == failed } == kept)
        #expect(store.allAssets.filter { $0.sourceAssetID == draft.sourceAssetID }.count == 4)
        #expect(store.selectedAssets.count == 4 && store.selectedAssets.allSatisfy { $0.sourceAssetID == draft.sourceAssetID })
        #expect(store.alert?.parts.first?.key == "studio.batchAutoPartial")
        #expect(store.alert?.parts.first?.arguments == ["1", "2", "4", "1"])
        // The strip that was left alone is on the list, with the reason.
        #expect(store.batchFailures?.work == .splitting && store.openBatchFailures.map(\.id) == [failed])
        #expect(store.openBatchFailures.first?.reason.parts.first?.key == "studio.unsupported" && store.exportNotice == .failures)
        undo.undo()
        #expect(!undo.canUndo && store.rolls == before)
    }

    @Test(arguments: [false, true])
    func automaticBatchWithUnusablePrimary(secondSucceeds: Bool) async throws {
        let (store, original) = try await batchDraft()
        let undo = StudioUndoHistory()
        store.undoManager = undo
        let before = store.rolls
        var draft = original
        draft.automaticSegmentation.frames = []
        let state = FilmStripSplitState(draft: draft)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        #expect(state.frames.isEmpty && state.canCommit)
        TestEngine.$stripAnalysis.withValue({ _ in
            let frames = secondSucceeds ? FilmStripLayout.equalFrames(axis: .horizontal, count: 6) : []
            return .init(axis: .horizontal, frames: frames, confidence: 0.8)
        }) {
            state.commit(draft, in: store)
        }
        try await waitUntil("首张识别失败") { !store.isAnalyzingFilmStrip }
        if secondSucceeds {
            #expect(store.selectedAssets.count == 6 && undo.canUndo)
            #expect(store.selectedAssets.allSatisfy { $0.sourceAssetID != draft.sourceAssetID })
            #expect(store.alert?.parts.first?.key == "studio.batchAutoPartial")
        } else {
            #expect(store.rolls == before && !undo.canUndo)
            #expect(store.alert?.parts.first?.key == "studio.batchAutoFailed")
            #expect(store.statusNotice == store.alert)
        }
    }

    @Test func automaticBatchRejectsStaleDetectionAfterRelink() async throws {
        let (store, draft) = try await batchDraft()
        let replacement = try writeSampleNegative(to: root.appendingPathComponent("replacement.png"))
        TestEngine.$stripAnalysis.withValue({ asset in
            let index = try #require(store.rolls[0].assets.firstIndex { $0.id == asset.id })
            store.rolls[0].assets[index].url = replacement
            return draft.automaticSegmentation
        }) {
            store.commitAutomaticBatchFilmStrips(from: draft)
        }
        try await waitUntil("重定位后跳过旧画格") { !store.isAnalyzingFilmStrip }
        #expect(store.selectedAssets.count == 4)
        #expect(store.selectedAssets.allSatisfy { $0.sourceAssetID == draft.sourceAssetID })
        #expect(store.alert?.parts.first?.key == "studio.batchAutoPartial")
    }

    @Test func automaticBatchModeReturnsToSharedLayoutOnEdit() async throws {
        let (store, draft) = try await batchDraft()
        let state = FilmStripSplitState(draft: draft)
        let template = try #require(store.builtInFilmStripTemplates.first)
        #expect(state.batchMode == .sharedLayout && state.commitTitle(for: draft) == "创建 8 个画格")
        state.apply(template, to: draft)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        #expect(state.frames == draft.automaticSegmentation.frames && state.activeTemplateID == nil)
        #expect(state.commitTitle(for: draft) == "逐条自动分割 2 张")
        state.moveSelectedEdge(.left, to: 0.05)
        #expect(state.batchMode == .sharedLayout && state.mode == .manual)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        state.apply(template, to: draft)
        #expect(state.batchMode == .sharedLayout && state.activeTemplateID == template.id)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        state.setAxis(.vertical)
        #expect(state.batchMode == .sharedLayout)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        state.setFrameCount(5)
        #expect(state.batchMode == .sharedLayout)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        state.setEqualLayoutParameter(\.gap, to: 0.02)
        #expect(state.batchMode == .sharedLayout)
        var single = draft
        single.targetSourceAssetIDs = [draft.sourceAssetID]
        state.setBatchMode(.automaticPerStrip, draft: single)
        #expect(state.batchMode == .sharedLayout)
    }

    @Test func splitSelection() async throws {
        let folder = root.appendingPathComponent("split")
        let input = try writeSampleNegative(to: root.appendingPathComponent("input.png"))
        let source = FilmAsset(url: input, rating: 4, isConverted: true)
        let store = try await openLibrary(at: folder, assets: [source])
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        store.libraryFilter.minimumRating = 3
        store.searchText = "input.png"
        store.commitFilmStripFrames(sourceAssetIDs: [source.id], axis: .horizontal, frames: frames)
        let ids = store.selectedAssetIDs
        let visible = Set(store.filteredAssets.filter(\.isVirtualFrame).map(\.id))
        let targets = Set(store.selectedAssets.map(\.id))
        let primary = store.selectedAssetID
        let notice = store.statusMessage
        store.exportSelection()
        let count = store.exportDraftAssetCount
        store.cancelExportSetup()
        store.setRating(5)
        store.moveSelectionToTrash()
        try require(store.flushPendingSave(), "分帧操作未保存")
        let saved = try savedAssets(in: folder)
        let trashed = Set(saved.filter { $0.trashedAt != nil }.map(\.id))
        try require(trashed.count == 3 && trashed == ids && trashed == visible && trashed == targets && count == 3,
                    "分帧后可见、选中、导出与移到回收站的画格应一致（可见 \(visible.count)，回收站 \(trashed.count)）")
        try require(primary.map(visible.contains) == true && notice.contains("已清除搜索"), "应显示主选画格，提示清除搜索")
        try require(Set(saved.filter { $0.rating == 5 }.map(\.id)) == ids, "评分只应作用于全部新画格")
        try require(store.searchText.isEmpty && store.libraryFilter.minimumRating == 3, "只应清除不匹配的搜索")

        // The filter may change between opening the split sheet and committing.
        store.libraryFilter.minimumRating = 5
        store.libraryFilter.developmentState = .converted
        store.commitFilmStripFrames(sourceAssetIDs: [source.id], axis: .horizontal, frames: frames)
        let current = try requireValue(store.selectedAssetID, "清除筛选后应有主选画格")
        try require(store.selectedAssetIDs.contains(current) && store.selectedAssets.count == 3
                    && store.selectedAssetIDs.isSubset(of: Set(store.filteredAssets.map(\.id))), "筛选后不应选中隐藏画格")
        try require(store.statusMessage.contains("已清除") && store.libraryFilter.developmentState == .converted,
                    "应提示已清除不匹配的筛选并保留匹配项")
    }

    @Test func splitSelectAll() async throws {
        let folder = root.appendingPathComponent("split-all")
        let input = try writeSampleNegative(to: root.appendingPathComponent("strip-all.png"), width: 384, height: 96)
        let source = FilmAsset(url: input)
        let store = try await openLibrary(at: folder, assets: [source])
        try await waitUntil("长条预览") { store.previewShowsSelectedPhoto }
        let strip = try requireValue(store.previewImage, "没有长条预览")
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        store.commitFilmStripFrames(sourceAssetIDs: [source.id], axis: .horizontal, frames: frames)
        let primary = try requireValue(store.selectedAssetID, "没有主选画格")
        store.selectAllVisible()
        try require(store.selectedAssetID == primary && store.selectedAssetIDs.count == 4, "全选应保留主选画格")
        try await waitUntil("全选后主预览仍停在原长条", timeout: .seconds(5)) {
            store.previewShowsSelectedPhoto && store.previewAssetID == primary
        }
        let preview = try requireValue(store.previewImage, "分帧预览缺失")
        try require(store.flushPendingSave(), "分帧后保存失败")
        let saved = try savedAssets(in: folder)
        try require(saved.first { $0.id == primary }?.sourceAssetID == source.id
                    && preview.size.width / preview.size.height < strip.size.width / strip.size.height / 2,
                    "主预览应显示磁盘上的第一格，不能仍显示整条")
    }

    @Test func mixedHealSpots() async throws {
        let folder = root.appendingPathComponent("mixed-spots")
        let input = try writeSampleNegative(to: root.appendingPathComponent("spots.png"))
        let manual = HealSpot(points: [.center])
        let disabled = HealSpot(points: [.center], isEnabled: false)
        let infrared = HealSpot(points: [.center], origin: .infrared)
        let reviewed = HealSpot(points: [.center], origin: .automatic, isEnabled: false)
        let proposal = HealSpot(points: [.center], origin: .automatic, isEnabled: false, isPendingReview: true)
        let spots = [manual, disabled, infrared, reviewed, proposal]
        let photo = FilmAsset(url: input, adjustments: FilmAdjustments(healSpots: spots))
        let store = try await openLibrary(at: folder, assets: [photo])
        let original = try requireValue(store.selectedAsset, "除尘照片未载入")
        try require(!original.isEdited && original.adjustments == photo.adjustments && store.healProposalCount == 2,
                    "载入不应改写旧除尘点，旧的待审候选应保留")
        let fingerprint = store.thumbnailFingerprint(for: original)
        store.selectHealSpot(reviewed.id)
        store.setSelectedHealSpotEnabled(true)
        store.setSelectedHealSpotEnabled(false)
        let count = store.healProposalCount
        let updated = try requireValue(store.selectedAsset, "停用后照片未找到")
        try require(store.thumbnailFingerprint(for: updated) == fingerprint, "仅改变审阅状态不应改变缩略图指纹")
        let undo = StudioUndoHistory()
        store.undoManager = undo
        try require(store.flushPendingSave(), "停用已审点后保存失败")
        let disk = try savedAssets(in: folder)[0].adjustments.resolvedHealSpots
        let outlines = disk.map(HealSpotStyle.init)
        try require(outlines[3] == outlines[1] && outlines[3] != outlines[4],
                    "预览中已审后停用的自动点应与手工停用点一致，区别于待审候选")
        try require(outlines[4].color == .orange && outlines[4].isDashed, "待审点应显示橙色虚线")
        step(undo) { store.acceptHealProposals() }
        try require(store.flushPendingSave(), "应用候选后保存失败")
        let accepted = try savedAssets(in: folder)[0].adjustments.resolvedHealSpots
        undo.undo()
        step(undo) { store.discardHealProposals() }
        try require(store.flushPendingSave(), "丢弃候选后保存失败")
        let kept = try savedAssets(in: folder)[0].adjustments.resolvedHealSpots
        try require(kept.map(\.id) == spots.dropLast().map(\.id) && kept.map(\.isEnabled) == [true, false, true, false],
                    "丢弃候选误删了已停用的点，剩余 \(kept.count) 个")
        try require(kept.last?.isPendingReview == false && accepted.last?.isPendingReview == false,
                    "手动停用或应用后应保存已审阅状态")
        try require(count == 1 && accepted.dropLast() == kept[...] && accepted.last?.isEnabled == true,
                    "应用候选只能启用待审点")
    }

    @Test func continuousSaving() async throws {
        let folder = root.appendingPathComponent("continuous-save")
        let input = try writeSampleNegative(to: root.appendingPathComponent("continuous.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input)])
        try require(store.flushPendingSave(), "开始连续编辑前应能保存")
        let clock = ContinuousClock()
        let start = clock.now
        var edits = 0
        repeat {
            edits += 1
            store.setRating(edits % 5 + 1)
            if edits == 2 {
                let early = try savedAssets(in: folder)
                // A slow machine may only get here after the idle deadline.
                try require(early[0].rating == 0 || start.duration(to: clock.now) > .milliseconds(400), "短时间内的编辑仍应合并写入")
            }
            try await Task.sleep(for: .milliseconds(100))
        } while start.duration(to: clock.now) < .milliseconds(2_500)
        let saved = try savedAssets(in: folder)
        try require(saved[0].rating > 0, "连续编辑超过 2 秒仍未写入磁盘")
        store.setRating(0)
        try await waitUntil("停止编辑后应合并保存最后的修改") { (try? savedAssets(in: folder))?.first?.rating == 0 }
    }

    @Test func largeLibrarySaving() async throws {
        let folder = root.appendingPathComponent("large-library")
        let input = try writeSampleNegative(to: root.appendingPathComponent("large.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input, isConverted: true)])
        try await waitUntil("大图库初始预览") { store.previewShowsSelectedPhoto }
        let analysis = try requireValue(store.selectedAsset?.filmAnalysis, "缺少合成胶卷分析")
        func frame() -> FilmAsset { FilmAsset(url: input, isConverted: true, filmAnalysis: analysis) }
        store.rolls[0].assets += (1..<40).map { _ in frame() }
        store.rolls += (1..<250).map { index in
            FilmRoll(name: "胶卷 \(index)", assets: (0..<40).map { _ in frame() })
        }
        let clock = ContinuousClock()
        let start = clock.now
        var last = start
        var longest = Duration.zero
        var edits = 0
        repeat {
            edits += 1
            store.setRating(edits % 5 + 1)
            try await Task.sleep(for: .milliseconds(50))
            let now = clock.now
            longest = max(longest, now - last)
            last = now
        } while last - start < .milliseconds(2_100)

        // Quit while the checkpoint can still be encoding an earlier rating.
        store.setRating(0)
        store.toggleFavorite(store.rolls[249].assets[39].id)
        try require(store.flushPendingSave(), "大图库退出补写失败")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let expected = try encoder.encode(store.rolls)
        let url = folder.appendingPathComponent("library.json")
        let saved = try Data(contentsOf: url)
        try require(saved == expected, "大图库退出时应同步写完最后一次修改，保留原格式")
        try await Task.sleep(for: .milliseconds(550))
        let later = try Data(contentsOf: url)
        try require(later == expected && !store.hasUnwrittenLibraryChanges, "旧检查点覆盖了退出保存")
        let separate = folder.appendingPathComponent("generations.json")
        let writer = LibraryWriter(url: separate)
        writer.submit(.init(generation: 2, rolls: [store.rolls[0]], allowsBackup: false))
        try writer.writeAndWait(.init(generation: 1, rolls: [], allowsBackup: false)).get()
        let latest = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: separate))
        try require(latest.first?.id == store.rolls[0].id, "迟到的旧代次覆盖了新快照")
    }

    @Test func backgroundSaveRecovery() async throws {
        let folder = root.appendingPathComponent("background-retry")
        let input = try writeSampleNegative(to: root.appendingPathComponent("background.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input)])
        try await waitUntil("后台补写初始预览") { store.previewShowsSelectedPhoto }
        let manager = FileManager.default
        let library = folder.appendingPathComponent("library.json")
        let backup = folder.appendingPathComponent("library.backup.json")
        try require(store.flushPendingSave(), "初始备份未完成")
        try manager.removeItem(at: backup)
        try blockWrites(to: library)
        store.setRating(2)
        try await waitUntil("后台保存失败提示") { store.showingError?.contains("图库保存失败") == true }
        try restoreWrites(to: library)
        let unchanged = try savedAssets(in: folder)
        try require(unchanged.first?.rating == 0 && store.hasUnwrittenLibraryChanges, "失败时应保留原文件和修改")
        store.setRating(4)
        try await waitUntil("后台重试成功") { !store.hasUnwrittenLibraryChanges }
        let saved = try Data(contentsOf: library)
        let backedUp = try Data(contentsOf: backup)
        let photos = try savedAssets(in: folder)
        try require(photos.first?.rating == 4 && saved == backedUp, "后台补写应保存最新评分并同步每日备份")

        let broken = folder.appendingPathComponent("new")
        try manager.createDirectory(at: broken, withIntermediateDirectories: false)
        let damaged = broken.appendingPathComponent("library.json")
        let originalBackup = broken.appendingPathComponent("library.backup.json")
        try Data("bad".utf8).write(to: damaged)
        try saved.write(to: originalBackup)
        try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(-172_800)], ofItemAtPath: originalBackup.path)
        configureEnvironment(root: broken, library: damaged)
        let fresh = makeStore()
        try await waitUntil("新建图库前的写保护") { fresh.isLibraryWriteProtected }
        fresh.startNewLibraryAfterLoadFailure()
        let empty = try savedAssets(in: broken)
        let preserved = try Data(contentsOf: originalBackup)
        try require(empty.isEmpty && preserved == saved, "新建图库必须同步落盘并保留旧备份")
        try requireLibraryLocked(damaged)
    }

    @Test func batchCheckpoint() async throws {
        let folder = root.appendingPathComponent("checkpoints")
        let input = try writeSampleNegative(to: root.appendingPathComponent("batch.png"), width: 960, height: 640)
        let assets = (1...360).map { FilmAsset(url: input, filename: "frame-\($0).png") }
        let store = try await openLibrary(at: folder, assets: assets)
        await store.loadThumbnails()
        store.selectAllVisible()
        let clock = ContinuousClock()
        let start = clock.now
        // Leave the last frame in flight until the on-disk checkpoint is read.
        let lastFrame = RenderPause()
        defer { lastFrame.resume() }
        TestEngine.$beforeThumbnail.withValue({ asset in
            if store.batchState.waiting == [asset.id] { await lastFrame.pause() }
        }) { store.startBatchConversion() }
        try await waitUntil("批量保存检查点", timeout: .seconds(180)) {
            if !store.isBatchRunning { return true }
            guard clock.now - start >= .seconds(2) else { return false }
            return (try? savedAssets(in: folder).contains(where: \.isConverted)) == true
        }
        try require(store.isBatchRunning, "批量结束前没有保存检查点")
        let completed = store.batchState.completed
        let failed = store.batchState.failed
        let elapsed = start.duration(to: clock.now)
        let persisted = try savedAssets(in: folder).filter(\.isConverted).count
        lastFrame.resume()
        try await waitUntil("批量去色罩结束", timeout: .seconds(90)) { !store.isBatchRunning }
        try require(failed == 0, "批量渲染失败 \(failed)/\(completed) 张：\(store.showingError ?? "")")
        try require(completed > 0 && persisted > 0 && persisted <= completed,
                    "批量进行中应有磁盘检查点（\(elapsed)，完成 \(completed)，已保存 \(persisted)）")
        try require(store.flushPendingSave(), "批量结果应保存")
        let final = try savedAssets(in: folder)
        try require(final.filter(\.isConverted).count == assets.count, "批量最终结果不完整")
    }

    @Test func offlineThumbnailReset() async throws {
        let folder = root.appendingPathComponent("offline-reset")
        let online = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("a-online.png")), isConverted: true)
        let offline = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("b-offline.png")), isConverted: true)
        let store = try await openLibrary(at: folder, assets: [online, offline])
        await store.selectAsset(online.id)
        await store.loadThumbnails()
        let old = try requireValue(store.thumbnails[offline.id], "离线前缺少正片缩略图")
        try FileManager.default.removeItem(at: offline.url)
        store.refreshSourceAvailability()
        store.selectAllVisible()
        store.resetSelected()
        try require(store.thumbnails[online.id] != nil, "在线刷新应暂留旧图")
        let reset = try requireValue(store.asset(id: offline.id), "缺少重置后的离线照片")
        try require(store.isSourceMissing(reset) && !store.thumbnailIsCurrent(for: reset), "应立即显示离线占位")
        try await waitUntil("重置未清除离线正片", timeout: .seconds(5)) {
            store.thumbnailCache.images[offline.id] == nil
        }
        try require(store.flushPendingSave(), "批量重置未保存")
        let saved = try savedAssets(in: folder)
        let asset = try requireValue(saved.first { $0.id == offline.id }, "重置后离线照片丢失")
        try require(!asset.isConverted && store.isSourceMissing(asset), "应保留已重置的离线照片")
        try require(store.thumbnailCache.images[asset.id] == nil, "过期正片遮住了离线占位图")
        _ = try writeSampleNegative(to: offline.url)
        store.refreshSourceAvailability()
        await store.loadThumbnail(for: asset)
        try require(store.thumbnails[asset.id] !== old && store.thumbnailIsCurrent(for: asset), "重新连接后应生成负片缩略图")
    }

    @Test func flatFieldFingerprints() async throws {
        let folder = root.appendingPathComponent("fingerprints")
        let input = try writeSampleNegative(to: root.appendingPathComponent("field.png"))
        let assets = (0..<80).map { _ in FilmAsset(url: input) }
        let store = try await openLibrary(at: folder, assets: assets)
        let pixels = [Float](repeating: 0.25, count: 96 * 64 * 4)
        func profile(_ name: String) throws -> FlatFieldProfile {
            try FlatFieldCalibrator.build(
                linearRGBA: pixels, width: 96, height: 64, sourceFilename: name,
                sourcePixelWidth: 96, sourcePixelHeight: 64
            )
        }
        let original = try profile("one.png")
        let replacement = try profile("two.png")
        store.rolls[0].flatFieldProfile = original
        let first = store.thumbnailFingerprint(for: assets[0])
        store.toggleFavorite(assets[1].id)
        let fingerprints = assets.map { store.thumbnailFingerprint(for: $0) }
        try require(fingerprints.allSatisfy { $0.flatFieldRenderRevision == original.renderRevision },
                    "收藏不应改变平场版本")
        store.rolls[0].flatFieldProfile = replacement
        let second = store.thumbnailFingerprint(for: assets[0])
        try require(first != second && second.flatFieldRenderRevision == replacement.renderRevision,
                    "替换平场后指纹未更新")
        let undo = StudioUndoHistory()
        store.undoManager = undo
        step(undo) { store.setFlatFieldEnabled(false) }
        try require(store.thumbnailFingerprint(for: assets[0]).flatFieldRenderRevision == nil, "停用平场后指纹未更新")
        undo.undo()
        try require(store.thumbnailFingerprint(for: assets[0]) == second, "撤销未恢复平场指纹")
        try require(store.flushPendingSave(), "平场修改未保存")
        let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        let saved = try JSONDecoder().decode([FilmRoll].self, from: data)
        try require(saved.first?.flatFieldProfile?.effectiveRenderRevision == replacement.renderRevision,
                    "保存的平场版本与缩略图不一致")
        store.rolls[0].flatFieldProfile?.log2GainData[0] ^= 1
        try require(store.thumbnailFingerprint(for: assets[0]).flatFieldRenderRevision == nil,
                    "同修订号但校验失败的平场不应命中旧缓存")
    }

    @Test func flatFieldRowFixMigration() async throws {
        let migrationRoot = root.appendingPathComponent("flat-field-row-fix", isDirectory: true)
        try FileManager.default.createDirectory(at: migrationRoot, withIntermediateDirectories: true)
        // A vertical shading map as a pre-fix build stored it (96×64 like the
        // sample negatives, version 2).
        let gridWidth = 8
        let gridHeight = 6
        var gains = Data()
        for row in 0..<gridHeight {
            let value = Int16((0.4 * (Double(row) / Double(gridHeight - 1) - 0.5) * FlatFieldProfile.quantizationScale).rounded())
            for _ in 0..<(gridWidth * 3) {
                withUnsafeBytes(of: value.littleEndian) { gains.append(contentsOf: $0) }
            }
        }
        let oldRevision = UUID()
        let saved = FlatFieldProfile(
            version: 2,
            renderRevision: oldRevision,
            sourceFilename: "light-box.png",
            sourcePixelWidth: 96,
            sourcePixelHeight: 64,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            log2GainData: gains,
            diagnostics: FlatFieldDiagnostics(
                centerReference: RGBValue(red: 0.25, green: 0.25, blue: 0.25),
                maximumCompensationEV: 0.2,
                residualTextureEV: 0,
                validPixelFraction: 1,
                clippedPixelFraction: 0
            )
        )
        let upright = saved.upgradedFromMirroredRows()
        try require(upright.version == FlatFieldProfile.currentVersion && upright.isValid, "测试用旧平场应可迁移")
        let newRevision = FlatFieldProfile.renderRevision(afterRowFixOf: oldRevision)

        func frame(_ name: String) throws -> FilmAsset {
            var asset = FilmAsset(url: try writeSampleNegative(to: migrationRoot.appendingPathComponent("\(name).png")))
            asset.isConverted = true
            return asset
        }
        var measured = try frame("measured")
        let ownBase = DensityReference(
            linearRGB: RGBValue(red: 0.5, green: 0.4, blue: 0.3),
            // On the clear film border, as a real Dmin sample would be.
            point: NormalizedPoint(x: 0.04, y: 0.5),
            sourceAssetID: measured.id,
            sourceFlatFieldRevision: oldRevision
        )
        measured.adjustments.densityCalibration = DensityCalibration(filmBase: ownBase)
        measured.adjustments.neutralWhiteBalance = NeutralWhiteBalance(
            // A spot the synthetic frame develops to an unclipped grey.
            point: NormalizedPoint(x: 0.4, y: 0.6),
            sampledColor: RGBValue(red: 0.5, green: 0.45, blue: 0.4),
            gains: RGBValue(red: 0.9, green: 1, blue: 1.1),
            strength: 0.6,
            sourceFlatFieldRevision: oldRevision
        )
        var synced = try frame("synced")
        synced.adjustments.densityCalibration = DensityCalibration(filmBase: ownBase.withoutSpatialMarker())
        var orphan = try frame("orphan")
        orphan.adjustments.densityCalibration = DensityCalibration(filmBase: DensityReference(
            linearRGB: RGBValue(red: 0.45, green: 0.35, blue: 0.25),
            sourceAssetID: UUID(),
            sourceFlatFieldRevision: oldRevision
        ))
        let roll = FilmRoll(
            name: "旧平场",
            sourceFolder: migrationRoot,
            flatFieldProfile: saved,
            assets: [measured, synced, orphan]
        )
        let library = migrationRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([roll]).write(to: library)
        // An export queued before the upgrade, with the old map and samples.
        let exports = migrationRoot.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [
            ExportJob(
                asset: measured,
                flatFieldProfile: saved,
                destinationURL: exports.appendingPathComponent("measured-JNL.jpg"),
                recipe: .standardJPEG
            )
        ])).write(to: migrationRoot.appendingPathComponent("queue.json"))
        configureEnvironment(root: migrationRoot, library: library)

        var store: LibraryStore! = makeStore()
        try await waitUntil("旧平场迁移", timeout: .seconds(60)) { store.showingError != nil }
        try require(store.rolls.first?.flatFieldProfile == upright, "载入时应把旧平场翻正并升到新版本")
        let measuredNow = try requireValue(store.asset(id: measured.id), "缺少照片")
        let base = try requireValue(measuredNow.adjustments.densityCalibration?.filmBase, "Dmin 取样丢失")
        try require(
            base.sourceFlatFieldRevision == newRevision && base.point == ownBase.point && base.linearRGB != ownBase.linearRGB,
            "有位置的 Dmin 取样应按翻正后的平场重测"
        )
        let balance = try requireValue(measuredNow.adjustments.neutralWhiteBalance, "白平衡取样丢失")
        try require(
            balance.sourceFlatFieldRevision == newRevision && balance.strength == 0.6,
            "白平衡取样应按翻正后的平场重测并保留强度"
        )
        let syncedBase = store.asset(id: synced.id)?.adjustments.densityCalibration?.filmBase
        try require(
            syncedBase?.sourceFlatFieldRevision == newRevision && syncedBase?.point == nil
                && syncedBase?.linearRGB == base.linearRGB,
            "同步到整卷的 Dmin 应跟随来源照片的重测结果"
        )
        try require(
            store.asset(id: orphan.id)?.adjustments.densityCalibration?.filmBase?.sourceFlatFieldRevision == oldRevision,
            "无法重测的取样应保留原值"
        )
        try await waitUntil("升级前排队的导出", timeout: .seconds(60)) {
            store.exportJobs.first?.status.isFinished == true
        }
        let job = store.exportJobs[0]
        try require(
            job.status == .completed && job.failureMessage == nil && job.flatFieldProfile == upright
                && job.asset.adjustments.densityCalibration?.filmBase?.sourceFlatFieldRevision == newRevision
                && job.asset.adjustments.neutralWhiteBalance?.sourceFlatFieldRevision == newRevision,
            "升级前排队的导出应使用翻正的平场和重测后的取样（\(job.status)，\(job.failureMessage ?? "无提示")）"
        )
        let notice = store.showingError ?? ""
        try require(notice.contains("重新测量 2 张") && notice.contains("1 张照片的取样无法自动重测"), "应说明重测与需重新取样的照片：\(notice)")
        store.showingError = nil
        await store.selectAsset(orphan.id)
        try require(
            store.flatFieldRowFixNeedsResampling && store.densityReferencesNeedFlatFieldResampling,
            "无法重测的取样应在检查器中标为需要重新取样"
        )
        store.flushPendingSave()
        let written = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        try require(written.first?.flatFieldProfile == upright, "迁移后的平场应写回图库")

        // Loading the migrated library again changes nothing and says nothing.
        try await closeForRestart(&store)
        let reloaded = makeStore()
        try await waitUntil("再次载入", timeout: .seconds(60)) {
            reloaded.rolls.count == 1 && reloaded.previewImage != nil && !reloaded.isRendering
        }
        try await Task.sleep(for: .milliseconds(500))
        try require(reloaded.rolls.first?.flatFieldProfile == upright, "再次载入不应再翻转平场")
        try require(reloaded.asset(id: measured.id)?.adjustments.densityCalibration?.filmBase == base, "再次载入不应改变已重测的取样")
        try require(reloaded.showingError == nil, "再次载入不应重复提示")

        // Restoring a backup takes the same migration path.
        let backupRoot = migrationRoot.appendingPathComponent("backup", isDirectory: true)
        try FileManager.default.createDirectory(at: backupRoot, withIntermediateDirectories: true)
        let brokenLibrary = backupRoot.appendingPathComponent("library.json")
        try Data("{ not json".utf8).write(to: brokenLibrary)
        try JSONEncoder().encode([roll]).write(to: backupRoot.appendingPathComponent("library.backup.json"))
        configureEnvironment(root: backupRoot, library: brokenLibrary)
        let recovering = makeStore()
        try await waitUntil("损坏图库") { recovering.libraryLoadFailure != nil }
        recovering.restoreLibraryFromBackup()
        try await waitUntil("从备份恢复并迁移", timeout: .seconds(60)) {
            recovering.rolls.count == 1 && recovering.showingError != nil
        }
        try require(recovering.rolls.first?.flatFieldProfile == upright, "从备份恢复时应同样翻正旧平场")
        try require(
            recovering.asset(id: measured.id)?.adjustments.densityCalibration?.filmBase?.sourceFlatFieldRevision == newRevision,
            "从备份恢复时应同样重测取样"
        )
    }

    @Test func spatialToolsUseTheirOwnPreview() async throws {
        let toolRoot = root.appendingPathComponent("spatial-tools", isDirectory: true)
        try FileManager.default.createDirectory(at: toolRoot, withIntermediateDirectories: true)
        let assets = try (1...2).map { index -> FilmAsset in
            var asset = FilmAsset(url: try writeSampleNegative(to: toolRoot.appendingPathComponent("tool-\(index).png")))
            asset.isConverted = true
            return asset
        }
        let library = toolRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "工具", sourceFolder: toolRoot, assets: assets)]).write(to: library)
        configureEnvironment(root: toolRoot, library: library)
        let store = makeStore()
        try await waitUntil("工具图库载入") {
            store.selectedAssetID == assets[0].id && store.previewShowsSelectedPhoto && !store.isRendering
        }

        // The click lands while the first photo is still on screen.
        store.selectAssetWithoutWaiting(assets[1].id)
        try require(
            store.previewImage != nil && !store.previewShowsSelectedPhoto,
            "切换照片后、新预览完成前，画面仍是上一张"
        )
        store.beginHealSpotEditing()
        store.addHealSpot(points: [NormalizedPoint(x: 0.5, y: 0.5)])
        try require(store.pendingHealSpots.isEmpty, "对着上一张照片的预览点按，不应给新选中的照片添加除尘点")
        try await waitUntil("第二张预览完成") { store.previewShowsSelectedPhoto && !store.isRendering }
        try require(
            store.asset(id: assets[1].id)?.adjustments.resolvedHealSpots.isEmpty == true,
            "上一张预览上的点按不应写入新照片"
        )

        // The same photo turned, before the turned preview is up: the
        // picture on screen no longer matches the coordinates.
        store.rotateSelection(clockwise: true)
        try require(!store.previewShowsSelectedPhoto, "旋转后、新预览完成前不应接受空间输入")
        try await waitUntil("旋转后的预览") { store.previewShowsSelectedPhoto && !store.isRendering }

        // On its own preview the tool works, and a manual source wins over
        // an automatic one that is still being searched for.
        if store.spatialEditingMode != .healSpots { store.beginHealSpotEditing() }
        store.addHealSpot(points: [NormalizedPoint(x: 0.5, y: 0.5)])
        try await waitUntil("添加除尘点") { store.selectedAsset?.adjustments.resolvedHealSpots.count == 1 }
        let spotID = try requireValue(store.selectedHealSpotID, "新除尘点应被选中")
        store.repickSelectedHealSource()
        let manual = NormalizedPoint(x: 0.3, y: 0.7)
        store.setHealSpotSource(spotID, source: manual)
        _ = try? await waitUntil("迟到的自动选源", timeout: .seconds(2)) {
            store.selectedHealSpot?.isSourceManual == false
        }
        try require(
            store.selectedHealSpot?.isSourceManual == true && store.selectedHealSpot?.source == manual,
            "自动选源返回时不应覆盖其间手动选择的来源"
        )
        store.finishSpatialEditing()

        // Each mask control is its own undo step.
        let undo = StudioUndoHistory()
        store.undoManager = undo
        step(undo) { store.addRadialLocalAdjustment() }
        let initialMask = try requireValue(store.selectedLocalAdjustment, "缺少径向蒙版")
        try require(
            initialMask.tone.exposure != 0.6 && initialMask.tone.contrast != 0.3,
            "诊断取值应不同于蒙版默认值"
        )
        step(undo) {
            store.setLocalExposure(0.4)
            store.setLocalExposure(0.6)
        }
        step(undo) { store.setLocalContrast(0.3) }
        let mask = try requireValue(store.selectedLocalAdjustment, "缺少径向蒙版")
        try require(mask.tone.exposure == 0.6 && mask.tone.contrast == 0.3, "蒙版曝光与对比度未写入")
        // Undo may deselect the mask; read it from the photo.
        func storedMask() -> RadialLocalAdjustment? {
            store.selectedAsset?.adjustments.resolvedLocalAdjustments.first
        }
        undo.undo()
        try require(
            storedMask()?.tone.exposure == 0.6 && storedMask()?.tone.contrast == initialMask.tone.contrast,
            "紧接着调整的另一个蒙版控件应是独立的一步撤销（曝光 \(storedMask()?.tone.exposure ?? -1)，对比度 \(storedMask()?.tone.contrast ?? -1)）"
        )
        undo.undo()
        try require(
            storedMask()?.tone.exposure == initialMask.tone.exposure,
            "同一控件的连续拖动应合并为一步"
        )
        try await waitUntil("工具诊断渲染结束") { !store.isRendering }
    }

    @Test func savingSurvivesFailures() async throws {
        let fileManager = FileManager.default
        let saveRoot = root.appendingPathComponent("saving", isDirectory: true)
        let libraryFolder = saveRoot.appendingPathComponent("library", isDirectory: true)
        let exports = saveRoot.appendingPathComponent("exports", isDirectory: true)
        try fileManager.createDirectory(at: libraryFolder, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: exports, withIntermediateDirectories: true)
        let assets = try (1...6).map { index in
            FilmAsset(url: try writeSampleNegative(to: saveRoot.appendingPathComponent("frame-\(index).png")))
        }
        try require(FilmRoll(name: "新胶卷").filmStock.isEmpty, "新胶卷不应默认标记为某种胶片")
        try require(
            !ExportMetadata(title: "t", rating: 0, colorLabel: 0, filmStock: "", rollName: "卷").keywords
                .contains(where: { $0.contains("Kodak") }),
            "未指定型号时不应写入胶片关键词"
        )
        let library = libraryFolder.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "保存", sourceFolder: saveRoot, assets: assets)]).write(to: library)

        // Side files that cannot be read, and a job cancelled before a quit.
        configureEnvironment(root: saveRoot, library: library)
        let sideFiles = ["presets.json", "templates.json", "looks.json"]
        for name in sideFiles {
            try Data("{ not json".utf8).write(to: saveRoot.appendingPathComponent(name))
        }
        let cancelledDestination = exports.appendingPathComponent("cancelled-JNL.jpg")
        let moved = saveRoot.appendingPathComponent("moved", isDirectory: true)
        try fileManager.createDirectory(at: moved, withIntermediateDirectories: true)
        var relinked = assets[5]
        relinked.url = moved.appendingPathComponent("frame-6.png")
        let relinkedDestination = exports.appendingPathComponent("relinked-JNL.jpg")
        try JSONEncoder().encode(ExportQueueDocument(jobs: [
            ExportJob(
                asset: assets[0], destinationURL: cancelledDestination, recipe: .standardJPEG,
                status: .running, startedAt: .now.addingTimeInterval(-30), cancellationRequested: true
            ),
            // Queued while the original was at a folder that is gone now.
            ExportJob(asset: relinked, destinationURL: relinkedDestination, recipe: .standardJPEG, status: .failed)
        ])).write(to: saveRoot.appendingPathComponent("queue.json"))

        func damagedCopies(of name: String) throws -> [String] {
            let stem = (name as NSString).deletingPathExtension + ".damaged-"
            return try fileManager.contentsOfDirectory(atPath: saveRoot.path).filter { $0.hasPrefix(stem) }
        }
        var store: LibraryStore! = makeStore()
        try await waitUntil("保存图库载入") {
            store.rolls.count == 1 && store.selectedAssetID != nil && store.previewImage != nil && !store.isRendering
        }
        for name in sideFiles {
            let copies = try damagedCopies(of: name)
            try require(copies.count == 1, "读不出的 \(name) 应先另存一份")
        }
        try require(
            store.exportJobs.first?.status == .cancelled,
            "退出前已取消的导出不应在重启后重新导出（现为 \(String(describing: store.exportJobs.first?.status))）"
        )
        try require(!fileManager.fileExists(atPath: cancelledDestination.path), "已取消的导出不应留下文件")

        // A failed job retried after the photo was relinked uses the new location.
        let retryID = try requireValue(store.exportJobs.last?.id, "缺少待重试的导出")
        store.retryExportJob(retryID)
        try await waitUntil("重新定位后的重试导出完成", timeout: .seconds(60)) {
            store.exportJobs.last?.status.isFinished == true
        }
        try require(
            store.exportJobs.last?.status == .completed,
            "原片重新定位后重试导出应使用图库里的新位置（\(store.exportJobs.last?.failureMessage ?? "")）"
        )

        // A write that fails is retried when quitting.
        let undo = StudioUndoHistory()
        store.undoManager = undo
        func savedRating() throws -> Int {
            try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))[0].assets[0].rating
        }
        await store.selectAsset(assets[0].id)
        try require(store.flushPendingSave(), "没有待保存的修改时应视为已保存")
        try blockWrites(to: library)
        step(undo) { store.setRating(5) }
        let failed = !store.flushPendingSave()
        try restoreWrites(to: library)
        try require(failed, "图库文件夹不可写时保存应报告失败")
        let ratingAfterFailure = try savedRating()
        try require(ratingAfterFailure == 0, "失败的保存不应改动磁盘上的图库")
        store.showingError = nil
        try require(store.flushPendingSave(), "文件夹恢复可写后，退出前应补写之前失败的修改")
        let ratingAfterRetry = try savedRating()
        try require(ratingAfterRetry == 5, "补写后磁盘上的图库应包含失败期间的修改")

        // The daily backup is refreshed by a save, not only at launch.
        let backup = libraryFolder.appendingPathComponent("library.backup.json")
        try? fileManager.removeItem(at: backup)
        step(undo) { store.setRating(4) }
        try require(store.flushPendingSave(), "保存应成功")
        try require(fileManager.fileExists(atPath: backup.path), "保存时应补上缺失的每日备份")

        // The unreadable files are still there (nothing saved those lists),
        // and a second launch does not pile up more copies.
        try await closeForRestart(&store)
        store = makeStore()
        try await waitUntil("保存图库再次载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        for name in sideFiles {
            let copies = try damagedCopies(of: name)
            try require(copies.count == 1, "同一份读不出的 \(name) 只需另存一次")
        }
        try await waitUntil("保存诊断渲染结束") { !store.isRendering }
    }

    @Test func cancelledDrag() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("drag")
        let asset = FilmAsset(url: image, isConverted: true)
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("拖动测试预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        store.addRadialLocalAdjustment()
        let undo = StudioUndoHistory()
        store.undoManager = undo
        let initial = try requireValue(store.selectedLocalAdjustment?.mask, "缺少蒙版")
        var drag: JNLStudio.DragSession<RadialMask>?
        func move(_ dx: Double) {
            store.updateDrag(&drag, startingAt: store.selectedLocalAdjustment!.mask) { start in
                store.setLocalMaskCenter(NormalizedPoint(x: start.center.x + dx, y: start.center.y))
            }
        }
        func savedCenter() throws -> Double {
            try require(store.flushPendingSave(), "拖动未写入图库")
            return try requireValue(savedAssets(in: folder)[0].adjustments.resolvedLocalAdjustments.first?.mask.center.x, "缺少已存蒙版")
        }
        step(undo) {
            move(0.02)
            move(0.10)
        }
        // GestureState resets even without onEnded, including at the same pointer position.
        drag = nil
        let cancelled = try savedCenter()
        try require(abs(cancelled - initial.center.x - 0.10) < 1e-8, "同次拖动应从固定起点计算")
        step(undo) {
            move(0.01)
            move(0.03)
        }
        drag = nil
        let second = try savedCenter()
        try require(abs(second - cancelled - 0.03) < 1e-8, "取消后应从新位置开始")
        undo.undo()
        let restored = try savedCenter()
        try require(restored == cancelled, "取消后的新拖动与上次错误地合并为一次撤销")
        undo.undo()
        let original = try savedCenter()
        try require(original == initial.center.x && !undo.canUndo, "同一次拖动应只产生一步撤销")
    }

    @Test func selectionFollowsTheGrid() async throws {
        let selectionRoot = root.appendingPathComponent("selection", isDirectory: true)
        try FileManager.default.createDirectory(at: selectionRoot, withIntermediateDirectories: true)
        func roll(_ name: String, ratings: [Int]) throws -> FilmRoll {
            let assets = try ratings.enumerated().map { index, rating in
                let url = selectionRoot.appendingPathComponent("\(name)-\(index + 1).png")
                var asset = FilmAsset(url: try writeSampleNegative(to: url))
                asset.rating = rating
                return asset
            }
            return FilmRoll(name: name, sourceFolder: selectionRoot, assets: assets)
        }
        let first = try roll("A", ratings: [0, 0, 0])
        let second = try roll("B", ratings: [1, 5, 4])
        let library = selectionRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([first, second]).write(to: library)
        configureEnvironment(root: selectionRoot, library: library)
        let store = makeStore()
        try await waitUntil("选择图库载入") {
            store.rolls.count == 2 && store.selectedAssetID != nil && store.previewImage != nil && !store.isRendering
        }
        let undo = StudioUndoHistory()
        store.undoManager = undo
        func yieldUntil(_ label: String, _ condition: () -> Bool) async throws {
            for _ in 0..<10_000 where !condition() { await Task.yield() }
            try require(condition(), "等待超时：\(label)")
        }

        // A filter that hides the roll's first photo, and a sort order
        // that puts its last photo first.
        store.sortOrder = .filenameDescending
        await store.selectRoll(first.id)
        try require(store.selectedAssetID == first.assets[0].id, "切换胶卷应回到上次那一张")
        await store.selectRoll(second.id)
        try require(store.selectedAssetID == second.assets[2].id, "第一次打开胶卷应选中当前排序下的第一张")
        store.libraryFilter.minimumRating = 5
        await store.selectRoll(second.id)
        try require(
            store.selectedAssetID == second.assets[1].id,
            "切换胶卷应选中网格里的第一张，而不是被筛选隐藏的照片"
        )
        try require(store.selectedAssets.map(\.id) == [second.assets[1].id], "操作对象应是可见的那一张")
        store.sortOrder = .filenameAscending
        await store.selectRoll(first.id)
        try require(
            store.selectedAssetID == nil && store.selectedAssets.isEmpty,
            "筛选隐藏了整卷时不应选中看不见的照片"
        )
        store.libraryFilter.minimumRating = 0

        // A photo picked while the album's thumbnails load is kept.
        let opening = Task { await store.selectSection(.allPhotos) }
        try await yieldUntil("相簿切换开始") { store.selectedSection == .allPhotos }
        await store.selectAsset(second.assets[2].id)
        await opening.value
        try require(
            store.selectedAssetID == second.assets[2].id,
            "相簿载入缩略图期间选中的照片不应被换回第一张"
        )

        // So is a multiple selection made while a roll's thumbnails load.
        let switching = Task { await store.selectRoll(first.id) }
        try await yieldUntil("胶卷切换开始") { store.selectedRollID == first.id && store.selectedSection == .roll }
        await store.selectAsset(first.assets[2].id, mode: .toggle)
        await switching.value
        try require(
            store.selectedAssetIDs == [first.assets[0].id, first.assets[2].id],
            "胶卷载入缩略图期间建立的多选不应被压成单选（现为 \(store.selectedAssetIDs.count) 张）"
        )

        // Select All while a roll's thumbnails load keeps every photo and
        // still gets the first one's preview.
        let reopening = Task { await store.selectRoll(second.id) }
        try await yieldUntil("再次切换胶卷") { store.selectedRollID == second.id && store.selectedSection == .roll }
        store.selectAllVisible()
        await reopening.value
        try require(store.selectedAssetIDs.count == 3, "载入期间的全选不应被压成单选")
        try await waitUntil("载入期间全选后的预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        await store.selectRoll(first.id)

        // Deselecting the only selected photo leaves nothing to act on.
        await store.selectAsset(first.assets[0].id)
        await store.selectAsset(first.assets[0].id, mode: .toggle)
        try require(
            store.selectedAssetID == nil && store.selectedAssetIDs.isEmpty && store.selectedAssets.isEmpty,
            "⌘ 点按取消唯一选中的照片后不应再有操作对象"
        )
        step(undo) { store.moveSelectionToTrash() }
        try require(
            store.asset(id: first.assets[0].id)?.trashedAt == nil,
            "取消选择后按删除不应把刚取消的照片移入回收站"
        )

        // Select All after Deselect All previews the new primary photo.
        store.selectAllVisible()
        try require(store.selectedAssetIDs.count == 3, "全选应选中本卷三张")
        try await waitUntil("全选后重新显示预览") { store.previewImage != nil && !store.isRendering }

        // A context-menu action selects and acts in one turn.
        await store.selectAsset(first.assets[0].id)
        store.selectAssetWithoutWaiting(first.assets[1].id)
        try require(
            store.selectedAssetIDs == [first.assets[1].id],
            "右键操作应立即以被点按的照片为对象"
        )
        step(undo) { store.setRating(3) }
        await store.selectAsset(first.assets[2].id)
        try require(
            store.asset(id: first.assets[1].id)?.rating == 3
                && store.asset(id: first.assets[2].id)?.rating == 0,
            "右键评分应落在被点按的照片上"
        )
        try await waitUntil("选择诊断渲染结束") { !store.isRendering }
    }

    @Test func toneModelAdoption() async throws {
        let toneRoot = root.appendingPathComponent("tone-model", isDirectory: true)
        try FileManager.default.createDirectory(at: toneRoot, withIntermediateDirectories: true)
        var legacy = FilmAsset(url: try writeSampleNegative(to: toneRoot.appendingPathComponent("legacy.png")))
        legacy.adjustments.toneModel = nil
        let current = FilmAsset(url: try writeSampleNegative(to: toneRoot.appendingPathComponent("current.png")))
        let library = toneRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "色阶", sourceFolder: toneRoot, assets: [legacy, current])])
            .write(to: library)
        configureEnvironment(root: toneRoot, library: library)
        let store = makeStore()
        try await waitUntil("色阶图库载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        let undo = StudioUndoHistory()
        store.undoManager = undo

        await store.selectAsset(legacy.id)
        try require(store.selectedAsset?.adjustments.toneModel == nil, "旧照片载入后应保持旧色阶模型")
        step(undo) { store.setExposure(0.6) }
        step(undo) { store.setHighlights(-0.5) }
        try require(
            store.selectedAsset?.adjustments.toneModel == nil,
            "曝光与高光恢复不应改变旧照片的色阶模型"
        )
        step(undo) {
            store.setWhites(0.3)
            store.setWhites(0.5)
        }
        try require(
            store.selectedAsset?.adjustments.toneModel == .levelsV1
                && store.selectedAsset?.adjustments.whites == 0.5,
            "调整白色色阶应让旧照片改用色阶曲线"
        )
        undo.undo()
        try require(
            store.selectedAsset?.adjustments.toneModel == nil
                && store.selectedAsset?.adjustments.whites == FilmAdjustments().whites,
            "撤销白色色阶应一步还原数值与色阶模型"
        )
        step(undo) { store.setHighlights(0.4) }
        try require(store.selectedAsset?.adjustments.toneModel == .levelsV1, "正的高光应让旧照片改用色阶曲线")
        undo.undo()
        step(undo) { store.setBlacks(-0.4) }
        try require(store.selectedAsset?.adjustments.toneModel == .levelsV1, "调整黑色色阶应让旧照片改用色阶曲线")
        undo.undo()
        try require(store.selectedAsset?.adjustments.toneModel == nil, "撤销黑色色阶应还原色阶模型")

        // Pasting the tone group brings the model with it; other groups do not.
        await store.selectAsset(current.id)
        store.copyAdjustments()
        await store.selectAsset(legacy.id)
        step(undo) { store.pasteAdjustments() }
        try require(store.selectedAsset?.adjustments.toneModel == .levelsV1, "粘贴影调应带上来源照片的色阶模型")
    }

    @Test func localExposureModels() async throws {
        let folder = root.appendingPathComponent("local-exposure", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = folder.appendingPathComponent("library.json")
        let oldJSON = #"{"exposure":1,"contrast":0.3,"saturation":0,"temperature":0,"tint":0}"#
        let oldTone = try JSONDecoder().decode(LocalToneAdjustment.self, from: Data(oldJSON.utf8))
        let oldMask = RadialLocalAdjustment(mask: RadialMask(radiusX: 0.4), tone: oldTone)
        var source = FilmAsset(url: try writeSampleNegative(to: folder.appendingPathComponent("a.png")))
        source.isConverted = true
        source.adjustments.localAdjustments = [oldMask]
        let target = FilmAsset(url: try writeSampleNegative(to: folder.appendingPathComponent("b.png")))
        try JSONEncoder().encode([FilmRoll(name: "局部曝光", sourceFolder: folder, assets: [source, target])])
            .write(to: library)
        configureEnvironment(root: folder, library: library)
        let store = makeStore()
        try await waitUntil("局部曝光图库载入") { store.selectedAssetID == source.id }
        let undo = StudioUndoHistory()
        store.undoManager = undo

        func savedMasks(_ id: UUID) throws -> [RadialLocalAdjustment] {
            try require(store.flushPendingSave(), "局部曝光图库未保存")
            let rolls = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
            let asset = try requireValue(rolls.first?.assets.first { $0.id == id }, "缺少蒙版照片")
            return asset.adjustments.resolvedLocalAdjustments
        }
        step(undo) { store.addRadialLocalAdjustment() }
        let masks = try savedMasks(source.id)
        try require(
            masks.count == 2 && masks[0] == oldMask && masks[0].tone.exposureModel == nil
                && masks[1].tone.exposureModel == .linearV1 && masks[1].tone.exposure == 0.5,
            "新蒙版应使用 +0.5 EV，已有蒙版应保持不变"
        )
        step(undo) { store.setLocalExposure(3.5) }
        store.copyAdjustments()
        await store.selectAsset(target.id)
        step(undo) { store.pasteAdjustments(groups: .localAdjustments) }
        let pasted = try savedMasks(target.id)
        try require(
            pasted.count == 2 && pasted[0].id != oldMask.id && pasted[0].tone == oldTone
                && pasted[1].tone == LocalToneAdjustment(exposure: 3.5),
            "选择性粘贴应保留两种蒙版的曝光"
        )
        let snapshot = ExportJob(
            asset: try requireValue(store.selectedAsset, "缺少粘贴后的照片"),
            destinationURL: folder.appendingPathComponent("snapshot.tif"),
            recipe: .archivalTIFF
        )

        store.selectLocalAdjustment(pasted[0].id)
        step(undo) { store.setLocalExposure(3.5) }
        let edited = try savedMasks(target.id)
        try require(edited[0].tone.exposure == 2 && edited[0].tone.exposureModel == nil, "旧蒙版应保留原范围")
        step(undo) { store.resetLocalExposure() }
        let exposureReset = try savedMasks(target.id)
        try require(
            exposureReset[0].tone == LocalToneAdjustment(contrast: 0.3) && exposureReset[1] == pasted[1],
            "双击曝光应改用线性曝光并保留其他参数"
        )
        undo.undo()
        let restored = try savedMasks(target.id)
        try require(restored == edited, "撤销重置曝光应一步还原数值和旧模型")

        store.selectLocalAdjustment(pasted[0].id)
        step(undo) { store.resetLocalTone() }
        var expected = edited
        expected[0].tone = LocalToneAdjustment()
        let reset = try savedMasks(target.id)
        try require(reset == expected, "重置应只改变选中蒙版的影调和曝光模型")
        undo.undo()
        let undone = try savedMasks(target.id)
        try require(undone == edited, "撤销重置蒙版应一步恢复旧参数和模型")
        undo.redo()
        let redone = try savedMasks(target.id)
        let original = try savedMasks(source.id)
        try require(redone == expected && original[0] == oldMask, "重做重置不应改变来源照片")
        let queue = folder.appendingPathComponent("snapshot.json")
        try JSONEncoder().encode(ExportQueueDocument(jobs: [snapshot])).write(to: queue)
        let saved = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: queue))
        try require(
            saved.jobs.first?.asset.adjustments.localAdjustments == pasted,
            "照片副本应保留复制时各蒙版的曝光模型"
        )
    }

    @Test func exportPlaceholderRecovery() async throws {
        let folder = root.appendingPathComponent("export-placeholder", isDirectory: true)
        let exports = folder.appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: folder.appendingPathComponent("frame.png"))
        func interrupted(_ name: String) -> ExportJob {
            ExportJob(asset: FilmAsset(url: image), destinationURL: exports.appendingPathComponent(name),
                      recipe: .standardJPEG, status: .running)
        }
        let retry = interrupted("retry.jpg")
        let other = interrupted("other.jpg")
        let longer = interrupted("longer.jpg")
        let marker = Data("JNL export placeholder \(retry.id.uuidString)\n".utf8)
        let extra = Data("JNL export placeholder \(longer.id.uuidString)\n+".utf8)
        try marker.write(to: retry.destinationURL)
        try marker.write(to: other.destinationURL)
        try extra.write(to: longer.destinationURL)
        let document = ExportQueueDocument(jobs: [retry, other, longer])
        try JSONEncoder().encode(document).write(to: folder.appendingPathComponent("queue.json"))
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = makeStore()
        try await waitUntil("中断占位恢复") {
            store.exportJobs.count == 3 && store.exportJobs.allSatisfy { $0.status.isFinished }
        }
        let jobs = try queueOnDisk(folder).jobs
        try require(jobs.allSatisfy { $0.status == .completed }
                    && jobs.map(\.filename) == ["retry.jpg", "other-2.jpg", "longer-2.jpg"]
                    && (try? Data(contentsOf: retry.destinationURL)) == (try? Data(contentsOf: retry.asset.url)),
                    "重启后应只收回本任务的完整占位并按原名导出")
        try require((try? Data(contentsOf: other.destinationURL)) == marker
                    && (try? Data(contentsOf: longer.destinationURL)) == extra, "其他任务或额外内容的文件必须原样保留")
        try checkNoExportFragments(exports)
    }

    @Test func reconnectedExport() async throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("export-reconnect", isDirectory: true)
        let exports = folder.appendingPathComponent("exports", isDirectory: true)
        let offline = folder.appendingPathComponent("offline", isDirectory: true)
        try manager.createDirectory(at: exports, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: folder.appendingPathComponent("frame.png"))
        let job = ExportJob(asset: FilmAsset(url: image), destinationURL: exports.appendingPathComponent("frame.jpg"),
                            recipe: .standardJPEG, status: .running)
        let staging = exports.appendingPathComponent(".jnl-export-\(job.id.uuidString)-image.jpg")
        let external = Data("other writer".utf8)
        try Data("interrupted".utf8).write(to: staging)
        try external.write(to: job.destinationURL)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: folder.appendingPathComponent("queue.json"))
        try manager.moveItem(at: exports, to: offline)
        // Keep createDirectory from silently recreating the missing volume.
        let blocker = folder.appendingPathComponent("exports")
        try Data().write(to: blocker)
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = makeStore()
        try await waitUntil("目标卷离线时暂停导出") { store.isExportQueuePaused }
        try manager.removeItem(at: blocker)
        try manager.moveItem(at: offline, to: exports)
        try require(manager.fileExists(atPath: staging.path), "离线启动应留下中断的临时文件")
        store.resumeExportQueue()
        try await waitUntil("重新接入后重试") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "重试任务未写回")
        try require(saved.id == job.id && saved.status == .completed && saved.filename == "frame-2.jpg"
                    && (try? Data(contentsOf: saved.destinationURL)) == (try? Data(contentsOf: saved.asset.url))
                    && (try? Data(contentsOf: job.destinationURL)) == external,
                    "重连后应清理本任务中断的临时文件并另存：\(saved.failureMessage ?? saved.filename)")
        try checkNoExportFragments(exports)
    }

    @Test func exportPersistence() async throws {
        let folder = root.appendingPathComponent("export-save", isDirectory: true)
        let store = try await exportStore(in: folder)
        let queue = folder.appendingPathComponent("queue.json")
        let backup = folder.appendingPathComponent("previous.json")
        let manager = FileManager.default
        func blockWrites() throws {
            store.showingError = nil
            if manager.fileExists(atPath: queue.path) { try manager.moveItem(at: queue, to: backup) }
            try manager.createDirectory(at: queue, withIntermediateDirectories: false)
        }
        func checkAndRestore(_ action: String) throws {
            try require(store.showingError != nil && !store.flushPendingSave(), "\(action)失败后退出应重试并报告失败")
            try manager.removeItem(at: queue)
            if manager.fileExists(atPath: backup.path) { try manager.moveItem(at: backup, to: queue) }
            try require(store.flushPendingSave(), "\(action)恢复可写后应补写")
            let disk = try queueOnDisk(folder)
            try require(disk.jobs == store.exportJobs && disk.lastRecipe == store.exportRecipe, "\(action)补写后队列与磁盘不一致")
        }

        try blockWrites()
        store.exportSelection()
        store.enqueueExportDraft()
        try checkAndRestore("入队")
        let queued = try requireValue(store.exportJobs.first, "没有待导出任务")
        try blockWrites()
        store.cancelExportJob(queued.id)
        try checkAndRestore("取消")
        try blockWrites()
        store.clearFinishedExports()
        try checkAndRestore("清除已结束项目")

        store.exportSelection()
        store.enqueueExportDraft()
        try blockWrites()
        try await waitUntil("开始前保存失败") { store.isExportQueuePausedForSave }
        try require(store.exportJobs.first?.status == .queued, "未能写入正在导出状态时应保持排队")
        let files = try manager.contentsOfDirectory(atPath: folder.appendingPathComponent("exports").path)
        try require(files.isEmpty, "未能写入正在导出状态时不应开始写文件")
        store.resumeExportQueue()
        try await waitUntil("继续时仍然不可写") { store.isExportQueuePausedForSave }
        try checkAndRestore("开始任务")
        let exporting = RenderPause()
        defer { exporting.resume() }
        TestEngine.$beforeExport.withValue({ await exporting.pause() }) { store.resumeExportQueue() }
        let running = try await runningExport(store)
        let disk = try queueOnDisk(folder)
        try require(disk.jobs == [running], "继续后应先保存正在导出的任务")
        try blockWrites()
        exporting.resume()
        try await waitUntil("任务结束时写入失败") { store.exportJobs.first?.status.isFinished == true }
        let exported = try Data(contentsOf: running.destinationURL)
        let expected = try Data(contentsOf: running.asset.url)
        try require(
            store.exportJobs.first?.status == .completed && exported == expected,
            "继续导出后应生成成品，记录写入失败不应删除它"
        )
        #if os(Windows) || canImport(Darwin)
        #expect(ExportFile.wasCommitted(running))
        #endif
        try checkAndRestore("任务结束")
        let data = try Data(contentsOf: queue)
        try require(!data.contains(0x0A), "队列应使用紧凑 JSON")
    }

    @Test func rollActionsFollowTheirRoll() async throws {
        let raceRoot = root.appendingPathComponent("roll-actions", isDirectory: true)
        try FileManager.default.createDirectory(at: raceRoot, withIntermediateDirectories: true)
        func roll(_ name: String, count: Int, converted: Bool) throws -> FilmRoll {
            let assets = try (1...count).map { index -> FilmAsset in
                var asset = FilmAsset(url: try writeSampleNegative(
                    to: raceRoot.appendingPathComponent("\(name)-\(index).png")
                ))
                asset.isConverted = converted
                return asset
            }
            return FilmRoll(name: name, sourceFolder: raceRoot, assets: assets)
        }
        let target = try roll("target", count: 2, converted: false)
        let other = try roll("other", count: 2, converted: false)
        let exportTarget = try roll("export-target", count: 2, converted: true)
        let exportOther = try roll("export-other", count: 3, converted: true)
        let library = raceRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([target, other, exportTarget, exportOther]).write(to: library)
        configureEnvironment(root: raceRoot, library: library)
        let store = makeStore()
        try await waitUntil("胶卷操作图库载入") { store.rolls.count == 4 && store.selectedAssetID != nil }

        func yieldUntil(_ label: String, _ condition: () -> Bool) async throws {
            var yields = 0
            while !condition() {
                yields += 1
                try require(yields < 100_000, "等待超时：\(label)")
                await Task.yield()
            }
        }

        // Start from another roll so the action's own selectRoll is what
        // the loops below observe.
        await store.selectRoll(exportOther.id)
        let converting = RenderPause()
        defer { converting.resume() }
        let conversion = Task {
            await TestEngine.$beforeThumbnail.withValue({ _ in await converting.pause() }) { await store.convertRoll(target.id) }
        }
        try await yieldUntil("开始打开批量去色罩的胶卷") { store.selectedRollID == target.id && converting.isWaiting }
        await store.selectRoll(other.id)
        converting.resume()
        await conversion.value
        try await waitUntil("批量去色罩结束") { !store.isBatchRunning }
        let otherAssets = store.rolls.first { $0.id == other.id }?.assets ?? []
        try require(otherAssets.allSatisfy { !$0.isConverted }, "批量去色罩本卷途中切换胶卷，不应转换另一卷")

        await store.selectRoll(target.id)
        let exporting = RenderPause()
        defer { exporting.resume() }
        let export = Task {
            await TestEngine.$beforeThumbnail.withValue({ _ in await exporting.pause() }) { await store.exportRoll(exportTarget.id) }
        }
        try await yieldUntil("开始打开导出的胶卷") { store.selectedRollID == exportTarget.id && exporting.isWaiting }
        await store.selectRoll(exportOther.id)
        exporting.resume()
        await export.value
        try require(!store.isShowingExportSetup, "导出整卷途中切换胶卷，不应为另一卷打开导出设置")

        // Switching photos keeps the previous preview until the new one
        // renders. Aperture actions in that window must use the new photo's
        // own analysis, never copy the previous photo's onto it.
        await store.selectRoll(exportTarget.id)
        let frameIDs = exportTarget.assets.map(\.id)
        await store.selectAsset(frameIDs[0])
        try await waitUntil("画幅分析") { store.filmAnalysis != nil && !store.isRendering }
        let automatic = try requireValue(store.filmAnalysis?.effectiveAperture, "缺少自动画幅")
        store.setManualAperture(NormalizedRect(
            x: automatic.x + 0.03,
            y: automatic.y + 0.03,
            width: automatic.width - 0.06,
            height: automatic.height - 0.06
        ))
        try await waitUntil("手动画幅") { store.filmAnalysis?.isManuallyAdjusted == true && !store.isRendering }
        let preview = RenderPause()
        defer { preview.resume() }
        let switching = Task {
            await TestEngine.$beforePreview.withValue({ await preview.pause() }) { await store.selectAsset(frameIDs[1]) }
        }
        try await yieldUntil("切换照片") { store.selectedAssetID == frameIDs[1] && preview.isWaiting }
        store.restoreAutomaticAperture()
        preview.resume()
        await switching.value
        let second = try requireValue(store.asset(id: frameIDs[1]), "缺少第二张照片")
        try require(
            !second.isEdited && second.filmAnalysis?.isManuallyAdjusted != true,
            "切换照片后点“恢复自动”，不应把上一张的画幅分析写到这一张"
        )
        try require(
            store.asset(id: frameIDs[0])?.filmAnalysis?.isManuallyAdjusted == true,
            "上一张的手动画幅应保留"
        )

        // Leaving chart mode cancels a calibration; when that task winds
        // down it must not end the "calibrating" state of the next one.
        try await waitUntil("色卡前预览") {
            store.previewImage != nil && !store.isRendering && store.filmAnalysis != nil
        }
        store.showingError = nil
        store.beginColorCheckerCalibration()
        try require(store.spatialEditingMode == .colorChecker, "未进入色卡校准")
        store.applyColorCheckerCalibration()
        try require(store.isCalibratingColorChecker, "色卡校准应开始")
        store.finishSpatialEditing()
        try require(!store.isCalibratingColorChecker, "退出色卡模式应结束校准")
        store.beginColorCheckerCalibration()
        store.applyColorCheckerCalibration()
        try require(store.isCalibratingColorChecker, "第二次色卡校准应开始")
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(60)
        while store.isCalibratingColorChecker {
            try require(clock.now < deadline, "等待超时：第二次色卡校准")
            await Task.yield()
        }
        try require(
            store.spatialEditingMode != .colorChecker || store.showingError != nil,
            "被取消的旧校准不应结束新校准的进行状态"
        )
    }

    @Test func readerQueue() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("reader-queue")
        let asset = FilmAsset(url: image)
        let owner = try await openLibrary(at: folder, assets: [asset])
        defer { _ = owner.flushPendingSave() }
        let job = ExportJob(asset: asset, destinationURL: folder.appendingPathComponent("new.jpg"), recipe: .standardJPEG)
        var running = job
        running.id = UUID()
        running.status = .running
        let queue = folder.appendingPathComponent("queue.json")
        let bytes = try JSONEncoder().encode(ExportQueueDocument(jobs: [job, running]))
        try bytes.write(to: queue)
        let reader = makeStore()
        try await waitUntil("只读队列载入") { reader.previewImage != nil }
        let after = try Data(contentsOf: queue)
        try require(reader.exportJobs.count == 2 && reader.libraryLockMessage != nil && after == bytes
                    && reader.pendingExportCount == 0 && reader.activeExportJob == nil && !reader.blocksUpdateRestart,
                    "只读快照不应阻止更新、显示运行中或计入角标")
    }

    @Test func catalogCommit() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("catalog-commit")
        let manager = FileManager.default
        let presets = folder.appendingPathComponent("presets")
        try manager.createDirectory(at: presets, withIntermediateDirectories: true)
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image)], presetFolder: presets)
        let cube = folder.appendingPathComponent("loaded.cube")
        try Data(("TITLE \"Warm\"\nLUT_3D_SIZE 2\n" + String(repeating: "0.2 0.3 0.4\n", count: 8)).utf8).write(to: cube)
        store.importColorLooks(from: [cube, cube])
        try require(store.flushPendingSave(), "导入 LUT 保存失败")
        let file = folder.appendingPathComponent("looks.json")
        let bytes = try Data(contentsOf: file)
        let catalog = try JSONDecoder().decode(ColorLookDocument.self, from: bytes)
        let look = try requireValue(catalog.looks.last, "未导入 LUT")
        let first = try savedAssets(in: folder)
        try require(catalog.looks.map(\.name) == ["Warm", "Warm 2"] && first[0].adjustments.colorLookID == look.id,
                    "多文件导入应避免重名并应用最后一项")
        try store.saveDevelopmentPreset(named: "预设", adjustments: first[0].adjustments)
        let created = try savedPresets(in: presets)
        var updated = first[0].adjustments
        updated.exposure = 0.6
        try store.saveDevelopmentPreset(named: "预设", adjustments: updated)
        let overwritten = try savedPresets(in: presets)
        try require(overwritten.count == 1 && overwritten.first?.id == created.first?.id
                    && overwritten.first?.adjustments.exposure == 0.6, "同名预设覆盖失败")
        try blockWrites(to: presets.appendingPathComponent("presets.json"))
        store.showingError = nil
        store.deleteColorLook(look)
        store.flushPendingSave()
        let after = try Data(contentsOf: file)
        let photos = try savedAssets(in: folder)
        try restoreWrites(to: presets.appendingPathComponent("presets.json"))
        let preserved = try savedPresets(in: presets)
        try require(bytes == after && store.showingError != nil && store.customColorLooks == catalog.looks
                    && photos.first?.adjustments.colorLookID == look.id && preserved == overwritten,
                    "预设不可写时删除 LUT 必须恢复原目录和照片引用")
    }

    @Test func catalogUndoRollback() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("catalog-undo-rollback")
        let presets = folder.appendingPathComponent("custom")
        let looks = folder.appendingPathComponent("looks.json")
        let previous = folder.appendingPathComponent("previous.json")
        let manager = FileManager.default
        try manager.createDirectory(at: presets, withIntermediateDirectories: true)
        let look = try sampleLook()
        let settings = FilmAdjustments(colorLookID: look.id)
        let photo = FilmAsset(url: image, isConverted: true, adjustments: settings)
        let preset = DevelopmentPreset(name: "关联", adjustments: settings.reusablePresetAdjustments)
        var store: LibraryStore? = try await openLibrary(
            at: folder, assets: [photo], looks: [look], presets: [preset], presetFolder: presets
        )
        let undo = StudioUndoHistory()
        store?.undoManager = undo
        step(undo) { store?.deleteColorLook(look) }
        try require(store?.flushPendingSave() == true, "首次删除 LUT 保存失败")
        let empty = try JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: looks))
        try require(empty.looks.isEmpty, "首次删除未生效")
        try manager.moveItem(at: looks, to: previous)
        try manager.createDirectory(at: looks, withIntermediateDirectories: false)
        undo.undo()
        try require(store?.flushPendingSave() == false && store?.customColorLooks == [look], "未触发撤销补写")
        try manager.removeItem(at: looks)
        try manager.moveItem(at: previous, to: looks)
        try blockWrites(to: presets.appendingPathComponent("presets.json"))
        store?.showingError = nil
        step(undo) { store?.deleteColorLook(look) }
        try require(store?.showingError?.contains("预设保存失败") == true && store?.flushPendingSave() == true,
                    "预设写入应失败，LUT 应恢复")
        try restoreWrites(to: presets.appendingPathComponent("presets.json"))
        try await closeForRestart(&store)
        let reopened = makeStore()
        try await waitUntil("回滚后重新打开图库") { reopened.selectedAssetID == photo.id }
        let saved = try JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: looks))
        let assets = try savedAssets(in: folder)
        let references = try savedPresets(in: presets)
        try require(saved.looks == [look] && reopened.customColorLooks == [look]
                    && assets.first?.adjustments.colorLookID == look.id && references.first?.adjustments.colorLookID == look.id
                    && reopened.selectedAsset?.adjustments.colorLookID == look.id
                    && reopened.customDevelopmentPresets.first?.adjustments.colorLookID == look.id,
                    "撤销补写失败后再次删除回滚，重开图库不能丢失 LUT 或留下悬空引用")
    }

    private func checkBackupIdentity(root: URL, custom: Bool) throws {
        let folder = root.appendingPathComponent(custom ? "custom-backup" : "future-backup")
        let library = folder.appendingPathComponent(custom ? "archive.json" : "library.json")
        let writer = LibraryWriter(url: library)
        let backup = folder.appendingPathComponent(custom ? "archive.backup.json" : "library.backup.json")
        let manager = FileManager.default
        if !custom {
            try Data("future".utf8).write(to: backup)
            try manager.setAttributes([.modificationDate: Date.now.addingTimeInterval(86_400)], ofItemAtPath: backup.path)
            writer.backupStatus.refresh()
        }
        let date = writer.backupStatus.date
        try writer.writeAndWait(.init(generation: 1, rolls: [FilmRoll(name: "本卷")], allowsBackup: true)).get()
        let contents = try Data(contentsOf: library)
        let copy = try? Data(contentsOf: backup)
        try require(copy == contents && date == nil
                    && (!custom || !manager.fileExists(atPath: folder.appendingPathComponent("library.backup.json").path)),
                    "备份未随图库命名或未来日期阻止了刷新")
    }

    @Test func backupIdentity() throws {
        try checkBackupIdentity(root: root, custom: false)
        try checkBackupIdentity(root: root, custom: true)
    }

    private func taggedScan(
        to url: URL, timestamp: Date? = nil, aperture: Double? = nil, camera: String? = nil
    ) async throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var tags = ImageMetadata(pixelWidth: 96, pixelHeight: 64)
        tags.capturedAt = timestamp
        tags.apertureFNumber = aperture
        if let camera { tags.camera = camera }
        var bytes = Data("scan".utf8)
        if timestamp != nil { bytes.append(1) }
        if aperture != nil { bytes.append(2) }
        if let camera { bytes.append(contentsOf: camera.utf8) }
        try bytes.write(to: url)
        await pipeline.record(tags, for: url)
        return url
    }

    @Test func relinkKeepsOriginalsApart() async throws {
        let old = root.appendingPathComponent("relink-old", isDirectory: true)
        let new = root.appendingPathComponent("relink-new", isDirectory: true)
        for folder in ["a", "b", "x", "y"] {
            let directory = new.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            _ = try writeSampleNegative(to: directory.appendingPathComponent("DSC_0001.png"))
        }
        let first = FilmAsset(url: old.appendingPathComponent("a/DSC_0001.png"))
        let second = FilmAsset(url: old.appendingPathComponent("b/DSC_0001.png"))
        let duplicate = FilmAsset(url: old.appendingPathComponent("b/DSC_0001.png"))
        var frame = FilmAsset(url: second.url)
        frame.sourceCrop = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        frame.sourceAssetID = second.id
        frame.sourceFrameIndex = 1
        let assets = [first, second, duplicate, frame]

        let onlyB = [new.appendingPathComponent("b/DSC_0001.png")]
        var result = await pipeline.relinkedSources(for: assets, among: onlyB).matches.mapValues(\.url)
        try require(result[second.id] == onlyB[0], "同名原片应优先匹配原来所在的子文件夹")
        try require(result[first.id] == nil, "文件不够时，另一张同名原片应保持离线，而不是指向别人的文件")
        try require(result[duplicate.id] == onlyB[0], "原本指向同一文件的记录应继续共用")
        try require(result[frame.id] == onlyB[0], "虚拟画格应跟随它的长条原片")

        let both = [new.appendingPathComponent("b/DSC_0001.png"), new.appendingPathComponent("a/DSC_0001.png")]
        result = await pipeline.relinkedSources(for: assets, among: both).matches.mapValues(\.url)
        try require(
            result[first.id] == both[1] && result[second.id] == both[0],
            "两个子文件夹的同名原片应各自匹配到自己的文件夹"
        )

        // Frames whose strip record is gone stand for a file of their own:
        // the file from b goes to them, not to the original from a.
        var orphan = FilmAsset(url: old.appendingPathComponent("b/DSC_0001.png"))
        orphan.sourceCrop = NormalizedRect(x: 0.5, y: 0, width: 0.5, height: 1)
        orphan.sourceAssetID = UUID()
        orphan.sourceFrameIndex = 2
        result = await pipeline.relinkedSources(for: [first, orphan], among: onlyB).matches.mapValues(\.url)
        try require(
            result[orphan.id] == onlyB[0] && result[first.id] == nil,
            "长条记录已不在本卷的虚拟画格应按自己的原片参与配对"
        )

        // Without the folder hierarchy, even a one-to-one assignment would be a guess.
        let flat = [new.appendingPathComponent("x/DSC_0001.png"), new.appendingPathComponent("y/DSC_0001.png")]
        result = await pipeline.relinkedSources(for: assets, among: flat).matches.mapValues(\.url)
        try require(
            result.isEmpty, "层级丢失后不能按顺序猜测同名原片"
        )
        let single = await pipeline.relinkedSources(for: [first, second], among: [flat[0]])
        try require(single.matches.isEmpty && single.ambiguous == 2, "同一候选被同分认领时也不可猜测")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let raw = try writeSampleNegative(to: old.appendingPathComponent("photo.dng"))
        let renamed = try writeSampleNegative(to: new.appendingPathComponent("photo.dng"))
        await pipeline.record(ImageMetadata(pixelWidth: 96, pixelHeight: 64, sourceOrientation: 6), for: raw)
        await pipeline.record(ImageMetadata(pixelWidth: 96, pixelHeight: 64, sourceOrientation: 3), for: renamed)
        let rawAssets = await pipeline.importSources([raw])
        let rawResult = await pipeline.relinkedSources(for: rawAssets, among: [renamed])
        try require(rawResult.matches.isEmpty && rawResult.mismatched == 1, "相同尺寸的 RAW 方向标记不符应跳过")

        let originals = try ["changed", "duplicate", "wrong", "unreadable"].map {
            try writeSampleNegative(to: old.appendingPathComponent("\($0).png"))
        }
        let manager = FileManager.default
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_600_000_000)],
                                  ofItemAtPath: originals[0].path)
        var imported = await pipeline.importSources(originals)
        imported[0].isConverted = true
        imported[0].adjustments.negativeConversionMethod = .adaptiveLegacy
        imported[0].adjustments.neutralWhiteBalance = NeutralWhiteBalance(
            point: .center, sampledColor: RGBValue(red: 0.4, green: 0.3, blue: 0.2),
            gains: RGBValue(red: 0.9, green: 1, blue: 1.1)
        )
        imported[0].filmAnalysis = .fallback
        imported[0].filmAnalysis?.setManualAperture(NormalizedRect(x: 0.12, y: 0.12, width: 0.76, height: 0.76))
        let replacement = try writeSampleNegative(to: new.appendingPathComponent("x/changed.png"), shadeOffset: 25)
        _ = try writeSampleNegative(to: new.appendingPathComponent("y/changed.png"), width: 192)
        try manager.copyItem(at: originals[1], to: new.appendingPathComponent("x/duplicate.png"))
        try manager.copyItem(at: originals[1], to: new.appendingPathComponent("y/duplicate.png"))
        _ = try writeSampleNegative(to: new.appendingPathComponent("wrong.png"), height: 128)
        try Data("broken".utf8).write(to: new.appendingPathComponent("unreadable.png"))
        await pipeline.record(ImageMetadata(pixelWidth: 192, pixelHeight: 64), for: new.appendingPathComponent("y/changed.png"))
        await pipeline.record(ImageMetadata(pixelWidth: 96, pixelHeight: 128), for: new.appendingPathComponent("wrong.png"))
        await pipeline.record(ImageMetadata(), for: new.appendingPathComponent("unreadable.png"))
        try manager.removeItem(at: old)

        let folder = root.appendingPathComponent("relink-library")
        let store = try await openLibrary(at: folder, assets: imported)
        let saved = try savedAssets(in: folder)
        try require(saved[0].originalFileInfo?.width == 96 && saved[0].originalFileInfo?.height == 64,
                    "应保存整张原片尺寸")
        let rollID = try requireValue(store.selectedRollID, "未选中重定位胶卷")
        await store.relinkRoll(rollID, to: new)
        try require(store.statusMessage == "已重新定位 1 张，同名无法确定 1 张，信息不符跳过 1 张，无法核对 1 张",
                    "重定位分类计数不符：\(store.statusMessage)")
        try require(store.flushPendingSave(), "重定位未保存")
        let after = try savedAssets(in: folder)
        try require(after[0].url == replacement && after.dropFirst().map(\.url) == Array(originals.dropFirst()),
                    "只应更新能唯一核对的原片")
        try require(after[0].adjustments == imported[0].adjustments, "换源后应保留取样")
        try require(after[0].originalFileInfo != saved[0].originalFileInfo, "更换后没有保存核对信息")
    }

    @Test func relinkRanking() async throws {
        let folder = root.appendingPathComponent("evidence")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        let stamp = Date(timeIntervalSince1970: 1_700_000_000)
        var assets: [FilmAsset] = []
        var expected: [URL] = []
        for name in ["time", "length", "tie", "camera"] {
            let filename = "\(name).tiff"
            let original = folder.appendingPathComponent("missing/\(filename)")
            let a = try await taggedScan(to: scans.appendingPathComponent("a/\(filename)"),
                                   timestamp: name == "time" ? stamp : nil, aperture: name == "length" ? 8 : nil,
                                   camera: name == "camera" ? "JNL" : nil)
            let b = try await taggedScan(to: scans.appendingPathComponent("b/\(filename)"))
            let tags = await pipeline.metadata(for: a)
            let info = try requireValue(OriginalFileInfo(url: b, metadata: tags), "没有原片尺寸")
            let same = info.byteCount == OriginalFileInfo(url: a, metadata: tags)?.byteCount
            try require(same == (name == "tie") && (tags.capturedAt != nil) == (name == "time"), "候选证据设置错误")
            var asset = FilmAsset(url: original, capturedAt: tags.capturedAt, originalFileInfo: info)
            if name == "camera" {
                asset.filmAnalysis = .fallback
                asset.filmAnalysis?.densityStatistics = DensityStatistics(
                    filmBaseLinear: .init(red: 0.8, green: 0.6, blue: 0.4),
                    maximumDensityLinear: .init(red: 0.1, green: 0.1, blue: 0.1),
                    apertureSampleCount: 100, filmBaseSampleCount: 40, scanSession: tags.densityScanSession
                )
                try require(tags.densityScanSession?.camera != nil, "未写入相机信息")
            }
            assets.append(asset)
            expected.append(name == "tie" ? original : name == "length" ? b : a)
        }
        let store = try await openLibrary(at: folder, assets: assets)
        await store.relinkRoll(store.rolls[0].id, to: scans)
        try require(store.flushPendingSave(), "匹配结果未保存")
        let saved = try savedAssets(in: folder)
        try require(saved.map(\.url) == expected && store.statusMessage.contains("同名无法确定 1 张"),
                    "明确时间、相机匹配应优先于长度，无时间时比较长度，同分保持离线：\(saved.map { $0.url.deletingLastPathComponent().lastPathComponent })")
    }

    @Test func relinkCompetition() async throws {
        let folder = root.appendingPathComponent("competition")
        let old = folder.appendingPathComponent("old")
        let scans = folder.appendingPathComponent("new", isDirectory: true)
        var assets: [FilmAsset] = []
        var expected: [URL] = []
        for name in ["one-camera", "both-cameras", "tie", "one-time", "one-size"] {
            let filename = "\(name).tiff"
            let tied = name == "tie" || name == "one-size"
            let stamp = name == "one-time" ? Date(timeIntervalSince1970: 1_700_000_000) : nil
            let a = try await taggedScan(to: old.appendingPathComponent("a/\(filename)"),
                                   timestamp: stamp, aperture: tied ? nil : 8, camera: "JNL")
            let b = try await taggedScan(to: old.appendingPathComponent("b/\(filename)"),
                                   camera: name == "both-cameras" ? "ABC" : "JNL")
            let candidate = try await taggedScan(to: scans.appendingPathComponent((tied ? "c/" : "b/") + filename),
                                           timestamp: stamp, camera: "JNL")
            let tags = await pipeline.metadata(for: candidate)
            let info = try requireValue(OriginalFileInfo(url: candidate, metadata: tags), "未读取候选文件")
            var pair = await pipeline.importSources([a, b])
            try require(pair.count == 2 && pair[0].url == a && pair[1].url == b, "导入同名原片失败")
            if name == "one-camera" {
                try require(pair[0].originalFileInfo?.byteCount != info.byteCount
                            && pair[1].originalFileInfo?.byteCount == info.byteCount, "未构造长度差异")
            }
            if name == "one-size" { pair[0].originalFileInfo = nil }
            if name == "one-camera" || name == "both-cameras" || name == "tie" {
                for index in (name == "both-cameras" ? [0, 1] : [0]) {
                    let analysis = try await pipeline.densityAnalysis(for: pair[index], flatFieldProfile: nil, maxDimension: 96)
                    try require(analysis.densityStatistics?.scanSession?.camera != nil, "缺少相机分析记录")
                    pair[index].filmAnalysis = analysis
                }
            }
            assets += pair
            if tied {
                expected += [a, b]
            } else if name == "both-cameras" {
                expected += [candidate, b]
            } else {
                expected += [a, candidate]
            }
        }
        try FileManager.default.removeItem(at: old)
        let store = try await openLibrary(at: folder, assets: assets)
        await store.relinkRoll(store.rolls[0].id, to: scans)
        try require(store.flushPendingSave(), "争用结果未保存")
        let saved = try savedAssets(in: folder)
        let mismatches = zip(saved.map(\.url), expected).filter { $0 != $1 }.map { $0.0.lastPathComponent }
        try require(saved.count == assets.count && mismatches.isEmpty, "同名竞争归属错误：\(mismatches)")
    }

    @Test func flatFieldRelink() async throws {
        let folder = root.appendingPathComponent("flat-relink")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        let wrong = try await taggedScan(to: scans.appendingPathComponent("bad.tiff"), aperture: 4)
        let good = try await taggedScan(to: scans.appendingPathComponent("good.tiff"), aperture: 8)
        let missing = try await taggedScan(to: scans.appendingPathComponent("unknown.tiff"))
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: Array(repeating: 0.3, count: 96 * 64 * 4), width: 96, height: 64, sourceFilename: "light.tiff",
            sourcePixelWidth: 96, sourcePixelHeight: 64, captureSignature: .init(apertureFNumber: 8)
        )
        let assets = [wrong, good, missing].map { FilmAsset(url: folder.appendingPathComponent("offline/\($0.lastPathComponent)")) }
        let roll = FilmRoll(name: "平场", flatFieldProfile: profile, assets: assets)
        let library = folder.appendingPathComponent("library.json")
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: folder, library: library)
        let store = makeStore()
        try await waitUntil("平场图库载入") { store.selectedAssetID != nil }
        await store.relinkRoll(roll.id, to: scans)
        try require(store.flushPendingSave(), "平场重新定位保存失败")
        let saved = try savedAssets(in: folder)
        try require(saved.map(\.url) == [assets[0].url, good, missing] && store.isSourceMissing(saved[0])
                    && store.statusMessage.contains("平场不兼容 1 张"), "光圈不同应拒绝，兼容或签名缺失应沿用导入规则：\(store.statusMessage)")
    }

    @Test func queuedDensityRelink() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let folder = root.appendingPathComponent("queued-density")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = try writeSampleNegative(to: folder.appendingPathComponent("old.png"), width: 128)
        await pipeline.record(ImageMetadata(pixelWidth: 128, pixelHeight: 64), for: old)
        let sources = await pipeline.importSources([old, image])
        let base = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
        var border = FilmAsset(url: image, isConverted: true, filmAnalysis: .fallback)
        border.adjustments.negativeConversionMethod = .densityV1
        border.filmAnalysis?.densityStatistics = DensityStatistics(
            filmBaseLinear: base, maximumDensityLinear: .init(red: 0.02, green: 0.01, blue: 0.01),
            apertureSampleCount: 1000, filmBaseSampleCount: 400, filmBaseSource: .filmBorder,
            apertureHighlightLinear: .init(red: 0.3, green: 0.2, blue: 0.1)
        )
        let second = FilmAsset(url: image, isConverted: true, adjustments: border.adjustments, filmAnalysis: border.filmAnalysis)
        let queued = FilmAsset(
            url: old, isConverted: true, adjustments: border.adjustments, filmAnalysis: border.filmAnalysis,
            originalFileInfo: sources[0].originalFileInfo
        )
        var current = queued
        current.relink(to: image, info: sources[1].originalFileInfo)
        try require(current.filmAnalysis == nil, "换源应丢弃旧片边分析")
        // The library has measured the replacement and found no border.
        current.filmAnalysis = border.filmAnalysis
        current.filmAnalysis?.densityStatistics?.filmBaseSource = .frameHighlight
        current.filmAnalysis?.densityStatistics?.maximumDensityBaseLinear = base
        try FileManager.default.removeItem(at: old)
        let job = ExportJob(asset: queued, destinationURL: folder.appendingPathComponent("result.jpg"), recipe: .standardJPEG)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: folder.appendingPathComponent("queue.json"))
        let store = try await openLibrary(at: folder, assets: [border, second, current])
        try await waitUntil("换源后密度参考导出") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "没有导出记录")
        try require(saved.status == .completed && saved.asset.url == image && saved.asset.filmAnalysis == nil
                    && saved.rollDensityReference?.filmBaseLinear == base && saved.rollDensityReference?.contributingFrameCount == 2,
                    "队列先用了旧片边分析，未采用新原片的同卷片基：\(String(describing: saved.rollDensityReference))")
    }

    @Test func inspectorAndCommandCatalogues() async throws {
        let frame = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("film.png")))
        let store = try await openLibrary(at: root, assets: [frame])
        let controls = store.adjustmentControls
        #expect(Set(controls.map(\.id)) == Set(AdjustmentControlSpec.ID.allCases))
        #expect(Set(controls.map(\.titleKey)).count == controls.count)
        for control in controls where control.kind == .slider {
            let range = try #require(control.range)
            #expect(range.lowerBound < range.upperBound)
            #expect(control.format != .none)
            if let value = control.defaultValue {
                #expect(range.contains(value))
                #expect(!control.isModified(value))
                #expect(!control.format.display(value).isEmpty)
            }
        }
        #expect(!store.control(.spotRadius).isEnabled(in: store))
        #expect(!store.control(.localExposure).isEnabled(in: store))
        let exposure = store.control(.exposure)
        #expect(exposure.keyPath == \FilmAdjustments.exposure)
        let history = StudioUndoHistory()
        store.undoManager = history
        exposure.set(0.25, in: store)
        exposure.set(0.5, in: store)
        exposure.set(8, in: store)
        exposure.set(.nan, in: store)
        #expect(store.selectedAsset?.adjustments.exposure == exposure.sliderRange.upperBound)
        // No explicit undo group. The store coalesces the slider registrations.
        #expect(store.perform(.undo))
        #expect(store.selectedAsset?.adjustments.exposure == exposure.defaultValue)
        #expect(!history.canUndo)
        #expect(store.perform(.redo))
        exposure.reset(in: store)
        #expect(store.selectedAsset?.adjustments.exposure == exposure.defaultValue)

        let entries = store.commands
        #expect(Set(entries.map(\.id)).count == entries.count)
        // The bridge consumes this same table, including actions that only
        // appear once the user has created a custom template.
        let localization = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Support/Localization")
        let keys = Set((entries + [.deleteTemplate(UUID())]).map(\.titleKey) + controls.map(\.titleKey))
        for language in ["zh-Hans", "en"] {
            let url = localization.appendingPathComponent("\(language).lproj/Localizable.strings")
            let contents = try String(contentsOf: url, encoding: .utf8)
            for key in keys {
                #expect(contents.contains("\"\(key)\" = "), "缺少 \(language) 标题 \(key)")
            }
        }
        for command in entries {
            #expect(!store.title(for: command).isEmpty)
            #expect(!command.titleKey.isEmpty)
        }
        for spec in ShortcutSpec.menu + ShortcutSpec.workspace {
            #expect(entries.contains(spec.command))
        }
        #expect(!store.perform(.rate(-1)))
        #expect(!store.perform(.applyPreset(UUID())))
        #expect(!store.perform(.favorite, source: .photo(UUID())))
        #expect(!store.perform(.paste))
        #expect(store.perform(.chooseStock(StudioOptions.filmStocks[0].id)))
        #expect(store.selectedFilmStockProfile == StudioOptions.filmStocks[0])
        #expect(store.perform(.chooseStock(nil)))
        #expect(store.selectedFilmStockProfile == nil)
    }

    @Test func keyboardRoutingAndSemanticConfirmations() async throws {
        let frames = try (1...3).map {
            FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("film-\($0).png")))
        }
        let store = try await openLibrary(at: root, assets: frames)
        let platform = try #require(store.platform as? TestPlatform)
        platform.defaults.set(true, forKey: AutoAdvance.defaultsKey)
        #expect(!store.routeShortcut("4", editingText: true))
        #expect(!store.routeShortcut("p", sheet: true))
        #expect(!store.routeShortcut("right", adjustable: true))
        #expect(!store.routeShortcut("q", modifiers: .command))
        #expect(!store.routeShortcut("x"))
        #expect(store.routeShortcut("4", repeating: true))
        #expect(store.selectedAsset?.rating == 0)
        #expect(store.routeShortcut("4"))
        try await waitUntil("标记后自动前进") { store.selectedAssetID == frames[1].id }
        #expect(store.asset(id: frames[0].id)?.rating == 4)
        #expect(store.routeShortcut("right", modifiers: .shift))
        try await waitUntil("键盘扩选") { store.selectedAssetCount == 2 }
        #expect(store.routeShortcut("6"))
        #expect(store.selectedAssets.allSatisfy { $0.colorLabel == FilmColorLabel.red.rawValue })
        #expect(store.perform(.favorite, source: .photo(frames[0].id)))
        #expect(store.selectedAssetIDs == [frames[0].id])
        #expect(store.selectedAsset?.isFavorite == true)
        #expect(store.perform(.reveal))
        #expect(platform.revealed == frames[0].url)
        #expect(store.routeShortcut("delete", repeating: true))
        #expect(store.trashCount == 0)
        #expect(store.routeShortcut("delete"))
        try await waitUntil("键盘回收") { store.trashCount == 1 }
        platform.answers = [nil, ""]
        #expect(store.perform(.emptyTrash))
        #expect(store.trashCount == 1)
        #expect(store.perform(.emptyTrash))
        #expect(store.trashCount == 0)
        #expect(platform.prompts == [.emptyTrash, .emptyTrash])
        #expect(FileManager.default.fileExists(atPath: frames[0].url.path))
    }

    @Test func previewInputUsesDisplayedCoordinates() async throws {
        var frame = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("pointer.png")))
        frame.isConverted = true
        frame.adjustments.preserveSprockets = true
        frame.adjustments.rotationQuarterTurns = 1
        let store = try await openLibrary(at: root, assets: [frame])
        try await waitUntil("旋转预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        let canvas = CGSize(width: 600, height: 900)
        let mapper = store.previewCoordinateMapper
        let point = mapper.sourcePoint(forDisplayPoint: NormalizedPoint(x: 0.25, y: 0.5))
        store.beginNeutralWhiteBalanceSampling()
        store.handlePreviewTap(CGPoint(x: 150, y: 450), canvas: canvas)
        try await waitUntil("白平衡取样") { store.selectedAsset?.adjustments.neutralWhiteBalance != nil }
        #expect(store.selectedAsset?.adjustments.neutralWhiteBalance?.point == point)

        store.addRadialLocalAdjustment()
        let mask = try #require(store.selectedLocalAdjustment?.mask)
        let center = mapper.displayPoint(forSourcePoint: mask.center)
        let from = CGPoint(x: center.x * canvas.width, y: center.y * canvas.height)
        store.dragLocalMask(mask, startLocation: from, location: CGPoint(x: from.x + 60, y: from.y),
                            translation: CGSize(width: 60, height: 0), canvas: canvas)
        let moved = try #require(store.selectedLocalAdjustment?.mask)
        let display = mapper.displayPoint(forSourcePoint: moved.center)
        #expect(abs(display.x - center.x - 0.1) < 1e-6 && abs(display.y - center.y) < 1e-6)
        let radii = mapper.displayRadii(forSourceRadii: .init(x: moved.radiusX, y: moved.radiusY), at: moved.center)
        let handle = CGPoint(x: (display.x + radii.x) * canvas.width, y: (display.y + radii.y) * canvas.height)
        store.dragLocalMask(moved, startLocation: handle, location: CGPoint(x: handle.x - 30, y: handle.y),
                            translation: CGSize(width: -30, height: 0), canvas: canvas)
        let resized = try #require(store.selectedLocalAdjustment?.mask)
        #expect(resized.center == moved.center)
        #expect(resized.radiusX < moved.radiusX || resized.radiusY < moved.radiusY)

        store.beginManualApertureEditing()
        try await waitUntil("画幅边界") { store.analysisGuideRect != nil }
        let original = try #require(store.analysisGuideRect)
        store.dragAperture(.left, from: original, translation: CGSize(width: 0, height: 0), canvas: canvas)
        #expect(store.filmAnalysis?.isManuallyAdjusted == false)
        store.dragAperture(.left, from: original, translation: CGSize(width: 30, height: 0), canvas: canvas)
        let changed = try #require(store.analysisGuideRect)
        #expect(abs(changed.x - original.x - 0.05) < 1e-6)
        #expect(abs(changed.width - original.width + 0.05) < 1e-6)
        #expect(store.filmAnalysis?.isManuallyAdjusted == true)
    }

    /// Every side and corner moves what one sees under the pointer, and
    /// nothing else, however the photo is turned. The sliders agree.
    @Test func frameEdgesFollowTheHandOnTurnedPhotos() async throws {
        let ways = [(0, false), (1, false), (2, false), (3, false), (0, true), (1, true), (3, true)]
        let frames = try ways.enumerated().map { index, way in
            var frame = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("turned-\(index).png")))
            frame.isConverted = true
            frame.adjustments.preserveSprockets = true
            frame.adjustments.rotationQuarterTurns = way.0
            frame.adjustments.isHorizontallyFlipped = way.1
            return frame
        }
        let store = try await openLibrary(at: root, assets: frames)
        let canvas = CGSize(width: 600, height: 900)
        let inner = NormalizedRect(x: 0.2, y: 0.1, width: 0.5, height: 0.6)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }
        for (frame, way) in zip(frames, ways) {
            await store.selectAsset(frame.id)
            try await waitUntil("预览 \(way)") { store.previewShowsSelectedPhoto && !store.isRendering && store.filmAnalysis != nil }
            store.beginManualApertureEditing()
            try await waitUntil("画幅边界 \(way)") { store.analysisGuideRect != nil }
            for handle in CropHandle.allCases {
                store.dragAperture(handle, from: inner, translation: CGSize(width: 30, height: 45), canvas: canvas)
                let shown = try #require(store.analysisGuideRect)
                let insets = try #require(store.shownApertureInsets)
                func moved(_ edge: FilmApertureEdge, _ value: Double) -> Double { value + (handle.edges.contains(edge) ? 0.05 : 0) }
                let left = moved(.left, 0.2), top = moved(.top, 0.1), right = moved(.right, 0.7), bottom = moved(.bottom, 0.7)
                #expect(near(shown.x, left) && near(shown.maxX, right), "\(handle) \(way)")
                #expect(near(shown.y, top) && near(shown.maxY, bottom), "\(handle) \(way)")
                #expect(near(insets.left, left) && near(insets.right, 1 - right), "\(handle) \(way)")
                #expect(near(insets.top, top) && near(insets.bottom, 1 - bottom), "\(handle) \(way)")
            }
            let before = try #require(store.analysisGuideRect)
            store.control(.insetTop).set(0.3, in: store)
            let after = try #require(store.analysisGuideRect)
            #expect(near(after.y, 0.3) && near(after.maxY, before.maxY) && near(after.x, before.x) && near(after.width, before.width))
            store.finishManualApertureEditing()
        }
        for handle in CropHandle.allCases {
            let at = handle.unitPosition
            let point = CGPoint(x: (0.2 + 0.5 * at.x) * 600, y: (0.1 + 0.6 * at.y) * 900)
            #expect(store.apertureHandle(at: point, guide: inner, canvas: canvas) == handle)
        }
        // Along the whole side, at the same reach on screen when zoomed in.
        let side = CGPoint(x: 126, y: 200)
        #expect(store.apertureHandle(at: side, guide: inner, canvas: canvas) == .left)
        #expect(store.apertureHandle(at: side, guide: inner, canvas: canvas, zoom: 4) == nil)
        #expect(store.apertureHandle(at: CGPoint(x: 250, y: 400), guide: inner, canvas: canvas) == nil)
    }

    @Test func healingHitPriorityAndStrokeThresholds() async throws {
        let frame = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("brush.png")))
        let store = try await openLibrary(at: root, assets: [frame])
        let geometry = HealCanvas(canvas: CGSize(width: 600, height: 400), zoom: 2, mapper: store.previewCoordinateMapper)
        let start = NormalizedPoint(x: 0.2, y: 0.3)
        let end = NormalizedPoint(x: 0.5, y: 0.3)
        let spot = HealSpot(points: [start, end], source: end)
        let shape = geometry.shape(for: spot)
        let first = try #require(shape.path.first)
        let last = try #require(shape.path.last)
        let middle = CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
        if case .source(let id, _) = geometry.hitTest(last, shapes: [shape], selectedID: spot.id) {
            #expect(id == spot.id)
        } else { Issue.record("所选取样圈应优先于目标路径") }
        if case .target(let id, _) = geometry.hitTest(middle, shapes: [shape], selectedID: nil) {
            #expect(id == spot.id)
        } else { Issue.record("线段中点应命中目标") }
        if case .brush = geometry.hitTest(CGPoint(x: 20, y: 10), shapes: [shape], selectedID: nil) {
            var stroke = [first]
            let zero = CGSize(width: 0, height: 0)
            geometry.update(.brush, location: CGPoint(x: first.x + 2, y: first.y),
                            translation: zero, brush: 10, stroke: &stroke, in: store)
            #expect(stroke.count == 1)
            geometry.update(.brush, location: CGPoint(x: first.x + 4, y: first.y),
                            translation: zero, brush: 10, stroke: &stroke, in: store)
            #expect(stroke.count == 2)
            #expect(geometry.sourceStroke(stroke, brush: 10).count == 1)
            geometry.update(.brush, location: last, translation: zero, brush: 10, stroke: &stroke, in: store)
            let points = geometry.sourceStroke(stroke, brush: 10)
            #expect(points.count == 3)
            let anchor = try #require(points.first)
            #expect(abs(anchor.x - start.x) < 1e-6 && abs(anchor.y - start.y) < 1e-6)
        } else { Issue.record("空白位置应开始笔刷") }
    }

    @Test func stripEditorAndCropHandles() async throws {
        let frame = FilmAsset(url: try writeSampleNegative(to: root.appendingPathComponent("strip.png")))
        let store = try await openLibrary(at: root, assets: [frame])
        #expect(store.perform(.split))
        try await waitUntil("长条分析") { store.filmStripSplitDraft != nil }
        let draft = try #require(store.filmStripSplitDraft)
        let state = FilmStripSplitState(draft: draft)
        #expect(state.mode == .automatic && state.frames.count == 4)
        state.setFrameCount(70)
        #expect(state.frameCount == StudioOptions.stripCounts.upperBound)
        let template = try #require(store.allFilmStripTemplates.first)
        #expect(store.perform(.applyTemplate(template.id), stripState: state))
        #expect(state.activeTemplateID == template.id && state.canCommit)
        state.moveSelectedEdge(.right, to: 0.99)
        #expect(state.activeTemplateID == nil && state.canCommit)
        state.selectMode(.automatic, draft: draft)
        #expect(state.frames.count == 4)
        let origin = CGPoint(x: 10, y: 20)
        let size = CGSize(width: 200, height: 120)
        let crop = NormalizedRect(x: 0.1, y: 0.25, width: 0.75, height: 0.5)
        let box = FilmStripSplitState.displayRect(crop, imageSize: size, origin: origin)
        #expect(FilmStripFrameEdge.top.position(at: box.origin, imageSize: size, origin: origin) == 0.75)
        #expect(FilmStripFrameEdge.left.position(at: box.origin, imageSize: size, origin: origin) == crop.x)
        #expect(state.commitTitle(for: draft) == "创建 4 个画格")
        let rect = studioRect(x: 10, y: 20, width: 200, height: 120)
        #expect(store.cropHandle(at: CGPoint(x: 9, y: 56), rect: rect) == .left)
        #expect(store.cropHandle(at: CGPoint(x: 110, y: 80), rect: rect) == nil)
        #expect(store.cropHandle(at: CGPoint(x: 10, y: 20), rect: rect)?.isCorner == true)
        // Corner reach includes a four-point priority adjustment. Keep
        // fractional pointer coordinates on either side of its boundary.
        #expect(store.cropHandle(at: CGPoint(x: -10, y: 20), rect: rect)?.isCorner == true)
        #expect(store.cropHandle(at: CGPoint(x: -10.125, y: 20), rect: rect) == nil)
    }

    @Test func exportOptionsAndNaming() {
        var recipe = ExportRecipe.archivalTIFF
        #expect(recipe.allowsDepthSelection && !recipe.usesJPEGQuality)
        recipe.format = .jpeg
        recipe.applyFormatConstraints()
        #expect(recipe.bitDepth == .eight && recipe.usesJPEGQuality)
        recipe.editableTemplate = ""
        #expect(recipe.filenameTemplate == nil)
        recipe.appendToken("roll")
        recipe.appendToken("seq")
        recipe.appendToken("invalid")
        #expect(recipe.editableTemplate == "{roll}-{seq}")
        recipe.editableTemplate += "_"
        recipe.appendToken("name")
        #expect(recipe.editableTemplate == "{roll}-{seq}_{name}")
    }

    private func checkLostWriter(root: URL, image: URL, moveFolder: Bool) async throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent(moveFolder ? "move-library" : "replace-lock")
        let library = folder.appendingPathComponent("library.json")
        let lock = library.appendingPathExtension("lock")
        let moved = root.appendingPathComponent("moved-library")
        let owner = try await openLibrary(at: folder, assets: [FilmAsset(url: image)])
        try await waitUntil("等待首个预览") { owner.previewImage != nil && !owner.isRendering }
        owner.setRating(1)
        try require(owner.flushPendingSave(), "初次保存失败")
        let original = try Data(contentsOf: library)
        try manager.removeItem(at: folder.appendingPathComponent("library.backup.json"))
        let changed = ChangeFlag()
        withObservationTracking { _ = owner.isLibraryWriteProtected } onChange: { changed.fired = true }
        if moveFolder {
            #if os(Windows)
            // NTFS prevents moving the folder while the lock is open in it.
            try manager.moveItem(at: lock, to: root.appendingPathComponent("moved.lock"))
            #endif
            try manager.moveItem(at: folder, to: moved)
        } else {
            try manager.moveItem(at: lock, to: folder.appendingPathComponent("old.lock"))
            try Data().write(to: lock)
        }
        owner.setRating(2)
        owner.exportRecipe = .archivalTIFF
        owner.flushPendingSave()
        let oldFolder = moveFolder ? moved : folder
        let unchanged = try Data(contentsOf: oldFolder.appendingPathComponent("library.json"))
        try require(unchanged == original && (!moveFolder || !manager.fileExists(atPath: folder.path))
                    && !manager.fileExists(atPath: oldFolder.appendingPathComponent("library.backup.json").path)
                    && !manager.fileExists(atPath: oldFolder.appendingPathComponent("queue.json").path),
                    "丢锁后改写了图库、备份、队列或重建了目录")
        try await waitUntil("只读横幅刷新") { changed.fired && owner.libraryLockMessage != nil }
        if moveFolder {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try original.write(to: library)
        }
        let next = makeStore()
        try await waitUntil("替换后重新打开") { next.selectedAssetID != nil }
        next.setRating(4)
        try require(!next.isLibraryWriteProtected && next.flushPendingSave(), "新实例不能保存")
        let current = try Data(contentsOf: library)
        let written = try savedAssets(in: folder)
        owner.setRating(5)
        try owner.saveFilmStripTemplate(
            named: "旧窗口", axis: .horizontal, frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        )
        owner.flushPendingSave()
        let final = try Data(contentsOf: library)
        try require(written.first?.rating == 4 && final == current && owner.hasUnsavedReadOnlyChanges
                    && !manager.fileExists(atPath: folder.appendingPathComponent("templates.json").path),
                    "旧实例覆盖了新窗口")
    }

    @Test func losingWriterLockCancelsRunningExport() async throws {
        let folder = root.appendingPathComponent("lost-export-lock")
        let manager = FileManager.default
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image, isConverted: true)])
        try await waitUntil("导出前载入") { store.previewImage != nil }
        let queue = folder.appendingPathComponent("queue.json")
        let lock = folder.appendingPathComponent("library.json.lock")
        let gate = RenderPause()
        defer { gate.resume() }
        store.exportDestinationFolder = folder
        store.exportSelection()
        TestEngine.$beforeExport.withValue({ await gate.pause() }) {
            store.enqueueExportDraft()
        }
        store.exportSelection()
        store.enqueueExportDraft()
        try await waitUntil("导出渲染中暂停") { gate.isWaiting }
        let snapshot = try Data(contentsOf: queue)
        let staging = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".jnl-export-") }
        #expect(staging.count == 1)
        try manager.moveItem(at: lock, to: folder.appendingPathComponent("lost.lock"))
        try await waitUntil("渲染期间发现丢锁") { store.libraryLockMessage != nil }
        gate.resume()
        try await waitUntil("丢锁后停止导出") { store.exportJobs.first?.status.isFinished == true }
        let after = try Data(contentsOf: queue)
        #expect(after == snapshot && gate.wasCancelled)
        #expect(store.exportJobs.map(\.status) == [.cancelled, .queued])
        #expect(store.exportJobs.allSatisfy { !manager.fileExists(atPath: $0.destinationURL.path) })
        try checkNoExportFragments(folder)
    }

    @Test func secondWriterRetriesAfterLiveStagingClaim() async throws {
        let folder = root.appendingPathComponent("takeover", isDirectory: true)
        let manager = FileManager.default
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let first = try await openLibrary(at: folder, assets: [FilmAsset(url: image, isConverted: true)])
        try await waitUntil("接管前载入") { first.previewShowsSelectedPhoto && !first.isRendering }
        let exports = folder.appendingPathComponent("exports", isDirectory: true)
        try manager.createDirectory(at: exports, withIntermediateDirectories: true)
        let gate = RenderPause()
        defer { gate.resume() }
        first.exportDestinationFolder = exports
        first.exportSelection()
        TestEngine.$beforeExport.withValue({ await gate.pause() }) { first.enqueueExportDraft() }
        try await waitUntil("首个写者导出中") { gate.isWaiting }
        let running = try #require(first.activeExportJob)
        let lock = folder.appendingPathComponent("library.json.lock")
        try manager.moveItem(at: lock, to: folder.appendingPathComponent("old.lock"))
        let next = makeStore()
        // Separate processes may stage concurrently. In one process the
        // existing encoder still holds the job's staging claim until it exits.
        try await waitUntil("接管时旧写者仍在编码") { next.exportJobs.first?.status.isFinished == true }
        let blocked = try #require(next.exportJobs.first)
        #expect(blocked.status == .failed && next.canRetryExport(blocked))
        #expect(!manager.fileExists(atPath: running.destinationURL.path))
        gate.resume()
        try await waitUntil("原写者放弃提交") { first.exportJobs.first?.status == .cancelled }
        try checkNoExportFragments(exports)
        let beforeRetry = try queueOnDisk(folder)
        #expect(beforeRetry.jobs == next.exportJobs)
        next.retryExportJob(running.id)
        try await waitUntil("新写者接管导出") { next.exportJobs.first?.status == .completed }
        let snapshot = try queueOnDisk(folder)
        #expect(snapshot.jobs.map(\.id) == [running.id])
        #expect(snapshot.jobs.first?.status == .completed)
        let expected = try Data(contentsOf: image)
        #expect(try Data(contentsOf: running.destinationURL) == expected)
        #expect(try manager.contentsOfDirectory(atPath: exports.path) == [running.destinationURL.lastPathComponent])
    }

    @Test func relinkDuringDetection() async throws {
        let folder = root.appendingPathComponent("dust-relink")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: scans, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let replacement = try writeSampleNegative(to: scans.appendingPathComponent(image.lastPathComponent))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image, isConverted: true)])
        try await waitUntil("旧预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        let detection = RenderPause()
        let preview = RenderPause()
        defer { detection.resume(); preview.resume() }
        store.beginHealSpotEditing()
        TestEngine.$beforeDust.withValue({ await detection.pause() }) { store.detectDust() }
        let task = try #require(store.dustDetectionTask)
        try await waitUntil("旧原片已检出灰尘") { detection.isWaiting }
        let relink = Task {
            await TestEngine.$beforePreview.withValue({ await preview.pause() }) {
                await store.relinkRoll(store.rolls[0].id, to: scans)
            }
        }
        try await waitUntil("等待重定位预览") { preview.isWaiting }
        #expect(store.isAwaitingRelinkPreview && !store.previewShowsSelectedPhoto)
        #expect(store.previewAssetID == nil && store.previewImage == nil && store.detailPreviewImage == nil)
        store.beginHealSpotEditing()
        store.addHealSpot(points: [.center])
        store.addRadialLocalAdjustment()
        #expect(store.pendingHealSpots.isEmpty && store.spatialEditingMode == .none)
        preview.resume()
        await relink.value
        detection.resume()
        await task.value
        #expect(store.flushPendingSave())
        let saved = try #require(savedAssets(in: folder).first)
        #expect(saved.url == replacement)
        #expect(saved.adjustments.resolvedHealSpots.isEmpty && saved.adjustments.resolvedLocalAdjustments.isEmpty)
        #expect(store.previewShowsSelectedPhoto && !store.isDetectingDust && !store.isAwaitingRelinkPreview)
    }

    @Test func dustDetectionKeepsOtherModes() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let store = try await openLibrary(at: root, assets: [FilmAsset(url: image, isConverted: true)])
        try await waitUntil("除尘预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        let gate = RenderPause()
        defer { gate.resume() }
        TestEngine.$beforeDust.withValue({ await gate.pause() }) { store.detectDust() }
        let task = try #require(store.dustDetectionTask)
        try await waitUntil("检测暂停") { gate.isWaiting }
        store.beginNeutralWhiteBalanceSampling()
        gate.resume()
        await task.value
        #expect(store.healProposalCount == 1)
        #expect(store.spatialEditingMode == .neutralWhiteBalance)
    }

    @Test func dustDetectionRunsForASelectionAndReviewsTogether() async throws {
        let folder = root.appendingPathComponent("dust-batch")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let first = try writeSampleNegative(to: folder.appendingPathComponent("one.png"))
        let second = try writeSampleNegative(to: folder.appendingPathComponent("two.png"))
        let store = try await openLibrary(at: folder, assets: [
            FilmAsset(url: first, isConverted: true), FilmAsset(url: second, isConverted: true)
        ])
        try await waitUntil("批量除尘预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        let ids = store.rolls[0].assets.map(\.id)
        store.selectedAssetIDs = Set(ids)
        store.detectDust()
        try await waitUntil("批量除尘完成") { !store.isBatchRunning && !store.isDetectingDust }
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.resolvedHealSpots.count == 1 })
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.resolvedHealSpots.first?.needsReview == true })
        store.acceptHealProposals()
        #expect(store.rolls[0].assets.allSatisfy { $0.adjustments.resolvedHealSpots.first?.isEnabled == true })
    }

    @Test func previewWarning() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let folder = root.appendingPathComponent("preview-warning")
        var field = try FlatFieldCalibrator.build(
            linearRGBA: [Float](repeating: 0.5, count: 96 * 64 * 4), width: 96, height: 64,
            sourceFilename: "field.png", sourcePixelWidth: 96, sourcePixelHeight: 64
        )
        field.setEnabled(false)
        let asset = FilmAsset(url: image, isConverted: true)
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("平场启用前预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        store.rolls[0].flatFieldProfile = field
        TestEngine.$omitFlatField.withValue(true) { store.setFlatFieldEnabled(true) }
        try await waitUntil("启用平场后的状态覆盖") { store.statusMessage == "已启用本卷平场校正" }
        try require(store.flushPendingSave(), "启用平场后未保存")
        let bytes = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        let disk = try JSONDecoder().decode([FilmRoll].self, from: bytes)
        try require(disk.first?.flatFieldProfile?.effectiveRenderRevision == field.renderRevision
                    && store.filmAnalysis?.sourceFlatFieldRevision == nil && store.previewImage != nil
                    && store.previewMissingStep?.contains("平场校正") == true, "启用平场的成功消息盖掉了降级提示")
        await store.renderSelectedPreview(forceAnalysis: true)
        try require(store.filmAnalysis?.sourceFlatFieldRevision == field.renderRevision && store.previewMissingStep == nil,
                    "恢复完整预览后仍有降级提示")
        await TestEngine.$omitFlatField.withValue(true) {
            await store.renderSelectedPreview(forceAnalysis: true)
        }
        try require(store.previewMissingStep != nil, "再次降级未提示")
        store.clearSelection()
        try require(store.previewImage == nil && store.previewMissingStep == nil, "清除预览后仍有降级提示")
    }

    @Test func restoredWriterPath() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("negative.png"))
        let manager = FileManager.default
        let folder = root.appendingPathComponent("move-with-lock", isDirectory: true)
        let other = root.appendingPathComponent("moved-with-lock", isDirectory: true)
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image)])
        try await waitUntil("等待锁监视") { store.previewImage != nil && !store.isRendering }
        store.flushPendingSave()
        let lock = folder.appendingPathComponent("library.json.lock")
        let library = folder.appendingPathComponent("library.json")
        let original = try Data(contentsOf: library)
        let changed = ChangeFlag()
        withObservationTracking { _ = store.libraryLockMessage } onChange: { changed.fired = true }
        // Move the open lock separately so NTFS permits renaming its parent.
        // The directory identity changes while the lock identity stays the same.
        let held = root.appendingPathComponent("held.lock")
        try manager.moveItem(at: lock, to: held)
        try manager.moveItem(at: folder, to: other)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        try manager.moveItem(at: held, to: lock)
        try original.write(to: library)
        try await waitUntil("空闲窗口应观察到图库目录已被替换", timeout: .seconds(3)) { changed.fired }
        store.setRating(5)
        store.flushPendingSave()
        let replaced = try Data(contentsOf: library)
        try manager.moveItem(at: lock, to: held)
        try manager.removeItem(at: folder)
        try manager.moveItem(at: other, to: folder)
        try manager.moveItem(at: held, to: lock)
        store.setRating(4)
        store.flushPendingSave()
        let final = try Data(contentsOf: library)
        try require(store.libraryLockMessage != nil && replaced == original && final == original,
                    "恢复原目录和原锁后，旧实例也不应自行恢复写入")
    }

    @Test func lostWriterCannotResumeSaving() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        try await checkLostWriter(root: root, image: image, moveFolder: false)
        try await checkLostWriter(root: root, image: image, moveFolder: true)
    }

    private func checkPendingAnalysis(root: URL, legacy: Bool) async throws {
        // v0.22.0 FilmModels.swift:668 and ImagePipeline.swift:1481–1505,
        // adaptiveLegacy with no flat field or density statistics.
        func reusedBy022(_ saved: FilmAnalysis) -> Bool {
            var old = saved
            if old.version < 2 {
                old.aperture = old.aperture.verticallyFlipped()
                if old.manualAperture != nil { old.densityStatistics = nil }
                old.version = 2
            }
            return old.version == 2 && old.sourceFlatFieldRevision == nil
        }
        let folder = root.appendingPathComponent(legacy ? "pending-legacy" : "pending")
        var asset = FilmAsset(url: folder.appendingPathComponent("offline.png"), isConverted: true, filmAnalysis: .fallback)
        asset.adjustments.negativeConversionMethod = .adaptiveLegacy
        let manual = NormalizedRect(x: 0.1, y: 0.2, width: 0.72, height: 0.63)
        asset.filmAnalysis?.manualAperture = manual
        asset.relink(to: folder.appendingPathComponent("moved.png"), info: nil, changed: true)
        if legacy { asset.filmAnalysis?.version = -1 }
        let job = ExportJob(asset: asset, destinationURL: folder.appendingPathComponent("job.jpg"),
                            recipe: .standardJPEG, status: .failed)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: folder.appendingPathComponent("queue.json"))
        let store = try await openLibrary(at: folder, assets: [asset])
        store.setRating(3)
        try require(store.flushPendingSave(), "待测量画幅保存失败")
        let saved = try requireValue(try savedAssets(in: folder).first?.filmAnalysis, "待测量画幅丢失")
        let queued = try queueOnDisk(folder).jobs.first?.asset.filmAnalysis
        try require(queued == saved && saved.version >= 2 && saved.version != FilmAnalysis.currentVersion && !reusedBy022(saved)
                    && saved.manualAperture == manual && saved.aperture == asset.filmAnalysis?.aperture,
                    "0.22 会误复用占位分析或画幅被翻转，写盘版本 \(saved.version)")
    }

    @Test func pendingAnalysisSurvivesRestart() async throws {
        try await checkPendingAnalysis(root: root, legacy: false)
        try await checkPendingAnalysis(root: root, legacy: true)
    }

    #if os(Windows) || canImport(Darwin)
    @Test func interruptedExportRecovery() async throws {
        let folder = root.appendingPathComponent("export-recovery", isDirectory: true)
        let exports = folder.appendingPathComponent("exports", isDirectory: true)
        let manager = FileManager.default
        try manager.createDirectory(at: exports, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: folder.appendingPathComponent("frame.png"))
        let external = Data("someone else's file".utf8)
        let started = Date.now.addingTimeInterval(-86_400)
        func interrupted(_ name: String, cancelled: Bool) throws -> ExportJob {
            let url = exports.appendingPathComponent(name)
            try external.write(to: url)
            return ExportJob(
                asset: FilmAsset(url: image), destinationURL: url, recipe: .standardJPEG,
                status: .running, startedAt: started, cancellationRequested: cancelled
            )
        }
        let cancelled = try interrupted("cancelled.jpg", cancelled: true)
        let retry = try interrupted("retry.jpg", cancelled: false)
        let committed = try interrupted("committed.jpg", cancelled: false)
        let lateCancel = try interrupted("late.jpg", cancelled: true)
        let output = try Data(contentsOf: image)
        func mark(_ job: ExportJob, bytes: Data) throws {
            try manager.removeItem(at: job.destinationURL)
            var staging = try ExportFile(for: job)
            defer { staging.discardIfNeeded() }
            try bytes.write(to: staging.temporaryURL)
            #expect(try staging.commit(to: job.destinationURL))
            #expect(ExportFile.wasCommitted(job))
        }
        try mark(committed, bytes: output)
        try mark(lateCancel, bytes: external)
        var otherJob = retry
        otherJob.id = UUID()
        try mark(otherJob, bytes: external)
        let temporary = ".jnl-export-\(cancelled.id.uuidString)-cancelled.jpg"
        let orphan = ".jnl-export-\(UUID().uuidString)-orphan.tif"
        let abandoned = ".jnl-export-\(retry.id.uuidString)-\(UUID().uuidString)-image.jpg"
        let expired = [orphan, ".jnl-metadata-\(UUID().uuidString)-\(orphan)",
                       abandoned, ".jnl-metadata-\(UUID().uuidString)-\(abandoned)"]
        let fragments = [
            temporary, ".jnl-metadata-\(UUID().uuidString)-\(temporary)",
            ".jnl-metadata-\(UUID().uuidString)-retry.jpg"
        ] + expired
        let foreign = ".jnl-export-\(UUID().uuidString)-image.jpg"
        let live = ".jnl-export-\(retry.id.uuidString)-\(UUID().uuidString)-image.jpg"
        // Not JNL output: an unrelated original with a look-alike name survives any age.
        let unrelated = [".jnl-export-\(UUID().uuidString)-original.dng",
                         ".jnl-metadata-\(UUID().uuidString)-.jnl-export-\(UUID().uuidString)-original.dng"]
        let preserved = [foreign, ".jnl-metadata-\(cancelled.id.uuidString)-\(foreign)", ".jnl-export-not-a-uuid-photo.jpg",
                         live, ".jnl-metadata-\(UUID().uuidString)-\(live)"] + unrelated
        // Advance the cleanup clock instead of relying on the host's
        // timestamp precision or permission to change last-write times.
        for name in expired + unrelated { try external.write(to: exports.appendingPathComponent(name)) }
        ExportFile.removeStaleFiles(for: [retry], now: .now.addingTimeInterval(23 * 3600))
        let recent = try manager.contentsOfDirectory(atPath: exports.path)
        #expect(Set(expired).isSubset(of: recent))
        ExportFile.removeStaleFiles(for: [retry], now: .now.addingTimeInterval(25 * 3600))
        let cleaned = try manager.contentsOfDirectory(atPath: exports.path)
        #expect(Set(expired).intersection(cleaned).isEmpty)
        #expect(Set(unrelated).isSubset(of: cleaned), "非 JPEG/TIFF 的同名前缀文件不是 JNL 的暂存文件，不应删除")
        for name in fragments + preserved where !expired.contains(name) && !unrelated.contains(name) {
            try external.write(to: exports.appendingPathComponent(name))
        }
        let document = ExportQueueDocument(schemaVersion: 2, jobs: [cancelled, retry, committed, lateCancel])
        try JSONEncoder().encode(document).write(to: folder.appendingPathComponent("queue.json"))
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = makeStore()
        try await waitUntil("恢复的导出完成", timeout: .seconds(60)) {
            store.exportJobs.count == 4 && store.exportJobs.allSatisfy { $0.status.isFinished }
        }
        let files = Set(try manager.contentsOfDirectory(atPath: exports.path))
        let disk = try queueOnDisk(folder)
        try require(disk.schemaVersion == 3 && disk.jobs.count == 4, "旧队列应保留全部任务并升级到 schema 3")
        try require(
            (try? Data(contentsOf: cancelled.destinationURL)) == external && disk.jobs[0].status == .cancelled,
            "重启时不应删除取消后才出现的外部文件"
        )
        try require(
            (try? Data(contentsOf: retry.destinationURL)) == external && disk.jobs[1].filename == "retry-2.jpg"
                && disk.jobs[1].status == .completed && files.contains("retry-2.jpg"),
            "其他任务的成品应保留，中断的导出应另取名"
        )
        try require(
            (try? Data(contentsOf: committed.destinationURL)) == output && disk.jobs[2].status == .completed
                && !files.contains("committed-2.jpg") && (try? Data(contentsOf: lateCancel.destinationURL)) == external
                && disk.jobs[3].status == .completed && !disk.jobs[3].cancellationRequested,
            "已提交成品应保留并记为完成，即使取消请求较晚"
        )
        #expect(files.intersection(fragments).isEmpty, "本队列的中断文件及过期孤儿文件应被清理")
        for name in preserved {
            try require((try? Data(contentsOf: exports.appendingPathComponent(name))) == external,
                        "不应清理其他实例新建的文件或无关文件：\(name)")
        }
    }
    #endif

    @Test func sideFileProtection() async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        let manager = FileManager.default
        let encoder = JSONEncoder()
        let asset = FilmAsset(url: image)
        let preset = DevelopmentPreset(name: "测试导入", adjustments: asset.adjustments.reusablePresetAdjustments)
        let input = root.appendingPathComponent("import-preset.json")
        try encoder.encode(DevelopmentPresetDocument(presets: [preset])).write(to: input)
        let look = try sampleLook()
        for partial in [false, true] {
            let folder = root.appendingPathComponent(partial ? "partial-catalog" : "damaged-side-files")
            let side = folder.appendingPathComponent("side")
            let library = folder.appendingPathComponent("library.json")
            try manager.createDirectory(at: side, withIntermediateDirectories: true)
            configureEnvironment(root: side, library: library)
            try encoder.encode([FilmRoll(name: "可写", assets: [asset])]).write(to: library)
            var originals = ["looks.json": Data("bad looks".utf8)]
            if partial {
                let catalog = try encoder.encode(ColorLookDocument(looks: [look]))
                var json = try JSONSerialization.jsonObject(with: catalog) as! [String: Any]
                var looks = json["looks"] as! [[String: Any]]
                looks.append([:])
                json["looks"] = looks
                originals["looks.json"] = try JSONSerialization.data(withJSONObject: json)
            } else {
                for name in ["presets.json", "templates.json", "queue.json"] {
                    originals[name] = Data("bad \(name)".utf8)
                }
            }
            for (name, bytes) in originals { try bytes.write(to: side.appendingPathComponent(name)) }
            let platform = TestPlatform(environment: environment)
            platform.rejectsRecoveryCopies = true
            let store = LibraryStore(platform: platform, makeEngine: { TestEngine() })
            try await waitUntil("载入无法另存的侧文件") { store.selectedAssetID == asset.id }
            let warning = store.showingError ?? ""
            try require((store.exportQueueWriteProtection != nil) == !partial, "应只保护无法另存的队列")
            let names = try manager.contentsOfDirectory(atPath: side.path)
            try require(!names.contains(where: { $0.contains(".damaged-") }), "副本应确实无法保存")
            try require(!store.isLibraryWriteProtected && store.customColorLooks.count == (partial ? 1 : 0),
                        "侧文件损坏不应锁定图库或丢弃可用 LUT")
            // Restoring permission must not make the next edit overwrite the only copy.
            platform.rejectsRecoveryCopies = false
            let layout = folder.appendingPathComponent("portable.jnltemplate.json")
            store.exportFilmStripTemplate(FilmStripTemplateCatalog.builtIn[0], to: layout)
            store.importFilmStripTemplates(from: [layout])
            #expect(store.customFilmStripTemplates.count == (partial ? 1 : 0))
            store.importDevelopmentPresets(from: [input])
            try store.saveFilmStripTemplate(
                named: "诊断模板", axis: .horizontal, frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
            )
            store.deleteColorLook(look)
            store.exportRecipe = .archivalTIFF
            store.setRating(5)
            try require(store.flushPendingSave() && store.flushPendingSave(), "有意跳过只读文件不应阻止退出")
            let saved = try savedAssets(in: folder)
            try require(saved.first?.rating == 5, "图库本身仍应保存")
            for name in originals.keys.sorted() {
                let bytes = try Data(contentsOf: side.appendingPathComponent(name))
                try require(bytes == originals[name], "唯一的原文件被改写：\(name)")
                try require(warning.contains(name) && warning.contains("副本") && warning.contains("不会保存"),
                            "提示应说明 \(name) 读取及副本保存失败，修改不会保存：\(warning)")
            }
            if partial {
                let saved = try savedPresets(in: side)
                let queue = try queueOnDisk(side)
                let templates = try Data(contentsOf: side.appendingPathComponent("templates.json"))
                try require(saved.first?.name == preset.name && queue.lastRecipe == .archivalTIFF && !templates.isEmpty,
                            "只有无法保全的 LUT 目录应只读")
            }
        }
    }

    private func checkCatalogRejection(root: URL, image: URL, mode: String) async throws {
        let folder = root.appendingPathComponent("catalog-\(mode)")
        let side = folder.appendingPathComponent("side")
        let library = folder.appendingPathComponent("library.json")
        let manager = FileManager.default
        try manager.createDirectory(at: side, withIntermediateDirectories: true)
        configureEnvironment(root: side, library: library)
        let look = try sampleLook()
        let asset = FilmAsset(url: image, adjustments: FilmAdjustments(colorLookID: look.id))
        let preset = DevelopmentPreset(name: "原预设", adjustments: asset.adjustments)
        let encoder = JSONEncoder()
        try encoder.encode([FilmRoll(name: "保护", assets: [asset])]).write(to: library)
        let cube = folder.appendingPathComponent("new.cube")
        try Data(("TITLE \"K\"\nLUT_3D_SIZE 2\n" + String(repeating: "0.1 0.2 0.3\n", count: 8)).utf8).write(to: cube)
        var originals = [
            "looks.json": try encoder.encode(ColorLookDocument(looks: [look])),
            "presets.json": try encoder.encode(DevelopmentPresetDocument(presets: [preset])),
            "templates.json": try encoder.encode(FilmStripTemplateDocument(templates: []))
        ]
        if mode == "protected" {
            var json = try JSONSerialization.jsonObject(with: originals["looks.json"]!) as! [String: Any]
            var looks = json["looks"] as! [[String: Any]]
            looks.append([:])
            json["looks"] = looks
            originals["looks.json"] = try JSONSerialization.data(withJSONObject: json)
            originals["presets.json"] = Data("bad".utf8)
            originals["templates.json"] = Data("bad".utf8)
        }
        for (name, bytes) in originals { try bytes.write(to: side.appendingPathComponent(name)) }
        let owner = mode == "reader" ? LibraryWriter(url: library) : nil
        defer { withExtendedLifetime(owner) {} }
        let platform = TestPlatform(environment: environment)
        platform.rejectsRecoveryCopies = mode == "protected"
        let store = LibraryStore(platform: platform, makeEngine: { TestEngine() })
        try await waitUntil("侧文件载入") { store.previewImage != nil && !store.isRendering }
        platform.rejectsRecoveryCopies = false
        if mode == "io" {
            for name in originals.keys { try blockWrites(to: side.appendingPathComponent(name)) }
        }
        let before = store.customDevelopmentPresets
        store.showingError = nil
        store.importColorLooks(from: [cube])
        let refusedImport = store.showingError != nil && !store.statusMessage.contains("已导入")
            && store.customColorLooks == [look] && store.selectedAsset?.adjustments.colorLookID == look.id
        store.flushPendingSave()
        let afterImport = try savedAssets(in: folder)
        store.showingError = nil
        store.deleteColorLook(look)
        let refusedDelete = store.showingError != nil && store.customColorLooks == [look]
        store.showingError = nil
        _ = try? store.saveDevelopmentPreset(named: "新预设", adjustments: asset.adjustments)
        _ = try? store.saveDevelopmentPreset(named: preset.name, adjustments: FilmAdjustments(exposure: 1))
        store.renameDevelopmentPreset(preset.id, to: "重命名")
        store.deleteDevelopmentPreset(preset)
        let refusedPreset = store.showingError != nil && store.customDevelopmentPresets == before
        store.showingError = nil
        try store.saveFilmStripTemplate(
            named: "新模板", axis: .horizontal, frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 3)
        )
        let refusedTemplate = store.showingError != nil && store.customFilmStripTemplates.isEmpty
        store.setRating(3)
        store.flushPendingSave()
        let after = try savedAssets(in: folder)
        for (name, bytes) in originals {
            if mode == "io" { try restoreWrites(to: side.appendingPathComponent(name)) }
            let saved = try Data(contentsOf: side.appendingPathComponent(name))
            try require(bytes == saved, "\(mode) 改写了 \(name)")
        }
        try require(refusedImport && refusedDelete && refusedPreset && refusedTemplate
                    && !store.statusMessage.hasPrefix("已存储") && !store.statusMessage.hasPrefix("已删除")
                    && afterImport.first?.adjustments.colorLookID == look.id && after.first?.adjustments.colorLookID == look.id
                    && store.selectedAsset?.adjustments.colorLookID == look.id,
                    "\(mode) 拒绝导入、删除、预设、模板或引用保护失败：\(refusedImport) \(refusedDelete) \(refusedPreset) \(refusedTemplate)")
    }

    @Test(arguments: ["protected", "reader", "io"])
    func catalogRejection(_ mode: String) async throws {
        let image = try writeSampleNegative(to: root.appendingPathComponent("frame.png"))
        try await checkCatalogRejection(root: root, image: image, mode: mode)
    }

    @Test func detailViewport() throws {
        let fitted = CGSize(width: 800, height: 500)
        let native = CGSize(width: 12_000, height: 7_500)
        var viewport = PreviewViewport(fittedSize: fitted, containerSize: CGSize(width: 1_000, height: 600))
        let unit = studioRect(x: 0, y: 0, width: 1, height: 1)
        #expect(viewport.visibleRect.origin.x == 0 && viewport.visibleRect.size.width == 1)
        #expect(viewport.visibleRect.origin.y == 0 && viewport.visibleRect.size.height == 1)
        let zoom = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: native)
        #expect(zoom.actualPixels == 7.5 && zoom.range == 1...15)
        #expect(zoom.label(at: 1) == "适合" && zoom.label(at: 5) == "67%")
        #expect(zoom.label(at: 7.5) == "100%" && zoom.label(at: 15) == "200%")
        let small = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: CGSize(width: 500, height: 800))
        #expect(small.range == 0.5...6 && small.label(at: 0.5) == "100%")
        viewport.zoom(to: 4, within: zoom.range)
        let centre = viewport.visibleRect
        #expect(centre.size.width == 0.3125 && abs(centre.size.height - 0.3) < 1e-10)
        viewport.panOffset = CGSize(width: 200, height: -130)
        func middle(_ rect: CGRect) -> CGPoint {
            CGPoint(x: rect.origin.x + rect.size.width / 2, y: rect.origin.y + rect.size.height / 2)
        }
        let panned = middle(viewport.visibleRect)
        viewport.zoom(to: zoom.actualPixels, within: zoom.range)
        #expect(abs(middle(viewport.visibleRect).x - panned.x) < 1e-10)
        #expect(abs(middle(viewport.visibleRect).y - panned.y) < 1e-10)
        viewport.panOffset = CGSize(width: 99_999, height: -99_999)
        let clamped = viewport.clampedPan(viewport.panOffset)
        #expect(clamped.width == 2_600 && clamped.height == -1_625)
        let edge = DetailRegionPlan(visible: viewport.visibleRect, nativeSize: native, target: 24_000)
        #expect(edge.rect.studioMinX == 0 && edge.rect.studioMaxY == 1 && edge.longEdge == 12_000)
        let plan = DetailRegionPlan(visible: centre, nativeSize: native, target: 4_500)
        #expect(plan.rect.size.width == centre.size.width * 1.5)
        var shifted = centre
        shifted.origin.x += 0.02
        #expect(plan.covers(shifted, required: 5_000, native: native.width))
        #expect(!plan.covers(centre, required: 5_001, native: native.width))
        shifted.origin.x -= 0.22
        #expect(!plan.covers(shifted, required: 4_500, native: native.width))
        let limited = DetailRegionPlan(visible: unit, nativeSize: native, target: 14_000)
        let pixels = limited.longEdge * (limited.longEdge * native.height / native.width).rounded(.up)
        #expect(pixels <= StudioDetailRegion<StudioImage>.pixelBudget && pixels > 16_000_000)
    }
}
