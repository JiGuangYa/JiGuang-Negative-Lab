@testable import JNLStudio
import AppKit
import CoreGraphics
import CoreImage
import CryptoKit
import Synchronization
import Foundation
import ImageIO
import JNLCore
import Observation
import UniformTypeIdentifiers

/// Headless regression checks for the macOS library store: undo/redo,
/// slider coalescing, copy/paste settings, labels and filters, keyboard
/// navigation, trash, debounced persistence, unreadable-library recovery and
/// which store changes invalidate which views (Observation).
/// Runs against an isolated temporary library; never touches user data.
private enum StoreDiagnosticFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): message
        }
    }
}

@main
struct JNLStoreDiagnostics {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jnl-store-diagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let images = try (1...4).map { index in
            try writeSampleNegative(to: root.appendingPathComponent(String(format: "frame-%02d.png", index)))
        }
        let library = root.appendingPathComponent("library.json")
        let assets = images.map { FilmAsset(url: $0) }
        let roll = FilmRoll(name: "诊断胶卷", sourceFolder: root, assets: assets)
        try JSONEncoder().encode([roll]).write(to: library)
        // An absolute suite lives in the disposable directory. Removing a
        // named domain can leave an empty plist when cfprefsd writes it back.
        // It has to be there before anything asks for a setting.
        let suite = root.appendingPathComponent("com.jiguang.negative-lab.diagnostics.\(UUID().uuidString)")
        setenv("JNL_DEFAULTS_SUITE", suite.path, 1)
        configureEnvironment(root: root, library: library)
        let defaults = AppDefaults.store
        try require(defaults !== UserDefaults.standard, "诊断必须使用隔离的偏好设置域")
        defaults.set(root.path, forKey: "JNLDiagnosticsRoot")
        try require(defaults.synchronize(), "诊断偏好未同步")
        let data = try Data(contentsOf: suite.appendingPathExtension("plist"))
        let domain = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        try require(domain?["JNLDiagnosticsRoot"] as? String == root.path, "偏好设置应写入本进程的临时目录")
        if CommandLine.arguments.contains("--exif-wall-clock") {
            try await checkEXIFWallClock(root: root, image: images[0])
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--paused-export" {
            try await pauseExport(in: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            return
        }
        try await checkDetailRegions(root: root)
        if CommandLine.arguments.contains("--detail-regions") { return }
        try await checkExportMemory(root: root)
        try await checkTIFFMetadata(root: root, source: images[0])
        try await checkRollArchive(root: root)
        configureEnvironment(root: root, library: library)
        try await checkLostWriter(root: root, image: images[0], moveFolder: false)
        try await checkLostWriter(root: root, image: images[0], moveFolder: true)
        try await checkQueueLockLoss(root: root, image: images[0])
        try await checkExportTakeover(root: root, image: images[0])
        try await checkFallbackLockLoss(root: root)
        try await checkRestoredWriterPath(root: root, image: images[0])
        try await checkCatalogCommit(root: root, image: images[0])
        try await checkCatalogUndoRollback(root: root, image: images[0])
        try checkBackupIdentity(root: root, custom: false)
        try checkBackupIdentity(root: root, custom: true)
        try await checkReaderQueue(root: root, image: images[0])
        try await checkCatalogRejection(root: root, image: images[0], mode: "protected")
        try await checkCatalogRejection(root: root, image: images[0], mode: "reader")
        try await checkCatalogRejection(root: root, image: images[0], mode: "io")
        try await checkRelinkRanking(root: root, image: images[0])
        try await checkRelinkCompetition(root: root, image: images[0])
        try checkShanghaiTimeZone()
        try await checkFlatFieldRelink(root: root, image: images[0])
        try await checkQueuedDensityRelink(root: root, image: images[0])
        try await checkQueueSourceIdentity(root: root, legacy: false)
        try await checkQueueSourceIdentity(root: root, legacy: true)
        try await checkPendingAnalysis(root: root, legacy: false)
        try await checkPendingAnalysis(root: root, legacy: true)
        try checkMacTestPaths()
        try checkBitmapSeams()
        try checkFloatBitmapSeams()
        try await checkHealSourceRead(root: root)
        try await checkPreviewWarning(root: root, image: images[0])
        try await checkChartPreview(root: root)
        try await checkHealInterruption(root: root)
        try await ImagePipeline.$forceBitmapPatches.withValue(true) {
            try await checkHealInterruption(root: root, compactBitmap: true)
        }
        try await checkFailedHealRead(root: root)
        try await checkDegradedPreview(root: root, image: images[0])
        try await checkLensCorrection(root: root)
        try await checkRequiredRenderSteps(root: root, image: images[0])
        try await checkLibraryLock(root: root, image: images[0])
        try await checkBackupWarning(root: root, image: images[0])
        try await checkSideFileProtection(root: root, image: images[0])
        try await checkRAWOrientationPolicy(root: root, image: images[0])
        try await checkRAWImport(root: root)
        try await checkRAWSensorFlatField(root: root)
        try await checkRAWStripTemplate(root: root)
        try await checkLocalExposureModels(root: root)
        configureEnvironment(root: root, library: library)

        let store = LibraryStore()
        try await waitUntil("图库载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        // Called outside an undo group on purpose: with `groupsByEvent` off,
        // any registration here raises immediately and fails the run.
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
        // Outside a group: any undo registration would raise.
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
        print("✓ 撤销/重做、拖动合并、拷贝粘贴、色标筛选、导航与回收站检查通过")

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
        print("✓ 除尘点：取样后一步撤销、拖动合并、[ ] 只调画笔、候选应用/丢弃、手动选源、删除与选择性粘贴")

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
        print("✓ 裁剪：比例预设、拖动合并、方向切换、随旋转变换，保留齿孔时遮挡、关闭时裁切")

        // A preview rendered for a mode the user has already left must not
        // land: \ starts the original, white-balance picking ends it while
        // that render is in flight, and the developed picture must follow.
        await store.selectAsset(ids[2])
        step(undo) { store.convertSelected() }
        try await waitUntil("对比原片前显影") {
            store.filmAnalysis != nil && !store.isRendering && store.previewImage != nil
        }
        store.toggleOriginalPreview()
        var yields = 0
        while !store.isRendering {
            yields += 1
            try require(yields < 100_000, "对比原片的渲染未开始")
            await Task.yield()
        }
        // Same main-actor turn: the original render is still in flight.
        store.beginNeutralWhiteBalanceSampling()
        try require(!store.isShowingOriginal && store.spatialEditingMode == .neutralWhiteBalance, "区域白平衡应结束原片对比")
        try await waitUntil("离开对比后的显影预览", timeout: .seconds(5)) {
            !store.isRendering && store.filmAnalysis != nil && !store.renderedPreviewGeometry.isOriginal
        }
        store.finishSpatialEditing()
        undo.undo() // conversion
        try require(store.selectedAsset?.isConverted == false, "撤销去色罩失败")
        print("✓ 渲染途中切换预览模式：只显示当前模式的渲染结果")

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
        let rollStore = LibraryStore()
        let rollUndo = UndoManager()
        rollUndo.groupsByEvent = false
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
        await rollStore.selectAsset(bordered.id)
        try await waitUntil("片边画格分析") { rollStore.filmAnalysis?.densityStatistics?.filmBaseSource == .filmBorder }
        try require(rollStore.activeDensityProfile?.filmBaseOrigin == .filmBorder, "有片边的画格应使用自身片边")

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
        print("✓ 色卡校准写入、强度合并撤销、整卷同步与清除检查通过")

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
        print("✓ 同卷片基共享：需两张一致的片边画格，缩略图分析写回，回收与撤销即时更新")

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
        let recovering = LibraryStore()
        let recoveringUndo = UndoManager()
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
        print("✓ 损坏图库写保护、保留原文件并可从备份恢复")

        // One damaged LUT keeps the others usable, is reported, and the
        // original catalog is copied aside before a save drops it.
        let looksRoot = root.appendingPathComponent("looks", isDirectory: true)
        try FileManager.default.createDirectory(at: looksRoot, withIntermediateDirectories: true)
        configureEnvironment(root: looksRoot, library: looksRoot.appendingPathComponent("library.json"))
        let identity = try CubeLUT(
            title: "Identity",
            size: 2,
            values: (0..<8).map { RGBValue(red: Double($0 & 1), green: Double($0 >> 1 & 1), blue: Double($0 >> 2 & 1)) }
        )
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
        let looksStore = LibraryStore()
        try await waitUntil("LUT 目录载入") { looksStore.showingError != nil }
        try require(looksStore.customColorLooks.map(\.id) == [goodLook.id], "损坏的 LUT 应跳过，其余 LUT 保留")
        try require(looksStore.showingError?.contains("1 个") == true, "应提示有 LUT 已损坏")
        let damagedCopies = try FileManager.default.contentsOfDirectory(atPath: looksRoot.path)
            .filter { $0.hasPrefix("looks.damaged-") }
        try require(damagedCopies.count == 1, "覆盖前应另存原 LUT 目录")
        print("✓ 损坏的 LUT 被跳过并提示，其余 LUT 可用，原目录另存")

        try await checkTemplateImport(root: root)
        try await checkPresetImport(root: root)
        try await checkPresetImportRollback(root: root)
        try await checkSideFileRetries(root: root)
        try await checkLookDeletion(root: root)
        try await checkUnavailableLook(root: root)
        try await checkLookExportWarning(root: root)
        try await checkSplitSelection(root: root)
        try await checkAutomaticBatchSplit(root: root)
        try await checkSplitSelectAll(root: root)
        try await checkMixedHealSpots(root: root)
        try await checkQueuedHeal(root: root)
        try await checkContinuousSaving(root: root)
        try await checkLargeLibrarySaving(root: root)
        try await checkBackgroundSaveRecovery(root: root)
        try await checkBatchCheckpoint(root: root)
        try await checkThumbnailAfterSwitch(root: root)
        try await checkOfflineThumbnailReset(root: root)
        try await checkFlatFieldFingerprints(root: root)
        try await checkRollActionsFollowTheirRoll(root: root)
        try await checkInterruptedExportRecovery(root: root)
        try await checkExportPlaceholderRecovery(root: root)
        try await checkReconnectedExport(root: root)
        try await checkExportFileCommit(root: root)
        try await checkExportOwnership(root: root)
        try await checkFallbackExportRace(root: root)
        try await checkExportVolumes(root: root)
        try await checkUnmarkedExportRecovery(root: root)
        try await checkExportPersistence(root: root)
        try await checkQueuedSnapshots(root: root)
        try await checkDustDetectionKeepsOtherModes(root: root)
        try await checkFlatFieldRowFixMigration(root: root)
        try await checkToneModelAdoption(root: root)
        try await checkSelectionFollowsTheGrid(root: root)
        try await checkSavingSurvivesFailures(root: root)
        try await checkRelinkKeepsOriginalsApart(root: root)
        try await checkCancelledDrag(root: root, image: images[0])
        try await checkSpatialToolsUseTheirOwnPreview(root: root)
        try require(defaults.synchronize(), "诊断偏好清理前未同步")
        let preferences = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences")
        let escaped = preferences.appendingPathComponent(suite.lastPathComponent).appendingPathExtension("plist")
        try require(!FileManager.default.fileExists(atPath: escaped.path), "诊断偏好写到了临时目录之外")
        print("✓ 诊断偏好只写入本次临时目录（\(suite.lastPathComponent)）")
        print("✓ JNL Store Diagnostics 全部通过")
    }

    private static func checkMacTestPaths() throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let workflow = try String(contentsOf: project.appendingPathComponent(".github/workflows/jnl-macos.yml"),
                                  encoding: .utf8)
        for event in ["push", "pull_request"] {
            let section = workflow.components(separatedBy: "\n  \(event):\n").dropFirst().first ?? ""
            let paths = section.split(separator: "\n").prefix { $0.hasPrefix("    ") }
            try require(paths.contains { $0.trimmingCharacters(in: .whitespaces) == "- Tests/**" },
                        "macOS \(event) 路径过滤未覆盖整个 Tests 目录")
        }
        print("✓ macOS 推送和拉取请求均覆盖整个测试目录")
    }

    @MainActor
    private static func checkRAWOrientationPolicy(root: URL, image: URL) async throws {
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
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        try require(ignored.rawOrientationPolicy == .ignore && RAWOrientationPolicy.lastSelection == .ignore,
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
        try require(restored == initial && !undo.canUndo && RAWOrientationPolicy.lastSelection == .camera,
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
        await store.importURLs([image])
        try require(store.flushPendingSave(), "新胶卷未保存")
        let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        let roll = try requireValue(JSONDecoder().decode([FilmRoll].self, from: data).last, "缺少新胶卷")
        try require(roll.id != id && roll.rawOrientationPolicy == .ignore && !roll.containsLegacyRAW
                    && roll.assets.first?.rawSourceOrientation == nil && roll.assets.first?.rawEXIFOrientation == nil,
                    "新胶卷未沿用偏好设置，或非 RAW 资产被写入方向模型")
        RAWOrientationPolicy.lastSelection = .camera
        print("✓ 离线混合胶卷 EXIF 1–8 的方向、裁剪、梯形、拉直往返和一步撤销，重置与新卷偏好已核对磁盘")
    }

    @MainActor
    private static func checkRAWImport(root: URL) async throws {
        guard let path = ProcessInfo.processInfo.environment["JNL_REAL_RAW_SAMPLE"] else {
            print("– 未设置 JNL_REAL_RAW_SAMPLE，跳过 RAW 导入检查")
            return
        }
        let url = URL(fileURLWithPath: path)
        let folder = root.appendingPathComponent("raw-import")
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: url)])
        await store.importURLs([url])
        try require(store.flushPendingSave(), "RAW 导入后未保存")
        let library = folder.appendingPathComponent("library.json")
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        let old = try requireValue(saved.first?.assets.first, "原胶卷丢失")
        let fresh = try requireValue(saved.last?.assets.first, "新胶卷丢失")
        let pipeline = ImagePipeline()
        let source = await pipeline.metadata(for: url)
        let turned = (5...8).contains(source.sourceOrientation)
        let preview = try await pipeline.preview(for: fresh, maxDimension: 900).image
        let aspect = Double(source.pixelWidth) / Double(source.pixelHeight)
        let expected = turned ? 1 / aspect : aspect
        let rendered = Double(preview.width) / Double(preview.height)
        try require(abs(rendered / expected - 1) < 0.01,
                    "新导入 RAW 的 EXIF \(source.sourceOrientation) 方向错误，渲染 \(preview.width)×\(preview.height)")
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(fresh)) as? [String: Any]
        try require(fields?["rawSourceOrientation"] as? String == "sensor"
                    && fields?["rawEXIFOrientation"] as? Int == source.sourceOrientation,
                    "新导入 RAW 未保存传感器坐标和相机方向")
        try require(old.id != fresh.id, "重复导入不应覆盖旧记录")
        try require(abs(store.cropFrameAspect / expected - 1) < 0.01, "裁剪工具比例未随相机方向转正")
        store.toggleOriginalPreview()
        try await waitUntil("RAW 原片对照") { store.renderedPreviewGeometry.isOriginal && store.previewShowsSelectedPhoto }
        let point = NormalizedPoint(x: 0.23, y: 0.32)
        let original = store.previewCoordinateMapper.sourcePoint(forDisplayPoint: point)
        let expectedPoint = point.unoriented(
            quarterTurns: fresh.adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: fresh.adjustments.isHorizontallyFlipped == true
        ).verticallyFlipped()
        try require(original == expectedPoint, "原片密度取样未反变换相机方向")
        let rollID = saved[0].id
        await store.selectRoll(rollID)
        store.toggleOriginalPreview()
        try await waitUntil("旧 RAW 原片对照") { store.renderedPreviewGeometry.isOriginal && store.previewShowsSelectedPhoto }
        store.setRAWOrientationPolicy(.ignore, for: rollID)
        try require(store.isShowingOriginal, "切换方向不应中断旧 RAW 的原片对照")
        await store.importURLs([url], into: rollID)
        let appended = try requireValue(store.rolls.first?.assets.last, "追加到旧卷失败")
        try require(appended.id != old.id && FrameOrientation(appended.adjustments) == FrameOrientation()
                    && appended.rawSourceOrientation == .sensor, "追加 RAW 未采用本卷翻拍台设置")
        let layout = FilmStripTemplate(name: "旧模板", axis: .horizontal,
                                       frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 2))
        store.commitFilmStripFrames(sourceAssetIDs: [old.id, appended.id], axis: layout.axis, frames: layout.frames)
        try require(store.flushPendingSave(), "混合分帧未保存")
        let split = try savedAssets(in: folder).filter(\.isVirtualFrame)
        try require(split.count == 4, "旧卷混合分帧的数量错误")
        let oldFrame = try requireValue(split.first { $0.sourceAssetID == old.id }, "缺少旧画格")
        let newFrame = try requireValue(split.first { $0.sourceAssetID == appended.id }, "缺少新画格")
        for child in [oldFrame, newFrame] {
            store.selectAssetWithoutWaiting(child.id)
            store.convertSelected()
        }
        store.selectAssetWithoutWaiting(oldFrame.id, mode: .toggle)
        store.exportRecipe.maxLongEdge = 720
        store.exportSelection()
        store.enqueueExportDraft()
        let queue = folder.appendingPathComponent("queue.json")
        let queued = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: queue))
        try require(Set(queued.jobs.map(\.asset.id)) == [oldFrame.id, newFrame.id], "新旧虚拟画格未入队")
        store.setRAWOrientationPolicy(.camera, for: rollID)
        try require(store.flushPendingSave(), "切回相机方向失败")
        let changed = try savedAssets(in: folder)
        try await waitUntil("RAW 画格快照导出", timeout: .seconds(90)) {
            store.exportJobs.allSatisfy { $0.status.isFinished }
        }
        let completed = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: queue))
        try require(completed.jobs.map(\.asset) == queued.jobs.map(\.asset), "方向切换影响已排队的快照")
        for job in completed.jobs {
            guard job.status == .completed,
                  let file = CGImageSourceCreateWithURL(job.destinationURL as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(file, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int
            else { throw StoreDiagnosticFailure.failed("RAW 虚拟画格导出失败") }
            let child = job.asset.id == oldFrame.id ? oldFrame : newFrame
            let size = await pipeline.metadata(for: child)
            let aspect = Double(size.pixelWidth) / Double(size.pixelHeight)
            try require(job.asset.rawSourceOrientation == child.rawSourceOrientation
                        && job.asset.rawEXIFOrientation == child.rawEXIFOrientation
                        && abs(Double(width) / Double(height) / aspect - 1) < 0.01, "成品未按入队方向导出")
        }
        for child in split {
            let parent = child.sourceAssetID == old.id ? old : appended
            let current = try requireValue(changed.first { $0.id == child.id }, "缺少虚拟画格")
            try require(child.rawSourceOrientation == parent.rawSourceOrientation
                        && child.rawEXIFOrientation == parent.rawEXIFOrientation
                        && child.sourceCrop == layout.frames[child.sourceFrameIndex! - 1].crop
                        && child.sourceCrop == current.sourceCrop, "模板轴或画格源坐标被改变")
            let orientation = parent.id == old.id ? FrameOrientation() : FrameOrientation(fresh.adjustments)
            try require(FrameOrientation(current.adjustments) == orientation, "旧卷中虚拟画格的方向模型错误")
        }
        try require(changed.contains(old) && changed.contains(fresh), "切换影响旧照片或其他胶卷")
        print("✓ 新 RAW 导入、旧卷追加、模板轴与新旧虚拟画格、队列快照和裁剪比例检查通过")
    }

    // A single uncompressed RGGB strip with an asymmetric light gradient.
    // Only the orientation tag changes between files.
    private static func writeDNG(in folder: URL, flag: Int, lensCorrection: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent("strip-\(flag).dng")
        let width = 768, height = 512
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var entries = [(tag: Int, type: Int, count: Int, data: Data)]()
        func short(_ tag: Int, _ value: Int) { entries.append((tag, 3, 1, bytes(UInt16(value)))) }
        func long(_ tag: Int, _ value: Int) { entries.append((tag, 4, 1, bytes(UInt32(value)))) }
        long(254, 0)
        long(256, width)
        long(257, height)
        short(258, 16)
        short(259, 1)
        short(262, 32803)
        long(273, 0) // Strip offset follows the directory and its out-of-line values.
        short(274, flag)
        short(277, 1)
        long(278, height)
        long(279, width * height * 2)
        short(284, 1)
        entries.append((33421, 3, 2, Data([2, 0, 2, 0])))
        entries.append((33422, 1, 4, Data([0, 1, 1, 2])))
        entries.append((50706, 1, 4, Data([1, 4, 0, 0])))
        entries.append((50707, 1, 4, Data([1, 1, 0, 0])))
        entries.append((50708, 2, 8, Data("JNL RAW\0".utf8)))
        long(50717, 65535)
        var matrix = Data()
        for i in 0..<9 {
            matrix += bytes(Int32(i % 4 == 0 ? 1 : 0)) + bytes(Int32(1))
        }
        entries.append((50721, 10, 9, matrix))
        entries.append((50728, 5, 3, (0..<6).reduce(into: Data()) { data, _ in data += bytes(UInt32(1)) }))
        short(50778, 21)
        if lensCorrection {
            // OpcodeList3 carries a big-endian WarpRectilinear even in a little-endian DNG.
            var warp = Data()
            for word: UInt32 in [1, 1, 0x01030000, 0, 68, 1] {
                withUnsafeBytes(of: word.bigEndian) { warp.append(contentsOf: $0) }
            }
            for value in [1.0, -0.08, 0, 0, 0, 0, 0.5, 0.5] {
                withUnsafeBytes(of: value.bitPattern.bigEndian) { warp.append(contentsOf: $0) }
            }
            entries.append((51022, 7, warp.count, warp))
        }

        var data = Data([73, 73, 42, 0, 8, 0, 0, 0]) + bytes(UInt16(entries.count))
        let start = data.count + entries.count * 12 + 4
        let offset = start + entries.filter { $0.data.count > 4 }.reduce(0) { $0 + $1.data.count }
        var extra = Data()
        for (tag, type, count, value) in entries {
            data += bytes(UInt16(tag)) + bytes(UInt16(type)) + bytes(UInt32(count))
            if tag == 273 {
                data += bytes(UInt32(offset))
            } else if value.count > 4 {
                data += bytes(UInt32(start + extra.count))
                extra += value
            } else {
                data += value + Data(repeating: 0, count: 4 - value.count)
            }
        }
        data += bytes(UInt32(0)) + extra
        let samples = (0..<(width * height)).map { index -> UInt16 in
            UInt16(13_000 + (index % width) * 10 + (index / width) * 6).littleEndian
        }
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
        return url
    }

    private static func pixelData(_ image: CGImage) -> CFData? {
        let stride = image.bitsPerPixel / 8
        guard image.width > 0, image.height > 0, stride > 0, image.bitsPerPixel % 8 == 0,
              image.bytesPerRow / stride >= image.width, let data = image.dataProvider?.data,
              CFDataGetLength(data) / image.bytesPerRow >= image.height else { return nil }
        return data
    }

    private static func samePixels(_ lhs: CGImage, _ rhs: CGImage) -> Bool {
        guard lhs.width == rhs.width, lhs.height == rhs.height,
              lhs.bitsPerPixel == rhs.bitsPerPixel,
              let left = pixelData(lhs), let right = pixelData(rhs),
              let a = CFDataGetBytePtr(left), let b = CFDataGetBytePtr(right) else { return false }
        defer { withExtendedLifetime((left, right)) {} }
        return (0..<lhs.height).allSatisfy { y in
            memcmp(a + y * lhs.bytesPerRow, b + y * rhs.bytesPerRow, lhs.width * (lhs.bitsPerPixel / 8)) == 0
        }
    }

    @MainActor
    private static func checkRAWSensorFlatField(root: URL) async throws {
        let folder = root.appendingPathComponent("sensor-flat")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let pipeline = ImagePipeline()
        let flags = [1, 6, 8, 3, 5]
        let urls = try flags.map { try writeDNG(in: folder, flag: $0) }
        let assets = await pipeline.importSources(urls)
        try require(assets.compactMap(\.rawEXIFOrientation) == flags, "合成 DNG 导入方向错误")
        let profile = try await pipeline.makeFlatFieldProfile(from: urls[0])
        let reference = try await pipeline.preview(for: assets[0], flatFieldProfile: profile).image
        let uncorrected = try await pipeline.preview(for: assets[0]).image
        try require(!samePixels(reference, uncorrected), "合成平场未改变像素")
        try await pipeline.validateFlatFieldProfile(profile, for: Set(assets.map(FlatFieldSource.init)))
        let thumbnail = try await pipeline.thumbnail(for: assets[0], flatFieldProfile: profile)
        for asset in assets.dropFirst() {
            let image = try await pipeline.preview(for: asset, flatFieldProfile: profile).image
            let small = try await pipeline.thumbnail(for: asset, flatFieldProfile: profile)
            try require(samePixels(image, reference) && samePixels(small, thumbnail),
                        "\(asset.filename) 的平场校正与传感器坐标参考不符")
        }

        let library = folder.appendingPathComponent("library.json")
        configureEnvironment(root: folder, library: library)
        let roll = FilmRoll(name: "翻拍台", rawOrientationPolicy: .ignore, flatFieldProfile: profile, assets: [assets[0]])
        try JSONEncoder().encode([roll]).write(to: library)
        let store = LibraryStore()
        try await waitUntil("平场胶卷载入") { store.selectedAssetID == assets[0].id }
        await store.importURLs(Array(urls.dropFirst()), into: roll.id)
        try require(store.flushPendingSave(), "追加到平场胶卷后保存失败")
        let saved = try savedAssets(in: folder)
        try require(Set(saved.compactMap(\.rawEXIFOrientation)) == Set(flags), "平场胶卷拒绝了不同方向的 RAW")
        let source = try requireValue(saved.first { $0.rawEXIFOrientation == 6 }, "缺少方向 6")
        await store.selectAsset(source.id)
        store.convertSelected()
        store.exportRecipe = .archivalTIFF
        store.exportSelection()
        store.enqueueExportDraft()
        try await waitUntil("翻拍台平场导出") { store.exportJobs.first?.status.isFinished == true }
        let queue = try JSONDecoder().decode(
            ExportQueueDocument.self, from: Data(contentsOf: folder.appendingPathComponent("queue.json"))
        )
        let job = try requireValue(queue.jobs.first, "缺少平场快照")
        try require(job.status == .completed && job.flatFieldProfile == profile && job.asset.rawEXIFOrientation == 6,
                    "平场导出快照错误")
        var control = job.asset
        control.url = urls[0]
        control.rawEXIFOrientation = 1
        let controlURL = folder.appendingPathComponent("control.tif")
        try await pipeline.export(asset: control, flatFieldProfile: profile, to: controlURL, recipe: job.recipe)
        func read(_ url: URL) throws -> CGImage {
            let source = try requireValue(CGImageSourceCreateWithURL(url as CFURL, nil), "无法打开平场成品")
            return try requireValue(CGImageSourceCreateImageAtIndex(source, 0, nil), "无法读取平场成品")
        }
        let result = try read(job.destinationURL), expected = try read(controlURL)
        try require(samePixels(result, expected), "队列平场成品与传感器坐标参考不符")
        print("✓ 传感器平场 EXIF 1 → 6/8/3/5 整卷验证、追加、预览、缩略图与队列 TIFF 像素一致")
    }

    @MainActor
    private static func checkRAWStripTemplate(root: URL) async throws {
        let pipeline = ImagePipeline()
        let frames = [
            FilmStripFrame(index: 1, crop: NormalizedRect(x: 0.0625, y: 0.125, width: 0.25, height: 0.625)),
            FilmStripFrame(index: 2, crop: NormalizedRect(x: 0.5, y: 0.25, width: 0.375, height: 0.5))
        ]
        let rotated = [
            NormalizedRect(x: 0.6875, y: 0.25, width: 0.25, height: 0.625),
            NormalizedRect(x: 0.125, y: 0.25, width: 0.375, height: 0.5)
        ]
        for legacySource in [true, false] {
            let folder = root.appendingPathComponent(legacySource ? "strip-legacy" : "strip-sensor")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = try writeDNG(in: folder, flag: 6)
            let old = FilmAsset(url: url)
            let sensor = FilmAsset(url: url, rawSourceOrientation: .sensor, rawEXIFOrientation: 6)
            let source = legacySource ? old : sensor
            let target = legacySource ? sensor : old
            let store = try await openLibrary(at: folder, assets: [old, sensor])
            await store.selectAsset(source.id)
            store.beginFilmStripSplit()
            try await waitUntil("分帧模板来源预览") { store.filmStripSplitDraft != nil }
            try store.saveFilmStripTemplate(named: "长条", axis: .horizontal, frames: frames)
            store.cancelFilmStripSplit()
            let catalog = folder.appendingPathComponent("templates.json")
            let document = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: Data(contentsOf: catalog))
            let template = try requireValue(document.templates.first, "未保存 RAW 模板")
            try require(template.rawCoordinates == (legacySource ? .sensorRotated180 : .sensor),
                        "长条模板未保存实际预览坐标")

            await store.selectAsset(target.id)
            store.selectAllVisible()
            store.beginFilmStripSplit()
            try await waitUntil("混合分帧预览") { store.filmStripSplitDraft != nil }
            let draft = try requireValue(store.filmStripSplitDraft, "缺少分帧预览")
            let applied = template.frames(for: draft.previewRAWCoordinates)
            try require(draft.sourceAssetID == target.id && applied.map(\.crop) == rotated, "预览边界或编号错误")
            try store.saveFilmStripTemplate(named: "长条", axis: template.axis, frames: applied)
            let updated = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: Data(contentsOf: catalog))
            try require(updated.templates.count == 1 && updated.templates[0].rawCoordinates == draft.previewRAWCoordinates
                        && updated.templates[0].frames == applied, "同名覆盖没有更新坐标或保留原帧号")
            store.commitFilmStripFrames(
                sourceAssetIDs: draft.targetSourceAssetIDs, axis: template.axis,
                frames: template.frames, rawCoordinates: template.rawCoordinates
            )
            try require(store.flushPendingSave(), "套用模板后未保存")
            let children = try savedAssets(in: folder).filter(\.isVirtualFrame)
            try require(children.count == 4, "遗漏了批量分帧目标")
            for parent in [source, target] {
                let saved = children.filter { $0.sourceAssetID == parent.id }
                try require(saved.compactMap(\.sourceFrameIndex) == [1, 2], "帧号错误")
                let crops = parent.id == source.id ? frames.map(\.crop) : rotated
                for (offset, child) in saved.enumerated() {
                    var manual = child
                    manual.sourceCrop = crops[offset]
                    let actual = try await pipeline.preview(for: child).image
                    let expected = try await pipeline.preview(for: manual).image
                    try require(samePixels(actual, expected), "EXIF 6 模板第 \(offset + 1) 格与手工裁切像素不同")
                    try require(child.sourceCrop == crops[offset], "模板裁切框未按帧号写入")
                }
            }
        }
        let folder = root.appendingPathComponent("strip-untagged")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let legacy = FilmStripTemplate(name: "旧模板", axis: .horizontal, frames: frames)
        let catalog = folder.appendingPathComponent("templates.json")
        try JSONEncoder().encode(FilmStripTemplateDocument(templates: [legacy])).write(to: catalog)
        let strips = try [8, 3, 5].map { FilmAsset(url: try writeDNG(in: folder, flag: $0)) }
        let scan = FilmAsset(url: try writeSampleNegative(to: folder.appendingPathComponent("scan.png")))
        let store = try await openLibrary(at: folder, assets: strips + [scan])
        let loaded = try requireValue(store.customFilmStripTemplates.first, "旧模板目录载入失败")
        await store.selectAsset(scan.id)
        store.selectAllVisible()
        store.beginFilmStripSplit()
        try await waitUntil("旧模板混合分帧") { store.filmStripSplitDraft != nil }
        let draft = try requireValue(store.filmStripSplitDraft, "缺少扫描长条预览")
        try require(draft.previewRAWCoordinates == nil && draft.rawCoordinates[scan.id] == nil
                    && strips.compactMap { draft.rawCoordinates[$0.id] } == [.sensorRotated180, .sensor, .sensor],
                    "扫描图或旧坐标方向 8/3/5 识别错误")
        try store.saveFilmStripTemplate(named: "扫描", axis: .horizontal, frames: frames)
        let saved = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: Data(contentsOf: catalog))
        try require(saved.templates.count == 2 && saved.templates.allSatisfy { $0.rawCoordinates == nil },
                    "非 RAW 长条模板或旧模板不应写入 RAW 坐标")
        store.commitFilmStripFrames(
            sourceAssetIDs: draft.targetSourceAssetIDs, axis: loaded.axis,
            frames: loaded.frames, rawCoordinates: loaded.rawCoordinates
        )
        try require(store.flushPendingSave(), "旧模板分帧未保存")
        let children = try savedAssets(in: folder).filter(\.isVirtualFrame)
        for strip in strips + [scan] {
            try require(children.filter { $0.sourceAssetID == strip.id }.compactMap(\.sourceCrop) == frames.map(\.crop),
                        "旧模板套用后边界或编号改变")
        }
        print("✓ EXIF 6 新旧长条双向套用、同坐标批量分帧、同名覆盖与逐帧手工裁切像素一致，旧模板和扫描图兼容")
    }

    @MainActor
    private static func openLibrary(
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
        setenv("JNL_PRESETS_PATH", presetsURL.path, 1)
        try encoder.encode(DevelopmentPresetDocument(presets: presets)).write(to: presetsURL)
        let store = LibraryStore()
        try await waitUntil("载入 \(folder.lastPathComponent)") { store.selectedAssetID != nil }
        return store
    }

    private static func savedAssets(in folder: URL) throws -> [FilmAsset] {
        let data = try Data(contentsOf: folder.appendingPathComponent("library.json"))
        return try JSONDecoder().decode([FilmRoll].self, from: data).flatMap(\.assets)
    }

    private static func savedPresets(in folder: URL) throws -> [DevelopmentPreset] {
        let data = try Data(contentsOf: folder.appendingPathComponent("presets.json"))
        return try JSONDecoder().decode(DevelopmentPresetDocument.self, from: data).presets
    }

    private static func sampleLook() throws -> ColorLook {
        let cube = try CubeLUT(
            title: "A", size: 2, values: Array(repeating: RGBValue(red: 0.5, green: 0.4, blue: 0.2), count: 8)
        )
        return ColorLook(name: "暖调", sourceFilename: "warm.cube", cube: cube)
    }

    @MainActor
    private static func checkTemplateImport(root: URL) async throws {
        let folder = root.appendingPathComponent("strip-import")
        let input = try writeSampleNegative(to: root.appendingPathComponent("strip-import.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input)])
        let builtIn = store.builtInFilmStripTemplates[0]
        let first = folder.appendingPathComponent("built-in.jnltemplate.json")
        let second = folder.appendingPathComponent("rig.jnltemplate.json")
        let catalog = folder.appendingPathComponent("templates.json")
        store.exportFilmStripTemplate(builtIn, to: first)
        let custom = FilmStripTemplate(name: "机位", axis: builtIn.axis, frames: builtIn.frames, rawCoordinates: .sensor)
        store.exportFilmStripTemplate(custom, to: second)
        store.importFilmStripTemplates(from: [first, second])
        let bytes = try Data(contentsOf: catalog)
        let saved = try JSONDecoder().decode(FilmStripTemplateDocument.self, from: bytes).templates
        try require(saved.count == 2 && saved == store.customFilmStripTemplates
            && saved.allSatisfy { !$0.isBuiltIn && $0.id != builtIn.id && $0.name != builtIn.name }
            && saved.contains { $0.name == custom.name && $0.rawCoordinates == .sensor && $0.frames == custom.frames },
            "导入模板未保留机位坐标或覆盖了内置模板")
        try Data("invalid".utf8).write(to: second)
        store.importFilmStripTemplates(from: [first, second])
        let after = try Data(contentsOf: catalog)
        try require(bytes == after && saved == store.customFilmStripTemplates
            && store.showingError?.contains(second.lastPathComponent) == true, "模板批量导入失败后未完整回滚")
    }

    @MainActor
    private static func checkPresetImport(root: URL) async throws {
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
        print("✓ 预设跨库导入只清理缺失的 LUT，提示预设名和原文件名")
    }

    @MainActor
    private static func checkPresetImportRollback(root: URL) async throws {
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
        print("✓ 批量导入失败点名文件，内存和磁盘保留原预设")
    }

    @MainActor
    private static func closeForRestart(_ store: inout LibraryStore?) async throws {
        let closed: @MainActor @Sendable () -> Bool = { [weak store] in store == nil }
        store = nil
        try await waitUntil("重启前关闭原图库", closed)
    }

    private static func requireLibraryLocked(_ library: URL) throws {
        let fd = open(library.appendingPathExtension("lock").path, O_RDONLY)
        try require(fd >= 0, "缺少图库旁的锁文件")
        defer { close(fd) }
        try require(flock(fd, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK, "替换图库后不应丢锁")
    }

    @MainActor
    private static func checkLibraryLock(root: URL, image: URL) async throws {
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

        let reader = LibraryStore()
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
        let reopened = LibraryStore()
        try await waitUntil("释放锁后重开") { reopened.selectedAssetID == asset.id }
        reopened.setRating(4)
        try require(!reopened.isLibraryWriteProtected && reopened.flushPendingSave(), "释放锁后应可写")
        let updated = try savedAssets(in: folder)
        try require(updated.first?.rating == 4, "重开后修改未写入")
        print("✓ 同一图库只允许一个写入者，另一窗口不写图库、备份或四个侧文件，不启动导出；关闭后可重开保存")

        for code in [ENOTSUP, EOPNOTSUPP] {
            let volume = root.appendingPathComponent("no-flock-\(code)")
            let unsupported = try await LibraryWriter.$simulatedLockError.withValue(code) {
                try await openLibrary(at: volume, assets: [asset])
            }
            unsupported.setRating(1)
            try require(unsupported.flushPendingSave(), "不支持文件锁时保存失败")
            let photos = try savedAssets(in: volume)
            try require(unsupported.showingError == nil && !unsupported.isLibraryWriteProtected
                        && photos.first?.rating == 1, "不支持文件锁时应无提示地正常保存")
        }
        print("✓ 模拟 flock 返回 ENOTSUP 和 EOPNOTSUPP 时，图库照常写入且没有提示")
    }

    @MainActor
    private static func checkBackupWarning(root: URL, image: URL) async throws {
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
        print("✓ 备份写入失败只提示一次，图库照常保存，恢复后备份内容和设置中的时间与磁盘一致")
    }

    @MainActor
    private static func checkSideFileProtection(root: URL, image: URL) async throws {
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
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: side.path)
            defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: side.path) }
            let store = LibraryStore()
            try await waitUntil("载入无法另存的侧文件") { store.selectedAssetID == asset.id }
            let warning = store.showingError ?? ""
            try require((store.exportQueueWriteProtection != nil) == !partial, "应只保护无法另存的队列")
            let names = try manager.contentsOfDirectory(atPath: side.path)
            try require(!names.contains(where: { $0.contains(".damaged-") }), "副本应确实无法保存")
            try require(!store.isLibraryWriteProtected && store.customColorLooks.count == (partial ? 1 : 0),
                        "侧文件损坏不应锁定图库或丢弃可用 LUT")
            // Restoring permission must not make the next edit overwrite the only copy.
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: side.path)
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
        print("✓ 四种侧文件及部分损坏的 LUT 无法另存时保留原字节、逐项提示，不阻止退出或其他文件保存")
    }

    @MainActor
    private static func checkSideFileRetries(root: URL) async throws {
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
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        step(undo) { store.deleteColorLook(look) }
        try require(store.flushPendingSave(), "删除 LUT 后未保存")
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: presetFolder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: presetFolder.path) }
        undo.undo()
        try require(store.showingError?.contains("显影预设保存失败") == true, "撤销时未报告预设写入失败")
        let rejected = !store.flushPendingSave()
        let looks = folder.appendingPathComponent("looks.json")
        let catalog = try JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: looks))
        let blocked = try savedPresets(in: presetFolder)
        let photos = try savedAssets(in: folder)
        try require(blocked.first?.adjustments.colorLookID == nil && photos.first?.adjustments.colorLookID == look.id
                    && catalog.looks.first?.id == look.id, "预设目录只读时应保留旧预设，其他文件应照常写入")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: presetFolder.path)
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
        print("✓ 预设、LUT 和分帧模板分别在保存或退出时补写")
    }

    @MainActor
    private static func checkLookDeletion(root: URL) async throws {
        let folder = root.appendingPathComponent("delete-look")
        let input = try writeSampleNegative(to: root.appendingPathComponent("delete-look.png"))
        let look = try sampleLook()
        let settings = FilmAdjustments(exposure: 1.23, colorLookID: look.id)
        let preset = DevelopmentPreset(name: "旧预设", adjustments: settings.reusablePresetAdjustments)
        let photo = FilmAsset(url: input, isConverted: true, adjustments: settings)
        let store = try await openLibrary(at: folder, assets: [photo], looks: [look], presets: [preset])
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 删除 LUT、撤销、重做及再套用预设同步照片和预设引用")
    }

    @MainActor
    private static func checkUnavailableLook(root: URL) async throws {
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
        print("✓ 多选套用引用失效的旧预设保留其他参数并显示提示")
    }

    @MainActor
    private static func checkHealInterruption(root: URL, compactBitmap: Bool = false) async throws {
        let folder = root.appendingPathComponent(compactBitmap ? "heal-interruption-bitmap" : "heal-interruption")
        let exports = folder.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: folder.appendingPathComponent("dense.png"),
                                            width: compactBitmap ? 768 : 1_536, height: compactBitmap ? 512 : 1_024)
        var photo = FilmAsset(url: image)
        photo.adjustments.healSpots = (0..<96).map { i in
            let point = NormalizedPoint(x: (Double(i % 12) + 0.5) / 12, y: (Double(i / 12) + 0.5) / 8)
            return HealSpot(points: [point], radius: 0.02, source: .center, mode: .clone)
        }
        let retained = Mutex<Int?>(nil)
        let pipeline = ImagePipeline(observeHealBuffers: { usage in retained.withLock { $0 = usage.retainedBytes } })
        let output = exports.appendingPathComponent("cancelled.jpg")
        for exporting in [false, true] {
            let visited = Mutex(0)
            let task = Task {
                try await ImagePipeline.$beforeHealSpot.withValue({
                    if visited.withLock({ $0 += 1; return $0 == 3 }) {
                        withUnsafeCurrentTask { $0?.cancel() }
                    }
                }) {
                    if exporting {
                        try await pipeline.export(asset: photo, to: output)
                    } else {
                        _ = try await pipeline.preview(for: photo)
                    }
                }
            }
            do {
                try await task.value
                throw StoreDiagnosticFailure.failed("密集除尘未取消")
            } catch is CancellationError {}
            let cached = await pipeline.hasPreviewRepairs
            let files = try FileManager.default.contentsOfDirectory(atPath: exports.path)
            try require(visited.withLock { $0 } == 3 && !cached && files.isEmpty,
                        "取消后仍处理了 \(visited.withLock { $0 }) 个点，缓存 \(cached)，文件 \(files)")
            try checkNoExportFragments(exports)
        }
        let complete = try await pipeline.preview(for: photo)
        let fresh = try await ImagePipeline().preview(for: photo)
        let cached = await pipeline.hasPreviewRepairs
        let bytes = try requireValue(retained.withLock { $0 }, "取消后重试时没有生成除尘补丁")
        // Without sparse Metal textures the same 96 repairs can retain
        // more than 16 MiB. The smaller bitmap must always fit the cache.
        let fits = bytes <= 16 * 1_024 * 1_024
        try require(!compactBitmap || (fits && cached), "小位图重试后必须缓存：\(bytes) 字节")
        try require(cached == fits && complete.missingStep == nil && samePixels(complete.image, fresh.image),
                    "取消后重试的除尘像素或缓存不正确：\(bytes) 字节，缓存 \(cached)")
        photo.isConverted = true
        let store = try await openLibrary(at: folder, assets: [photo])
        store.exportSelection()
        ImagePipeline.$beforeHealSpot.withValue({ withUnsafeCurrentTask { $0?.cancel() } }) {
            store.enqueueExportDraft()
        }
        try await waitUntil("取消队列除尘") { store.exportJobs.first?.status.isFinished == true }
        let job = try requireValue(queueOnDisk(folder).jobs.first, "取消后队列缺失")
        let files = try FileManager.default.contentsOfDirectory(atPath: exports.path)
        try require(job.status == .cancelled && files.isEmpty, "取消后队列状态错误或遗留导出文件")
        try checkNoExportFragments(exports)
        print("✓ 密集除尘预览和导出在第 3/96 个修复点取消，无缓存和残留，重试像素一致")
    }

    @MainActor
    private static func checkFailedHealRead(root: URL) async throws {
        let folder = root.appendingPathComponent("failed-heal-read")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = try writeSampleNegative(to: folder.appendingPathComponent("read.png"), width: 1_024, height: 256)
        let original = FilmAsset(url: image, isConverted: true)
        var edited = original
        edited.adjustments.healSpots = [HealSpot(points: [.init(x: 0.1, y: 0.5)], radius: 0.08,
                                                 source: .init(x: 0.9, y: 0.5), mode: .clone)]
        let pipeline = ImagePipeline()
        let unhealed = try await pipeline.preview(for: original)
        try await ImagePipeline.$failedHealRead.withValue(2) {
            let degraded = try await pipeline.preview(for: edited)
            let cached = await pipeline.hasPreviewRepairs
            try require(!cached && samePixels(degraded.image, unhealed.image), "读取失败应整张退回未修复预览且不缓存")
            let output = folder.appendingPathComponent("failed.tif")
            let reason: String
            do {
                try await pipeline.export(asset: edited, to: output, recipe: .archivalTIFF)
                throw StoreDiagnosticFailure.failed("读取失败仍导出")
            } catch let error as ImagePipelineError {
                reason = error.localizedDescription
            }
            try require(reason.contains("除尘读取") && !FileManager.default.fileExists(atPath: output.path),
                        "除尘读取失败后未点名或写出了文件")
            let store = try await openLibrary(at: folder, assets: [edited])
            store.exportSelection()
            store.enqueueExportDraft()
            try await waitUntil("除尘读取失败入队") { store.exportJobs.first?.status.isFinished == true }
            let job = try requireValue(queueOnDisk(folder).jobs.first, "读取失败后队列缺失")
            try require(job.status == .failed && job.failureMessage == reason
                        && !FileManager.default.fileExists(atPath: job.destinationURL.path), "未保存除尘读取失败原因")
            try checkNoExportFragments(job.destinationURL.deletingLastPathComponent())
        }
        let retried = try await pipeline.preview(for: edited)
        let fresh = try await ImagePipeline().preview(for: edited)
        try require(!samePixels(retried.image, unhealed.image) && samePixels(retried.image, fresh.image),
                    "除尘读取恢复后没有重新计算修复")
        print("✓ 第 2 批除尘读取失败不缓存、不写成品，队列保留原因，恢复后逐位一致")
    }

    @MainActor
    private static func checkHealSourceRead(root: URL) async throws {
        let folder = root.appendingPathComponent("heal-source-read")
        let image = try writeSampleNegative(to: root.appendingPathComponent("sources.png"), width: 384, height: 256)
        let existing = HealSpot(points: [.init(x: 0.2, y: 0.5)], radius: 0.025, source: .center)
        let asset = FilmAsset(url: image, adjustments: FilmAdjustments(healSpots: [existing]))
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("选源前预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        store.beginHealSpotEditing()
        let point = NormalizedPoint(x: 0.6, y: 0.5)
        func saved() throws -> [HealSpot] {
            try require(store.flushPendingSave(), "选源后图库未保存")
            return try savedAssets(in: folder)[0].adjustments.resolvedHealSpots
        }
        ImagePipeline.$failedHealRead.withValue(1) { store.addHealSpot(points: [point]) }
        try await waitUntil("选源读取失败") { store.pendingHealSpots.isEmpty }
        let afterFailure = try saved()
        try require(afterFailure == [existing] && store.statusMessage == "除尘读取失败，请重试",
                    "读取失败后保存了 \(afterFailure.count) 个点，提示为 \(store.statusMessage)")

        store.addHealSpot(points: [point])
        let pending = try requireValue(store.pendingHealSpots.first, "缺少待选源点")
        let candidate = try await ImagePipeline().suggestHealSource(for: asset, spot: pending, otherSpots: [existing])
        let expected = try requireValue(candidate, "测试图应有候选取样源")
        try await waitUntil("恢复选源") { store.pendingHealSpots.isEmpty }
        let retried = try saved()
        try require(retried.count == 2 && retried[1].source == expected && expected != pending.source,
                    "读取恢复后应保存实际搜索到的来源")
        await store.renderSelectedPreview()
        ImagePipeline.$failedHealRead.withValue(1) { store.repickSelectedHealSource() }
        try await waitUntil("重新选源读取失败") { store.statusMessage != "正在重新寻找取样区域…" }
        let repicked = try saved()
        try require(repicked == retried && store.statusMessage == "除尘读取失败，请重试",
                    "重新选源读取失败应保留原取样源，提示为 \(store.statusMessage)")

        // No translation can place this entire stroke inside the scan.
        store.addHealSpot(points: [.init(x: 0, y: 0.5), .init(x: 1, y: 0.5)])
        let fallback = try requireValue(store.pendingHealSpots.first, "缺少待选源笔迹")
        try await waitUntil("无候选笔迹") { store.pendingHealSpots.isEmpty }
        let noCandidate = try saved()
        try require(noCandidate == retried + [fallback], "正常搜索无候选应保留就近取样")
        print("✓ 除尘添加和重新选源读取失败不改磁盘，重试保存搜索结果，无候选仍就近取样")
    }

    @MainActor
    private static func checkBitmapSeams() throws {
        let w = 1_536, h = 256
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        var input = HealRaster(width: w, height: h, pixels: [Float](repeating: 1, count: w * h * 4))
        for i in 0..<(w * h / 2) {
            for channel in 0..<3 { input.pixels[i * 4 + channel] = 0 }
        }
        func image(_ raster: HealRaster) -> CIImage {
            CIImage(bitmapData: raster.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
                    size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space)
                .transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
        }
        let spot = HealSpot(
            points: [.init(x: 0.0625, y: 0.3125), .init(x: 0.9375, y: 0.3125)],
            radius: 0.046875, source: .init(x: 0.0625, y: 0.8125), feather: 0, mode: .clone
        )
        var reference = input
        HealSpotRenderer.apply(spot.pixelSpot(imageWidth: w, imageHeight: h), to: &reference)
        var usage = HealBufferUsage()
        let healed = try ImagePipeline.$forceBitmapPatches.withValue(true) {
            try ImagePipeline().healed(image(input), spots: [spot], observeBuffers: { usage = $0 })
        }
        try require(usage.patches > 1, "笔迹须跨过多个位图补丁")
        func pixels(_ image: CIImage, _ transform: CGAffineTransform) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w * h * 4)
            context.render(image.transformed(by: transform), toBitmap: &data, rowBytes: w * 4,
                           bounds: image.extent, format: .RGBA8, colorSpace: space)
            return data
        }
        let translation = CGAffineTransform(translationX: 0.375, y: 0.375)
        for transform in [CGAffineTransform.identity, translation, translation.rotated(by: 0.013)] {
            let actual = pixels(healed, transform), expected = pixels(image(reference), transform)
            var missing = 0, maximum = 0
            for i in actual.indices {
                if i.isMultiple(of: 4), expected[i] == 255 && actual[i] < 128 { missing += 1 }
                maximum = max(maximum, abs(Int(actual[i]) - Int(expected[i])))
            }
            let tolerance = transform.b == 0 ? 0 : 1
            try require(missing == 0 && maximum <= tolerance, "位图除尘接缝：漏 \(missing) px，最大差 \(maximum)")
        }
        print("✓ 跨 \(usage.patches) 个位图补丁的白色笔迹在平移和旋转后没有接缝")
    }

    @MainActor
    private static func checkFloatBitmapSeams() throws {
        let w = 1_536, h = 256
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .workingFormat: CIFormat.RGBAh.rawValue,
                                          .cacheIntermediates: false])
        let transform = CGAffineTransform(translationX: 12.375, y: 1.375).rotated(by: 0.013)
            .scaledBy(x: 0.913, y: 0.913)
        let spot = HealSpot(
            points: [.init(x: 0.0625, y: 0.3125), .init(x: 0.9375, y: 0.3125)],
            radius: 0.046875, source: .init(x: 0.0625, y: 0.8125), feather: 0, mode: .clone
        )
        func image(_ raster: HealRaster) -> CIImage {
            CIImage(bitmapData: raster.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
                    size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space)
                .transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: CGFloat(h)))
        }
        func pixels(_ image: CIImage) -> [Float] {
            var data = [Float](repeating: 0, count: w * h * 4)
            context.render(image.transformed(by: transform), toBitmap: &data, rowBytes: w * 16,
                           bounds: image.extent, format: .RGBAf, colorSpace: space)
            return data
        }
        // Three full-width scans put each class on both sides of every seam.
        for (name, alpha, gain) in [("alpha 0.5", Float(0.5), Float(0.5)),
                                    ("alpha > 1", 1.001953125, 1), ("超白 RGB", 1, 2)] {
            var input = HealRaster(width: w, height: h, pixels: [Float](repeating: alpha, count: w * h * 4))
            for y in 0..<h {
                for x in 0..<w {
                    let i = (y * w + x) * 4
                    input.pixels[i] = gain * (y < h / 2 ? 0.125 : 0.875)
                    input.pixels[i + 1] = gain * Float(x % 2)
                    input.pixels[i + 2] = gain * Float(y % 2)
                }
            }
            var reference = input
            HealSpotRenderer.apply(spot.pixelSpot(imageWidth: w, imageHeight: h), to: &reference)
            var usage = HealBufferUsage()
            let healed = try ImagePipeline.$forceBitmapPatches.withValue(true) {
                try ImagePipeline().healed(image(input), spots: [spot], observeBuffers: { usage = $0 })
            }
            try require(usage.bitmapBatches > 1 && reference.pixels != input.pixels, "笔迹未跨位图补丁")
            // Upload the CPU result in one top-down bitmap. Keep the same mask,
            // background and orientation so only the patch split can affect sampling.
            let strip = (64..<96).reversed().flatMap { y in
                reference.pixels[((y * w + 64) * 4)..<((y * w + w - 64) * 4)]
            }
            let width = w - 128
            let single = CIImage(
                bitmapData: strip.withUnsafeBytes { Data($0) }, bytesPerRow: width * 16,
                size: CGSize(width: width, height: 32), format: .RGBAf, colorSpace: nil
            ).transformed(by: CGAffineTransform(translationX: 64, y: 64))
            let coverage = CIImage(color: .white).cropped(to: single.extent).samplingNearest()
            let unsplit = try ImagePipeline().healed(
                image(input), spots: [spot], cached: [HealPatch(image: single, coverage: coverage)]
            )
            let actual = pixels(healed), expected = pixels(unsplit)
            let seam = CGPoint(x: w / 2, y: 80).applying(transform)
            let center = ((h - 1 - Int(seam.y)) * w + Int(seam.x)) * 4
            try require(actual[center] == gain * 0.875 && actual[center + 3] == alpha,
                        "接缝处未保留仿制颜色或透明度")
            var maximum: Float = 0, different = 0
            for i in stride(from: 0, to: actual.count, by: 4) {
                var delta: Float = 0
                for channel in 0..<4 {
                    let error = abs(actual[i + channel] - expected[i + channel])
                    delta = error.isFinite ? max(delta, error) : .infinity
                }
                if delta != 0 { different += 1 }
                maximum = max(maximum, delta)
            }
            print("· RGBAh → RGBAf \(name)，\(usage.bitmapBatches) 块 → \(usage.patches) 张位图，最大差 \(maximum)，差异 \(different) px")
            try require(maximum <= 1.0 / 255, "\(name) 跨补丁缩放旋转后超出容差")
        }
    }

    private static func syntheticChartSamples(base: RGBValue, dense: RGBValue) -> [RGBValue] {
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

    @MainActor
    private static func checkPreviewWarning(root: URL, image: URL) async throws {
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
        PipelineKernels.$unavailableFunction.withValue("jnlFlatField") { store.setFlatFieldEnabled(true) }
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
        await PipelineKernels.$unavailableFunction.withValue("jnlFlatField") {
            await store.renderSelectedPreview(forceAnalysis: true)
        }
        try require(store.previewMissingStep != nil, "再次降级未提示")
        store.clearSelection()
        try require(store.previewImage == nil && store.previewMissingStep == nil, "清除预览后仍有降级提示")
        print("✓ 启用成功消息不覆盖平场降级提示，完整预览或清除画面后提示消失")
    }

    @MainActor
    private static func checkChartPreview(root: URL) async throws {
        let w = 192, h = 128
        let base = RGBValue(red: 0.8, green: 0.6, blue: 0.4)
        let dense = RGBValue(red: 0.032, green: 0.024, blue: 0.016)
        let patches = syntheticChartSamples(base: base, dense: dense)
        var pixels = [Float](), field = [Float]()
        for y in 0..<h {
            for x in 0..<w {
                let patch = patches[(y / 32) * 6 + x / 32]
                pixels += [Float(patch.red), Float(patch.green), Float(patch.blue), 1]
                let value = 0.5 + Float(x) / 8_000
                field += [value, value, value, 1]
            }
        }
        let image = CIImage(bitmapData: pixels.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
                            size: CGSize(width: w, height: h), format: .RGBAf,
                            colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB))
        let url = root.appendingPathComponent("chart.png")
        try CIContext().writePNGRepresentation(of: image, to: url, format: .RGBA8,
                                               colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: field, width: w, height: h, sourceFilename: "field.png", sourcePixelWidth: w, sourcePixelHeight: h
        )
        let revision = profile.renderRevision
        let calibration = DensityCalibration(
            filmBase: DensityReference(linearRGB: base, sourceFlatFieldRevision: revision),
            maximumDensity: DensityReference(linearRGB: dense, sourceFlatFieldRevision: revision)
        )
        var photo = FilmAsset(url: url, isConverted: true)
        photo.adjustments.densityCalibration = calibration
        func open(_ folder: URL) async throws -> LibraryStore {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let library = folder.appendingPathComponent("library.json")
            configureEnvironment(root: folder, library: library)
            let roll = FilmRoll(name: "色卡", flatFieldProfile: profile, assets: [photo])
            try JSONEncoder().encode([roll]).write(to: library)
            let store = LibraryStore()
            try await waitUntil("色卡预览") { store.previewShowsSelectedPhoto && !store.isRendering }
            return store
        }
        func fit(_ store: LibraryStore, in folder: URL) async throws -> DensityCalibration {
            store.showingError = nil
            store.beginColorCheckerCalibration()
            store.colorCheckerCorners = [
                .init(x: 1.0 / 12, y: 0.125), .init(x: 11.0 / 12, y: 0.125),
                .init(x: 11.0 / 12, y: 0.875), .init(x: 1.0 / 12, y: 0.875)
            ]
            store.applyColorCheckerCalibration()
            try await waitUntil("色卡拟合") { !store.isCalibratingColorChecker }
            try require(store.flushPendingSave(), "色卡图库保存失败")
            return try requireValue(savedAssets(in: folder)[0].adjustments.densityCalibration, "丢失原有锚点")
        }

        let cleanFolder = root.appendingPathComponent("chart-clean")
        let clean = try await open(cleanFolder)
        let control = try await fit(clean, in: cleanFolder)
        try require(control.hasColorChartCalibration && control.colorChart != nil,
                    "完整参考预览校准失败，\(clean.showingError ?? clean.statusMessage)")
        let folder = root.appendingPathComponent("chart-retry")
        let store = try await open(folder)
        await PipelineKernels.$unavailableFunction.withValue("jnlFlatField") {
            await store.renderSelectedPreview(forceAnalysis: true)
        }
        let analysis = try requireValue(store.filmAnalysis, "缺少降级分析")
        let actual = try requireValue(store.activeDensityProfile, "缺少检查器密度说明")
        let expected = DensityDevelopmentProfile(analysis: analysis, sourceFlatFieldRevision: nil)
        let refused = try await fit(store, in: folder)
        try require(analysis.sourceFlatFieldRevision == nil && actual == expected
                    && !actual.usesManualBase && !actual.usesManualMaximumDensity
                    && refused == calibration && store.showingError == "请等待完整预览后再校准",
                    "降级时检查器手动锚点 \(actual.usesManualBase)/\(actual.usesManualMaximumDensity)，落盘拟合 \(refused.hasColorChartCalibration)，\(store.showingError ?? store.statusMessage)")
        await store.renderSelectedPreview(forceAnalysis: true)
        try require(store.activeDensityProfile?.usesManualBase == true
                    && store.activeDensityProfile?.usesManualMaximumDensity == true, "恢复后应使用手动锚点")
        var retried = try await fit(store, in: folder)
        retried.colorChart?.fittedAt = control.colorChart!.fittedAt
        try require(retried == control, "恢复完整预览后的色卡校准与未降级对照不一致")
        let swappedFolder = root.appendingPathComponent("chart-swapped")
        let swapped = try await open(swappedFolder)
        // Same ID, path, dimensions and valid chart, different file identity.
        try Data(contentsOf: url).write(to: url, options: .atomic)
        let stale = try await fit(swapped, in: swappedFolder)
        try require(stale == calibration && swapped.showingError == "请等待完整预览后再校准",
                    "原片在预览后被替换，仍用旧分析校准")
        print("✓ 降级检查器使用实际锚点，拒绝平场版本或原片不符的拟合，恢复校准与未降级对照一致")
    }

    @MainActor
    private static func checkDegradedPreview(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("degraded-flat")
        var pixels = [Float](repeating: 0.5, count: 96 * 64 * 4)
        for i in 0..<(96 * 64) {
            for channel in 0..<3 { pixels[i * 4 + channel] += Float(i % 96) / 500 }
        }
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: pixels, width: 96, height: 64, sourceFilename: "gradient.png",
            sourcePixelWidth: 96, sourcePixelHeight: 64
        )
        var old = FilmAnalysis.fallback
        old.sourceFlatFieldRevision = profile.renderRevision
        old.aperture = .init(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
        var photo = FilmAsset(url: image, isConverted: true, filmAnalysis: old)
        photo.adjustments.preserveSprockets = false
        let pending = FilmAsset(url: image, filename: "pending.png")
        let reference = try await ImagePipeline().preview(for: photo, forceAnalysis: true)
        let aperture = try requireValue(reference.analysis?.effectiveAperture, "缺少未校正的画幅")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let library = folder.appendingPathComponent("library.json")
        configureEnvironment(root: folder, library: library)
        let roll = FilmRoll(name: "降级", flatFieldProfile: profile, assets: [photo, pending])
        try JSONEncoder().encode([roll]).write(to: library)
        let store = try await PipelineKernels.$unavailableFunction.withValue("jnlFlatField") {
            let store = LibraryStore()
            try await waitUntil("初始预览") { store.previewAssetID == photo.id && !store.isRendering }
            await store.renderSelectedPreview(forceAnalysis: true)
            let mapper = store.previewCoordinateMapper
            let size = store.previewImage?.size
            try require(mapper.sourceViewport == aperture && aperture != old.aperture
                        && size == CGSize(width: reference.image.width, height: reference.image.height),
                        "降级预览映射未使用实际裁剪的画幅")
            let point = NormalizedPoint(x: aperture.x + 0.2 * aperture.width, y: aperture.y + 0.7 * aperture.height)
            let display = mapper.displayPoint(forSourcePoint: point)
            let back = mapper.sourcePoint(forDisplayPoint: display)
            try require(abs(display.x - 0.2) < 1e-8 && abs(display.y - 0.3) < 1e-8
                        && abs(point.x - back.x) < 1e-8 && abs(point.y - back.y) < 1e-8, "降级坐标往返错误")
            await store.loadThumbnail(for: photo)
            let thumb = try requireValue(
                store.thumbnails[photo.id]?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil), "缺少降级缩略图"
            )
            try require(!store.thumbnailIsCurrent(for: photo) && samePixels(thumb, reference.image),
                        "降级缩略图应按实际画幅显示且不作为正常平场命中")
            store.startBatchConversion()
            try await waitUntil("降级批处理") { !store.isBatchRunning }
            try require(store.flushPendingSave(), "降级图库未保存")
            let saved = try savedAssets(in: folder)
            try require(saved[0].filmAnalysis == old, "降级分析覆盖了已保存的平场分析")
            try require(!saved[1].isConverted && store.statusMessage.contains("平场"), "降级去色罩未报告失败")
            return store
        }
        await store.loadThumbnail(for: photo)
        let actual = try requireValue(store.thumbnails[photo.id]?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                      "恢复平场后缺少缩略图")
        let fresh = try await ImagePipeline().thumbnail(for: photo, flatFieldProfile: profile)
        try require(store.thumbnailIsCurrent(for: photo) && samePixels(actual, fresh)
                    && !samePixels(reference.image, fresh), "恢复平场后仍显示降级缩略图")
        try await PipelineKernels.$unavailableFunction.withValue("jnlFlatField") {
            let manual = NormalizedRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
            store.setManualAperture(manual)
            try require(store.flushPendingSave(), "降级手动画幅未保存")
            let edited = try savedAssets(in: folder)[0]
            var expected = old
            expected.setManualAperture(manual)
            try require(edited.filmAnalysis == expected, "手动画幅不应把临时分析写入图库")
            await store.renderSelectedPreview()
        }
        print("✓ 平场降级预览按实际画幅映射，原分析保留，批处理报告失败，恢复后重建缩略图")
    }

    @MainActor
    private static func checkLensCorrection(root: URL) async throws {
        let url = try writeDNG(in: root, flag: 1, lensCorrection: true)
        let raw = try requireValue(CIRAWFilter(imageURL: url), "无法读取镜头校正 DNG")
        try require(raw.isLensCorrectionSupported && raw.isLensCorrectionEnabled, "合成 DNG 的镜头校正未默认开启")
        let reads = Mutex(0)
        let pipeline = ImagePipeline { _ in reads.withLock { $0 += 1 } }
        var photo = await pipeline.importSources([url])[0]
        photo.adjustments.healSpots = [
            HealSpot(points: [.init(x: 0.12, y: 0.2)], radius: 0.09,
                     source: .init(x: 0.8, y: 0.7), mode: .clone)
        ]
        let profile = try await pipeline.makeFlatFieldProfile(from: url)
        let output = root.appendingPathComponent("lens.tif")
        try await PipelineKernels.$unavailableFunction.withValue("jnlHealBackground") {
            try await pipeline.export(asset: photo, to: output, recipe: .archivalTIFF)
        }
        let file = try requireValue(CGImageSourceCreateWithURL(output as CFURL, nil), "缺少镜头校正导出")
        try require(CGImageSourceCreateImageAtIndex(file, 0, nil) != nil, "镜头校正 RAW 不需要除尘背景内核")
        for size: CGFloat in [1_800, 4_096] {
            for (flat, failed, reuse) in [(false, false, false), (true, true, false), (false, false, true),
                                           (true, false, false), (true, true, false), (true, false, true)] {
                let count = reads.withLock { $0 }
                try await PipelineKernels.$unavailableFunction.withValue(failed ? "jnlFlatField" : nil) {
                    func render(_ renderer: ImagePipeline) async throws -> CGImage {
                        let field = flat ? profile : nil
                        if size > 2_000 {
                            return try await renderer.detailPreview(for: photo, flatFieldProfile: field, maxDimension: size)
                        }
                        return try await renderer.preview(for: photo, flatFieldProfile: field, maxDimension: size).image
                    }
                    let actual = try await render(pipeline), fresh = try await render(ImagePipeline())
                    try require(samePixels(actual, fresh), "镜头校正、平场降级切换后除尘像素与冷渲染不同")
                    try require(reads.withLock { $0 } == count + (reuse ? 0 : 1), "降级修复不应读写缓存")
                }
            }
        }
        print("✓ 镜头校正 DNG 无需除尘背景，交替平场降级的预览和高清预览均与冷渲染逐位一致")
    }

    @MainActor
    private static func checkRequiredRenderSteps(root: URL, image: URL) async throws {
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: Array(repeating: 0.5, count: 96 * 64 * 4), width: 96, height: 64,
            sourceFilename: "light.png", sourcePixelWidth: 96, sourcePixelHeight: 64
        )
        var edited = FilmAsset(url: image, isConverted: true)
        edited.adjustments.neutralWhiteBalance = NeutralWhiteBalance(
            point: .center, sampledColor: RGBValue(red: 0.5, green: 0.4, blue: 0.3),
            gains: RGBValue(red: 0.9, green: 1, blue: 1.2)
        )
        edited.adjustments.localAdjustments = [RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: 1))]
        edited.adjustments.colorGrading = ThreeWayColorGrading(shadows: TonalColorAdjustment(hueDegrees: 90, amount: 0.5))
        edited.adjustments.skinProtection = 0.6
        edited.adjustments.monochrome = MonochromeSettings(filter: .red, toning: .sepia)
        edited.adjustments.toneCurve = ToneCurve(master: CurveStyle.soft.points)
        edited.adjustments.healSpots = [HealSpot(points: [.center])]
        var neutral = FilmAsset(url: image, isConverted: true)
        neutral.adjustments.preserveSprockets = false
        neutral.adjustments.neutralWhiteBalance = edited.adjustments.neutralWhiteBalance
        neutral.adjustments.neutralWhiteBalance?.strength = 0
        neutral.adjustments.skinProtection = 1
        neutral.adjustments.toneCurve = ToneCurve()
        neutral.adjustments.localAdjustments = [RadialLocalAdjustment(isEnabled: false, tone: LocalToneAdjustment(exposure: 1))]
        neutral.adjustments.healSpots = [HealSpot(points: [.center], isEnabled: false)]

        let cases = [
            ("jnlNeutralWhiteBalance", "白平衡"), ("jnlThreeWayGrade", "调色"),
            ("jnlNegative", "显影"), ("jnlFilmEdge", "片边"), ("jnlLocalTone", "局部调整"),
            ("jnlSkinProtection", "肤色保护"), ("jnlFlatField", "平场"), ("jnlHealBackground", "除尘背景"),
            ("jnlHealReplace", "除尘合成"), ("jnlMonochrome", "黑白"), ("jnlPrintToning", "暗房调色"),
            ("jnlToneCurve", "色调曲线")
        ]
        for (name, label) in cases {
            var edited = edited
            if name == "jnlHealReplace" { edited.adjustments.straightenDegrees = 1.5 }
            try await PipelineKernels.$unavailableFunction.withValue(name) {
                let pipeline = ImagePipeline()
                let flat = name == "jnlFlatField" ? profile : nil
                let output = root.appendingPathComponent("\(name).jpg")
                let reason: String?
                do {
                    _ = try await pipeline.export(asset: edited, flatFieldProfile: flat, to: output)
                    reason = nil
                } catch {
                    reason = error.localizedDescription
                }
                try require(!FileManager.default.fileExists(atPath: output.path) && reason?.contains(label) == true,
                            "\(label)不可用时应停止写出并点名步骤，实际为\(reason ?? "导出成功")")
                let frame = try await pipeline.preview(for: edited, flatFieldProfile: flat)
                let thumb = try await pipeline.thumbnail(for: edited, flatFieldProfile: flat)
                let detail = try await pipeline.detailPreview(for: edited, flatFieldProfile: flat, maxDimension: 256)
                for preview in [frame.image, thumb, detail] {
                    let data = try requireValue(pixelData(preview), "缺少预览像素")
                    let bytes = try requireValue(CFDataGetBytePtr(data), "无法读取预览")
                    defer { withExtendedLifetime(data) {} }
                    let stride = preview.bitsPerPixel / 8
                    let middle = bytes + (preview.height / 2) * preview.bytesPerRow
                    try require((1..<preview.width).contains { memcmp(middle, middle + $0 * stride, stride) != 0 },
                                "\(label)失败后预览不应空白")
                }
                if name == "jnlHealReplace" {
                    var native = edited
                    native.adjustments.straightenDegrees = nil
                    let file = root.appendingPathComponent("native.tif")
                    try await pipeline.export(asset: native, to: file, recipe: .archivalTIFF)
                    try require(CGImageSourceCreateWithURL(file as CFURL, nil) != nil, "原尺寸除尘不依赖重采样合成")
                }
                let unused = name == "jnlNegative" ? FilmAsset(url: image) : neutral
                _ = try await pipeline.export(asset: unused, to: output)
                let source = try requireValue(CGImageSourceCreateWithURL(output as CFURL, nil), "未写出\(label)对照图")
                try require(CGImageSourceCreateImageAtIndex(source, 0, nil) != nil, "无需\(label)时成品应能解码")

                let folder = root.appendingPathComponent("queue-\(name)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let library = folder.appendingPathComponent("library.json")
                configureEnvironment(root: folder, library: library)
                let roll = FilmRoll(name: "测试", flatFieldProfile: flat, assets: [edited])
                try JSONEncoder().encode([roll]).write(to: library)
                let store = LibraryStore()
                try await waitUntil("载入\(label)照片") { store.selectedAssetID == edited.id }
                store.exportSelection()
                store.enqueueExportDraft()
                try await waitUntil("队列\(label)") { store.exportJobs.first?.status.isFinished == true }
                let job = try requireValue(queueOnDisk(folder).jobs.first, "队列缺失")
                try require(job.status == .failed && job.failureMessage == reason
                            && !FileManager.default.fileExists(atPath: job.destinationURL.path), "队列未保留\(label)失败原因")
                try checkNoExportFragments(job.destinationURL.deletingLastPathComponent())
            }
        }
        print("✓ 必需的 9 个渲染步骤失败时导出和队列均拒绝写出，预览可用，未使用的步骤不阻止导出")
    }

    @MainActor
    private static func checkLookExportWarning(root: URL) async throws {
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
        print("✓ 已在磁盘队列中读到 LUT 警告，检查器能识别并移除缺失引用")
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
        try require(CGImageSourceCreateWithURL(completed.destinationURL as CFURL, nil) != nil, "缺失 LUT 时仍应导出图像")
        print("✓ 旧照片的失效 LUT 可移除，导出任务入队、暂停补写、完成均带警告")
    }

    @MainActor
    private static func checkSplitSelection(root: URL) async throws {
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
        print("✓ 含扩展名的搜索和评分筛选下分帧，可见画格与操作对象一致")
    }

    @MainActor
    private static func checkAutomaticBatchSplit(root: URL) async throws {
        let counts = [4, 6]
        let sources = try counts.map { count in
            FilmAsset(url: try writeSampleNegative(
                to: root.appendingPathComponent("strip-\(count).png"), width: count * 160, height: 112, strip: true
            ))
        }
        let store = try await openLibrary(at: root.appendingPathComponent("split-auto"), assets: sources)
        await store.selectAsset(sources[0].id)
        store.selectAllVisible()
        store.beginFilmStripSplit()
        try await waitUntil("长条识别预览") { !store.isAnalyzingFilmStrip }
        let draft = try requireValue(store.filmStripSplitDraft, "没有批量分帧预览")
        let state = FilmStripSplitState(draft: draft)
        state.setBatchMode(.automaticPerStrip, draft: draft)
        try require(state.frames.count == counts[0], "首张长条应识别 4 格")
        state.commit(draft, in: store)
        try await waitUntil("逐条识别长条") { !store.isAnalyzingFilmStrip }
        let actual = sources.map { source in store.selectedAssets.filter { $0.sourceAssetID == source.id }.count }
        try require(actual == counts && store.selectedAssets.count == 10, "逐条自动识别应创建 4 和 6 格，实际为 \(actual)")
        try require(store.flushPendingSave(), "逐条自动识别未保存")
        print("✓ 逐条自动识别不同长度的长条，分别创建 4 和 6 个画格")
    }

    @MainActor
    private static func checkSplitSelectAll(root: URL) async throws {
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
        print("✓ 分帧后立即全选仍渲染主选画格")
    }

    @MainActor
    private static func checkMixedHealSpots(root: URL) async throws {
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
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        try require(store.flushPendingSave(), "停用已审点后保存失败")
        let disk = try savedAssets(in: folder)[0].adjustments.resolvedHealSpots
        let outlines = disk.map(HealSpotOutline.init)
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
        print("✓ 应用、丢弃候选都保留手工点、红外点及已审后停用的自动点")
    }

    @MainActor
    private static func checkExportMemory(root: URL) async throws {
        let folder = root.appendingPathComponent("export-memory")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appendingPathComponent("0.tif")
        try autoreleasepool { try writeDetailNegative(to: original, width: 3_000, height: 2_000) }
        let analysis = try await ImagePipeline().densityAnalysis(for: FilmAsset(url: original, isConverted: true))
        let assets = try (0..<8).map { index in
            let url = folder.appendingPathComponent("\(index).tif")
            if index > 0 { try FileManager.default.copyItem(at: original, to: url) }
            var asset = FilmAsset(url: url, isConverted: true, filmAnalysis: analysis)
            asset.adjustments.healSpots = [HealSpot(points: [.center], source: .init(x: 0.45, y: 0.4))]
            asset.adjustments.localAdjustments = [RadialLocalAdjustment()]
            return asset
        }
        let store = try await openLibrary(at: folder, assets: assets)
        try await waitUntil("导出前预览") {
            store.previewShowsSelectedPhoto && !store.isRendering && store.thumbnails.count == assets.count
        }
        var samples: [Double] = []
        store.beforeExportCommit = { _ in
            var info = task_vm_info_data_t()
            let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(capacity)
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
                }
            }
            try require(status == KERN_SUCCESS && info.phys_footprint > 0, "无法读取导出内存")
            samples.append(Double(info.phys_footprint) / 1e6)
        }
        store.selectAllVisible()
        store.exportRecipe = .archivalTIFF
        store.exportSelection()
        store.enqueueExportDraft()
        try await waitUntil("整卷 TIFF 导出", timeout: .seconds(90)) { store.finishedExportCount == assets.count }
        let jobs = try queueOnDisk(folder).jobs
        try require(jobs.count == assets.count && samples.count == assets.count, "整卷导出缺少任务或采样")
        // Decode only after sampling so verification does not prime ImageIO between jobs.
        var reference: CGImage?
        for job in jobs {
            try autoreleasepool {
                guard job.status == .completed, job.failureMessage == nil,
                      let source = CGImageSourceCreateWithURL(job.destinationURL as CFURL, nil),
                      let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                      image.width == 3_000, image.height == 2_000, image.bitsPerComponent == 16,
                      tiffCompression(source) == 1,
                      let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
                      CGImageMetadataCopyStringValueWithPath(xmp, nil, "dc:title" as CFString) as String? == job.metadata?.title
                else { throw StoreDiagnosticFailure.failed("整卷 TIFF 成品异常：\(job.filename)") }
                if let reference {
                    try require(samePixels(reference, image), "相同原片的导出像素不一致：\(job.filename)")
                } else {
                    reference = image
                }
            }
        }
        // M4: the old writer added 48 MB per frame, the new one about zero.
        // Allow 128 MB across the last four jobs for surface pool fluctuations.
        let half = samples.count / 2
        let growth = (samples[samples.count - 1] - samples[half - 1]) / Double(half)
        let report = "8 张 TIFF 导出 footprint（MB）\(samples.map { Int($0) })，后半卷 \(String(format: "%.2f", growth)) MB/张"
        try require(growth < 32, report)
        print("✓ \(report)")
    }

    private static func checkTIFFMetadata(root: URL, source: URL) async throws {
        let pipeline = ImagePipeline()
        let asset = FilmAsset(url: source)
        let metadata = ExportMetadata(title: "扫描 & 测试", rating: 3, colorLabel: 1)
        var recipe = ExportRecipe(format: .tiff, bitDepth: .eight, colorSpace: .adobeRGB1998)
        var digests: [SHA256.Digest] = []
        for enabled in [true, false] {
            recipe.embedsMetadata = enabled
            let url = root.appendingPathComponent("metadata-\(enabled).tif")
            let written = try await pipeline.export(asset: asset, to: url, recipe: recipe, metadata: metadata)
            guard written, let file = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(file, 0, nil),
                  image.bitsPerComponent == 8, image.colorSpace?.name == CGColorSpace.adobeRGB1998
            else { throw StoreDiagnosticFailure.failed("8 位 TIFF 位深或色彩空间异常") }
            // 0.23 wrote 8-bit TIFF with LZW; uncompressed files are several times larger.
            try require(tiffCompression(file) == 5, "8 位 TIFF 未使用 LZW 压缩：\(tiffCompression(file) ?? 0)")
            let title = CGImageSourceCopyMetadataAtIndex(file, 0, nil).flatMap {
                CGImageMetadataCopyStringValueWithPath($0, nil, "dc:title" as CFString) as String?
            }
            try require(title == (enabled ? metadata.title : nil), "TIFF 元数据开关异常")
            digests.append(try exportDigest(url))
        }
        try require(digests[0] == digests[1], "写入 XMP 改变了 TIFF 像素")
        print("✓ 8 位 Adobe RGB TIFF 保留元数据开关与 LZW 压缩，写入 XMP 前后像素一致")
    }

    private static func tiffCompression(_ source: CGImageSource) -> Int? {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let tiff = properties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        return (tiff?[kCGImagePropertyTIFFCompression] as? NSNumber)?.intValue
    }

    @MainActor
    private static func checkQueuedHeal(root: URL) async throws {
        let folder = root.appendingPathComponent("queued-heal")
        let exports = folder.appendingPathComponent("exports")
        try FileManager.default.createDirectory(at: exports, withIntermediateDirectories: true)
        let input = try writeSampleNegative(to: folder.appendingPathComponent("scan.png"), width: 960, height: 640)
        var photo = FilmAsset(url: input)
        photo.adjustments = .neutral
        // Copy from the bright film edge at the opposite corner.
        photo.adjustments.healSpots = [HealSpot(
            points: [NormalizedPoint(x: 0.1, y: 0.1)], radius: 0.06,
            source: NormalizedPoint(x: 0.996, y: 0.996), mode: .clone
        )]
        let job = ExportJob(asset: photo, destinationURL: exports.appendingPathComponent("healed.tif"), recipe: .archivalTIFF)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: folder.appendingPathComponent("queue.json"))
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = LibraryStore()
        try await waitUntil("远源除尘队列导出") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "除尘导出未写回队列")
        guard saved.status == .completed, let source = CGImageSourceCreateWithURL(saved.destinationURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let target = image.cropping(to: CGRect(x: 96, y: 575, width: 1, height: 1)) else {
            throw StoreDiagnosticFailure.failed("无法读取除尘队列成品")
        }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try requireValue(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), "无法读取队列除尘像素")
        context.draw(target, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        try require(image.width == 960 && image.height == 640 && pixel[0] > 205, "队列成品未仿制对角片边 \(pixel)")
        print("✓ 从磁盘队列恢复的全尺寸 TIFF 保留了对角取样的除尘结果")
    }

    @MainActor
    private static func checkContinuousSaving(root: URL) async throws {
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
                try require(early[0].rating == 0, "短时间内的编辑仍应合并写入")
            }
            try await Task.sleep(for: .milliseconds(100))
        } while start.duration(to: clock.now) < .milliseconds(2_500)
        let saved = try savedAssets(in: folder)
        try require(saved[0].rating > 0, "连续编辑超过 2 秒仍未写入磁盘")
        store.setRating(0)
        try await Task.sleep(for: .milliseconds(750))
        let final = try savedAssets(in: folder)
        try require(final[0].rating == 0, "停止编辑后应合并保存最后的修改")
        print("✓ 连续编辑超过 2 秒时磁盘已有修改，短时编辑合并保存")
    }

    @MainActor
    private static func checkLargeLibrarySaving(root: URL) async throws {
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
        print("· 10,000 张连续编辑，每 50 ms 一次，主线程最大间隔 \(longest)")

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
        print("✓ 大图库检查点和退出补写保留最后一次修改（\(saved.count) 字节）")
    }

    @MainActor
    private static func checkBackgroundSaveRecovery(root: URL) async throws {
        let folder = root.appendingPathComponent("background-retry")
        let input = try writeSampleNegative(to: root.appendingPathComponent("background.png"))
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: input)])
        try await waitUntil("后台补写初始预览") { store.previewShowsSelectedPhoto }
        let manager = FileManager.default
        let library = folder.appendingPathComponent("library.json")
        let backup = folder.appendingPathComponent("library.backup.json")
        try require(store.flushPendingSave(), "初始备份未完成")
        try manager.removeItem(at: backup)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        store.setRating(2)
        try await waitUntil("后台保存失败提示") { store.showingError?.contains("图库保存失败") == true }
        let unchanged = try savedAssets(in: folder)
        try require(unchanged.first?.rating == 0 && store.hasUnwrittenLibraryChanges, "失败时应保留原文件和修改")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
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
        try manager.setAttributes([.modificationDate: Date.distantPast], ofItemAtPath: originalBackup.path)
        configureEnvironment(root: broken, library: damaged)
        let fresh = LibraryStore()
        try await waitUntil("新建图库前的写保护") { fresh.isLibraryWriteProtected }
        fresh.startNewLibraryAfterLoadFailure()
        let empty = try savedAssets(in: broken)
        let preserved = try Data(contentsOf: originalBackup)
        try require(empty.isEmpty && preserved == saved, "新建图库必须同步落盘并保留旧备份")
        try requireLibraryLocked(damaged)
        print("✓ 后台失败后重试与每日备份一致，新建图库保留旧备份")
    }

    @MainActor
    private static func checkBatchCheckpoint(root: URL) async throws {
        let folder = root.appendingPathComponent("checkpoints")
        let input = try writeSampleNegative(to: root.appendingPathComponent("batch.png"), width: 960, height: 640)
        let assets = (1...144).map { FilmAsset(url: input, filename: "frame-\($0).png") }
        let store = try await openLibrary(at: folder, assets: assets)
        await store.loadThumbnails()
        store.selectAllVisible()
        let clock = ContinuousClock()
        let start = clock.now
        store.startBatchConversion()
        try await waitUntil("批量保存检查点", timeout: .seconds(180)) {
            !store.isBatchRunning || store.batchState.completed >= assets.count * 3 / 4
        }
        let completed = store.batchState.completed
        let failed = store.batchState.failed
        let elapsed = start.duration(to: clock.now)
        let persisted = try savedAssets(in: folder).filter(\.isConverted).count
        try await waitUntil("批量去色罩结束", timeout: .seconds(90)) { !store.isBatchRunning }
        try require(failed == 0, "批量渲染失败 \(failed)/\(completed) 张：\(store.showingError ?? "")")
        try require(completed > 0 && persisted > 0 && persisted <= completed,
                    "批量进行中应有磁盘检查点（\(elapsed)，完成 \(completed)，已保存 \(persisted)）")
        try require(store.flushPendingSave(), "批量结果应保存")
        let final = try savedAssets(in: folder)
        try require(final.filter(\.isConverted).count == assets.count, "批量最终结果不完整")
        print("✓ 批量处理中 \(elapsed) 已保存 \(persisted)/\(completed) 张，结束后保存全部 \(assets.count) 张")
    }

    @MainActor
    private static func checkThumbnailAfterSwitch(root: URL) async throws {
        let folder = root.appendingPathComponent("thumbnail")
        let input = try writeSampleNegative(to: root.appendingPathComponent("thumb.png"))
        let first = FilmAsset(url: input, filename: "a.png", isConverted: true)
        let second = FilmAsset(url: input, filename: "b.png", isConverted: true)
        let store = try await openLibrary(at: folder, assets: [first, second])
        try await waitUntil("初次预览") { store.previewImage != nil || store.showingError != nil }
        try require(store.previewImage != nil, "初次预览失败：\(store.showingError ?? "")")
        await store.selectAsset(first.id)
        await store.loadThumbnails()
        func pixels() throws -> Data {
            let image = try requireValue(store.thumbnails[first.id], "缺少 A 的缩略图")
            let cg = try requireValue(image.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil), "缩略图无法解码")
            var bytes = [UInt8](repeating: 0, count: 32 * 24 * 4)
            try bytes.withUnsafeMutableBytes { buffer in
                let context = try requireValue(CGContext(
                    data: buffer.baseAddress, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 32 * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ), "无法读取缩略图像素")
                context.draw(cg, in: CGRect(x: 0, y: 0, width: 32, height: 24))
            }
            return Data(bytes)
        }
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let initial = try pixels()
        func isCurrent() -> Bool {
            guard let latest = store.asset(id: first.id) else { return false }
            return store.thumbnailIsCurrent(for: latest)
        }
        try require(isCurrent(), "初始缩略图指纹不匹配")
        step(undo) { store.setExposure(2) }
        try require(!isCurrent() && store.thumbnails[first.id] != nil, "曝光改变应暂留旧图但指纹过期")
        await store.selectAsset(second.id)
        try await waitUntil("快速切图后 A 的缩略图应更新", timeout: .seconds(5)) {
            isCurrent() && (try? pixels()).map { $0 != initial } == true
        }
        try require(store.selectedAssetID == second.id, "更新缩略图不应重新选择 A")
        undo.undo()
        try require(store.thumbnails[first.id] != nil, "撤销刷新时不应清空旧图")
        try await waitUntil("撤销后 A 的缩略图恢复") { isCurrent() && (try? pixels()) == initial }
        undo.redo()
        try await waitUntil("重做后 A 的缩略图更新") { isCurrent() && (try? pixels()).map { $0 != initial } == true }
        // Paste B's tone onto both photos. A is no longer the preview, so
        // only the thumbnail loader can refresh its cached image.
        let redone = try pixels()
        try require(store.selectedAssetID == second.id, "重做后应回到 B")
        store.copyAdjustments()
        store.selectAllVisible()
        step(undo) { store.pasteAdjustments(groups: [.tone]) }
        try require(!isCurrent() && store.thumbnails[first.id] != nil, "批量粘贴应保留过期的缩略图")
        try await waitUntil("批量粘贴后 A 的缩略图更新") {
            isCurrent() && (try? pixels()).map { $0 != redone } == true
        }
        print("✓ 快速切图后缩略图指纹和像素跟随编辑、撤销、重做与批量粘贴")
    }

    @MainActor
    private static func checkOfflineThumbnailReset(root: URL) async throws {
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
        print("✓ 重置清除离线旧正片，在线保留旧图，重连刷新负片")
    }

    @MainActor
    private static func checkFlatFieldFingerprints(root: URL) async throws {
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
        let validations = store.thumbnailFlatFieldChecks
        let first = store.thumbnailFingerprint(for: assets[0])
        store.toggleFavorite(assets[1].id)
        let start = ContinuousClock.now
        let fingerprints = assets.map { store.thumbnailFingerprint(for: $0) }
        let elapsed = start.duration(to: .now)
        print("· 平场 \(original.gridWidth)×\(original.gridHeight)，80 个缩略图指纹耗时 \(elapsed)")
        try require(fingerprints.allSatisfy { $0.flatFieldRenderRevision == original.renderRevision },
                    "收藏不应改变平场版本")
        try require(store.thumbnailFlatFieldChecks == validations + 1, "同卷平场应只校验一次，收藏不应使缓存失效")
        store.rolls[0].flatFieldProfile = replacement
        let second = store.thumbnailFingerprint(for: assets[0])
        try require(first != second && second.flatFieldRenderRevision == replacement.renderRevision,
                    "替换平场后指纹未更新")
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 缩略图指纹跟随平场替换、启停、撤销和损坏检测")
    }

    /// Libraries from before the row-order fix hold version 2 flat-field
    /// maps stored upside down, and samples keyed to their revision. Loading
    /// (and restoring a backup) turns the map upright once; samples with a
    /// point are measured again, synced copies follow their source, and the
    /// rest are left for a new sample with a visible notice.
    @MainActor
    private static func checkFlatFieldRowFixMigration(root: URL) async throws {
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

        var store: LibraryStore! = LibraryStore()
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
        let reloaded = LibraryStore()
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
        let recovering = LibraryStore()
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
        print("✓ 旧平场载入与备份恢复时翻正一次，有位置的取样重测、同步取样跟随、其余标为需重新取样；排队的导出使用重测结果")
    }

    /// Dust detection runs in the background. Its finds open the heal tool
    /// only if no other tool was picked meanwhile; a white-balance pick
    /// started during detection keeps its mode.
    @MainActor
    private static func checkDustDetectionKeepsOtherModes(root: URL) async throws {
        let dustRoot = root.appendingPathComponent("dust-modes", isDirectory: true)
        try FileManager.default.createDirectory(at: dustRoot, withIntermediateDirectories: true)
        let width = 320
        let height = 240
        let specks = [(60, 70), (150, 50), (250, 90), (90, 170), (200, 180), (270, 200)]
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                var level = 0.62 + 0.10 * Double(column) / Double(width)
                for (x, y) in specks where (column - x) * (column - x) + (row - y) * (row - y) <= 4 {
                    level *= 0.45
                }
                let offset = (row * width + column) * 4
                pixels[offset] = UInt8(level * 230)
                pixels[offset + 1] = UInt8(level * 150)
                pixels[offset + 2] = UInt8(level * 105)
            }
        }
        let url = dustRoot.appendingPathComponent("dusty.png")
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        try require(CGImageDestinationFinalize(destination), "无法写入灰尘测试图")
        var asset = FilmAsset(url: url)
        asset.isConverted = true
        let library = dustRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "灰尘", sourceFolder: dustRoot, assets: [asset])]).write(to: library)
        configureEnvironment(root: dustRoot, library: library)
        let store = LibraryStore()
        try await waitUntil("灰尘图载入") {
            store.selectedAssetID == asset.id && store.previewImage != nil && !store.isRendering
        }

        store.detectDust()
        try require(store.isDetectingDust, "自动除尘应开始")
        store.beginNeutralWhiteBalanceSampling()
        try await waitUntil("自动除尘结束", timeout: .seconds(60)) { !store.isDetectingDust }
        let found = store.selectedAsset?.adjustments.resolvedHealSpots.count ?? 0
        try require(found > 0, "测试图应检测到灰尘")
        try require(store.flushPendingSave(), "检测候选后保存失败")
        let saved = try savedAssets(in: dustRoot)[0].adjustments.resolvedHealSpots
        try require(saved.count == found && saved.allSatisfy { $0.isPendingReview == true && $0.needsReview },
                    "可见光检测应明确记录待审状态")
        try require(
            store.spatialEditingMode == .neutralWhiteBalance,
            "检测期间选择的区域白平衡不应被除尘结果切走（现为 \(store.spatialEditingMode)）"
        )
        print("✓ 自动除尘结果不切走检测期间选择的工具")
        try await checkRelinkDuringDetection(root: root, dusty: url)
    }

    /// Right after a selection change the previous photo's preview is still
    /// up: a dust click on it must not edit the newly selected photo. An
    /// automatic source that arrives after the spot was given one by hand is
    /// dropped. Two mask controls changed in quick succession are two undo
    /// steps.
    @MainActor
    private static func checkSpatialToolsUseTheirOwnPreview(root: URL) async throws {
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
        let store = LibraryStore()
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
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 空间工具只接受当前照片自己的预览；手动选源不被迟到的自动选源覆盖；蒙版各控件分别撤销")
    }

    /// Edits whose write failed are written when quitting; a long
    /// session refreshes the backup; unreadable side files
    /// are kept before a save can replace them; a job cancelled before a
    /// quit stays cancelled; a job queued before a relink exports from the
    /// new location; new rolls name no film.
    @MainActor
    private static func checkSavingSurvivesFailures(root: URL) async throws {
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
        var store: LibraryStore! = LibraryStore()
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
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        func savedRating() throws -> Int {
            try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))[0].assets[0].rating
        }
        await store.selectAsset(assets[0].id)
        try require(store.flushPendingSave(), "没有待保存的修改时应视为已保存")
        try fileManager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: libraryFolder.path)
        step(undo) { store.setRating(5) }
        let failed = !store.flushPendingSave()
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: libraryFolder.path)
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
        store = LibraryStore()
        try await waitUntil("保存图库再次载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        for name in sideFiles {
            let copies = try damagedCopies(of: name)
            try require(copies.count == 1, "同一份读不出的 \(name) 只需另存一次")
        }
        try await waitUntil("保存诊断渲染结束") { !store.isRendering }
        print("✓ 保存失败的修改在退出前补写，批量边做边存，保存时补每日备份；读不出的预设/模板/LUT 目录先另存；已取消的导出不复活，重新定位后重试用新位置；新胶卷不默认型号")
    }

    @MainActor
    private static func checkCancelledDrag(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("drag")
        let asset = FilmAsset(url: image, isConverted: true)
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("拖动测试预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        store.addRadialLocalAdjustment()
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 拖动取消后保留已发生的修改，下一次从新位置开始，磁盘记录可分两步撤销")
    }

    /// Relinking pairs each original with one file, by name and then by the
    /// folders it sat in; it never points two different photos at one file.
    @MainActor
    private static func checkRelinkKeepsOriginalsApart(root: URL) async throws {
        let pipeline = ImagePipeline()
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
        let raw = try writeDNG(in: old, flag: 6)
        let rawAssets = await pipeline.importSources([raw])
        let differentFlag = try writeDNG(in: new, flag: 3)
        let renamed = new.appendingPathComponent(raw.lastPathComponent)
        try FileManager.default.moveItem(at: differentFlag, to: renamed)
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
        imported[0].filmAnalysis = try await pipeline.preview(for: imported[0], forceAnalysis: true).analysis
        let replacement = try writeSampleNegative(to: new.appendingPathComponent("x/changed.png"), shadeOffset: 25)
        _ = try writeSampleNegative(to: new.appendingPathComponent("y/changed.png"), width: 192)
        try manager.copyItem(at: originals[1], to: new.appendingPathComponent("x/duplicate.png"))
        try manager.copyItem(at: originals[1], to: new.appendingPathComponent("y/duplicate.png"))
        _ = try writeSampleNegative(to: new.appendingPathComponent("wrong.png"), height: 128)
        try Data("broken".utf8).write(to: new.appendingPathComponent("unreadable.png"))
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
        let analysis = try requireValue(after[0].filmAnalysis, "重新分析丢失手动画幅")
        let reference = try await pipeline.preview(for: after[0], forceAnalysis: true)
        try require(analysis.low != imported[0].filmAnalysis?.low && analysis.low == reference.analysis?.low
                    && analysis.manualAperture == imported[0].filmAnalysis?.manualAperture
                    && after[0].adjustments == imported[0].adjustments, "更换原片应重算旧版影调并保留手动画幅和取样")
        try require(after[0].originalFileInfo != saved[0].originalFileInfo, "更换后没有保存核对信息")
        print("✓ 同名原片按层级、尺寸双向核对，重复、冲突、不可读分别提示，更新分析并保留画幅和取样")
    }

    /// Opening a roll selects the first photo the grid shows; a selection
    /// made while its thumbnails load stands; deselecting the last photo
    /// leaves nothing to act on; a context-menu action reaches the photo
    /// that was clicked.
    @MainActor
    private static func checkSelectionFollowsTheGrid(root: URL) async throws {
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
        let store = LibraryStore()
        try await waitUntil("选择图库载入") {
            store.rolls.count == 2 && store.selectedAssetID != nil && store.previewImage != nil && !store.isRendering
        }
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        func yieldUntil(_ label: String, _ condition: () -> Bool) async throws {
            for _ in 0..<10_000 where !condition() { await Task.yield() }
            try require(condition(), "等待超时：\(label)")
        }

        // A filter that hides the roll's first photo, and a sort order
        // that puts its last photo first.
        await store.selectRoll(first.id)
        await store.selectAsset(first.assets[0].id)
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
        print("✓ 选择跟随网格：切卷选中第一张可见照片，载入期间的选择保留，取消选择后无操作对象，右键操作作用于被点按的照片")
    }

    /// A photo edited before 0.22 keeps its tone rendering until whites,
    /// blacks or a positive highlights value is set; that edit and the move
    /// to the levels curve are one undo step.
    @MainActor
    private static func checkToneModelAdoption(root: URL) async throws {
        let toneRoot = root.appendingPathComponent("tone-model", isDirectory: true)
        try FileManager.default.createDirectory(at: toneRoot, withIntermediateDirectories: true)
        var legacy = FilmAsset(url: try writeSampleNegative(to: toneRoot.appendingPathComponent("legacy.png")))
        legacy.adjustments.toneModel = nil
        let current = FilmAsset(url: try writeSampleNegative(to: toneRoot.appendingPathComponent("current.png")))
        let library = toneRoot.appendingPathComponent("library.json")
        try JSONEncoder().encode([FilmRoll(name: "色阶", sourceFolder: toneRoot, assets: [legacy, current])])
            .write(to: library)
        configureEnvironment(root: toneRoot, library: library)
        let store = LibraryStore()
        try await waitUntil("色阶图库载入") { store.rolls.count == 1 && store.selectedAssetID != nil }
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 旧照片保持旧色阶模型，调整白/黑色阶或正向高光时一步改用色阶曲线并可撤销")
    }

    private static let ownerAttribute = "com.jiguang.negative-lab.export-job"

    private static func queueOnDisk(_ root: URL) throws -> ExportQueueDocument {
        try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: root.appendingPathComponent("queue.json")))
    }

    private static func checkExportFileCommit(root: URL) async throws {
        let folder = root.appendingPathComponent("export-commit", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let destination = folder.appendingPathComponent("frame.jpg")
        let job = ExportJob(
            asset: FilmAsset(url: root.appendingPathComponent("input.png")), destinationURL: destination, recipe: .standardJPEG
        )
        let external = Data("external".utf8)
        let rendered = Data("rendered".utf8)
        let attempt = UUID()
        var output = try ExportFile(for: job, attemptID: attempt)
        defer { output.discardIfNeeded() }
        try rendered.write(to: output.temporaryURL)
        do {
            _ = try ExportFile(for: job)
            throw StoreDiagnosticFailure.failed("不应覆盖已存在的任务临时文件")
        } catch let error as POSIXError where error.code == .EEXIST {}
        let metadata = folder.appendingPathComponent(".jnl-metadata-\(UUID().uuidString)-\(output.temporaryURL.lastPathComponent)")
        try rendered.write(to: metadata)
        ExportFile.removeStaleFiles(for: [job])
        try require((try? Data(contentsOf: output.temporaryURL)) == rendered && (try? Data(contentsOf: metadata)) == rendered,
                    "不得清理本进程正在写入的图像或 XMP 临时文件")
        try FileManager.default.removeItem(at: metadata)
        try external.write(to: destination)
        let committed = try output.commit(to: destination)
        try require(!committed && (try? Data(contentsOf: destination)) == external, "提交不能替换已有文件")
        let alternative = folder.appendingPathComponent("frame-2.jpg")
        let retried = try output.commit(to: alternative)
        try require(retried && (try? Data(contentsOf: alternative)) == rendered, "另取名应提交原来写好的文件")
        let cancelled = Task {
            var pending = try ExportFile(for: job)
            defer { pending.discardIfNeeded() }
            try rendered.write(to: pending.temporaryURL)
            withUnsafeCurrentTask { $0?.cancel() }
            return try pending.commit(to: folder.appendingPathComponent("cancelled.jpg"))
        }
        do {
            _ = try await cancelled.value
            throw StoreDiagnosticFailure.failed("提交前应检查取消")
        } catch is CancellationError {}
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        try require(Set(files) == ["frame.jpg", "frame-2.jpg"], "取消只应删除任务临时文件")
        let manager = FileManager.default
        let staging = output.temporaryURL
        // Force a collision with the exact attempt, including a regular file.
        try external.write(to: staging)
        do {
            _ = try ExportFile(for: job, attemptID: attempt)
            throw StoreDiagnosticFailure.failed("不得接管已存在的尝试文件")
        } catch let error as POSIXError where error.code == .EEXIST {}
        try require((try? Data(contentsOf: staging)) == external, "尝试文件冲突时不得删除原文件")
        try manager.removeItem(at: staging)
        try manager.createSymbolicLink(at: staging, withDestinationURL: destination)
        do {
            _ = try ExportFile(for: job, attemptID: attempt)
            throw StoreDiagnosticFailure.failed("临时路径为符号链接时不能接管")
        } catch let error as POSIXError where error.code == .EEXIST {}
        try require((try? manager.destinationOfSymbolicLink(atPath: staging.path)) == destination.path
                    && (try? Data(contentsOf: destination)) == external, "应保留符号链接和目标")
        try manager.removeItem(at: staging)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            _ = try ExportFile(for: job, attemptID: attempt)
            throw StoreDiagnosticFailure.failed("临时路径为目录时不能接管")
        } catch let error as POSIXError where error.code == .EEXIST {}
        try require(manager.fileExists(atPath: staging.path), "临时路径为目录时应保留")
        try manager.removeItem(at: staging)
        try ExportFile.$exclusiveRenameError.withValue(ENOTSUP) {
            var linked = try ExportFile(for: job)
            defer { linked.discardIfNeeded() }
            try rendered.write(to: linked.temporaryURL)
            let collision = try linked.commit(to: destination)
            try require(!collision && (try? Data(contentsOf: destination)) == external, "硬链接提交不能覆盖已有文件")
            let target = folder.appendingPathComponent("linked.jpg")
            let success = try linked.commit(to: target)
            try require(success && (try? Data(contentsOf: target)) == rendered, "硬链接提交失败")
            try require(!FileManager.default.fileExists(atPath: linked.temporaryURL.path), "硬链接提交应清理临时文件")
            try ExportFile.$hardLinkError.withValue(ENOTSUP) {
                var pending = try ExportFile(for: job)
                defer { pending.discardIfNeeded() }
                let occupied = try pending.commit(to: destination)
                try require(!occupied && (try? Data(contentsOf: destination)) == external, "占名不得覆盖已有文件")
                let reserved = folder.appendingPathComponent("reserved.jpg")
                let temporary = pending.temporaryURL
                do {
                    try ExportFile.$beforeFallbackRename.withValue({ url in
                        let marker = Data("JNL export placeholder \(job.id.uuidString)\n".utf8)
                        try require((try? Data(contentsOf: url)) == marker, "改名前必须已写入完整占位")
                        try FileManager.default.removeItem(at: temporary)
                    }) {
                        _ = try pending.commit(to: reserved)
                    }
                    throw StoreDiagnosticFailure.failed("临时文件丢失时改名应失败")
                } catch let error as POSIXError where error.code == .ENOENT {}
                try require(!manager.fileExists(atPath: reserved.path), "改名失败必须清理本任务的占位")
            }
        }
        for code in [ENOSPC, EIO] {
            let target = folder.appendingPathComponent("failed.jpg")
            do {
                try ExportFile.$markerWriteError.withValue(code) {
                    var pending = try ExportFile(for: job)
                    defer { pending.discardIfNeeded() }
                    try rendered.write(to: pending.temporaryURL)
                    _ = try pending.commit(to: target)
                    throw StoreDiagnosticFailure.failed("归属标记的磁盘错误不应被忽略")
                }
            } catch let error as POSIXError where error.code.rawValue == code {}
            try require(!FileManager.default.fileExists(atPath: target.path), "磁盘错误不应留下成品")
        }
        try checkNoExportFragments(folder)
        print("✓ 临时文件独占创建，提交时不替换，取消后只清理临时文件")
    }

    @MainActor
    private static func checkLocalExposureModels(root: URL) async throws {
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
        let store = LibraryStore()
        try await waitUntil("局部曝光图库载入") { store.selectedAssetID == source.id }
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        print("✓ 新旧蒙版的曝光范围、选择性粘贴、重置和一步撤销重做均已写回图库")
    }

    @MainActor
    private static func checkInterruptedExportRecovery(root: URL) async throws {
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
        try output.write(to: committed.destinationURL)
        func mark(_ url: URL, owner: UUID) throws {
            let result = owner.uuidString.withCString {
                setxattr(url.path, ownerAttribute, $0, 36, 0, 0)
            }
            try require(result == 0, "无法写入测试用导出归属")
        }
        try mark(committed.destinationURL, owner: committed.id)
        try mark(lateCancel.destinationURL, owner: lateCancel.id)
        try mark(retry.destinationURL, owner: UUID())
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
        let preserved = [foreign, ".jnl-metadata-\(cancelled.id.uuidString)-\(foreign)", ".jnl-export-not-a-uuid-photo.jpg",
                         live, ".jnl-metadata-\(UUID().uuidString)-\(live)"]
        for name in fragments + preserved { try external.write(to: exports.appendingPathComponent(name)) }
        let old = timeval(tv_sec: time(nil) - 25 * 3600, tv_usec: 0)
        for name in expired {
            try require(utimes(exports.appendingPathComponent(name).path, [old, old]) == 0, "无法设置孤儿文件时间")
        }
        let document = ExportQueueDocument(schemaVersion: 2, jobs: [cancelled, retry, committed, lateCancel])
        try JSONEncoder().encode(document).write(to: folder.appendingPathComponent("queue.json"))
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = LibraryStore()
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
        try require(files.isDisjoint(with: fragments), "本队列的中断文件及过期孤儿文件应被清理")
        for name in preserved {
            try require((try? Data(contentsOf: exports.appendingPathComponent(name))) == external,
                        "不应清理其他实例新建的文件或无关文件：\(name)")
        }
        print("✓ 中断导出保留外部文件和其他实例新建的临时文件，认领已提交成品，清理本任务和过期孤儿文件")
    }

    @MainActor
    private static func checkExportPlaceholderRecovery(root: URL) async throws {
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
        let store = LibraryStore()
        try await waitUntil("中断占位恢复") {
            store.exportJobs.count == 3 && store.exportJobs.allSatisfy { $0.status.isFinished }
        }
        let jobs = try queueOnDisk(folder).jobs
        try require(jobs.allSatisfy { $0.status == .completed }
                    && jobs.map(\.filename) == ["retry.jpg", "other-2.jpg", "longer-2.jpg"]
                    && CGImageSourceCreateWithURL(retry.destinationURL as CFURL, nil) != nil,
                    "重启后应只收回本任务的完整占位并按原名导出")
        try require((try? Data(contentsOf: other.destinationURL)) == marker
                    && (try? Data(contentsOf: longer.destinationURL)) == extra, "其他任务或额外内容的文件必须原样保留")
        try checkNoExportFragments(exports)
        print("✓ 重启仅收回任务和内容完全匹配的占位，其他文件逐字节保留")
    }

    @MainActor
    private static func checkReconnectedExport(root: URL) async throws {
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
        let store = LibraryStore()
        try await waitUntil("目标卷离线时暂停导出") { store.isExportQueuePaused }
        try manager.removeItem(at: blocker)
        try manager.moveItem(at: offline, to: exports)
        try require(manager.fileExists(atPath: staging.path), "离线启动应留下中断的临时文件")
        store.resumeExportQueue()
        try await waitUntil("重新接入后重试") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "重试任务未写回")
        try require(saved.id == job.id && saved.status == .completed && saved.filename == "frame-2.jpg"
                    && CGImageSourceCreateWithURL(saved.destinationURL as CFURL, nil) != nil
                    && (try? Data(contentsOf: job.destinationURL)) == external,
                    "重连后应清理本任务中断的临时文件并另存：\(saved.failureMessage ?? saved.filename)")
        try checkNoExportFragments(exports)
        print("✓ 中断后离线启动，重连后同一任务重试完成并保留外部文件")
    }

    @MainActor
    private static func exportStore(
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
        let store = LibraryStore()
        try await waitUntil("导出图库载入") {
            store.selectedAssetID == asset.id && store.previewImage != nil && !store.isRendering
        }
        return store
    }

    @MainActor
    private static func checkRollArchive(root: URL) async throws {
        let store = try await exportStore(in: root.appendingPathComponent("roll-archive"))
        let id = try requireValue(store.selectedRollID, "缺少档案胶卷")
        let undo = UndoManager()
        undo.groupsByEvent = false
        store.undoManager = undo
        let notes = "夜景 \"A\"\n桥下 <河边> & 灯光"
        step(undo) {
            store.updateRollArchive(for: id, filmCamera: " Leica M6 ", filmLens: "Summicron 35mm f/2",
                                    ratedISO: 400, rollNotes: notes)
        }
        try require(store.selectedRoll?.filmCamera == "Leica M6", "未记录胶片机身")
        undo.undo()
        try require(store.selectedRoll?.filmCamera == nil && store.selectedRoll?.ratedISO == nil, "未撤销胶卷档案")
        undo.redo()
        try require(store.selectedRoll?.rollNotes == notes, "未重做卷备注")
        for recipe in [ExportRecipe.standardJPEG, .archivalTIFF] {
            store.exportRecipe = recipe
            store.exportRecipe.filenameTemplate = "{camera}-{iso}"
            store.exportSelection()
            store.enqueueExportDraft()
            try await waitUntil("胶卷档案导出") { store.exportJobs.last?.status.isFinished == true }
            let job = try requireValue(store.exportJobs.last, "缺少胶卷档案导出任务")
            try require(job.filename.hasPrefix("Leica M6-ISO400"), "档案命名模板未生效")
            guard job.status == .completed,
                  let source = CGImageSourceCreateWithURL(job.destinationURL as CFURL, nil),
                  let xmp = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
                  let data = CGImageMetadataCreateXMPData(xmp, nil) else {
                throw StoreDiagnosticFailure.failed("无法读取胶卷档案 XMP")
            }
            let description = CGImageMetadataCopyStringValueWithPath(xmp, nil, "dc:description" as CFString) as String?
            try require(description == "Leica M6 · Summicron 35mm f/2 · ISO 400 · 导出 · " + notes, "XMP 档案摘要或转义错误")
            let xml = String(decoding: data as Data, as: UTF8.self)
            for keyword in ["Leica M6", "Summicron 35mm f/2", "ISO 400"] {
                try require(xml.contains("<rdf:li>\(keyword)</rdf:li>"), "XMP 缺少关键词 \(keyword)")
            }
        }
        print("✓ 胶卷档案编辑、撤销、重做、命名模板和 JPEG / TIFF 的 XMP 关键词与多行备注")
    }

    @MainActor
    private static func runningExport(_ store: LibraryStore) async throws -> ExportJob {
        for _ in 0..<100_000 {
            if let job = store.activeExportJob { return job }
            if store.exportJobs.last?.status.isFinished == true { break }
            await Task.yield()
        }
        throw StoreDiagnosticFailure.failed("没有观察到正在导出的任务")
    }

    private static func hdiutil(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        // An attached image's helper can keep a pipe open past hdiutil's exit.
        let log = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data().write(to: log, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: log) }
        let output = try FileHandle(forWritingTo: log)
        defer { try? output.close() }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let detail = try String(contentsOf: log, encoding: .utf8)
            throw StoreDiagnosticFailure.failed("hdiutil \(arguments[0]) 失败：\(detail)")
        }
    }

    @MainActor
    private static func checkExportVolumes(root: URL) async throws {
        // Plain MS-DOS selects FAT16 on small images. Request FAT32 explicitly.
        for format in ["ExFAT", "MS-DOS FAT32"] {
            let folder = root.appendingPathComponent("volume-\(format)", isDirectory: true)
            let image = folder.appendingPathComponent("test.dmg")
            let mount = folder.appendingPathComponent("mount", isDirectory: true)
            try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
            do {
                try hdiutil(["create", "-size", "96m", "-layout", "NONE", "-fs", format, "-volname", "JNLDIAG", image.path])
            } catch {
                print("– 跳过 \(format) 导出，无法创建测试映像：\(error.localizedDescription)")
                continue
            }
            try hdiutil(["attach", "-nobrowse", "-noverify", "-mountpoint", mount.path, image.path])
            var detachError: Error?
            do {
                defer {
                    do { try hdiutil(["detach", mount.path]) }
                    catch {
                        do { try hdiutil(["detach", "-force", mount.path]) }
                        catch { detachError = error }
                    }
                }
                try await checkExportOwnership(root: folder, mountedVolume: mount)
            }
            if let detachError { throw detachError }
            print("✓ \(format) 实际队列导出 JPEG / 16 位 TIFF、XMP、重名保留和无临时文件检查通过")
        }
    }

    @MainActor
    private static func checkUnmarkedExportRecovery(root: URL) async throws {
        let folder = root.appendingPathComponent("unmarked-export", isDirectory: true)
        let queue = folder.appendingPathComponent("queue.json")
        var store: LibraryStore! = try await exportStore(in: folder)
        ExportFile.$markerWriteError.withValue(ENOTSUP) {
            store.exportSelection()
            store.enqueueExportDraft()
        }
        let running = try await runningExport(store)
        let interrupted = try Data(contentsOf: queue)
        try await waitUntil("不支持扩展属性时导出") { store.exportJobs.first?.status.isFinished == true }
        let saved = try queueOnDisk(folder)
        try require(saved.jobs.first?.status == .completed, "不支持扩展属性仍应完成导出")
        let original = try Data(contentsOf: running.destinationURL)
        try require(!original.isEmpty && !ExportFile.wasCommitted(running), "测试成品应无归属标记")
        // Replay a crash between publishing the image and saving completion.
        try await closeForRestart(&store)
        try interrupted.write(to: queue, options: .atomic)
        let restored = LibraryStore()
        try await waitUntil("无标记成品重启恢复") { restored.exportJobs.first?.status.isFinished == true }
        let recovered = try requireValue(try queueOnDisk(folder).jobs.first, "缺少恢复任务")
        try require(
            recovered.id == running.id && recovered.status == .completed && recovered.filename == "photo-JNL-2.jpg"
                && CGImageSourceCreateWithURL(recovered.destinationURL as CFURL, nil) != nil
                && (try? Data(contentsOf: running.destinationURL)) == original,
            "无归属标记的成品应逐字节保留，恢复的任务应另取名"
        )
        print("✓ 模拟 setxattr ENOTSUP 时导出成功，重启后保留无标记成品并另存为 -2")
    }

    // Foundation directory listings can hide AppleDouble files.
    private static func checkNoExportFragments(_ folder: URL) throws {
        guard let directory = opendir(folder.path) else { throw StoreDiagnosticFailure.failed("无法读取导出目录") }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            try require(!name.hasPrefix(".jnl-") && !name.hasPrefix("._"), "导出目录残留文件：\(name)")
        }
    }

    @MainActor
    private static func checkExportOwnership(root: URL, mountedVolume: URL? = nil) async throws {
        let folder = root.appendingPathComponent("export-ownership", isDirectory: true)
        let exports = (mountedVolume ?? folder).appendingPathComponent("exports", isDirectory: true)
        let store = try await exportStore(in: folder)
        store.exportDestinationFolder = exports
        let external = Data("external".utf8)
        for recipe in [ExportRecipe.standardJPEG, .archivalTIFF] {
            store.exportRecipe = recipe
            store.exportSelection()
            store.enqueueExportDraft()
            let queued = try requireValue(store.exportJobs.last, "缺少待导出任务")
            if recipe.format == .tiff {
                let running = try await runningExport(store)
                try require(running.destinationURL == queued.destinationURL, "应在确定输出位置后制造冲突")
            }
            try external.write(to: queued.destinationURL, options: .withoutOverwriting)
            try await waitUntil("同名导出完成") { store.exportJobs.last?.status.isFinished == true }
            let disk = try queueOnDisk(folder)
            let job = try requireValue(disk.jobs.last, "队列没有记录成品")
            try require((try? Data(contentsOf: queued.destinationURL)) == external, "导出覆盖了同名外部文件")
            try require(
                job.status == .completed && job.filename == "photo-JNL-2.\(recipe.fileExtension)"
                    && store.exportJobs.last?.destinationURL == job.destinationURL,
                "同名应另取名并记录实际成品位置 \(job.failureMessage ?? job.filename)"
            )
            if mountedVolume == nil {
                var owner = [UInt8](repeating: 0, count: 36)
                let count = getxattr(job.destinationURL.path, ownerAttribute, &owner, 36, 0, 0)
                try require(count == 36 && String(decoding: owner, as: UTF8.self) == job.id.uuidString, "成品缺少任务归属")
            }
            guard let source = CGImageSourceCreateWithURL(job.destinationURL as CFURL, nil),
                  let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            else { throw StoreDiagnosticFailure.failed("无法读取导出文件的 XMP") }
            try require(CGImageMetadataCopyStringValueWithPath(metadata, nil, "xmp:Rating" as CFString) as String? == "4", "评分丢失")
            try require(properties[kCGImagePropertyDepth] as? Int == recipe.bitDepth.rawValue, "导出位深改变")
        }
        try checkNoExportFragments(exports)
        store.exportSelection()
        store.enqueueExportDraft()
        let cancelled = try await runningExport(store)
        try external.write(to: cancelled.destinationURL, options: .withoutOverwriting)
        store.cancelExportJob(cancelled.id)
        try await waitUntil("运行中取消") { store.exportJobs.last?.status == .cancelled }
        try checkNoExportFragments(exports)
        try require((try? Data(contentsOf: cancelled.destinationURL)) == external, "运行中取消只能移除本任务的临时文件")
        // An exclusive-create failure must not delete the file that caused it.
        store.exportSelection()
        store.enqueueExportDraft()
        let conflict = try ExportFile(for: requireValue(store.exportJobs.last, "缺少临时文件冲突任务"))
        defer { conflict.discardIfNeeded() }
        try external.write(to: conflict.temporaryURL)
        try await waitUntil("临时文件冲突") { store.exportJobs.last?.status.isFinished == true }
        try require(
            store.exportJobs.last?.status == .failed && (try? Data(contentsOf: conflict.temporaryURL)) == external,
            "临时文件已存在时应失败且不得修改它"
        )
        if mountedVolume == nil {
            print("✓ 入队后和写入期间的同名文件均保留，JPEG / 16 位 TIFF 成品含 XMP 和归属")
        }
    }

    @MainActor
    private static func checkFallbackExportRace(root: URL) async throws {
        let folder = root.appendingPathComponent("export-race", isDirectory: true)
        let store = try await exportStore(in: folder)
        let external = Data("other writer".utf8)
        let replace: @Sendable (URL) throws -> Void = { url in
            guard url.lastPathComponent == "photo-JNL.jpg" else { return }
            let job = try requireValue(try queueOnDisk(folder).jobs.first, "占名前任务应已写入队列")
            let marker = Data("JNL export placeholder \(job.id.uuidString)\n".utf8)
            let fd = open(url.path, O_CREAT | O_WRONLY | O_EXCL, 0o600)
            if fd >= 0 {
                close(fd)
            } else {
                try require(errno == EEXIST && (try? Data(contentsOf: url)) == marker, "独占创建应被本任务占位挡住")
            }
            try external.write(to: url, options: .atomic)
        }
        ExportFile.$exclusiveRenameError.withValue(ENOTSUP) {
            ExportFile.$hardLinkError.withValue(ENOTSUP) {
                ExportFile.$beforeFallbackRename.withValue(replace) {
                    store.exportSelection()
                    store.enqueueExportDraft()
                }
            }
        }
        let original = try requireValue(store.exportJobs.first?.destinationURL, "没有竞争导出任务")
        try await waitUntil("占位被替换后另取名") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "没有竞争导出记录")
        try require((try? Data(contentsOf: original)) == external, "最终回退覆盖或删除了竞争写入的文件")
        try require(saved.status == .completed && saved.filename == "photo-JNL-2.jpg"
                    && CGImageSourceCreateWithURL(saved.destinationURL as CFURL, nil) != nil,
                    "占位被替换后应保留成品并另存为 -2：\(saved.failureMessage ?? saved.filename)")
        try checkNoExportFragments(original.deletingLastPathComponent())
        print("✓ 独占改名和硬链接均不可用时，保留替换占位的外部文件，成品另存为 -2")
    }

    @MainActor
    private static func checkExportPersistence(root: URL) async throws {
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
        store.resumeExportQueue()
        let running = try await runningExport(store)
        let disk = try queueOnDisk(folder)
        try require(disk.jobs == [running], "继续后应先保存正在导出的任务")
        try blockWrites()
        try await waitUntil("任务结束时写入失败") { store.exportJobs.first?.status.isFinished == true }
        try require(
            store.exportJobs.first?.status == .completed && ExportFile.wasCommitted(running),
            "继续导出后应生成成品，记录写入失败不应删除它"
        )
        try checkAndRestore("任务结束")
        let data = try Data(contentsOf: queue)
        try require(!data.contains(0x0A), "队列应使用紧凑 JSON")
        print("✓ 入队、取消、清除、开始、结束写入失败时退出补写，未记入运行状态前暂停")
    }

    @MainActor
    private static func checkQueuedSnapshots(root: URL) async throws {
        let folder = root.appendingPathComponent("export-snapshots", isDirectory: true)
        let cube = try CubeLUT(title: "Swap", size: 2, values: (0..<8).map {
            RGBValue(red: Double($0 >> 2 & 1), green: Double($0 >> 1 & 1), blue: Double($0 & 1))
        })
        let look = ColorLook(name: "Swap", sourceFilename: "swap.cube", cube: cube)
        func profile(slope: Float) throws -> FlatFieldProfile {
            var pixels = [Float](repeating: 1, count: 96 * 64 * 4)
            for index in 0..<(96 * 64) {
                let value = 0.25 + slope * (Float(index % 96) / 95 - 0.5)
                for channel in 0..<3 { pixels[index * 4 + channel] = value }
            }
            return try FlatFieldCalibrator.build(
                linearRGBA: pixels, width: 96, height: 64, sourceFilename: "box.png",
                sourcePixelWidth: 96, sourcePixelHeight: 64
            )
        }
        let original = try profile(slope: 0.1)
        let store = try await exportStore(in: folder, look: look, profile: original)
        store.exportRecipe = .archivalTIFF
        store.exportSelection()
        store.enqueueExportDraft()

        // Reopen the queued document against a catalog with the LUT removed
        // and an opposite flat field. Stop the first worker before it starts.
        let reopened = folder.appendingPathComponent("reopened", isDirectory: true)
        try FileManager.default.createDirectory(at: reopened, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: folder.appendingPathComponent("queue.json"), to: reopened.appendingPathComponent("queue.json"))
        store.cancelPendingExports()
        store.flushPendingSave()
        var roll = try requireValue(store.rolls.first, "缺少待替换平场的胶卷")
        roll.flatFieldProfile = try profile(slope: -0.1)
        roll.assets[0].adjustments.colorLookID = nil
        let library = reopened.appendingPathComponent("library.json")
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: reopened, library: library)
        let restored = LibraryStore()
        try await waitUntil("快照导出", timeout: .seconds(60)) { restored.exportJobs.first?.status.isFinished == true }
        let job = try requireValue(try queueOnDisk(reopened).jobs.first, "缺少恢复的导出快照")
        try require(
            job.status == .completed && job.colorLook == look && job.flatFieldProfile == original
                && restored.customColorLooks.isEmpty && restored.rolls.first?.flatFieldProfile == roll.flatFieldProfile,
            "已入队的导出应保留原 LUT 和平场快照"
        )
        let reference = reopened.appendingPathComponent("expected.tif")
        try await ImagePipeline().export(
            asset: job.asset, colorLook: look, flatFieldProfile: original,
            rollDensityReference: job.rollDensityReference, to: reference, recipe: job.recipe, metadata: job.metadata
        )
        func pixels(_ url: URL) throws -> Data {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let data = image.dataProvider?.data else { throw StoreDiagnosticFailure.failed("无法读取导出像素") }
            return data as Data
        }
        let actual = try pixels(job.destinationURL)
        let expected = try pixels(reference)
        try require(actual == expected && !actual.isEmpty, "导出像素应与入队时的 LUT 和平场一致")
        print("✓ 删除图库 LUT 并替换平场后，重启导出与入队快照渲染的 TIFF 像素一致")
    }

    /// 批量去色罩本卷 / 导出整卷 open their roll and then act on what is
    /// selected. Clicking another roll while the first one loads must not
    /// convert or export that other roll.
    @MainActor
    private static func checkRollActionsFollowTheirRoll(root: URL) async throws {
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
        let store = LibraryStore()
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
        let conversion = Task { await store.convertRoll(target.id) }
        try await yieldUntil("开始打开批量去色罩的胶卷") { store.selectedRollID == target.id }
        await store.selectRoll(other.id)
        await conversion.value
        try await waitUntil("批量去色罩结束") { !store.isBatchRunning }
        let otherAssets = store.rolls.first { $0.id == other.id }?.assets ?? []
        try require(otherAssets.allSatisfy { !$0.isConverted }, "批量去色罩本卷途中切换胶卷，不应转换另一卷")

        await store.selectRoll(target.id)
        let export = Task { await store.exportRoll(exportTarget.id) }
        try await yieldUntil("开始打开导出的胶卷") { store.selectedRollID == exportTarget.id }
        await store.selectRoll(exportOther.id)
        await export.value
        try require(!store.isShowingExportSetup, "导出整卷途中切换胶卷，不应为另一卷打开导出设置")
        print("✓ 批量去色罩本卷与导出整卷只作用于自己的胶卷")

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
        let switching = Task { await store.selectAsset(frameIDs[1]) }
        try await yieldUntil("切换照片") { store.selectedAssetID == frameIDs[1] }
        store.restoreAutomaticAperture()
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
        print("✓ 切换照片后画幅操作只作用于当前照片自己的分析")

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
        print("✓ 被取消的色卡校准不影响之后开始的校准")
    }

    /// Views observe only the store properties they read. Preview, status
    /// and thumbnail updates must leave the contact sheet and sidebar alone,
    /// while the cached visible list, sidebar counts and offline badges must
    /// still invalidate when their inputs change, even after a cache hit.
    /// Everything runs synchronously on the main actor, so no background
    /// render or thumbnail can interleave with a check.
    @MainActor
    private static func checkObservationGranularity(_ store: LibraryStore, ids: [UUID], undo: UndoManager) throws {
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
        print("✓ Observation 只刷新读取了变化属性的视图，缓存命中仍跟踪输入")
    }

    private final class ChangeFlag: @unchecked Sendable {
        var fired = false
    }

    /// Whether `mutate` invalidates a view whose body ran `read`.
    @MainActor
    private static func invalidates(_ read: () -> Void, _ mutate: () -> Void) -> Bool {
        let flag = ChangeFlag()
        withObservationTracking(read) { flag.fired = true }
        mutate()
        return flag.fired
    }

    @MainActor
    private static func step(_ undo: UndoManager, _ body: () -> Void) {
        undo.beginUndoGrouping()
        body()
        undo.endUndoGrouping()
    }

    private static func configureEnvironment(root: URL, library: URL) {
        setenv("JNL_LIBRARY_PATH", library.path, 1)
        setenv("JNL_PRESETS_PATH", root.appendingPathComponent("presets.json").path, 1)
        setenv("JNL_FILM_STRIP_TEMPLATES_PATH", root.appendingPathComponent("templates.json").path, 1)
        setenv("JNL_COLOR_LOOKS_PATH", root.appendingPathComponent("looks.json").path, 1)
        setenv("JNL_SCAN_RIGS_PATH", root.appendingPathComponent("scan-rigs.json").path, 1)
        setenv("JNL_SMART_ALBUMS_PATH", root.appendingPathComponent("smart-albums.json").path, 1)
        setenv("JNL_PHOTO_ALBUMS_PATH", root.appendingPathComponent("photo-albums.json").path, 1)
        setenv("JNL_EXPORT_QUEUE_PATH", root.appendingPathComponent("queue.json").path, 1)
        setenv("JNL_EXPORT_DESTINATION_PATH", root.appendingPathComponent("exports").path, 1)
        // All libraries share one suite; each begins with a roll.
        AppDefaults.store.removeObject(forKey: "JNLLastCollection")
    }

    @MainActor
    private static func waitUntil(
        _ label: String,
        timeout: Duration = .seconds(20),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else { throw StoreDiagnosticFailure.failed("等待超时：\(label)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw StoreDiagnosticFailure.failed(message) }
    }

    private static func requireValue<Value>(_ value: Value?, _ message: String) throws -> Value {
        guard let value else { throw StoreDiagnosticFailure.failed(message) }
        return value
    }

    /// A small orange-masked synthetic negative with a darker image area.
    private static func writeSampleNegative(
        to url: URL, width: Int = 96, height: Int = 64, shadeOffset: Int = 0, strip: Bool = false
    ) throws -> URL {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let inFrame = strip ? (16..<144).contains(x % 160) : x > 8 && x < width - 8 && y > 6 && y < height - 6
                let shade = inFrame ? UInt8(90 + shadeOffset + (x * 2 + y) % 80) : 230
                let index = (y * width + x) * 4
                pixels[index] = shade
                pixels[index + 1] = UInt8(Double(shade) * 0.62)
                pixels[index + 2] = UInt8(Double(shade) * 0.38)
                pixels[index + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )!
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw StoreDiagnosticFailure.failed("无法创建测试图像")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw StoreDiagnosticFailure.failed("无法写入测试图像")
        }
        return url
    }

    @MainActor
    private static func checkLostWriter(root: URL, image: URL, moveFolder: Bool) async throws {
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
            try manager.moveItem(at: folder, to: moved)
        } else {
            try manager.removeItem(at: lock)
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
        let next = LibraryStore()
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
        print("✓ \(moveFolder ? "移动图库" : "重建锁文件")后旧窗口只读、横幅刷新，新窗口可独立保存")
    }

    @MainActor
    private static func checkQueueLockLoss(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("lost-export-lock")
        let manager = FileManager.default
        var asset = FilmAsset(url: image, isConverted: true)
        asset.adjustments.healSpots = [
            HealSpot(points: [.init(x: 0.3, y: 0.3)], radius: 0.06, source: .center, mode: .clone)
        ]
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("导出前载入") { store.previewImage != nil }
        let queue = folder.appendingPathComponent("queue.json")
        let lock = folder.appendingPathComponent("library.json.lock")
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let paused = Mutex(false)
        let cancelled = Mutex(false)
        store.exportDestinationFolder = folder
        store.exportSelection()
        ImagePipeline.$beforeHealSpot.withValue({
            let first = paused.withLock { value in
                defer { value = true }
                return !value
            }
            guard first else { return }
            _ = gate.wait(timeout: .now() + 20)
            cancelled.withLock { $0 = Task.isCancelled }
        }) {
            store.enqueueExportDraft()
        }
        // Queue a second job before the worker gets a turn.
        store.exportSelection()
        store.enqueueExportDraft()
        try await waitUntil("导出渲染中暂停") { paused.withLock { $0 } }
        let snapshot = try Data(contentsOf: queue)
        let staging = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".jnl-export-") }
        try require(staging.count == 1, "未观察到导出临时文件")
        try manager.removeItem(at: lock)
        try await waitUntil("渲染期间发现丢锁") { store.libraryLockMessage != nil }
        gate.signal()
        try await waitUntil("丢锁后停止导出") { store.exportJobs.first?.status.isFinished == true }
        let after = try Data(contentsOf: queue)
        try require(store.exportJobs.count == 2 && snapshot == after && cancelled.withLock { $0 }
                    && store.exportJobs[0].status == .cancelled && store.exportJobs[1].status == .queued
                    && !manager.fileExists(atPath: store.exportJobs[0].destinationURL.path)
                    && !manager.fileExists(atPath: store.exportJobs[1].destinationURL.path),
                    "丢锁后应取消当前文件、清理临时文件，不改写队列或启动后续任务")
        try checkNoExportFragments(folder)
        print("✓ 运行中丢锁取消当前文件，队列磁盘快照不变")
    }

    @MainActor
    private static func checkBackupIdentity(root: URL, custom: Bool) throws {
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
        print("✓ \(custom ? "自定义图库独立备份" : "未来时间戳不阻止备份刷新")")
    }

    @MainActor
    private static func checkReaderQueue(root: URL, image: URL) async throws {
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
        let reader = LibraryStore()
        try await waitUntil("只读队列载入") { reader.previewImage != nil }
        let after = try Data(contentsOf: queue)
        try require(reader.exportJobs.count == 2 && reader.libraryLockMessage != nil && after == bytes
                    && reader.pendingExportCount == 0 && reader.activeExportJob == nil && !reader.blocksUpdateRestart,
                    "只读快照不应阻止更新、显示运行中或计入角标")
        print("✓ 只读队列保留快照，不占用本窗口任务计数或阻止重启")
    }

    @MainActor
    private static func checkCatalogRejection(root: URL, image: URL, mode: String) async throws {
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
        if mode != "reader" {
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: side.path)
        }
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: side.path) }
        let store = LibraryStore()
        try await waitUntil("侧文件载入") { store.previewImage != nil && !store.isRendering }
        if mode == "protected" {
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: side.path)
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
            let saved = try Data(contentsOf: side.appendingPathComponent(name))
            try require(bytes == saved, "\(mode) 改写了 \(name)")
        }
        try require(refusedImport && refusedDelete && refusedPreset && refusedTemplate
                    && !store.statusMessage.hasPrefix("已存储") && !store.statusMessage.hasPrefix("已删除")
                    && afterImport.first?.adjustments.colorLookID == look.id && after.first?.adjustments.colorLookID == look.id
                    && store.selectedAsset?.adjustments.colorLookID == look.id,
                    "\(mode) 拒绝导入、删除、预设、模板或引用保护失败：\(refusedImport) \(refusedDelete) \(refusedPreset) \(refusedTemplate)")
        print("✓ \(mode) 下 LUT、预设和模板未发布失败的修改，照片原关联保留")
    }

    private static func taggedScan(
        _ image: URL, to url: URL, timestamp: String? = nil, aperture: Double? = nil, camera: String? = nil
    ) throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let source = CGImageSourceCreateWithURL(image as CFURL, nil),
              let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw StoreDiagnosticFailure.failed("无法创建翻拍样本") }
        var tags: [CFString: Any] = [:]
        var exif: [CFString: Any] = [:]
        if let timestamp { exif[kCGImagePropertyExifDateTimeOriginal] = timestamp }
        if let aperture { exif[kCGImagePropertyExifFNumber] = aperture }
        if let camera { tags[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFModel: camera] }
        if !exif.isEmpty { tags[kCGImagePropertyExifDictionary] = exif }
        CGImageDestinationAddImage(writer, frame, tags as CFDictionary)
        try require(CGImageDestinationFinalize(writer), "无法写入带拍摄信息的 TIFF")
        return url
    }

    @MainActor
    private static func checkRelinkRanking(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("evidence")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        let pipeline = ImagePipeline()
        let stamp = "2026:12:19 20:15:00"
        var assets: [FilmAsset] = []
        var expected: [URL] = []
        for name in ["time", "length", "tie", "camera"] {
            let filename = "\(name).tiff"
            let original = folder.appendingPathComponent("missing/\(filename)")
            let a = try taggedScan(image, to: scans.appendingPathComponent("a/\(filename)"),
                                   timestamp: name == "time" ? stamp : nil, aperture: name == "length" ? 8 : nil,
                                   camera: name == "camera" ? "JNL" : nil)
            let b = try taggedScan(image, to: scans.appendingPathComponent("b/\(filename)"))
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
        print("✓ 真实 TIFF 先比时间、相机再比长度，同分保持离线")
    }

    // Date.FormatStyle can cache the system zone before a change to NSTimeZone.default.
    private static func checkShanghaiTimeZone() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--exif-wall-clock"]
        child.environment = ProcessInfo.processInfo.environment.merging(["TZ": "Asia/Shanghai"]) { _, new in new }
        try child.run()
        child.waitUntilExit()
        try require(child.terminationStatus == 0, "非 UTC 时区翻拍时间诊断失败")
    }

    private static func checkEXIFWallClock(root: URL, image: URL) async throws {
        let url = try taggedScan(image, to: root.appendingPathComponent("time.tiff"), timestamp: "2026:12:19 20:15:00")
        let tags = await ImagePipeline().metadata(for: url)
        let local = Calendar(identifier: .gregorian)
        let date = try requireValue(local.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 20, minute: 15)),
                                    "无法构造本地时间")
        let expected = date.formatted(date: .abbreviated, time: .shortened)
        try require(tags.capturedTimeText == expected && local.timeZone.secondsFromGMT(for: date) == 8 * 3600,
                    "翻拍时间跨日：\(tags.capturedTimeText ?? "")，应为 \(expected)")
        print("✓ 上海时区显示相机记录的 12 月 19 日 20:15")
    }

    @MainActor
    private static func checkFlatFieldRelink(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("flat-relink")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        let wrong = try taggedScan(image, to: scans.appendingPathComponent("bad.tiff"), aperture: 4)
        let good = try taggedScan(image, to: scans.appendingPathComponent("good.tiff"), aperture: 8)
        let missing = try taggedScan(image, to: scans.appendingPathComponent("unknown.tiff"))
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: Array(repeating: 0.3, count: 96 * 64 * 4), width: 96, height: 64, sourceFilename: "light.tiff",
            sourcePixelWidth: 96, sourcePixelHeight: 64, captureSignature: .init(apertureFNumber: 8)
        )
        let assets = [wrong, good, missing].map { FilmAsset(url: folder.appendingPathComponent("offline/\($0.lastPathComponent)")) }
        let roll = FilmRoll(name: "平场", flatFieldProfile: profile, assets: assets)
        let library = folder.appendingPathComponent("library.json")
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: folder, library: library)
        let store = LibraryStore()
        try await waitUntil("平场图库载入") { store.selectedAssetID != nil }
        await store.relinkRoll(roll.id, to: scans)
        try require(store.flushPendingSave(), "平场重新定位保存失败")
        let saved = try savedAssets(in: folder)
        try require(saved.map(\.url) == [assets[0].url, good, missing] && store.isSourceMissing(saved[0])
                    && store.statusMessage.contains("平场不兼容 1 张"), "光圈不同应拒绝，兼容或签名缺失应沿用导入规则：\(store.statusMessage)")
        print("✓ 重新定位拒绝同尺寸不同光圈，兼容和缺失签名遵循导入规则")
    }

    @MainActor
    private static func checkRelinkDuringDetection(root: URL, dusty: URL) async throws {
        let folder = root.appendingPathComponent("dust-relink")
        let scans = folder.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: scans, withIntermediateDirectories: true)
        let replacement = try writeSampleNegative(to: scans.appendingPathComponent(dusty.lastPathComponent), width: 320, height: 240)
        let asset = FilmAsset(url: dusty, isConverted: true)
        let store = try await openLibrary(at: folder, assets: [asset])
        try await waitUntil("旧预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        var resume: CheckedContinuation<Void, Never>?
        var count = 0
        store.beforeDustCommit = { found in
            count = found
            await withCheckedContinuation { resume = $0 }
        }
        store.beginHealSpotEditing()
        store.detectDust()
        let task = try requireValue(store.dustDetectionTask, "检测未启动")
        try await waitUntil("旧原片已检出灰尘") { resume != nil }
        var refused = false
        store.beforeRelinkPreview = { [weak store] in
            guard let store else { return }
            let cleared = store.spatialEditingMode == .none && !store.previewShowsSelectedPhoto
                && store.previewAssetID == nil && store.previewImage == nil && store.detailPreviewImage == nil
            store.beginHealSpotEditing()
            store.addHealSpot(points: [.center])
            store.addRadialLocalAdjustment()
            refused = cleared && store.pendingHealSpots.isEmpty && store.spatialEditingMode == .none
        }
        await store.relinkRoll(store.rolls[0].id, to: scans)
        resume?.resume()
        await task.value
        try require(store.flushPendingSave(), "除尘重定位保存失败")
        let saved = try savedAssets(in: folder)
        try require(count > 0 && saved.first?.url == replacement && saved.first?.adjustments.resolvedHealSpots.isEmpty == true
                    && saved.first?.adjustments.resolvedLocalAdjustments.isEmpty == true
                    && refused && store.previewShowsSelectedPhoto && !store.isDetectingDust,
                    "旧检测或旧画面接受了编辑：旧候选 \(count)，已拒绝交互 \(refused)，落盘 \(saved.first?.adjustments.resolvedHealSpots.count ?? -1)")
        try require(!store.isAwaitingRelinkPreview, "新预览完成后仍无法编辑蒙版")
        print("✓ 重新定位后旧除尘结果和预览空窗期的除尘、蒙版操作均未落盘")
    }

    @MainActor
    private static func checkQueuedDensityRelink(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("queued-density")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let old = try writeSampleNegative(to: folder.appendingPathComponent("old.png"), width: 128)
        let pipeline = ImagePipeline()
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
        print("✓ 换源丢弃旧片边分析，导出队列保存新原片的同卷密度参考")
    }

    @MainActor
    private static func checkPendingAnalysis(root: URL, legacy: Bool) async throws {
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
        print("✓ \(legacy ? "旧开发版 -1 " : "新建")待测量分析在 0.22 不复用、不翻转")
    }

    @MainActor
    private static func checkRestoredWriterPath(root: URL, image: URL) async throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("move-with-lock", isDirectory: true)
        let other = root.appendingPathComponent("moved-with-lock", isDirectory: true)
        let store = try await openLibrary(at: folder, assets: [FilmAsset(url: image)])
        try await waitUntil("等待锁监视") { store.previewImage != nil && !store.isRendering }
        store.flushPendingSave()
        let lock = folder.appendingPathComponent("library.json.lock")
        let library = folder.appendingPathComponent("library.json")
        let original = try Data(contentsOf: library)
        try manager.moveItem(at: folder, to: other)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        // The directory changed even though the original inode is still there.
        try manager.linkItem(at: other.appendingPathComponent(lock.lastPathComponent), to: lock)
        try original.write(to: library)
        let changed = ChangeFlag()
        withObservationTracking { _ = store.libraryLockMessage } onChange: { changed.fired = true }
        try await waitUntil("空闲窗口应观察到图库目录已被替换", timeout: .seconds(3)) { changed.fired }
        store.setRating(5)
        store.flushPendingSave()
        let replaced = try Data(contentsOf: library)
        try manager.removeItem(at: folder)
        try manager.moveItem(at: other, to: folder)
        store.setRating(4)
        store.flushPendingSave()
        let final = try Data(contentsOf: library)
        try require(store.libraryLockMessage != nil && replaced == original && final == original,
                    "恢复原目录和原锁后，旧实例也不应自行恢复写入")
        print("✓ 空闲窗口发现目录替换，即使锁 inode 未变或目录恢复也不再写入")
    }

    @MainActor
    private static func checkCatalogCommit(root: URL, image: URL) async throws {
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
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: presets.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: presets.path) }
        store.showingError = nil
        store.deleteColorLook(look)
        store.flushPendingSave()
        let after = try Data(contentsOf: file)
        let photos = try savedAssets(in: folder)
        let preserved = try savedPresets(in: presets)
        try require(bytes == after && store.showingError != nil && store.customColorLooks == catalog.looks
                    && photos.first?.adjustments.colorLookID == look.id && preserved == overwritten,
                    "预设不可写时删除 LUT 必须恢复原目录和照片引用")
        print("✓ 批量 LUT 导入和预设覆盖写入正确，关联预设保存失败时撤回目录删除")
    }
}

extension JNLStoreDiagnostics {
    @MainActor
    private static func pauseExport(in folder: URL) async throws {
        configureEnvironment(root: folder, library: folder.appendingPathComponent("library.json"))
        let store = LibraryStore()
        store.beforeExportCommit = { url in
            try Data(url.lastPathComponent.utf8).write(to: folder.appendingPathComponent("ready"), options: .atomic)
            // Block the main actor so the lock watcher cannot run before commit.
            _ = try FileHandle.standardInput.read(upToCount: 1)
        }
        try await waitUntil("子进程丢锁停止") { store.libraryLockMessage != nil && store.activeExportJob == nil }
        try require(store.exportJobs.first?.status == .cancelled, "旧写者没有取消本次尝试")
    }

    private static func exportDigest(_ url: URL) throws -> SHA256.Digest {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let frame = CGImageSourceCreateImageAtIndex(source, 0, nil),
              frame.width == 96, frame.height == 64, let pixels = frame.dataProvider?.data,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw StoreDiagnosticFailure.failed("导出文件不完整或尺寸错误：\(url.lastPathComponent)")
        }
        return SHA256.hash(data: pixels as Data)
    }

    @MainActor
    private static func checkExportTakeover(root: URL, image: URL) async throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent("export-takeover")
        let exports = folder.appendingPathComponent("exports", isDirectory: true)
        let library = folder.appendingPathComponent("library.json")
        // A saved job with a missing destination pauses for the drive to
        // return. This test needs an attached drive through the first encode.
        try manager.createDirectory(at: exports, withIntermediateDirectories: true)
        let asset = FilmAsset(url: image, isConverted: true)
        let job = ExportJob(asset: asset, destinationURL: exports.appendingPathComponent("frame.tif"), recipe: .archivalTIFF)
        try JSONEncoder().encode([FilmRoll(name: "接管", assets: [asset])]).write(to: library)
        try JSONEncoder().encode(ExportQueueDocument(jobs: [job])).write(to: folder.appendingPathComponent("queue.json"))
        let child = Process()
        let gate = Pipe()
        child.standardInput = gate
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--paused-export", folder.path]
        try child.run()
        defer {
            try? gate.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
        }
        let ready = folder.appendingPathComponent("ready")
        try await waitUntil("子进程编码完成") { manager.fileExists(atPath: ready.path) || !child.isRunning }
        try requireLibraryLocked(library)
        let first = exports.appendingPathComponent(try String(contentsOf: ready, encoding: .utf8))
        let expected = try exportDigest(first)
        let running = try queueOnDisk(folder)
        try require(running.jobs.first?.status == .running, "子进程未保存运行中的任务")
        try manager.removeItem(at: library.appendingPathExtension("lock"))
        configureEnvironment(root: folder, library: library)
        let owner = LibraryStore()
        var separate = false
        owner.beforeExportCommit = { second in
            separate = second != first && (try? exportDigest(first)) == expected
        }
        try await waitUntil("新进程接管中断的导出") { owner.exportJobs.first?.status.isFinished == true }
        let queue = folder.appendingPathComponent("queue.json")
        let committed = try Data(contentsOf: queue)
        try gate.fileHandleForWriting.close()
        try await waitUntil("原进程停止") { !child.isRunning }
        let disk = try queueOnDisk(folder)
        let files = try manager.contentsOfDirectory(atPath: exports.path)
        let actual = try exportDigest(job.destinationURL)
        try require(separate && child.terminationStatus == 0 && files == [job.filename] && actual == expected
                    && disk.jobs.count == 1 && disk.jobs[0].id == job.id && disk.jobs[0].status == .completed
                    && disk.jobs[0].destinationURL == job.destinationURL && ExportFile.wasCommitted(job)
                    && (try? Data(contentsOf: queue)) == committed,
                    "两进程应独立暂存，只有新写者能提交完整成品和队列")
        try checkNoExportFragments(exports)
        print("✓ 双进程丢锁接管仅提交一份 96×64 TIFF，解码像素 SHA-256 一致，队列完成且无残留")
    }

    @MainActor
    private static func checkFallbackLockLoss(root: URL) async throws {
        let folder = root.appendingPathComponent("lost-placeholder")
        let store = try await exportStore(in: folder)
        let queue = folder.appendingPathComponent("queue.json")
        let snapshot = Mutex<Data?>(nil)
        ExportFile.$exclusiveRenameError.withValue(ENOTSUP) {
            ExportFile.$hardLinkError.withValue(ENOTSUP) {
                ExportFile.$beforeFallbackRename.withValue({ _ in
                    let bytes = try Data(contentsOf: queue)
                    snapshot.withLock { $0 = bytes }
                    try FileManager.default.removeItem(at: folder.appendingPathComponent("library.json.lock"))
                }) {
                    store.exportSelection()
                    store.enqueueExportDraft()
                }
            }
        }
        try await waitUntil("占位后丢锁") { store.exportJobs.first?.status.isFinished == true }
        let saved = try Data(contentsOf: queue)
        let exports = folder.appendingPathComponent("exports")
        let files = try FileManager.default.contentsOfDirectory(atPath: exports.path)
        try require(files.isEmpty && snapshot.withLock { $0 } == saved && store.libraryLockMessage != nil,
                    "占位后丢锁应放弃提交并清理自己的占位和临时文件")
        print("✓ 占位后丢锁不提交成品，清理本次占位，队列字节不变")
    }

    @MainActor
    private static func checkCatalogUndoRollback(root: URL, image: URL) async throws {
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
        let undo = UndoManager()
        undo.groupsByEvent = false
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
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: presets.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: presets.path) }
        store?.showingError = nil
        step(undo) { store?.deleteColorLook(look) }
        try require(store?.showingError?.contains("预设保存失败") == true && store?.flushPendingSave() == true,
                    "预设写入应失败，LUT 应恢复")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: presets.path)
        try await closeForRestart(&store)
        let reopened = LibraryStore()
        try await waitUntil("回滚后重新打开图库") { reopened.selectedAssetID == photo.id }
        let saved = try JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: looks))
        let assets = try savedAssets(in: folder)
        let references = try savedPresets(in: presets)
        try require(saved.looks == [look] && reopened.customColorLooks == [look]
                    && assets.first?.adjustments.colorLookID == look.id && references.first?.adjustments.colorLookID == look.id
                    && reopened.selectedAsset?.adjustments.colorLookID == look.id
                    && reopened.customDevelopmentPresets.first?.adjustments.colorLookID == look.id,
                    "撤销补写失败后再次删除回滚，重开图库不能丢失 LUT 或留下悬空引用")
        print("✓ 撤销写不回 LUT 后再次删除遇到预设只读，重开时目录、照片和预设仍一致")
    }

    @MainActor
    private static func checkRelinkCompetition(root: URL, image: URL) async throws {
        let folder = root.appendingPathComponent("competition")
        let old = folder.appendingPathComponent("old")
        let scans = folder.appendingPathComponent("new", isDirectory: true)
        let pipeline = ImagePipeline()
        var assets: [FilmAsset] = []
        var expected: [URL] = []
        for name in ["one-camera", "both-cameras", "tie", "one-time", "one-size"] {
            let filename = "\(name).tiff"
            let tied = name == "tie" || name == "one-size"
            let stamp = name == "one-time" ? "2026:12:19 20:15:00" : nil
            let a = try taggedScan(image, to: old.appendingPathComponent("a/\(filename)"),
                                   timestamp: stamp, aperture: tied ? nil : 8, camera: "JNL")
            let b = try taggedScan(image, to: old.appendingPathComponent("b/\(filename)"),
                                   camera: name == "both-cameras" ? "ABC" : "JNL")
            let candidate = try taggedScan(image, to: scans.appendingPathComponent((tied ? "c/" : "b/") + filename),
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
                    let analysis = try await pipeline.densityAnalysis(for: pair[index])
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
        print("✓ 同名原片争用只比较共有证据，相机冲突排除，目录和长度无法区分时都离线")
    }

    @MainActor
    private static func checkQueueSourceIdentity(root: URL, legacy: Bool) async throws {
        let folder = root.appendingPathComponent(legacy ? "queue-022" : "queue-degraded")
        let library = folder.appendingPathComponent("library.json")
        let old = folder.appendingPathComponent("old/frame.png")
        let moved = folder.appendingPathComponent("frame.png")
        let manager = FileManager.default
        try manager.createDirectory(at: old.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try writeSampleNegative(to: old)
        let pipeline = ImagePipeline()
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: Array(repeating: 0.5, count: 96 * 64 * 4), width: 96, height: 64,
            sourceFilename: "box.png", sourcePixelWidth: 96, sourcePixelHeight: 64
        )
        let cube = try CubeLUT(title: "Swap", size: 2, values: (0..<8).map {
            RGBValue(red: Double($0 >> 2 & 1), green: Double($0 >> 1 & 1), blue: Double($0 & 1))
        })
        let look = ColorLook(name: "Swap", sourceFilename: "swap.cube", cube: cube)
        var snapshot = await pipeline.importSources([old])[0]
        snapshot.isConverted = true
        snapshot.adjustments = FilmAdjustments(exposure: 0.3, colorLookID: look.id, negativeConversionMethod: .densityV1)
        snapshot.filmAnalysis = .fallback
        snapshot.filmAnalysis?.setManualAperture(.init(x: 0.12, y: 0.15, width: 0.76, height: 0.7))
        snapshot.filmAnalysis = try await pipeline.densityAnalysis(for: snapshot, flatFieldProfile: profile)
        let base = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
        let reference = RollDensityReference(filmBaseLinear: base, contributingFrameCount: 2,
                                             sourceFlatFieldRevision: profile.renderRevision)
        snapshot.filmAnalysis?.densityStatistics?.filmBaseSource = .frameHighlight
        snapshot.filmAnalysis?.densityStatistics?.maximumDensityBaseLinear = base
        if legacy {
            snapshot.originalFileInfo = nil
            _ = try writeSampleNegative(to: moved, shadeOffset: 45)
            try manager.removeItem(at: old)
        } else {
            try manager.moveItem(at: old, to: moved)
        }
        let job = ExportJob(
            asset: snapshot, colorLook: look, flatFieldProfile: profile, rollDensityReference: reference,
            destinationURL: folder.appendingPathComponent("result.tif"), recipe: .archivalTIFF, status: .failed
        )
        let queue = try JSONEncoder().encode(ExportQueueDocument(jobs: [job]))
        try require((queue.range(of: Data("originalFileInfo".utf8)) == nil) == legacy, "队列身份字段设置错误")
        try queue.write(to: folder.appendingPathComponent("queue.json"))
        let info = try requireValue(await pipeline.importSources([moved])[0].originalFileInfo, "缺少新原片信息")
        var current = FilmAsset(id: snapshot.id, url: moved, isConverted: true, originalFileInfo: info)
        current.adjustments.negativeConversionMethod = .densityV1
        let roll = FilmRoll(name: "换源", flatFieldProfile: profile, assets: [current])
        try JSONEncoder().encode([roll]).write(to: library)
        configureEnvironment(root: folder, library: library)
        let store = try await PipelineKernels.$unavailableFunction.withValue(legacy ? nil : "jnlFlatField") {
            let store = LibraryStore()
            try await waitUntil("换源预览") { store.previewAssetID == current.id && !store.isRendering }
            if !legacy {
                store.setManualAperture(.init(x: 0.2, y: 0.2, width: 0.6, height: 0.6))
                try require(store.flushPendingSave(), "降级画幅无法保存")
                let saved = try savedAssets(in: folder)[0]
                try require(saved.filmAnalysis?.version == FilmAnalysis.pendingSourceVersion
                            && saved.originalFileInfo == snapshot.originalFileInfo, "未构造同一原片的待分析状态")
            }
            return store
        }
        store.retryExportJob(job.id)
        try await waitUntil("换源重试完成") { store.exportJobs.first?.status.isFinished == true }
        let saved = try requireValue(try queueOnDisk(folder).jobs.first, "找不到重试任务")
        try require(saved.status == .completed && saved.asset.url == moved && saved.asset.adjustments == snapshot.adjustments
                    && saved.colorLook == look && saved.flatFieldProfile == profile, "未按入队参数导出：\(saved.failureMessage ?? "")")
        if legacy {
            var fresh = snapshot
            fresh.url = moved
            fresh.filmAnalysis = try await pipeline.densityAnalysis(for: fresh, flatFieldProfile: profile)
            let expected = folder.appendingPathComponent("fresh.tif")
            try await pipeline.export(asset: fresh, colorLook: look, flatFieldProfile: profile, to: expected, recipe: job.recipe)
            let actual = try exportDigest(saved.destinationURL)
            let measured = try exportDigest(expected)
            let placeholder = try requireValue(saved.asset.filmAnalysis, "旧任务丢失手动画幅")
            try require(placeholder.manualAperture == snapshot.filmAnalysis?.manualAperture
                        && placeholder.version == FilmAnalysis.pendingSourceVersion && placeholder.densityStatistics == nil
                        && placeholder.aperture == FilmAnalysis.fallback.aperture && placeholder.filmBase == FilmAnalysis.fallback.filmBase
                        && saved.rollDensityReference == nil && actual == measured,
                        "0.22 任务换源未清除旧测量或保留手动画幅，像素与重新测量一致：\(actual == measured)")
            print("✓ 无原片记录的 0.22 任务换源后保留手动画幅、显影、LUT 和平场，像素与重新测量一致")
        } else {
            try require(saved.asset.filmAnalysis == snapshot.filmAnalysis && saved.rollDensityReference == reference,
                        "同一原片移动后，降级待分析状态不应清除入队分析或同卷参考")
            print("✓ 同一原片移动后平场降级，重试仍保留入队分析和同卷参考")
        }
    }
}

extension JNLStoreDiagnostics {
    private static func writeDetailNegative(to url: URL, width: Int, height: Int, shift: Int = 0) throws {
        // Shift a textured row on every scan line so a one-pixel offset in
        // either direction is visible even at the corners after rotation.
        var row = [UInt16]()
        for x in 0..<(width * 2) {
            let level = UInt16(18_000 + (x * 181 + x % 7 * 415) % 28_000)
            row.append(contentsOf: [level, level / 2 + 3_000, level / 3 + 1_000])
        }
        var data = Data(capacity: width * height * 6)
        row.withUnsafeBytes { bytes in
            for y in 0..<height {
                let offset = ((y * 3 + y / 39 + shift) % width) * 6
                data.append(contentsOf: bytes[offset..<(offset + width * 6)])
            }
        }
        guard let provider = CGDataProvider(data: data as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 48, bytesPerRow: width * 6,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: .byteOrder16Little,
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw StoreDiagnosticFailure.failed("无法创建 16 位负片") }
        CGImageDestinationAddImage(writer, image, nil)
        try require(CGImageDestinationFinalize(writer), "无法写入 16 位负片")
        let source = try requireValue(CGImageSourceCreateWithURL(url as CFURL, nil), "无法重读负片")
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        try require(properties?[kCGImagePropertyDepth] as? Int == 16, "测试负片应为 16 位 TIFF")
    }

    private static func compareDetail(
        _ region: StudioDetailRegion<StudioImage>, full: CGImage, requested: CGRect
    ) throws -> (different: Int, maximum: Int) {
        try compareDetail(RenderedDetailRegion(
            image: region.image.cgImage, rect: region.rect, fullSize: region.fullSize,
            targetLongEdge: region.targetLongEdge, sourceIdentity: region.sourceIdentity
        ), full: full, requested: requested)
    }

    private static func compareDetail(
        _ region: RenderedDetailRegion, full: CGImage, requested: CGRect
    ) throws -> (different: Int, maximum: Int) {
        let size = CGSize(width: full.width, height: full.height)
        let expected = requested.applying(CGAffineTransform(scaleX: size.width, y: size.height)).integral
        let rect = region.rect.applying(CGAffineTransform(scaleX: size.width, y: size.height))
        let image = region.image
        try require(region.fullSize == size && abs(rect.minX - expected.minX) < 0.00001
                    && abs(rect.minY - expected.minY) < 0.00001 && abs(rect.width - expected.width) < 0.00001
                    && abs(rect.height - expected.height) < 0.00001
                    && image.width == Int(expected.width) && image.height == Int(expected.height),
                    "区域像素或定位不符：整图 \(size)，区域 \(region.fullSize) \(rect)，期望 \(expected)")
        guard full.bitsPerPixel == 32, image.bitsPerPixel == 32,
              CGRect(origin: .zero, size: size).contains(expected),
              let a = pixelData(full), let b = pixelData(image),
              let original = CFDataGetBytePtr(a), let detail = CFDataGetBytePtr(b)
        else { throw StoreDiagnosticFailure.failed("无法读取区域像素") }
        defer { withExtendedLifetime((a, b)) {} }
        var different = 0
        var maximum = 0
        for y in 0..<image.height {
            let left = original + (Int(expected.minY) + y) * full.bytesPerRow + Int(expected.minX) * 4
            let right = detail + y * image.bytesPerRow
            if memcmp(left, right, image.width * 4) == 0 { continue }
            for x in stride(from: 0, to: image.width * 4, by: 4) {
                var delta = 0
                for i in x..<(x + 4) { delta = max(delta, abs(Int(left[i]) - Int(right[i]))) }
                if delta > 0 { different += 1 }
                maximum = max(maximum, delta)
            }
        }
        return (different, maximum)
    }

    private static func checkDetailPixels(
        pipeline: ImagePipeline, asset: FilmAsset, flat: FlatFieldProfile, look: ColorLook, target: CGFloat
    ) async throws {
        let full = try await pipeline.detailPreview(
            for: asset, colorLook: look, flatFieldProfile: flat, maxDimension: target, allowFallback: false
        )
        let native = ImagePipeline.detailPixelSize(metadata: await pipeline.metadata(for: asset), asset: asset)
        if target >= max(native.width, native.height) {
            try require(native == CGSize(width: full.width, height: full.height), "实际像素尺寸与整图不符")
        }
        let regions = [
            CGRect(x: 0.4091, y: 0.3737, width: 0.1965, height: 0.2477),
            CGRect(x: 0, y: 0, width: 0.1137, height: 0.1543),
            CGRect(x: 0.8863, y: 0, width: 0.1137, height: 0.1543),
            CGRect(x: 0, y: 0.8457, width: 0.1137, height: 0.1543),
            CGRect(x: 0.8863, y: 0.8457, width: 0.1137, height: 0.1543),
            CGRect(x: 0.4889, y: 0.4801, width: 0.0293, height: 0.0415)
        ]
        var different = 0, maximum = 0, total = 0
        for rect in regions {
            let region = try await pipeline.detailRegion(
                for: asset, colorLook: look, flatFieldProfile: flat, maxDimension: target, rect: rect
            )
            let diff = try compareDetail(region, full: full, requested: rect)
            different += diff.different
            maximum = max(maximum, diff.maximum)
            total += region.image.width * region.image.height
        }
        let result = "区域与整图 \(full.width)×\(full.height) 的 6 个裁块：\(different)/\(total) 像素不同，最大 \(maximum)/255"
        try require(maximum <= 1, result)
        print("✓ \(result)")
    }

    @MainActor
    private static func checkDetailRegions(root: URL) async throws {
        try checkDetailViewport()
        let folder = root.appendingPathComponent("zoom")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("detail.tiff")
        try writeDetailNegative(to: url, width: 6_000, height: 4_000)
        var pixels = [Float](repeating: 1, count: 96 * 64 * 4)
        for index in 0..<(96 * 64) {
            let gain = 0.2 + Float(index % 96) / 1_024 + Float(index / 96) / 2_048
            for c in 0..<3 { pixels[index * 4 + c] = gain }
        }
        let flat = try FlatFieldCalibrator.build(
            linearRGBA: pixels, width: 96, height: 64, sourceFilename: "box.tiff",
            sourcePixelWidth: 6_000, sourcePixelHeight: 4_000
        )
        let values = (0..<8).map {
            RGBValue(red: Double($0 >> 2 & 1), green: Double($0 >> 1 & 1), blue: Double($0 & 1))
        }
        let look = ColorLook(name: "Swap", sourceFilename: "swap.cube", cube: try CubeLUT(title: "Swap", size: 2, values: values))
        let pipeline = ImagePipeline()
        var asset = FilmAsset(url: url, isConverted: true)
        asset.adjustments.preserveSprockets = false
        asset.adjustments.colorLookID = look.id
        asset.adjustments.straightenDegrees = 2.3
        asset.adjustments.keystoneHorizontal = 0.04
        asset.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0.04, y: 0.06, width: 0.92, height: 0.88))
        asset.adjustments.healSpots = [HealSpot(
            points: [NormalizedPoint(x: 0.46, y: 0.49), .center, NormalizedPoint(x: 0.54, y: 0.51)],
            source: NormalizedPoint(x: 0.39, y: 0.4)
        )]
        asset.adjustments.localAdjustments = [RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: -0.4))]
        asset.filmAnalysis = try await pipeline.preview(for: asset, flatFieldProfile: flat).analysisToSave
        asset.filmAnalysis?.manualAperture = NormalizedRect(x: 0.03, y: 0.035, width: 0.94, height: 0.93)
        try require(asset.filmAnalysis?.sourceFlatFieldRevision == flat.renderRevision, "区域测试未应用平场")
        try await checkDetailPixels(pipeline: pipeline, asset: asset, flat: flat, look: look, target: 6_000)
        var turned = asset
        turned.adjustments.rotationQuarterTurns = 1
        try await checkDetailPixels(pipeline: pipeline, asset: turned, flat: flat, look: look, target: 6_000)
        var offset = asset
        offset.adjustments.straightenDegrees = nil
        offset.adjustments.keystoneHorizontal = nil
        offset.adjustments.crop = nil
        try await checkDetailPixels(pipeline: pipeline, asset: offset, flat: flat, look: look, target: 4_397.25)
        let base = try await pipeline.detailRegion(
            for: offset, colorLook: look, flatFieldProfile: flat, maxDimension: 4_096, rect: nil
        )
        try require(base.image.width == 4_096 && base.image.height == 2_702,
                    "隐藏片边后缩放多出一行或一列：\(base.fullSize)")
        try await checkDetailRepairs(asset: offset, flat: flat, look: look)
        try await checkDetailFrame(pipeline: pipeline, url: url, expected: CGSize(width: 3_001, height: 2_001))
        try await checkMeasuringPreview(url: url)
        try await checkOversizedDetail(pipeline: pipeline, folder: folder)
        let limited = try await pipeline.detailRegion(
            for: FilmAsset(url: url), maxDimension: 6_000, rect: CGRect(x: 0, y: 0, width: 1, height: 1)
        )
        try require(limited.image.width > 4_096 && limited.image.width < 6_000
                    && limited.image.width * limited.image.height <= Int(RenderedDetailRegion.pixelBudget),
                    "超大视口应在生成位图前降比例")
        try await checkDetailRAW(pipeline: pipeline, folder: folder)
        try await checkDetailStore(folder: folder, asset: asset, flat: flat, look: look)
        try await checkDetailInputs(folder: folder)
        try await checkOriginalDetail(folder: folder, url: url)
        try await checkSharedLookDeletion(folder: folder, url: url, look: look)
    }

    private static func checkDetailRepairs(asset: FilmAsset, flat: FlatFieldProfile, look: ColorLook) async throws {
        let pipeline = ImagePipeline()
        let repaired = Mutex(0)
        let centre = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2)
        func region(_ photo: FilmAsset, _ rect: CGRect, _ target: CGFloat) async throws -> CGImage {
            try await ImagePipeline.$beforeHealSpot.withValue({ repaired.withLock { $0 += 1 } }) {
                try await pipeline.detailRegion(
                    for: photo, colorLook: look, flatFieldProfile: flat, maxDimension: target, rect: rect
                ).image
            }
        }
        _ = try await region(asset, centre.offsetBy(dx: -0.3, dy: 0), 5_640)
        try require(repaired.withLock { $0 } == 1, "首次区域渲染未执行一次除尘")
        let cached = try await region(asset, centre, 5_640)
        let fresh = try await ImagePipeline().detailRegion(
            for: asset, colorLook: look, flatFieldProfile: flat, maxDimension: 5_640, rect: centre
        )
        try require(repaired.withLock { $0 } == 1 && samePixels(cached, fresh.image),
                    "平移重复执行除尘或缓存像素与独立渲染不一致")
        var edited = asset
        edited.adjustments.healSpots = [HealSpot(points: [.center], source: .init(x: 0.2, y: 0.3))]
        let changed = try await region(edited, centre, 5_640)
        try require(repaired.withLock { $0 } == 2 && !samePixels(cached, changed), "除尘笔迹变化未更新缓存")
        let scaled = try await region(edited, centre, 5_000)
        try require(repaired.withLock { $0 } == 3 && scaled.width < changed.width, "缩放后未更新除尘缓存")
        print("✓ 连续两次区域请求只执行一次除尘，笔迹、比例变化后分别重算")
    }

    private static func checkDetailFrame(pipeline: ImagePipeline, url: URL, expected: CGSize) async throws {
        // Both edges fall between pixels. Rounding just the length loses one.
        let crop = NormalizedRect(x: 0.1001, y: 0.1251, width: 0.5, height: 0.5)
        let frame = FilmAsset(url: url, sourceCrop: crop)
        let size = ImagePipeline.detailPixelSize(metadata: await pipeline.metadata(for: frame), asset: frame)
        let full = try await pipeline.detailRegion(for: frame, maxDimension: max(size.width, size.height), rect: nil)
        try require(size == expected && size == full.fullSize
                    && size == CGSize(width: full.image.width, height: full.image.height),
                    "分帧元数据与实际尺寸不符：\(size)，\(full.fullSize)")
        print("✓ \(url.pathExtension) 非整数分帧原生尺寸 \(full.image.width)×\(full.image.height)")
    }

    private static func checkOversizedDetail(pipeline: ImagePipeline, folder: URL) async throws {
        // A one-bit scan crosses the full RGBA budget with only 8 MiB of input.
        let url = folder.appendingPathComponent("oversize.tiff")
        let width = 8_192, height = 8_193
        let pixels = Data(repeating: 0, count: width / 8 * height)
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 1, bitsPerPixel: 1,
                                  bytesPerRow: width / 8, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent),
              let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil)
        else { throw StoreDiagnosticFailure.failed("无法创建大幅扫描") }
        CGImageDestinationAddImage(writer, image, nil)
        try require(CGImageDestinationFinalize(writer), "大幅扫描写入失败")
        let asset = FilmAsset(url: url)
        do {
            _ = try await pipeline.detailRegion(for: asset, maxDimension: CGFloat(height), rect: nil)
            throw StoreDiagnosticFailure.failed("整图细节渲染超过安全上限")
        } catch ImagePipelineError.renderFailed {}
        let rect = CGRect(x: 0, y: 0, width: 0.01, height: 0.01)
        let small = try await pipeline.detailRegion(for: asset, maxDimension: CGFloat(height), rect: rect)
        try require(small.fullSize == CGSize(width: width, height: height) && small.image.width == 82,
                    "整图上限不应影响区域绘制")
    }

    private static func checkDetailRAW(pipeline: ImagePipeline, folder: URL) async throws {
        let url = try writeDNG(in: folder, flag: 6)
        // No RAW source model on the synthetic frame exercises legacy coordinates.
        try await checkDetailFrame(pipeline: pipeline, url: url, expected: CGSize(width: 385, height: 257))
        var roll = FilmRoll(name: "RAW", rawOrientationPolicy: .camera)
        roll.appendImportedSources(await pipeline.importSources([url]))
        var asset = try requireValue(roll.assets.first, "未导入合成 DNG")
        asset.adjustments.preserveSprockets = false
        asset.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0.04, y: 0.1, width: 0.82, height: 0.78))
        let size = ImagePipeline.detailPixelSize(metadata: await pipeline.metadata(for: asset), asset: asset)
        let full = try await pipeline.detailPreview(for: asset, maxDimension: 768, allowFallback: false)
        let rect = CGRect(x: 0.215, y: 0.472, width: 0.26, height: 0.326)
        let detail = try await pipeline.detailRegion(for: asset, maxDimension: size.height, rect: rect)
        let diff = try compareDetail(detail, full: full, requested: rect)
        try require(size.height > size.width && detail.fullSize == size && diff.maximum <= 4,
                    "EXIF 6 DNG 裁剪后实际像素或区域解码错误")
        print("✓ 合成 DNG EXIF 6 裁剪后 1:1 区域：\(diff.different) 像素不同，最大 \(diff.maximum)/255")
    }

    private static func checkDetailViewport() throws {
        let fitted = CGSize(width: 800, height: 500)
        let native = CGSize(width: 12_000, height: 7_500)
        var viewport = PreviewViewport(fittedSize: fitted, containerSize: CGSize(width: 1_000, height: 600))
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        try require(viewport.visibleRect == unit, "适合窗口时应看到完整画面")
        let zoom = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: native)
        try require(zoom.actualPixels == 7.5 && zoom.range == 1...15 && zoom.label(at: 1) == "适合"
                    && zoom.label(at: 5) == "67%" && zoom.label(at: 7.5) == "100%"
                    && zoom.label(at: 15) == "200%", "Retina 实际像素、最大缩放或缩放标签错误")
        let small = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: CGSize(width: 500, height: 800))
        try require(small.range == 0.5...6 && small.label(at: 0.5) == "100%", "小照片也应能按原尺寸查看")
        viewport.zoom(to: 4, within: zoom.range)
        let centre = viewport.visibleRect
        try require(abs(centre.midX - 0.5) < 1e-10 && abs(centre.midY - 0.5) < 1e-10 && centre.width == 0.3125
                    && abs(centre.height - 0.3) < 1e-10, "居中放大可见范围错误")
        viewport.panOffset = CGSize(width: 200, height: -130)
        let panned = viewport.visibleRect
        viewport.zoom(to: zoom.actualPixels, within: zoom.range)
        try require(abs(viewport.visibleRect.midX - panned.midX) < 1e-10
                    && abs(viewport.visibleRect.midY - panned.midY) < 1e-10, "实际像素缩放丢失当前视图中心")
        viewport.panOffset = CGSize(width: 99_999, height: -99_999)
        try require(viewport.clampedPan(viewport.panOffset) == CGSize(width: 2_600, height: -1_625)
                    && viewport.visibleRect.minX == 0 && viewport.visibleRect.maxY == 1, "贴边平移未夹紧")
        let edge = DetailRegionPlan(visible: viewport.visibleRect, nativeSize: native, target: 24_000)
        try require(edge.rect.minX == 0 && edge.rect.maxY == 1 && edge.longEdge == 12_000, "边距越界或超过原片尺寸")
        let plan = DetailRegionPlan(visible: centre, nativeSize: native, target: 4_500)
        try require(plan.rect.width == centre.width * 1.5
                    && plan.covers(centre.offsetBy(dx: 0.02, dy: 0), required: 5_000, native: native.width)
                    && !plan.covers(centre, required: 5_001, native: native.width)
                    && !plan.covers(centre.offsetBy(dx: -0.2, dy: 0), required: 4_500, native: native.width),
                    "区域的 25% 边距或 90% 复用门槛错误")
        let limited = DetailRegionPlan(visible: unit, nativeSize: native, target: 14_000)
        let pixels = limited.longEdge * (limited.longEdge * native.height / native.width).rounded(.up)
        try require(pixels <= RenderedDetailRegion.pixelBudget && pixels > 16_000_000, "超大视口应降低比例到 16 MP 左右")
        print("✓ 实际像素、缩放中心、贴边平移、区域覆盖与像素预算")
    }

    @MainActor
    private static func checkDetailStore(
        folder: URL, asset: FilmAsset, flat: FlatFieldProfile, look: ColorLook
    ) async throws {
        let other = folder.appendingPathComponent("other.tiff")
        try FileManager.default.copyItem(at: asset.url, to: other)
        let second = try requireValue(await ImagePipeline().importSources([other]).first, "缺少原片信息")
        let library = folder.appendingPathComponent("library.json")
        let roll = FilmRoll(name: "放大", sourceFolder: folder, flatFieldProfile: flat, assets: [asset, second])
        try JSONEncoder().encode([roll]).write(to: library)
        try JSONEncoder().encode(ColorLookDocument(looks: [look])).write(to: folder.appendingPathComponent("looks.json"))
        configureEnvironment(root: folder, library: library)
        let store = LibraryStore()
        try await waitUntil("大图预览") { store.previewAssetID == asset.id && !store.isRendering }
        let visible = CGRect(x: 0.42, y: 0.41, width: 0.15, height: 0.19)
        let far = CGRect(x: 0.03, y: 0.77, width: 0.15, height: 0.19)
        func request(_ rect: CGRect) {
            store.requestDetailPreview(targetLongEdge: 7_000, visibleRect: rect)
        }
        store.spatialEditingMode = .radialMask
        request(visible)
        try require(store.detailRegionTask == nil, "编辑蒙版时不应请求区域图")
        store.spatialEditingMode = .healSpots
        let native = max(store.detailPixelSize.width, store.detailPixelSize.height)
        store.requestDetailPreview(targetLongEdge: native * 0.95, visibleRect: visible)
        try await waitUntil("95% 区域图") { store.detailRegion != nil }
        let reduced = try requireValue(store.detailRegion, "无 95% 区域图")
        try require(abs(reduced.fullSize.width - native * 0.95) <= 1, "95% 区域图尺寸不符")
        store.requestDetailPreview(targetLongEdge: native, visibleRect: visible)
        try await waitUntil("100% 区域图") { store.detailRegion?.fullSize.width == native }
        let actual = try requireValue(store.detailRegion, "无 100% 区域图")
        store.requestDetailPreview(targetLongEdge: 2 * native, visibleRect: visible)
        try require(store.detailRegionTask == nil && store.detailRegion?.image === actual.image,
                    "200% 未复用 100% 区域图")
        try await waitUntil("除尘时的区域图") { store.detailRegion != nil && store.detailPreviewImage != nil }
        store.spatialEditingMode = .none
        let first = try requireValue(store.detailRegion, "无区域图")
        let base = try requireValue(store.detailPreviewImage, "无底图")
        let size = store.detailPixelSize
        let plan = DetailRegionPlan(visible: visible, nativeSize: size, target: 7_000)
        try require(first.fullSize == size && max(base.size.width, base.size.height) == 4_096,
                    "底图应保留 4096，区域图应按最终裁剪的原生分辨率渲染")
        let full = try await ImagePipeline().detailPreview(
            for: asset, colorLook: look, flatFieldProfile: flat, maxDimension: 6_000, allowFallback: false
        )
        let diff = try compareDetail(first, full: full, requested: plan.rect)
        try require(diff.maximum <= 1, "图库区域图与带平场和 LUT 的整图不一致")
        let count = store.detailRegionGeneration
        request(visible.offsetBy(dx: 0.02, dy: 0.01))
        try require(count == store.detailRegionGeneration && store.detailRegionTask == nil
                    && store.detailRegion?.image === first.image, "区域内轻微平移触发重复渲染")
        store.requestDetailPreview(targetLongEdge: native * 0.95, visibleRect: far)
        let pending = try requireValue(store.detailRegionTask, "未启动 95% 区域图")
        request(far)
        try require(pending.isCancelled && store.pendingRegion?.longEdge == native,
                    "100% 不应复用在途的 95% 区域图")
        try require(store.detailRegion?.image === first.image && store.detailPreviewImage === base,
                    "新区域未到达前不应清除上一次的区域和底图")
        request(visible)
        try require(store.detailRegionTask == nil && store.detailRegion?.image === first.image,
                    "平移返回已覆盖区域时未取消远处的请求")

        var markGate: CheckedContinuation<Void, Never>?
        store.beforeDetailRegionCommit = { await withCheckedContinuation { markGate = $0 } }
        request(far)
        let marked = try requireValue(store.detailRegionTask, "未启动标记期间的区域图")
        try await waitUntil("标记前暂停") { markGate != nil }
        store.setRating(4)
        store.toggleFavoriteForSelection()
        store.setColorLabel(.red)
        store.beforeDetailRegionCommit = nil
        markGate?.resume()
        await marked.value
        let afterMarks = try requireValue(store.detailRegion, "标记后无区域图")
        let markedPlan = DetailRegionPlan(visible: far, nativeSize: size, target: native)
        let markedDiff = try compareDetail(afterMarks, full: full, requested: markedPlan.rect)
        try require(markedDiff.different == 0 && store.detailPreviewImage === base && store.flushPendingSave(),
                    "评分、收藏或色标影响了在途区域的提交")
        let savedMark = try requireValue(try savedAssets(in: folder).first, "未写入标记")
        try require(savedMark.rating == 4 && savedMark.isFavorite && savedMark.colorLabel == FilmColorLabel.red.rawValue,
                    "标记未保存到磁盘")
        request(visible)
        await store.detailRegionTask?.value
        print("✓ 95% → 100% 重绘、200% 复用，评分、收藏、色标期间区域像素不变")

        // A late result must not replace the layers still showing the old preview.
        for change in ["曝光", "原片", "换片"] {
            let previous = try requireValue(store.detailRegion, "缺少变更前的区域图")
            let previousBase = try requireValue(store.detailPreviewImage, "缺少变更前的底图")
            var gate: CheckedContinuation<Void, Never>?
            store.beforeDetailRegionCommit = { await withCheckedContinuation { gate = $0 } }
            request(far)
            let late = try requireValue(store.detailRegionTask, "没有启动远处的区域渲染")
            try await waitUntil("等待区域图提交") { gate != nil }
            let oldPreview = store.previewImage
            switch change {
            case "曝光": store.setExposure(0.8)
            case "原片": store.toggleOriginalPreview()
            default: store.selectAssetWithoutWaiting(second.id)
            }
            store.beforeDetailRegionCommit = nil
            gate?.resume()
            try require(store.detailRegion?.image === previous.image && store.detailPreviewImage === previousBase,
                        "\(change)预览未替换时不应提前清空细节")
            await late.value
            if store.previewImage === oldPreview {
                try require(store.detailRegion?.image === previous.image && store.detailPreviewImage === previousBase,
                            "\(change)后旧预览接受了晚到区域")
            }
            try await waitUntil("更新\(change)预览") {
                store.previewImage != nil && store.previewImage !== oldPreview && !store.isRendering
            }
            try require(store.detailRegion == nil && store.detailPreviewImage == nil, "\(change)后接受了旧区域")
            request(visible)
            try await waitUntil("更新\(change)细节") { store.detailRegion != nil && store.detailPreviewImage != nil }
            let current = try requireValue(store.detailRegion, "更新后无区域图")
            if change == "曝光" {
                try require(!samePixels(first.image.cgImage, current.image.cgImage), "曝光调整后区域图仍是旧像素")
            } else {
                try require(current.fullSize == CGSize(width: 6_000, height: 4_000), "原片或新照片沿用了前一张的裁剪")
            }
        }
        store.selectAllVisible()
        func checkDuringThumbnails(_ change: String, apply: () -> Void) async throws {
            let preview = try requireValue(store.previewImage, "无变更前的预览")
            let oldRegion = store.detailRegion?.image
            let oldBase = store.detailPreviewImage
            var paused: CheckedContinuation<Void, Never>?
            store.beforeThumbnailLoad = { await withCheckedContinuation { paused = $0 } }
            apply()
            try await waitUntil("暂停\(change)缩略图") { paused != nil }
            store.beforeThumbnailLoad = nil
            request(far)
            let blocked = store.previewImage === preview && store.detailRegion?.image === oldRegion
                && store.detailPreviewImage === oldBase && store.detailRegionTask == nil
                && !store.hasPendingDetailBase && !store.hasPendingPreview
            paused?.resume()
            try require(blocked, "\(change)缩略图期间不应抢先刷新、启动新细节或丢弃当前显示的图层")
            try await waitUntil("更新\(change)预览") {
                store.previewImage != nil && store.previewImage !== preview && !store.isRendering
            }
            try require(store.detailRegion == nil && store.detailPreviewImage == nil, "\(change)后新预览仍显示旧细节")
            request(visible)
            try await waitUntil("\(change)细节") { store.detailRegion != nil && store.detailPreviewImage != nil }
            let current = try requireValue(store.selectedAsset, "缺少选中照片")
            let plan = DetailRegionPlan(visible: visible, nativeSize: store.detailPixelSize, target: 7_000)
            let expected = try await ImagePipeline().detailRegion(
                for: current, colorLook: store.colorLook(for: current), flatFieldProfile: store.flatFieldProfile(for: current),
                rollDensityReference: store.renderedRollDensityReference(for: current), maxDimension: plan.longEdge, rect: plan.rect
            )
            let image = try requireValue(store.detailRegion?.image, "更新后没有区域图")
            try require(samePixels(image.cgImage, expected.image), "\(change)后的区域像素与独立渲染不同")
        }
        store.clearDetailPreview()
        try await checkDuringThumbnails("LUT") { store.applyColorLook(look.id) }
        try await checkDuringThumbnails("平场") { store.setFlatFieldEnabled(false) }
        try require(store.flushPendingSave(), "未能保存区域测试图库")
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        try require(saved.first?.flatFieldProfile?.isEnabled == false
                    && saved.first?.assets.first?.adjustments.exposure == 0.8
                    && saved.first?.assets.last?.adjustments.colorLookID == look.id, "放大操作干扰编辑保存")
        store.clearDetailPreview()
        let preset = try requireValue(store.builtInDevelopmentPresets.first, "缺少显影预设")
        try await checkDuringThumbnails("预设") { store.applyDevelopmentPreset(preset.id) }
        print("✓ 4096 底图、1:1 区域像素、平移复用与取消，拒绝曝光、显示原片、换片前的晚到结果，批量 LUT、平场、预设失效")
        try await checkMetadataOnlySourceChange(store: store, folder: folder, far: far)
        try await checkReplacedDetailSource(store: store, folder: folder, visible: visible, far: far)
        try await checkOfflineDetailSource(store: store, folder: folder, visible: visible)
    }

    /// Core Image can draw a large 16-bit TIFF wrongly the second time it
    /// renders the same source (rows shift in part of the frame). A preview
    /// that measures first must still equal a render from the saved result.
    private static func checkMeasuringPreview(url: URL) async throws {
        let unmeasured = FilmAsset(url: url, isConverted: true)
        var differing = 0, remeasured = 0
        var reference: FilmAnalysis?
        for _ in 0..<8 {
            let pipeline = ImagePipeline()
            _ = try await pipeline.thumbnailFrame(for: unmeasured)
            let first = try await pipeline.preview(for: unmeasured)
            var measured = unmeasured
            measured.filmAnalysis = try requireValue(first.analysisToSave, "首次预览没有测量")
            let again = try await ImagePipeline().preview(for: measured)
            if !samePixels(first.image, again.image) { differing += 1 }
            // The density raster is the measurement's own second render.
            var analysis = measured.filmAnalysis
            analysis?.analyzedAt = .distantPast
            if let reference, analysis != reference { remeasured += 1 }
            reference = reference ?? analysis
        }
        try require(differing == 0, "首次测量的预览有 \(differing)/8 次与按保存测量的重绘不同")
        try require(remeasured == 0, "同一原片重复测量有 \(remeasured)/7 次结果不同")
        print("✓ 大幅 16 位 TIFF 首次测量 8 次结果相同，预览均等于按保存测量的重绘")
    }

    @MainActor
    private static func checkDetailPixelsAfterRefresh(
        _ store: LibraryStore, visible: CGRect, label: String
    ) async throws {
        let asset = try requireValue(store.selectedAsset, "缺少\(label)后的照片")
        let look = store.colorLook(for: asset)
        let flat = store.flatFieldProfile(for: asset)
        let reference = store.renderedRollDensityReference(for: asset)
        let pipeline = ImagePipeline()
        let fresh = try await pipeline.preview(
            for: asset, colorLook: look, flatFieldProfile: flat, rollDensityReference: reference,
            maxDimension: PreviewQuality.current.maxDimension
        )
        let preview = try requireValue(store.previewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                       "\(label)后无普通预览")
        try require(samePixels(preview, fresh.image), "\(label)后普通预览与当前输入的独立渲染不同")
        store.requestDetailPreview(targetLongEdge: 9_000, visibleRect: visible)
        try await waitUntil("\(label)后的细节") { store.detailRegion != nil && store.detailPreviewImage != nil }
        let plan = DetailRegionPlan(visible: visible, nativeSize: store.detailPixelSize, target: 9_000)
        let expected = try await pipeline.detailRegion(
            for: asset, colorLook: look, flatFieldProfile: flat, rollDensityReference: reference,
            maxDimension: plan.longEdge, rect: plan.rect
        )
        let region = try requireValue(store.detailRegion, "\(label)后无区域")
        let base = try requireValue(store.detailPreviewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                    "\(label)后无底图")
        let expectedBase = try await pipeline.detailPreview(
            for: asset, colorLook: look, flatFieldProfile: flat, rollDensityReference: reference,
            maxDimension: 4_096, allowFallback: false
        )
        try require(region.sourceIdentity == fresh.sourceIdentity && region.rect == expected.rect
                    && samePixels(region.image.cgImage, expected.image) && samePixels(base, expectedBase),
                    "\(label)后底图或区域像素与独立渲染不同")
    }

    @MainActor
    private static func checkSourceRefresh(
        _ store: LibraryStore, folder: URL, visible: CGRect, label: String, changedPixels: Bool
    ) async throws {
        let old = try requireValue(store.previewImage, "\(label)前无预览")
        let previous = try requireValue(old.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil), "无旧像素")
        let saved = try savedAssets(in: folder)
        var commits = 0
        var keptPreviewOnly = false
        store.beforePreviewCommit = {
            commits += 1
            keptPreviewOnly = store.previewImage === old && store.detailPreviewImage == nil && store.detailRegion == nil
                && !store.isAwaitingRelinkPreview
        }
        defer { store.beforePreviewCommit = nil }
        // Exercise the full-frame path alone, too: a region must not mask a stale base.
        if changedPixels {
            store.requestDetailPreview(targetLongEdge: 7_000, visibleRect: visible)
        } else {
            store.requestDetailPreview(targetLongEdge: 4_096)
        }
        try await waitUntil("\(label)后预览或底图") {
            !store.isRendering && (store.previewImage !== old || (!changedPixels && store.detailPreviewImage != nil))
        }
        if changedPixels || commits > 0 {
            try require(commits == 1 && keptPreviewOnly && store.previewImage !== old,
                        "\(label)混用了新旧像素、清空了预览或重复刷新")
            let current = try requireValue(store.previewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                           "\(label)后无预览")
            try require(samePixels(previous, current) != changedPixels, "\(label)后普通预览像素变化不符")
        }
        try await checkDetailPixelsAfterRefresh(store, visible: visible, label: label)
        try require(commits <= 1 && !store.isRendering && !store.isAwaitingRelinkPreview && store.flushPendingSave(),
                    "\(label)后重复刷新或仍在解码")
        let after = try savedAssets(in: folder)
        try require(after == saved && store.rolls[0].assets == saved,
                    "\(label)改变了图库测量、原片信息或同文件的虚拟画格")
        print("✓ \(label)，普通预览刷新 \(commits) 次，三层像素与独立渲染一致，图库未变")
    }

    @MainActor
    private static func checkMetadataOnlySourceChange(store: LibraryStore, folder: URL, far: CGRect) async throws {
        let selected = try requireValue(store.selectedAsset, "无原片")
        try require(selected.filmAnalysis != nil && selected.originalFileInfo != nil && store.flushPendingSave(),
                    "元数据测试缺少测量或原片信息")
        store.clearDetailPreview()
        let path = selected.url.path
        let before = try FileManager.default.attributesOfItem(atPath: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        let tag = Array("diagnostic".utf8)
        try require(setxattr(path, "com.jiguang.diagnostic", tag, tag.count, 0, 0) == 0, "无法写入扩展属性")
        let after = try FileManager.default.attributesOfItem(atPath: path)
        try require(before[.size] as? Int == after[.size] as? Int
                    && before[.modificationDate] as? Date == after[.modificationDate] as? Date,
                    "测试本身改变了原片大小或修改时间")
        try await checkSourceRefresh(store, folder: folder, visible: far, label: "只改权限和扩展属性", changedPixels: false)
    }

    @MainActor
    private static func checkReplacedDetailSource(
        store: LibraryStore, folder: URL, visible: CGRect, far: CGRect
    ) async throws {
        let selected = try requireValue(store.selectedAsset, "无待替换的原片")
        let analysis = try requireValue(selected.filmAnalysis, "换源前没有分析")
        var child = FilmAsset(
            url: selected.url, isConverted: true, filmAnalysis: analysis,
            sourceCrop: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5),
            sourceAssetID: selected.id, sourceFrameIndex: 1, originalFileInfo: selected.originalFileInfo
        )
        child.filmAnalysis?.manualAperture = .init(x: 0.05, y: 0.05, width: 0.9, height: 0.9)
        store.rolls[0].assets.append(child)
        store.saveLibrary()
        try require(store.flushPendingSave(), "虚拟画格未保存")
        let files = FileManager.default
        let replacement = folder.appendingPathComponent("replacement.tiff")
        try writeDetailNegative(to: replacement, width: 5_100, height: 3_000)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)], ofItemAtPath: replacement.path)
        _ = try files.replaceItemAt(selected.url, withItemAt: replacement)
        try await checkSourceRefresh(store, folder: folder, visible: visible, label: "同路径替换不同尺寸原片", changedPixels: true)
        try require(store.metadata.pixelWidth == 5_100 && store.metadata.pixelHeight == 3_000
                    && selected.originalFileInfo?.width == 6_000, "显示尺寸与图库原片信息未分离")

        let before = try requireValue(store.previewAnalysisSource, "无换源前的身份")
        let attributes = try files.attributesOfItem(atPath: selected.url.path)
        let modified = try requireValue(attributes[.modificationDate] as? Date, "无原片修改时间")
        try writeDetailNegative(to: replacement, width: 5_100, height: 3_000, shift: 73)
        try files.setAttributes([.modificationDate: modified], ofItemAtPath: replacement.path)
        _ = try files.replaceItemAt(selected.url, withItemAt: replacement)
        let after = try requireValue(PreviewSourceIdentity(selected), "无换源后的身份")
        try require(before.size == after.size && before.modified == after.modified && before.inode != after.inode,
                    "未构造出等长、同修改时间、不同 inode 的原子替换")
        try await checkSourceRefresh(store, folder: folder, visible: far, label: "等长同修改时间原子替换", changedPixels: true)
    }

    @MainActor
    private static func checkOfflineDetailSource(store: LibraryStore, folder: URL, visible: CGRect) async throws {
        let selected = try requireValue(store.selectedAsset, "离线前无原片")
        let preview = try requireValue(store.previewImage, "离线前无预览")
        let moved = folder.appendingPathComponent("offline.tiff")
        store.clearDetailPreview()
        try FileManager.default.moveItem(at: selected.url, to: moved)
        store.refreshSourceAvailability()
        try require(store.isSourceMissing(selected), "原片未离线")
        store.requestDetailPreview(targetLongEdge: 7_000, visibleRect: visible)
        let task = try requireValue(store.detailRegionTask, "离线后没有尝试区域渲染")
        await task.value
        try await waitUntil("离线底图退出") { !store.hasPendingDetailBase }
        try require(store.previewImage === preview && store.detailRegion == nil && store.detailPreviewImage == nil
                    && !store.isRendering && !store.isAwaitingRelinkPreview, "离线丢失预览或卡在解码中")
        try FileManager.default.moveItem(at: moved, to: selected.url)
        store.refreshSourceAvailability()
        try await checkSourceRefresh(store, folder: folder, visible: visible, label: "原片离线再恢复", changedPixels: false)
    }

    @MainActor
    private static func checkNativeSampling(_ store: LibraryStore, asset: FilmAsset) async throws {
        let native: CGFloat = 8_192
        try require(store.detailPixelSize.width == native, "实际像素诊断原片长边不符")
        let visible = CGRect(x: 0.4, y: 0.4, width: 0.12, height: 0.2)
        let full = try await ImagePipeline().detailPreview(for: asset, maxDimension: native)
        for target in [native - 1, native - 0.25] {
            store.clearDetailPreview()
            store.requestDetailPreview(targetLongEdge: target, visibleRect: visible)
            await store.detailRegionTask?.value
            let reduced = try requireValue(store.detailRegion, "未生成降采样区域")
            try require(reduced.targetLongEdge == target && reduced.fullSize.width == target.rounded(.up),
                        "降采样区域的取整尺寸不符")
            store.requestDetailPreview(targetLongEdge: native, visibleRect: visible)
            let pending = try requireValue(store.detailRegionTask, "1:1 复用了 \(target) 的缓存区域")
            await pending.value
            let actual = try requireValue(store.detailRegion, "缺少 1:1 区域")
            let plan = DetailRegionPlan(visible: visible, nativeSize: store.detailPixelSize, target: native)
            let diff = try compareDetail(actual, full: full, requested: plan.rect)
            try require(actual.targetLongEdge == native && actual.image !== reduced.image && diff.different == 0
                        && !samePixels(reduced.image.cgImage, actual.image.cgImage), "1:1 未按原生像素重新采样")
        }
        let far = visible.offsetBy(dx: 0.3, dy: 0)
        store.requestDetailPreview(targetLongEdge: native - 1, visibleRect: far)
        let pending = try requireValue(store.detailRegionTask, "未启动 8191 区域")
        store.requestDetailPreview(targetLongEdge: native, visibleRect: far)
        await store.detailRegionTask?.value
        let actual = try requireValue(store.detailRegion, "取消降采样后无 1:1 区域")
        let plan = DetailRegionPlan(visible: far, nativeSize: store.detailPixelSize, target: native)
        let diff = try compareDetail(actual, full: full, requested: plan.rect)
        try require(pending.isCancelled && actual.targetLongEdge == native && diff.different == 0,
                    "1:1 复用了在途的 8191 区域")
        print("✓ 8191、8191.75 → 8192，缓存与在途降采样区域均重绘，逐像素等于原生整图")
    }

    @MainActor
    private static func checkDetailInputs(folder: URL) async throws {
        let dir = folder.appendingPathComponent("scan-session")
        let texture = folder.appendingPathComponent("borderless.tiff")
        try writeDetailNegative(to: texture, width: 8_192, height: 1_536)
        let url = try taggedScan(texture, to: dir.appendingPathComponent("a-frame.tiff"), camera: "JNL")
        let asset = FilmAsset(url: url)
        let pipeline = ImagePipeline()
        let session = try requireValue(await pipeline.metadata(for: asset).densityScanSession, "无扫描会话")
        var assets = [asset]
        for index in 1...2 {
            let image = try writeSampleNegative(to: dir.appendingPathComponent("edge-\(index).png"), shadeOffset: index)
            let tagged = try taggedScan(image, to: dir.appendingPathComponent("edge-\(index).tiff"), camera: "JNL")
            var edge = FilmAsset(url: tagged, isConverted: true, filmAnalysis: .fallback)
            edge.adjustments.negativeConversionMethod = .densityV1
            edge.filmAnalysis?.manualAperture = .init(x: 0.1, y: 0.12, width: 0.8, height: 0.76)
            edge.filmAnalysis = try await pipeline.densityAnalysis(for: edge)
            try require(edge.filmAnalysis?.densityStatistics?.filmBaseSource == .filmBorder
                        && edge.filmAnalysis?.densityStatistics?.scanSession == session, "同会话片边样本无效")
            assets.append(edge)
        }
        let store = try await openLibrary(at: dir, assets: assets)
        // Balancing renders the photo again with the base of the roll, which
        // would hide the mismatch this is about.
        (store.balancesColour, store.keepsQuietScenes) = (false, false)
        try await waitUntil("首次转换前的预览") { store.previewAssetID == asset.id && !store.isRendering }
        try await checkNativeSampling(store, asset: asset)
        store.clearDetailPreview()
        // The first pass learns the camera settings, the second one follows on
        // its own with the base of the roll. Hold it to look in between.
        var passes = 0
        var gate: CheckedContinuation<Void, Never>?
        store.beforePreviewCommit = {
            passes += 1
            if passes == 2 { await withCheckedContinuation { gate = $0 } }
        }
        defer { store.beforePreviewCommit = nil }
        store.convertSelected()
        try await waitUntil("首次转换后自动套用卷片基") { gate != nil }
        let first = try requireValue(store.selectedAsset, "首次转换丢失照片")
        let stats = try requireValue(first.filmAnalysis?.densityStatistics, "首次转换缺少测量")
        let reference = try requireValue(store.renderedRollDensityReference(for: first), "首次分析后未取得卷片基")
        try require(reference.contributingFrameCount == 2 && stats.scanSession == session
                    && stats.filmBaseSource == .frameHighlight && stats.maximumDensityBaseLinear == nil,
                    "首次转换未复现从无片边分析获得会话的情形")
        let visible = CGRect(x: 0.3, y: 0.2, width: 0.12, height: 0.3)
        let old = try requireValue(store.previewImage, "首次转换后无预览")
        for _ in 0..<3 { store.requestDetailPreview(targetLongEdge: 9_000, visibleRect: visible) }
        try require(store.detailRegionTask == nil && !store.hasPendingDetailBase && store.previewImage === old,
                    "首次转换后在旧预览上启动了新细节")
        gate?.resume()
        try await waitUntil("套用卷片基后的预览") { store.previewImage !== old && !store.isRendering }
        try await checkDetailPixelsAfterRefresh(store, visible: visible, label: "首次分析取得扫描会话")
        try require(passes == 2 && store.flushPendingSave(), "首次转换后的刷新次数或图库保存错误")
        store.beforePreviewCommit = nil
        print("✓ 首次分析取得扫描会话，自动套用卷片基只多渲染一次，预览、底图与区域像素符合当前图库")
        let saved = try requireValue(try savedAssets(in: dir).first { $0.id == asset.id }, "未保存首次转换")
        try require(saved.filmAnalysis?.densityStatistics?.maximumDensityBaseLinear == reference.filmBaseLinear
                    && store.activeDensityProfile?.filmBaseOrigin == .roll, "刷新后的测量没有采用卷片基")
        let unshared = try await pipeline.preview(for: saved)
        let shown = try requireValue(store.previewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil), "未显示卷片基预览")
        try require(!samePixels(shown, unshared.image), "无卷片基的对照渲染与卷片基渲染没有区别")
        try await checkExportBeforePreview(folder: folder, asset: asset, visible: visible)
    }

    @MainActor
    private static func checkInputRefresh(_ store: LibraryStore, visible: CGRect, label: String) async throws {
        let old = try requireValue(store.previewImage, "\(label)前无预览")
        var commits = 0
        store.beforePreviewCommit = { commits += 1 }
        defer { store.beforePreviewCommit = nil }
        for _ in 0..<3 { store.requestDetailPreview(targetLongEdge: 9_000, visibleRect: visible) }
        try require(store.detailRegionTask == nil && !store.hasPendingDetailBase && store.previewImage === old,
                    "\(label)在旧预览上启动了新细节")
        try await waitUntil("\(label)后刷新预览") { store.previewImage !== old && !store.isRendering }
        try await checkDetailPixelsAfterRefresh(store, visible: visible, label: label)
        try require(commits == 1 && store.flushPendingSave(), "\(label)刷新次数或图库保存错误")
        print("✓ \(label)，普通预览只刷新一次，预览、底图与区域像素符合当前图库")
    }

    @MainActor
    private static func checkExportBeforePreview(folder: URL, asset: FilmAsset, visible: CGRect) async throws {
        let dir = folder.appendingPathComponent("export-first")
        let store = try await openLibrary(at: dir, assets: [asset])
        (store.balancesColour, store.keepsQuietScenes) = (false, false)
        try await waitUntil("导出补测前的预览") { store.previewAssetID == asset.id && !store.isRendering }
        var gate: CheckedContinuation<Void, Never>?
        store.beforePreviewCommit = { await withCheckedContinuation { gate = $0 } }
        store.convertSelected()
        try await waitUntil("暂停普通预览提交") { gate != nil }
        store.beforePreviewCommit = nil
        store.exportSelection()
        store.enqueueExportDraft()
        await store.exportQueueTask?.value
        let measured = store.selectedAsset?.filmAnalysis
        gate?.resume()
        try await waitUntil("补测后提交普通预览") { !store.isRendering }
        let job = try requireValue(store.exportJobs.first, "没有启动导出补测")
        try require(job.status == .completed && FileManager.default.fileExists(atPath: job.destinationURL.path)
                    && measured?.densityStatistics?.filmBaseSource == .frameHighlight
                    && store.filmAnalysis != measured && store.selectedAsset?.filmAnalysis == measured,
                    "未复现导出补测先写回、普通预览后提交")
        try await checkInputRefresh(store, visible: visible, label: "导出补测先写回")
        let saved = try savedAssets(in: dir)
        try require(saved.first?.filmAnalysis == measured && store.filmAnalysis == measured,
                    "预览刷新覆盖了导出补测结果")

        // Reproduce the same mismatch without a second export changing analyzedAt.
        store.mutateAsset(asset.id) { $0.filmAnalysis = nil }
        store.beforePreviewCommit = { store.mutateAsset(asset.id) { $0.filmAnalysis = measured } }
        await store.renderSelectedPreview()
        store.beforePreviewCommit = nil
        let stale = try requireValue(store.previewImage, "重复冲突后预览丢失")
        store.requestDetailPreview(targetLongEdge: 9_000, visibleRect: visible)
        try require(store.filmAnalysis != measured && store.previewImage === stale && !store.hasPendingPreview
                    && store.detailRegionTask == nil && !store.hasPendingDetailBase,
                    "同一输入冲突重复触发了自动刷新或混用细节")
        await store.renderSelectedPreview()
        try await checkDetailPixelsAfterRefresh(store, visible: visible, label: "重复冲突后手动刷新")
        print("✓ 同一分析指纹冲突不会循环刷新，手动刷新后细节像素正确")
    }

    @MainActor
    private static func checkOriginalDetail(folder: URL, url: URL) async throws {
        let base = RGBValue(red: 0.8, green: 0.5, blue: 0.3)
        func photo(_ url: URL, converted: Bool, border: Bool, red: Double) -> FilmAsset {
            var asset = FilmAsset(url: url, isConverted: converted, filmAnalysis: .fallback)
            asset.adjustments.negativeConversionMethod = .densityV1
            asset.filmAnalysis?.densityStatistics = DensityStatistics(
                filmBaseLinear: RGBValue(red: red, green: 0.5, blue: 0.3),
                maximumDensityLinear: .init(red: 0.02, green: 0.01, blue: 0.01),
                apertureSampleCount: 1000, filmBaseSampleCount: border ? 400 : 0,
                filmBaseSource: border ? .filmBorder : .frameHighlight,
                apertureHighlightLinear: .init(red: 0.3, green: 0.2, blue: 0.1), maximumDensityBaseLinear: base
            )
            return asset
        }
        let selected = photo(url, converted: true, border: false, red: 0.3)
        let siblings = try (0..<4).map { index in
            let image = try writeSampleNegative(to: folder.appendingPathComponent("sibling-\(index).png"))
            return photo(image, converted: index < 2, border: true, red: index < 2 ? 0.8 : 0.82)
        }
        let dir = folder.appendingPathComponent("roll-base")
        let store = try await openLibrary(at: dir, assets: [selected] + siblings)
        try await waitUntil("同卷预览") { store.previewAssetID == selected.id && !store.isRendering }
        let previous = try requireValue(store.renderedRollDensityReference(for: selected), "无片边照片没有同卷参考")
        store.toggleOriginalPreview()
        try await waitUntil("同卷对比原片") { store.renderedPreviewGeometry.isOriginal && !store.isRendering }
        let original = store.previewImage
        let visible = CGRect(x: 0.1, y: 0.1, width: 0.15, height: 0.2)
        store.requestDetailPreview(targetLongEdge: 6_000, visibleRect: visible)
        try await waitUntil("同卷原片区域") { store.detailRegion != nil && store.detailPreviewImage != nil }
        let first = try requireValue(store.detailRegion, "同卷原片没有区域图")
        store.startBatchConversion()
        await store.batchTask?.value
        let changed = try requireValue(store.renderedRollDensityReference(for: selected), "批量转换后无同卷参考")
        try require(changed.contributingFrameCount == 4 && changed.filmBaseLinear != previous.filmBaseLinear
                    && store.previewImage === original && store.detailRegion?.image === first.image,
                    "同卷参考改变不应使正在显示的原片细节失效")
        let next = visible.offsetBy(dx: 0.6, dy: 0.6)
        store.requestDetailPreview(targetLongEdge: 6_000, visibleRect: next)
        await store.detailRegionTask?.value
        let result = try requireValue(store.detailRegion, "同卷转换后无法请求原片细节")
        let plan = DetailRegionPlan(visible: next, nativeSize: store.detailPixelSize, target: 6_000)
        let reference = try await ImagePipeline().detailRegion(
            for: FilmAsset(url: url, adjustments: .neutral), maxDimension: 6_000, rect: plan.rect
        )
        try require(result.rect == reference.rect && samePixels(result.image.cgImage, reference.image),
                    "同卷转换影响了原片平移后的细节像素")
        try require(store.flushPendingSave(), "同卷转换未落盘")
        print("✓ 显示原片时批量转换同卷其他照片，片基改变后仍可平移查看原片")
    }

    @MainActor
    private static func checkSharedLookDeletion(folder: URL, url: URL, look: ColorLook) async throws {
        let dir = folder.appendingPathComponent("shared-look")
        let tiny = try writeSampleNegative(to: folder.appendingPathComponent("tiny.png"))
        let selected = FilmAsset(url: url)
        var assets = [selected]
        for i in 1..<5_000 {
            var asset = FilmAsset(url: tiny, filename: "small-\(i).png")
            if i <= 2_000 { asset.adjustments.colorLookID = look.id }
            assets.append(asset)
        }
        let store = try await openLibrary(at: dir, assets: assets, looks: [look])
        try await waitUntil("大图库预览") { store.previewAssetID == selected.id && !store.isRendering }
        let visible = CGRect(x: 0.1, y: 0.1, width: 0.15, height: 0.2)
        func zoom() async throws {
            store.requestDetailPreview(targetLongEdge: 6_000, visibleRect: visible)
            try await waitUntil("大图库区域") { store.detailRegion != nil && store.detailPreviewImage != nil }
        }
        try await zoom()
        let preview = store.previewImage
        let before = store.assetLocationRebuilds
        store.deleteColorLook(look)
        _ = store.selectedAsset
        let rebuilds = store.assetLocationRebuilds - before
        try require(rebuilds <= 1 && store.flushPendingSave(), "删除 LUT 重建索引 \(rebuilds) 次或未落盘")
        let saved = try savedAssets(in: dir)
        try require(saved.count == 5_000 && saved.allSatisfy { $0.adjustments.colorLookID == nil },
                    "删除 LUT 后图库仍引用已删除的 LUT")
        try await waitUntil("删除 LUT 后预览") { store.previewImage !== preview && !store.isRendering }
        print("✓ 放大时删除 5000 张中 2000 张共用的 LUT，位置索引重建 \(rebuilds) 次")

        // An unconverted frame has no analysis but still needs a source identity.
        try await zoom()
        let replacement = folder.appendingPathComponent("fit.tiff")
        try writeDetailNegative(to: replacement, width: 2_400, height: 1_600)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        let old = store.previewImage
        store.requestDetailPreview(targetLongEdge: 6_000, visibleRect: visible.offsetBy(dx: 0.6, dy: 0))
        try await waitUntil("未转换原片换源后预览") {
            store.previewImage != nil && store.previewImage !== old && !store.isRendering
        }
        try require(store.detailRegionTask == nil && store.previewAnalysisSource == nil
                    && store.detailPreviewImage == nil && store.detailRegion == nil,
                    "未转换原片换源后仍有旧细节或记录了分析来源")
        let fitted = CGSize(width: 1_200, height: 800)
        var viewport = PreviewViewport(fittedSize: fitted, containerSize: fitted)
        let scale = PreviewZoom(fittedSize: fitted, displayScale: 2, nativeSize: store.detailPixelSize)
        try require(scale.actualPixels == 1 && viewport.detailTarget(for: scale) == nil
                    && store.previewImage?.size.width == 1_800, "适合窗口的测试前提不符")
        let fit = viewport
        viewport.zoomToActualPixels(scale)
        let target = try requireValue(viewport.detailTarget(for: scale), "适合倍率下点击 1:1 没有请求细节")
        try require(viewport != fit && !viewport.isFit && viewport.zoomScale == 1 && target == 2_400,
                    "适合窗口和 1:1 未区分")
        store.requestDetailPreview(targetLongEdge: target, visibleRect: viewport.visibleRect)
        try await waitUntil("同倍率下补齐底图") { store.detailPreviewImage != nil }
        let base = try requireValue(store.detailPreviewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
                                    "没有实际像素底图")
        let fresh = try await ImagePipeline().detailPreview(for: selected, maxDimension: 2_400)
        try require(base.width == 2_400 && base.height == 1_600 && samePixels(base, fresh),
                    "适合窗口等于 100% 时未补齐原生底图")
        print("✓ 未转换原片换源后重建预览，适合窗口等于实际像素时 1:1 底图从 1800 补至 2400")
    }
}
