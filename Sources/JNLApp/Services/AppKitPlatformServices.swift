import JNLStudio
import JNLCore
import AppKit
import UniformTypeIdentifiers

extension LibraryStore {
    convenience init() {
        self.init(platform: AppKitPlatformServices(), makeEngine: CoreImageStudioEngine.init)
    }
}

@MainActor
final class AppKitPlatformServices: StudioPlatformServices {
    // Background UI smoke tests use a disposable defaults suite and must
    // neither take focus nor check the production update feed.
    static var isBackgroundDiagnostic: Bool {
        let env = ProcessInfo.processInfo.environment
        let keys = [
            "JNL_DEFAULTS_SUITE", "JNL_LIBRARY_PATH", "JNL_PRESETS_PATH", "JNL_FILM_STRIP_TEMPLATES_PATH",
            "JNL_COLOR_LOOKS_PATH", "JNL_EXPORT_QUEUE_PATH", "JNL_EXPORT_DESTINATION_PATH"
        ]
        return env["JNL_BACKGROUND_DIAGNOSTIC"] == "1" && keys.allSatisfy { env[$0]?.isEmpty == false }
    }

    let storage = LibraryStorageLocations()
    let videoEncoder: (any StudioVideoEncoder)? = AVFoundationVideoEncoder()
    var defaults: UserDefaults { AppDefaults.store }
    var defaultExportFolder: URL? {
        FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("JNL Exports", isDirectory: true)
    }

    func prompt(_ request: StudioPrompt, reply: @escaping @MainActor (String?) -> Void) {
        #if JNL_STORE_DIAGNOSTICS
        // The orientation diagnostics deliberately re-import the same scan.
        if request.kind == .duplicateImport { reply(""); return }
        if request.kind == .importFolders { reply(StudioPrompt.alternativeAnswer); return }
        #endif
        reply(Self.runModal(request))
    }

    static func runModal(_ request: StudioPrompt) -> String? {
        let alert = NSAlert()
        alert.messageText = request.title.text
        alert.informativeText = request.message.text
        if request.warning { alert.alertStyle = .warning }
        let field = request.initialText.map { NSTextField(string: $0.text) }
        field?.frame = NSRect(x: 0, y: 0, width: request.kind == .renameRoll || request.kind == .renameKeyword ? 280 : 300, height: 24)
        alert.accessoryView = field
        if let candidates = request.candidates, !candidates.isEmpty {
            // jnl-feature: shell.import-review
            let label = safetyText("import.matches", "所选文件及对应的图库原片")
            let list = NSTextView.scrollableTextView()
            list.frame = NSRect(x: 0, y: 0, width: 420, height: min(210, 56 * CGFloat(candidates.count) + 32))
            list.hasHorizontalScroller = false
            if let text = list.documentView as? NSTextView {
                text.isEditable = false
                text.isSelectable = true
                text.isRichText = false
                text.textContainerInset = NSSize(width: 6, height: 6)
                text.string = candidates.joined(separator: "\n\n")
                text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
                text.setAccessibilityLabel(label)
            }
            alert.informativeText += (alert.informativeText.isEmpty ? "" : "\n") + label
            alert.accessoryView = list
        }
        // jnl-feature: shell.duplicates
        if request.kind == .duplicateImport {
            // jnl-feature: shell.duplicates-trash
            if let alternative = request.alternative { alert.addButton(withTitle: alternative.text) }
            alert.addButton(withTitle: request.cancel.text)
            alert.addButton(withTitle: request.accept.text)
            alert.addButton(withTitle: L10n.catalogueTitle("command.cancelImport", fallback: "取消导入")).keyEquivalent = "\u{1b}"
            switch alert.runModal() {
            case .alertFirstButtonReturn: return request.alternative == nil ? nil : StudioPrompt.alternativeAnswer
            case .alertSecondButtonReturn: return request.alternative == nil ? "" : nil
            case .alertThirdButtonReturn where request.alternative != nil: return ""
            default: return StudioPrompt.cancelImportAnswer
            }
        }
        if request.kind == .quitWithoutSaving || request.kind == .quitReadOnly {
            if let alternative = request.alternative { alert.addButton(withTitle: alternative.text) }
            let cancel = alert.addButton(withTitle: request.cancel.text)
            alert.addButton(withTitle: request.accept.text)
            guard request.alternative != nil else {
                return alert.runModal() == .alertSecondButtonReturn ? "" : nil
            }
            cancel.keyEquivalent = "\u{1b}"
            return switch alert.runModal() {
            case .alertFirstButtonReturn: StudioPrompt.alternativeAnswer
            case .alertThirdButtonReturn: ""
            default: nil
            }
        }
        alert.addButton(withTitle: request.accept.text)
        // jnl-feature: shell.card-import
        // jnl-feature: shell.import-folders
        if let alternative = request.alternative {
            alert.addButton(withTitle: alternative.text)
            alert.addButton(withTitle: request.cancel.text).keyEquivalent = "\u{1b}"
            return switch alert.runModal() {
            case .alertFirstButtonReturn: ""
            case .alertSecondButtonReturn: StudioPrompt.alternativeAnswer
            default: nil
            }
        }
        alert.addButton(withTitle: request.cancel.text)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field?.stringValue ?? ""
    }

    func choose(_ request: StudioPanel) -> [URL] {
        switch request {
        case .safetyFolder(let title, let previous):
            let panel = NSOpenPanel()
            panel.title = title
            panel.directoryURL = previous
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.urls : []
        case .exportFolder(let exportDestinationFolder):
            let panel = NSOpenPanel()
            panel.title = L10n.text("选择导出文件夹")
            panel.prompt = L10n.text("选择")
            panel.directoryURL = exportDestinationFolder
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.urls : []
        // jnl-feature: settings.editor
        case .externalEditor(let editor):
            let panel = NSOpenPanel()
            panel.title = L10n.catalogueTitle("retouch.openTitle", fallback: "选择修图软件")
            panel.prompt = L10n.catalogueTitle("retouch.openAction", fallback: "选择")
            panel.message = L10n.catalogueTitle("retouch.openMessage", fallback: "照片会以 16 位 TIFF 在这个软件中打开。")
            panel.directoryURL = editor?.deletingLastPathComponent()
                ?? FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
            panel.allowedContentTypes = [.application]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            return panel.runModal() == .OK ? panel.urls : []
        case .watchedFolder(let folder):
            let panel = NSOpenPanel()
            panel.title = L10n.catalogueTitle("tether.openTitle", fallback: "选择联机翻拍文件夹")
            panel.prompt = L10n.catalogueTitle("tether.openAction", fallback: "选择")
            panel.message = L10n.catalogueTitle("tether.openMessage", fallback: "选择相机的联机软件保存照片的文件夹。")
            panel.directoryURL = folder
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.canCreateDirectories = true
            return panel.runModal() == .OK ? panel.urls : []
        case .flatField:
            let panel = NSOpenPanel()
            panel.title = L10n.text("导入空白灯箱平场图")
            panel.prompt = L10n.text("生成平场")
            panel.message = L10n.text("请保持相机位置、镜头、光圈、焦距和灯箱不变，取下胶片后拍摄均匀的参考图。")
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            panel.resolvesAliases = true
            return panel.runModal() == .OK ? panel.urls : []
        case .importRecipe:
            let panel = NSOpenPanel()
            panel.title = L10n.catalogueTitle("recipe.openTitle", fallback: "选择配方卡")
            panel.prompt = L10n.catalogueTitle("recipe.openAction", fallback: "读取")
            panel.message = L10n.catalogueTitle("recipe.openMessage", fallback: "可以选择保存下来的配方卡图片、截图，或含有配方链接的文本文件。")
            panel.allowedContentTypes = [.image, .plainText]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            return panel.runModal() == .OK ? panel.urls : []
        case .importFrameLog:
            let panel = NSOpenPanel()
            panel.title = L10n.catalogueTitle("record.openTitle", fallback: "导入拍摄记录")
            panel.prompt = L10n.catalogueTitle("record.openAction", fallback: "导入")
            panel.message = L10n.catalogueTitle("record.openMessage", fallback: "选择带列名的 CSV、TSV、TXT 表格，或本地 GPX 轨迹。")
            panel.allowedContentTypes = FrameLog.importExtensions.compactMap { UTType(filenameExtension: $0) } + [.plainText]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            return panel.runModal() == .OK ? panel.urls : []
        case .lightReport(let filename):
            let panel = NSSavePanel()
            panel.title = L10n.catalogueTitle("light.title", fallback: "翻拍光源体检")
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = filename
            return panel.runModal() == .OK ? panel.url.map { [$0] } ?? [] : []
        case .exportFrameLog(let filename):
            let panel = NSSavePanel()
            panel.title = L10n.catalogueTitle("record.saveTitle", fallback: "导出拍摄记录")
            panel.prompt = L10n.catalogueTitle("record.saveAction", fallback: "导出")
            panel.allowedContentTypes = [.commaSeparatedText]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = filename
            return panel.runModal() == .OK ? panel.url.map { [$0] } ?? [] : []
        case .importLooks:
            let panel = NSOpenPanel()
            panel.title = L10n.text("导入 3D Cube LUT")
            panel.prompt = L10n.text("导入")
            panel.allowedContentTypes = [UTType(filenameExtension: "cube") ?? .data]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = true
            return panel.runModal() == .OK ? panel.urls : []
        case .softProofProfile:
            let panel = NSOpenPanel()
            panel.title = L10n.catalogueTitle("softProof.choose", fallback: "选择打印机或相纸 ICC 配置")
            panel.prompt = L10n.catalogueTitle("softProof.chooseAction", fallback: "选择")
            panel.message = L10n.catalogueTitle("softProof.chooseHint", fallback: "软打样只影响预览，不会改变导出文件。")
            panel.allowedContentTypes = [UTType(filenameExtension: "icc") ?? .data,
                                         UTType(filenameExtension: "icm") ?? .data]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = false
            return panel.runModal() == .OK ? panel.urls : []
        case .importPresets, .importTemplates:
            let panel = NSOpenPanel()
            if case .importTemplates = request {
                panel.title = L10n.catalogueTitle("split.openTitle", fallback: "导入 JNL 分帧模板")
                panel.prompt = L10n.catalogueTitle("split.import", fallback: "导入")
            } else {
                panel.title = L10n.text("导入 JNL 显影预设")
                panel.prompt = L10n.text("导入")
            }
            panel.allowedContentTypes = [.json]
            panel.canChooseDirectories = false
            panel.canChooseFiles = true
            panel.allowsMultipleSelection = true
            return panel.runModal() == .OK ? panel.urls : []
        case .exportPreset(let filename), .exportTemplate(let filename):
            let panel = NSSavePanel()
            if case .exportTemplate = request {
                panel.title = L10n.catalogueTitle("split.saveTitle", fallback: "导出 JNL 分帧模板")
                panel.prompt = L10n.catalogueTitle("split.export", fallback: "导出")
            } else {
                panel.title = L10n.text("导出 JNL 显影预设")
                panel.prompt = L10n.text("导出")
            }
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = filename
            return panel.runModal() == .OK ? panel.url.map { [$0] } ?? [] : []
        case .contactSheet(let filename), .recipeCard(let filename), .webAlbum(let filename), .printMap(let filename):
            let panel = NSSavePanel()
            if case .webAlbum = request {
                panel.title = L10n.catalogueTitle("windows.webalbum.show", fallback: "导出网页相册")
                panel.prompt = L10n.catalogueTitle("contact.save", fallback: "导出")
            } else if case .printMap = request {
                panel.title = L10n.catalogueTitle("windows.printmap.show", fallback: "加减光示意图")
                panel.prompt = L10n.catalogueTitle("recipe.saveAction", fallback: "存储")
            } else if case .recipeCard = request {
                panel.title = L10n.catalogueTitle("recipe.saveTitle", fallback: "存储配方卡")
                panel.prompt = L10n.catalogueTitle("recipe.saveAction", fallback: "存储")
            } else {
                panel.title = L10n.catalogueTitle("contact.saveTitle", fallback: "导出接触印样")
                panel.prompt = L10n.catalogueTitle("contact.save", fallback: "导出")
            }
            panel.allowedContentTypes = [UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data]
            panel.canCreateDirectories = true
            panel.nameFieldStringValue = filename
            return panel.runModal() == .OK ? panel.url.map { [$0] } ?? [] : []
        case .importPhotos:
            let panel = NSOpenPanel()
            panel.title = L10n.text("导入胶片翻拍文件")
            panel.prompt = L10n.text("导入")
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            panel.canChooseFiles = true
            panel.resolvesAliases = true
            return panel.runModal() == .OK ? panel.urls : []
        case .relink(let rollName):
            let panel = NSOpenPanel()
            panel.title = L10n.text("重新定位“%@”的原片文件夹", rollName)
            panel.prompt = L10n.text("重新定位")
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.resolvesAliases = true
            return panel.runModal() == .OK ? panel.urls : []
        }
    }

    func reveal(_ url: URL) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    func open(_ files: [URL], with application: URL, failed: @escaping @MainActor @Sendable (String) -> Void) {
        NSWorkspace.shared.open(files, withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let reason = error?.localizedDescription else { return }
            Task { @MainActor in failed(reason) }
        }
    }

    private var activity: NSObjectProtocol?

    func keepAwake(_ active: Bool) {
        if active, activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: .idleSystemSleepDisabled, reason: "JNL")
        } else if !active, let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    func setExportBadge(_ label: String?) {
        guard let app = NSApp as NSApplication?, app.dockTile.badgeLabel != label else { return }
        app.dockTile.badgeLabel = label
    }

    func requestAttentionIfInactive() {
        guard let app = NSApp as NSApplication?, !app.isActive else { return }
        app.requestUserAttention(.informationalRequest)
    }

    func announce(_ text: String) {
        guard !text.isEmpty, NSWorkspace.shared.isVoiceOverEnabled, let app = NSApp as NSApplication?, app.isActive else { return }
        NSAccessibility.post(element: app.mainWindow ?? app, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }

    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func observeSourceChanges(_ refresh: @escaping @MainActor @Sendable () -> Void) {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(NotificationCenter, Notification.Name)] = [
            (.default, NSApplication.didBecomeActiveNotification),
            (workspace, NSWorkspace.didMountNotification),
            (workspace, NSWorkspace.didUnmountNotification),
            (workspace, NSWorkspace.didWakeNotification)
        ]
        observers = events.map { center, name in
            (center, center.addObserver(forName: name, object: nil, queue: .main) { _ in
                Task { @MainActor in refresh() }
            })
        }
    }

    /// The window with the grid and the controls.
    static weak var workspace: NSWindow?
    static let workspaceMoved = Notification.Name("JNLWorkspaceMoved")
    private var displayObservers: [any NSObjectProtocol] = []

    // jnl-feature: second-display.display
    var displays: [ConnectedDisplay] {
        let own = Self.workspace?.screen ?? NSScreen.main
        return NSScreen.screens.compactMap { screen in
            screen.displayUUID.map { ConnectedDisplay(id: $0, name: screen.localizedName, hasWorkspace: screen == own) }
        }
    }

    func observeDisplays(_ changed: @escaping @MainActor @Sendable () -> Void) {
        let center = NotificationCenter.default
        displayObservers = [NSApplication.didChangeScreenParametersNotification, Self.workspaceMoved].map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { _ in Task { @MainActor in changed() } }
        }
        displayObservers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: nil, queue: .main) { note in
            let window = (note.object as? NSWindow).map(ObjectIdentifier.init)
            Task { @MainActor in
                if let window, window == Self.workspace.map(ObjectIdentifier.init) { changed() }
            }
        })
    }

    var clipboardRevision: Int { NSPasteboard.general.changeCount }

    func copyPhotos(_ files: [URL]) throws {
        let items = files.map { file in
            let item = NSPasteboardItem()
            item.setString(file.absoluteString, forType: .fileURL)
            return item
        }
        // Chat windows and image editors take the picture itself. Several
        // pictures at once are understood as files only.
        if files.count == 1 {
            let data = try Data(contentsOf: files[0])
            items[0].setData(data, forType: .init(UTType.jpeg.identifier))
            if let tiff = NSImage(data: data)?.tiffRepresentation { items[0].setData(tiff, forType: .tiff) }
        }
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.writeObjects(items) else { throw CocoaError(.fileWriteUnknown) }
    }

    private var printInfo: NSPrintInfo?

    func beginPrinting(pages: Int) throws -> (any PagePrinter)? {
        // Printer and paper stay as they were chosen until JNL quits.
        let info = printInfo ?? NSPrintInfo.shared
        let printer = SystemPrinter(asking: info)
        if printer != nil { printInfo = info }
        return printer
    }

    private var memoryPressure: (any DispatchSourceMemoryPressure)?
    private(set) var isShortOfMemory = false

    func observeMemoryPressure(_ release: @escaping @MainActor @Sendable () -> Void) {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let source else { return }
                self.isShortOfMemory = !source.data.contains(.normal)
                if self.isShortOfMemory { release() }
            }
        }
        source.resume()
        memoryPressure = source
    }

    isolated deinit {
        memoryPressure?.cancel()
        for (center, observer) in observers { center.removeObserver(observer) }
    }
}

extension NSScreen {
    /// The same when the display is connected again, unlike its number.
    var displayUUID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}

extension UndoManager: StudioUndoManaging {
    package var continuesGroup: Bool { groupingLevel > 0 }
    package var undoTitle: String? { canUndo ? undoActionName : nil }
    package var redoTitle: String? { canRedo ? redoActionName : nil }

    package func record(_ store: LibraryStore, named name: EditAction, action: @escaping @MainActor (LibraryStore) -> Void) {
        registerUndo(withTarget: store) { target in MainActor.assumeIsolated { action(target) } }
        setActionName(name.message.text)
    }
}
