import Foundation
import JNLStudio

package extension StudioPanel {
    /// The dev host and WebView2 consume the same picker kinds and save names.
    var webPicker: (kind: String, name: String) {
        switch self {
        case .importPhotos: ("import", "")
        case .lightReport(let name): ("save", name)
        case .flatField: ("flat", "")
        case .importPresets: ("preset", "")
        case .exportPreset(let name): ("savePreset", name)
        case .importTemplates: ("template", "")
        case .exportTemplate(let name): ("saveTemplate", name)
        case .contactSheet(let name): ("saveSheet", name)
        case .printMap(let name): ("saveSheet", name)
        case .webAlbum(let name): ("saveAlbum", name)
        case .recipeCard(let name): ("saveCard", name)
        case .importRecipe: ("recipe", "")
        case .importFrameLog: ("log", "")
        case .exportFrameLog(let name): ("saveLog", name)
        case .importLooks: ("cube", "")
        case .softProofProfile: ("softProof", "")
        case .externalEditor: ("editor", "")
        case .exportFolder, .relink, .safetyFolder: ("folder", "")
        case .watchedFolder: ("watch", "")
        }
    }
}

@MainActor
package final class WebPlatform: StudioPlatformServices {
    package let defaults: UserDefaults
    package let storage: LibraryStorageLocations
    package let defaultExportFolder: URL?
    /// Set by the native host. The browser mock intentionally leaves this nil
    /// and reports an unavailable encoder instead of pretending to create a
    /// movie.
    package var videoEncoder: (any StudioVideoEncoder)?
    package var choosePanel: (StudioPanel) throws -> [URL]
    package var revealFile: (URL) -> Void
    package var openURL: (URL) -> Void
    package var badge: (String?) -> Void
    package var attention: () -> Void
    private var refreshTask: Task<Void, Never>?
    package var memoryIsShort: () -> Bool = { false }
    package var isShortOfMemory: Bool { memoryIsShort() }
    private var release: (@MainActor @Sendable () -> Void)?
    package func observeMemoryPressure(_ release: @escaping @MainActor @Sendable () -> Void) { self.release = release }
    package var clipboardCount: () -> Int = { 0 }
    package var clipboardRevision: Int { clipboardCount() }
    package var writePhotos: ([URL]) throws -> Void = { _ in throw StudioError.invalid }
    package func copyPhotos(_ files: [URL]) throws { try writePhotos(files) }
    package var dragFiles: ([URL], @escaping @MainActor @Sendable (DragOutcome) -> Void) -> Void = { $1(.cancelled) }
    package func dragOut(_ files: [URL], done: @escaping @MainActor @Sendable (DragOutcome) -> Void) { dragFiles(files, done) }
    package var pointerOutside: () -> Bool = { false }
    package var isPointerOutside: Bool { pointerOutside() }
    package var listDisplays: () -> [ConnectedDisplay] = { [] }
    package var displays: [ConnectedDisplay] { listDisplays() }
    package var placeSecondDisplay: (String?) -> Void = { _ in }
    var willCloseSecondDisplay: (() -> Void)?
    package func showSecondDisplay(on id: String?) {
        if id == nil { willCloseSecondDisplay?() }
        placeSecondDisplay(id)
    }
    private var displaysChanged: (@MainActor @Sendable () -> Void)?
    package func observeDisplays(_ changed: @escaping @MainActor @Sendable () -> Void) { displaysChanged = changed }
    package func displaysDidChange() { displaysChanged?() }
    var report: ((Error) -> Void)?
    var present: ((Prompt) -> Void)?
    var scriptReply: ((StudioPrompt) -> String?)?
    private var prompts: [(Prompt, (String?) -> Void, StudioPrompt.Kind)] = []

    package init(environment: [String: String], root: URL, defaults: UserDefaults,
                 choose: @escaping (StudioPanel) throws -> [URL],
                 reveal: @escaping (URL) -> Void, open: @escaping (URL) -> Void,
                 badge: @escaping (String?) -> Void, attention: @escaping () -> Void) {
        var paths = environment
        if paths["JNL_LIBRARY_PATH"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
            paths["JNL_LIBRARY_PATH"] = root.appendingPathComponent("library.json").path
        }
        storage = LibraryStorageLocations(environment: paths)
        self.defaults = defaults
        defaultExportFolder = storage.exportDestination ?? root.appendingPathComponent("Exports", isDirectory: true)
        choosePanel = choose
        revealFile = reveal
        openURL = open
        self.badge = badge
        self.attention = attention
    }

    package func prompt(_ request: StudioPrompt, reply: @escaping @MainActor (String?) -> Void) {
        if let scriptReply { reply(scriptReply(request)); return }
        let dto = Prompt(id: UUID(), title: request.title.parts, message: request.message.parts, accept: request.accept.parts,
                         alternative: request.alternative?.parts, cancel: request.cancel.parts, initialText: request.initialText?.parts, warning: request.warning,
                         candidates: request.candidates)
        prompts.append((dto, reply, request.kind))
        if prompts.count == 1 { present?(dto) }
    }

    func respond(_ answer: Answer) throws {
        guard let first = prompts.first, first.0.id == answer.id else { throw StudioError.invalid }
        prompts.removeFirst()
        // A reply may enqueue its own confirmation. Only present an existing
        // successor here, as prompt() already presents a new first item.
        let next = prompts.first
        first.1(answer.alternative == true ? StudioPrompt.alternativeAnswer : answer.text)
        if let next { present?(next.0) }
    }

    package func cancelImportPrompt() {
        guard let index = prompts.firstIndex(where: { [.cardImport, .duplicateImport, .importFolders].contains($0.2) }) else { return }
        let waiting = prompts.remove(at: index)
        waiting.1(nil)
        if index == 0, let next = prompts.first { present?(next.0) }
    }

    func cancelPrompts() {
        let pending = prompts
        prompts.removeAll()
        for (_, reply, _) in pending { reply(nil) }
    }

    package func choose(_ panel: StudioPanel) -> [URL] {
        do { return try choosePanel(panel) }
        catch { report?(error); return [] }
    }
    package func reveal(_ url: URL) { revealFile(url) }
    package func open(_ url: URL) { openURL(url) }
    package var startProgram: ([URL], URL) throws -> Void = { _, _ in throw StudioError.invalid }
    package func open(_ files: [URL], with application: URL, failed: @escaping @MainActor @Sendable (String) -> Void) {
        do { try startProgram(files, application) } catch { failed(error.localizedDescription) }
    }
    package var startPrinting: (Int) throws -> (any PagePrinter)? = { _ in throw StudioError.invalid }
    package func beginPrinting(pages: Int) throws -> (any PagePrinter)? { try startPrinting(pages) }
    package var activity: (Bool) -> Void = { _ in }
    package func keepAwake(_ active: Bool) { activity(active) }
    package func setExportBadge(_ label: String?) { badge(label) }
    package func requestAttentionIfInactive() { attention() }

    package var isActive: () -> Bool = { true }
    package var isInFront: Bool { isActive() }
    /// Whether the system took the notification.
    package var showNotice: (StudioMessage) -> Bool = { _ in false }
    private var openNotice: (@MainActor @Sendable () -> Void)?
    package func notify(_ message: StudioMessage, opened: @escaping @MainActor @Sendable () -> Void, refused: @escaping @MainActor @Sendable () -> Void) {
        openNotice = showNotice(message) ? opened : nil
        if openNotice == nil { refused() }
    }

    func noticeOpened() {
        let open = openNotice
        openNotice = nil
        open?()
    }

    package func observeSourceChanges(_ refresh: @escaping @MainActor @Sendable () -> Void) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self, !Task.isCancelled else { return }
                refresh()
                if isShortOfMemory { release?() }
            }
        }
    }
}
