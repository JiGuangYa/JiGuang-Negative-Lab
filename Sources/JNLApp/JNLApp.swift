import AppKit
import JNLCore
import SwiftUI

@MainActor
final class JNLApplicationDelegate: NSObject, NSApplicationDelegate {
    /// Set by the app once the shared store exists.
    weak var store: LibraryStore?
    weak var updater: UpdateController?
    /// Opened files waiting to be imported together as one roll.
    private var pendingOpenURLs: [URL] = []
    private var isOpenedURLImportScheduled = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        AppAppearance.apply(
            AppDefaults.store.string(forKey: AppAppearance.defaultsKey) ?? AppAppearance.dark.rawValue
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    /// Finder "Open With", Dock drops and `open -a` import the files as a roll.
    /// SwiftUI delivers part of an open event to the library window's
    /// `onOpenURL` and forwards the remaining files here.
    func application(_ application: NSApplication, open urls: [URL]) {
        receiveOpenedURLs(urls)
    }

    /// Both halves of an open event arrive back to back on the main actor;
    /// importing on the next turn keeps them in a single roll.
    func receiveOpenedURLs(_ urls: [URL]) {
        pendingOpenURLs.append(contentsOf: urls)
        scheduleOpenedURLImport()
    }

    func attach(_ store: LibraryStore) {
        guard self.store !== store else { return }
        self.store = store
        scheduleOpenedURLImport()
    }

    private func scheduleOpenedURLImport() {
        guard store != nil, !pendingOpenURLs.isEmpty, !isOpenedURLImportScheduled else { return }
        isOpenedURLImportScheduled = true
        Task { [weak self] in await self?.importPendingOpenedURLs() }
    }

    private func importPendingOpenedURLs() async {
        isOpenedURLImportScheduled = false
        guard let store, !pendingOpenURLs.isEmpty else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        await store.importURLs(urls)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        guard store.flushPendingSave() else {
            let alert = NSAlert()
            alert.messageText = "部分修改未能保存"
            alert.informativeText = "仍要退出可能丢失对图库、显影预设、LUT 目录或分帧模板的修改。导出队列中的新任务可能丢失，已取消或完成的任务也可能再次导出。原片不受影响。建议取消退出，检查磁盘空间和文件夹写入权限后再试。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "仍要退出")
            return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
        guard store.isLibraryWriteProtected, store.hasUnsavedReadOnlyChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "图库处于只读状态"
        alert.informativeText = store.libraryLockMessage
            ?? "原图库文件无法读取，本次会话中的导入和修改不会保存。可以先“恢复图库…”从备份恢复或开始新图库。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "仍要退出")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        updater?.installReadyUpdateOnQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}

@main
struct JiGuangNegativeLabApp: App {
    @NSApplicationDelegateAdaptor(JNLApplicationDelegate.self) private var appDelegate
    @State private var store = LibraryStore()
    @State private var updater = UpdateController()

    var body: some Scene {
        Window("JiGuang Negative Lab", id: "library") {
            AppShellView()
                .environment(store)
                .environment(store.thumbnailCache)
                .environment(updater)
                .defaultAppStorage(AppDefaults.store)
                .frame(minWidth: 1_080, minHeight: 680)
                // SwiftUI routes opened files to this scene. Without a handler it
                // re-presents the single window for every file, closing and
                // ordering it front once per file before it settles.
                .onOpenURL { url in
                    appDelegate.receiveOpenedURLs([url])
                }
                .onAppear {
                    appDelegate.attach(store)
                    appDelegate.updater = updater
                    updater.isBusy = { [weak store = store] in store?.blocksUpdateRestart ?? false }
                    updater.start()
                }
        }
        .defaultSize(width: 1_440, height: 900)
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unified)
        .commands {
            UpdateCommands(updater: updater)
            LibraryCommands(store: store)
        }

        Window("JiGuang Negative Lab 快捷键", id: "shortcuts") {
            KeyboardShortcutsView()
                .padding(20)
                .frame(width: 520)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(store)
                .defaultAppStorage(AppDefaults.store)
        }
    }
}

/// 检查更新… right after About in the app menu.
private struct UpdateCommands: Commands {
    var updater: UpdateController

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L10n.string(.updateCheck)) {
                updater.checkForUpdates()
            }
            .disabled(!updater.isEnabled || updater.isChecking)
        }
    }
}

/// Every menu command. Single-key shortcuts (ratings, labels, arrows) are
/// listed in Settings › 快捷键 and handled by the window's key monitor.
private struct LibraryCommands: Commands {
    @Bindable var store: LibraryStore
    @FocusedValue(\.workspaceLayout) private var layout
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("导入胶片…") {
                store.importWithPanel()
            }
            .keyboardShortcut("i", modifiers: .command)
            .disabled(store.isBatchRunning)
        }

        CommandGroup(after: .saveItem) {
            Button(store.selectedAssetCount > 1 ? "导出所选 \(store.selectedAssetCount) 张…" : "导出当前照片…") {
                store.exportSelection()
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            .disabled(!store.canExportSelection || store.isBatchRunning)

            Button("显示导出队列") {
                store.isShowingExportQueue = true
            }
            .keyboardShortcut("j", modifiers: [.command, .shift])

            if store.canRecoverLibrary {
                Divider()
                Button("恢复图库…") {
                    store.presentLibraryRecovery()
                }
            }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("拷贝显影设置") {
                store.copyAdjustments()
            }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(!store.canCopyAdjustments)

            Button(pasteTitle) {
                store.pasteAdjustments()
            }
            .keyboardShortcut("v", modifiers: [.command, .shift])
            .disabled(!store.canPasteAdjustments)

            Button("选择性粘贴显影设置…") {
                store.pasteAdjustmentsSelectively()
            }
            .keyboardShortcut("v", modifiers: [.command, .shift, .option])
            .disabled(!store.canPasteAdjustments)
        }

        SidebarCommands()

        CommandGroup(after: .sidebar) {
            Divider()

            Button(layout?.showsInspector.wrappedValue == false ? "显示检查器" : "隐藏检查器") {
                layout?.showsInspector.wrappedValue.toggle()
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(layout == nil)

            Button(layout?.showsFilmstrip.wrappedValue == true ? "隐藏胶片条" : "显示胶片条") {
                layout?.showsFilmstrip.wrappedValue.toggle()
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(layout == nil)

            Button("实际像素（100%）") {
                store.actualPixelsRequest &+= 1
            }
            .keyboardShortcut("0", modifiers: [.option, .command])
            .disabled(layout == nil || !store.canRequestDetail || !store.previewShowsSelectedPhoto)

            Toggle("显示直方图", isOn: $store.showHistogram)
                .keyboardShortcut("h", modifiers: [.command, .shift])

            Divider()
        }

        CommandMenu("照片") {
            Button("上一张") {
                Task { await store.selectAdjacentAsset(offset: -1) }
            }
            .disabled(!store.hasPreviousAsset)

            Button("下一张") {
                Task { await store.selectAdjacentAsset(offset: 1) }
            }
            .disabled(!store.hasNextAsset)

            Divider()

            Button("全选可见照片") {
                store.selectAllVisible()
            }
            .keyboardShortcut("a", modifiers: .command)
            .disabled(store.filteredAssets.isEmpty)

            Button("取消选择") {
                store.clearSelection()
            }
            .keyboardShortcut("a", modifiers: [.command, .shift])
            .disabled(store.selectedAssetCount == 0)

            Divider()

            Menu("评分") {
                ForEach(0...5, id: \.self) { value in
                    Button(value == 0 ? "无评分（0）" : String(repeating: "★", count: value) + "（\(value)）") {
                        store.setRating(value)
                    }
                }
            }
            .disabled(!canMark)

            Menu("色标") {
                ForEach(FilmColorLabel.allCases) { label in
                    Button(label.keyboardDigit.map { "\(label.title)（\(String($0))）" } ?? label.title) {
                        store.setColorLabel(label)
                    }
                }
            }
            .disabled(!canMark)

            Button(store.selectionIsFavorite ? "取消收藏" : "收藏") {
                store.toggleFavoriteForSelection()
            }
            .disabled(!canMark)

            Divider()

            Button(
                store.filmStripSplitCandidates.count > 1
                    ? "批量分割所选长条…"
                    : "分割长条底片…"
            ) {
                store.beginFilmStripSplit()
            }
            .disabled(!store.canSplitSelectedFilmStrip)

            Button("在访达中显示原片") {
                store.revealSelectedOriginal()
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(store.selectedAsset == nil)

            Divider()

            if store.selectedSection == .trash {
                Button("恢复所选照片") {
                    store.restoreSelectionFromTrash()
                }
                .disabled(store.selectedAssetCount == 0)

                Button("清空回收站…", role: .destructive) {
                    store.emptyTrashWithConfirmation()
                }
                .disabled(store.trashCount == 0)
            } else {
                Button("移到回收站", role: .destructive) {
                    store.moveSelectionToTrash()
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(store.selectedAssetCount == 0 || store.isBatchRunning)
            }
        }

        CommandMenu("显影") {
            Button("一键去色罩") {
                store.convertSelected()
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("重置调整") {
                store.resetSelected()
            }
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Divider()

            Button("点选中性白平衡") {
                store.beginNeutralWhiteBalanceSampling()
            }
            // ⌥⌘W is File › Close All (an alternate item); use ⌃⌘W.
            .keyboardShortcut("w", modifiers: [.command, .control])
            .disabled(
                store.selectedAsset?.isConverted != true
                    || !store.canDevelopSelection
                    || store.isBatchRunning
            )

            Button("添加径向蒙版") {
                store.addRadialLocalAdjustment()
            }
            // ⌥⌘M is Window › Minimize All; use ⌃⌘M.
            .keyboardShortcut("m", modifiers: [.command, .control])
            .disabled(
                store.selectedAsset?.isConverted != true
                    || store.isAwaitingRelinkPreview
                    || !store.canDevelopSelection
                    || store.isBatchRunning
                    || (store.selectedAsset?.adjustments.resolvedLocalAdjustments.count ?? 0)
                        >= RadialLocalAdjustment.maximumCount
            )

            Button(store.spatialEditingMode == .healSpots ? "完成除尘" : "除尘画笔") {
                store.toggleHealSpotEditing()
            }
            .disabled(
                (!store.canEditHealSpots && store.spatialEditingMode != .healSpots)
                    || store.isBatchRunning
            )

            Button(store.metadata.mayHaveInfraredChannel ? "红外除尘" : "自动检测灰尘") {
                store.detectDust()
            }
            .disabled(!store.canEditHealSpots || store.isDetectingDust || store.isBatchRunning)

            if store.isSpatialEditing {
                Button("完成局部编辑") {
                    store.finishSpatialEditing()
                }
                .keyboardShortcut(.escape, modifiers: [])
            }

            Menu("应用显影预设") {
                Section("内置外观") {
                    ForEach(store.builtInDevelopmentPresets) { preset in
                        presetButton(preset)
                    }
                }

                if !store.customDevelopmentPresets.isEmpty {
                    Section("自定义") {
                        ForEach(store.customDevelopmentPresets) { preset in
                            presetButton(preset)
                        }
                    }
                }
            }
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("存储当前显影预设…") {
                store.saveCurrentDevelopmentPresetWithPrompt()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("导入显影预设…") {
                store.importDevelopmentPresetWithPanel()
            }
            .disabled(store.isBatchRunning)

            Button("导出当前显影预设…") {
                store.exportActiveDevelopmentPresetWithPanel()
            }
            .disabled(!store.canExportActiveDevelopmentPreset || store.isBatchRunning)

            Button("重命名当前自定义预设…") {
                store.renameActiveDevelopmentPresetWithPrompt()
            }
            .disabled(!store.canDeleteActiveDevelopmentPreset || store.isBatchRunning)

            Button("删除当前自定义预设…", role: .destructive) {
                store.deleteActiveDevelopmentPresetWithConfirmation()
            }
            .disabled(!store.canDeleteActiveDevelopmentPreset || store.isBatchRunning)

            Divider()

            Button("重新分析画幅与片基") {
                store.reanalyzeSelectedFilm()
            }
            .disabled(
                !store.canDevelopSelection
                    || store.selectedAsset?.isConverted != true
                    || store.isBatchRunning
            )

            Toggle("显示画幅边界", isOn: $store.showFilmAnalysisOverlay)
                .disabled(
                    store.filmAnalysis == nil
                        || store.selectedAsset?.adjustments.preserveSprockets != true
                )

            Button(store.isEditingFilmAperture ? "完成画幅微调" : "手动微调画幅") {
                if store.isEditingFilmAperture {
                    store.finishManualApertureEditing()
                } else {
                    store.beginManualApertureEditing()
                }
            }
            .disabled(
                store.filmAnalysis == nil
                    || store.selectedAsset?.adjustments.preserveSprockets != true
                    || store.isBatchRunning
            )

            Button("恢复自动画幅") {
                store.restoreAutomaticAperture()
            }
            .disabled(store.filmAnalysis?.isManuallyAdjusted != true || store.isBatchRunning)

            Divider()

            Button("批量去色罩") {
                store.startBatchConversion()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            .disabled(store.batchConversionCandidates.isEmpty || store.isBatchRunning)

            if store.isBatchRunning {
                Button("取消批处理") {
                    store.cancelBatchOperation()
                }
                .keyboardShortcut(".", modifiers: .command)
            }

            Divider()

            Button(store.isShowingOriginal ? "返回显影效果" : "对比未调整原片") {
                store.toggleOriginalPreview()
            }
            .keyboardShortcut("\\", modifiers: .command)
            .disabled(!store.canDevelopSelection || store.isRendering)

            Button("逆时针旋转") {
                store.rotateSelection(clockwise: false)
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("顺时针旋转") {
                store.rotateSelection(clockwise: true)
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("水平翻转") {
                store.flipSelectionHorizontally()
            }
            .disabled(!store.canDevelopSelection || store.isBatchRunning)

            Button("画线拉直…") {
                store.beginStraightenLine()
            }
            .keyboardShortcut("l", modifiers: [.command, .option])
            .disabled(!store.canDevelopSelection || store.isBatchRunning || store.previewImage == nil)

            Button("清除拉直与梯形校正") {
                store.resetGeometryCorrection()
            }
            .disabled(store.selectedAsset?.adjustments.hasGeometryCorrection != true || store.isBatchRunning)

            Button(store.spatialEditingMode == .crop ? "完成裁剪" : "裁剪…") {
                store.toggleCropEditing()
            }
            .disabled((!store.canEditCrop && store.spatialEditingMode != .crop) || store.isBatchRunning)

            Menu("裁剪比例") {
                ForEach(CropAspectPreset.allCases) { preset in
                    Button(preset.title) {
                        store.setCropAspect(preset)
                    }
                }
            }
            .disabled(!store.canEditCrop || store.isBatchRunning)

            Button("清除裁剪") {
                store.resetCrop()
            }
            .disabled(store.selectedAsset?.adjustments.crop == nil || store.isBatchRunning)

            Divider()

            Button("色卡校准…") {
                store.beginColorCheckerCalibration()
            }
            .disabled(!store.canCalibrateColorChecker || store.isBatchRunning)
        }

        CommandGroup(replacing: .help) {
            Button("JiGuang Negative Lab 快捷键") {
                openWindow(id: "shortcuts")
            }
            .keyboardShortcut("/", modifiers: .command)

            Button("打开图库文件夹") {
                NSWorkspace.shared.activateFileViewerSelecting([store.libraryFolderURL])
            }
        }
    }

    private var canMark: Bool {
        store.selectedAsset != nil && store.selectedSection != .trash
    }

    private var pasteTitle: String {
        guard let clipboard = store.adjustmentClipboard else { return "粘贴显影设置" }
        let count = store.selectedAssetCount
        return count > 1
            ? "粘贴“\(clipboard.sourceFilename)”的设置到 \(count) 张"
            : "粘贴“\(clipboard.sourceFilename)”的显影设置"
    }

    private func presetButton(_ preset: DevelopmentPreset) -> some View {
        Button {
            store.applyDevelopmentPreset(preset.id)
        } label: {
            if store.activeDevelopmentPresetID == preset.id {
                Label(preset.name, systemImage: "checkmark")
            } else if store.partiallyAppliedPresetID == preset.id {
                Label(preset.name, systemImage: "exclamationmark.triangle")
            } else {
                Text(preset.name)
            }
        }
    }
}
