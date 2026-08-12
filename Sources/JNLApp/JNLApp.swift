import AppKit
import JNLCore
import SwiftUI

final class JNLApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard let window = NSApp.windows.first else { return }
            window.setContentSize(NSSize(width: 1_195, height: 850))
            window.center()
        }
    }
}

@main
struct JiGuangNegativeLabApp: App {
    @NSApplicationDelegateAdaptor(JNLApplicationDelegate.self) private var appDelegate
    @StateObject private var store = LibraryStore()

    var body: some Scene {
        WindowGroup {
            AppShellView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1_100, minHeight: 720)
        }
        // The selected 1487 × 1058 visual target is represented at 80% logical
        // scale so it opens comfortably on the current MacBook display.
        .defaultSize(width: 1_195, height: 850)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("导入胶片…") {
                    store.importWithPanel()
                }
                .keyboardShortcut("i", modifiers: .command)
            }

            CommandGroup(after: .saveItem) {
                Button("导出当前照片…") {
                    store.exportSelection()
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(!store.canExportSelection || store.isBatchRunning)

                Button("显示导出队列") {
                    store.isShowingExportQueue = true
                }
                .keyboardShortcut("j", modifiers: [.command, .shift])
            }

            CommandMenu("选择") {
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
            }

            CommandMenu("图库") {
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
                .disabled(!store.canExportSelection)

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
                .keyboardShortcut("w", modifiers: [.command, .option])
                .disabled(
                    store.selectedAsset?.isConverted != true
                        || !store.canDevelopSelection
                        || store.isBatchRunning
                )

                Button("添加径向蒙版") {
                    store.addRadialLocalAdjustment()
                }
                .keyboardShortcut("m", modifiers: [.command, .option])
                .disabled(
                    store.selectedAsset?.isConverted != true
                        || !store.canDevelopSelection
                        || store.isBatchRunning
                        || (store.selectedAsset?.adjustments.resolvedLocalAdjustments.count ?? 0)
                            >= RadialLocalAdjustment.maximumCount
                )

                if store.isSpatialEditing {
                    Button("完成局部编辑") {
                        store.finishSpatialEditing()
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                }

                Menu("应用显影预设") {
                    Menu("内置外观") {
                        ForEach(store.builtInDevelopmentPresets) { preset in
                            Button {
                                store.applyDevelopmentPreset(preset.id)
                            } label: {
                                Label(
                                    preset.name,
                                    systemImage: store.activeDevelopmentPresetID == preset.id
                                        ? "checkmark.circle.fill"
                                        : "circle"
                                )
                            }
                        }
                    }

                    if !store.customDevelopmentPresets.isEmpty {
                        Menu("自定义") {
                            ForEach(store.customDevelopmentPresets) { preset in
                                Button {
                                    store.applyDevelopmentPreset(preset.id)
                                } label: {
                                    Label(
                                        preset.name,
                                        systemImage: store.activeDevelopmentPresetID == preset.id
                                            ? "checkmark.circle.fill"
                                            : "circle"
                                    )
                                }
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
            }
        }
    }
}
