#if os(macOS)
import AppIntents
import AppKit
import Foundation
import JNLStudio

/// Shortcuts actions deliberately call the same store paths as the menus. A
/// path parameter keeps the intent usable with both Files and shell-created
/// folders without asking Shortcuts to know JNL's private library location.
struct JNLImportFolderIntent: AppIntent {
    static let title: LocalizedStringResource = "导入文件夹"
    static let description = IntentDescription("把文件夹中的扫描图像导入 JiGuang Negative Lab。")
    static let openAppWhenRun = true

    @Parameter(title: "文件夹路径")
    var folderPath: String

    init() { folderPath = "" }
    init(folderPath: String) { self.folderPath = folderPath }

    func perform() async throws -> some IntentResult {
        let folder = URL(fileURLWithPath: folderPath, isDirectory: true)
        await MainActor.run {
            if let store = (NSApp.delegate as? JNLApplicationDelegate)?.store {
                Task { await store.importURLs([folder]) }
            }
        }
        return .result()
    }
}

struct JNLDevelopAndExportIntent: AppIntent {
    static let title: LocalizedStringResource = "去色罩并导出"
    static let description = IntentDescription("导入扫描图像，按当前设置去色罩并加入导出队列。")
    static let openAppWhenRun = true

    @Parameter(title: "输入路径")
    var inputPath: String
    @Parameter(title: "导出文件夹路径")
    var outputPath: String

    init() { inputPath = ""; outputPath = "" }
    init(inputPath: String, outputPath: String) {
        self.inputPath = inputPath
        self.outputPath = outputPath
    }

    func perform() async throws -> some IntentResult {
        let input = URL(fileURLWithPath: inputPath)
        let output = URL(fileURLWithPath: outputPath, isDirectory: true)
        await MainActor.run {
            guard let delegate = NSApp.delegate as? JNLApplicationDelegate, let store = delegate.store else { return }
            store.exportDestinationFolder = output
            Task { await store.importURLs([input]) }
        }
        return .result()
    }
}

struct JNLAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: JNLDevelopAndExportIntent(), phrases: ["去色罩并导出到 \(.applicationName)"], shortTitle: "去色罩并导出", systemImageName: "square.and.arrow.up")
        AppShortcut(intent: JNLImportFolderIntent(), phrases: ["导入文件夹到 \(.applicationName)"], shortTitle: "导入文件夹", systemImageName: "folder.badge.plus")
    }
}
#endif
