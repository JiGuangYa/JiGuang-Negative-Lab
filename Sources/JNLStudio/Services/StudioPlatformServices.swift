import Foundation

/// Semantic requests keep the decision, wording and validation in the store.
/// The host provides only the modal presentation and the user's answer.
package struct StudioPrompt {
    package enum Kind {
        case packageRoll, unpackRoll, missingOriginals
        case cardImport, restoreArchive, relinkOthers, duplicateImport, importFolders, emptyTrash, renameRoll, renameKeyword, removeRoll, deleteLook, savePreset, renamePreset, deletePreset
        case saveExportPlan, renameExportPlan, deleteExportPlan, convertForExport
        case saveSnapshot, renameSnapshot, newAlbum, renameAlbum, deleteAlbum
        case removeFlatField, replaceChannelCurves, replaceStrip, saveTemplate, deleteTemplate, retouchMany, quitWithoutSaving, quitReadOnly
    }
    package let kind: Kind
    package let title: StudioMessage
    package var message = StudioMessage.empty
    package let accept: StudioMessage
    /// A second way to go on, besides `accept`.
    package var alternative: StudioMessage? = nil
    package var cancel = StudioMessage("studio.cancel", "取消")
    package var initialText: StudioMessage? = nil
    package var warning = false
    /// File paths in selection order, including the linked path of a renamed copy.
    package var candidates: [String]? = nil

    /// The reply for `alternative`. No name anyone types contains it.
    package static let alternativeAnswer = "\u{0}alternative"
    /// Skipping matches and cancelling the entire import are different actions.
    package static let cancelImportAnswer = "\u{0}cancelImport"
}

package enum StudioPanel {
    case safetyFolder(String, URL?)
    case importPhotos, relink(String), exportFolder(URL?), watchedFolder(URL?), importLooks, importPresets, exportPreset(String), flatField, softProofProfile
    case importTemplates, exportTemplate(String)
    case contactSheet(String), recipeCard(String), importRecipe
    case lightReport(String)
    case importFrameLog, exportFrameLog(String)
    case webAlbum(String), printMap(String)
    /// The program that is chosen now, if any.
    case externalEditor(URL?)
}

@MainActor
package protocol StudioPlatformServices: AnyObject {
    var defaults: UserDefaults { get }
    var storage: LibraryStorageLocations { get }
    var defaultExportFolder: URL? { get }
    /// nil means cancellation. Accepting a confirmation returns an empty string.
    func prompt(_ request: StudioPrompt, reply: @escaping @MainActor (String?) -> Void)
    /// Release a pending import question after an explicit cancel.
    func cancelImportPrompt()
    func choose(_ panel: StudioPanel) -> [URL]
    /// Never replace another recovery copy, even if two saves share a timestamp.
    func preserveCopy(of original: URL, at destination: URL) throws
    func reveal(_ url: URL)
    func open(_ url: URL)
    /// Opens files in a program the user has chosen. `failed` tells why it did not start.
    func open(_ files: [URL], with application: URL, failed: @escaping @MainActor @Sendable (String) -> Void)
    func keepAwake(_ active: Bool)
    func setExportBadge(_ label: String?)
    func requestAttentionIfInactive()
    /// Whether the user is working in JNL right now.
    var isInFront: Bool { get }
    /// Shows a system notification without a sound, in place of an earlier
    /// one. `opened` follows a click, once JNL is in front again; `refused`
    /// tells that the user or the system does not allow it.
    func notify(_ message: StudioMessage, opened: @escaping @MainActor @Sendable () -> Void, refused: @escaping @MainActor @Sendable () -> Void)
    /// Reads a finished answer to a screen reader.
    func announce(_ text: String)
    func observeSourceChanges(_ refresh: @escaping @MainActor @Sendable () -> Void)
    var sourceProbe: SourceProbe { get }
    /// Calls when the system runs short of memory, to give up what can be rendered again.
    func observeMemoryPressure(_ release: @escaping @MainActor @Sendable () -> Void)
    var isShortOfMemory: Bool { get }
    /// Changes whenever any program writes to the clipboard.
    var clipboardRevision: Int { get }
    /// Puts finished photos on the clipboard as files, a single one also as a picture.
    func copyPhotos(_ files: [URL]) throws
    /// Where files for other programs are made. Old ones go at the next start.
    var sharedFilesFolder: URL { get }
    /// Drags these files out of the window, as copies, while the button is
    /// held. macOS starts its drags from the thumbnail instead.
    func dragOut(_ files: [URL], done: @escaping @MainActor @Sendable (DragOutcome) -> Void)
    /// Whether another program lies under the pointer. A page cannot tell
    /// while the button is held.
    var isPointerOutside: Bool { get }
    /// Shows the print dialog of the system. nil when it was cancelled.
    func beginPrinting(pages: Int) throws -> (any PagePrinter)?
    var displays: [ConnectedDisplay] { get }
    /// Calls when a display comes, goes or changes, or the workspace moves to another one.
    func observeDisplays(_ changed: @escaping @MainActor @Sendable () -> Void)
    /// Where the window with the photo belongs. Nil closes it.
    func showSecondDisplay(on id: String?)
    /// Native platform slideshow video encoder, when available.
    var videoEncoder: (any StudioVideoEncoder)? { get }
}

package extension StudioPlatformServices {
    func cancelImportPrompt() {}
    var sourceProbe: SourceProbe { SourceProbe() }
    var isInFront: Bool { true }
    func notify(_ message: StudioMessage, opened: @escaping @MainActor @Sendable () -> Void, refused: @escaping @MainActor @Sendable () -> Void) { refused() }
    func dragOut(_ files: [URL], done: @escaping @MainActor @Sendable (DragOutcome) -> Void) { done(.cancelled) }
    var isPointerOutside: Bool { false }
    func beginPrinting(pages: Int) throws -> (any PagePrinter)? { throw PrintJob.Failure() }
    var displays: [ConnectedDisplay] { [] }
    func observeDisplays(_ changed: @escaping @MainActor @Sendable () -> Void) {}
    func showSecondDisplay(on id: String?) {}
    /// The web UI has a live region.
    func announce(_ text: String) {}
    func observeMemoryPressure(_ release: @escaping @MainActor @Sendable () -> Void) {}
    var isShortOfMemory: Bool { false }
    var sharedFilesFolder: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("JNL Photos", isDirectory: true)
    }

    func preserveCopy(of original: URL, at destination: URL) throws {
        try FileManager.default.copyItem(at: original, to: destination)
    }
}
