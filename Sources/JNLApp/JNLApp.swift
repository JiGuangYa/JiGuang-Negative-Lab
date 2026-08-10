import AppKit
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
                .disabled(store.selectedAssetCount == 0 || store.isBatchRunning)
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

            CommandMenu("显影") {
                Button("一键去色罩") {
                    store.convertSelected()
                }
                .keyboardShortcut("n", modifiers: .command)
                .disabled(store.selectedAsset == nil || store.isBatchRunning)

                Button("重置调整") {
                    store.resetSelected()
                }
                .disabled(store.selectedAsset == nil || store.isBatchRunning)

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
            }
        }
    }
}
