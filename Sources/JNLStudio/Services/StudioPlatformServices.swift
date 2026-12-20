import Foundation

/// Semantic requests keep the decision, wording and validation in the store.
/// The host provides only the modal presentation and the user's answer.
struct StudioPrompt {
    enum Kind {
        case emptyTrash, renameRoll, removeRoll, deleteLook, savePreset, renamePreset, deletePreset
        case removeFlatField, replaceStrip, saveTemplate, deleteTemplate, quitWithoutSaving, quitReadOnly
    }
    let kind: Kind
    let title: String
    var message: String = ""
    let accept: String
    var cancel = "取消"
    var initialText: String? = nil
    var warning = false
}

enum StudioPanel {
    case importPhotos, relink(String), exportFolder(URL?), importLooks, importPresets, exportPreset(String), flatField
}

@MainActor
protocol StudioPlatformServices: AnyObject {
    var defaults: UserDefaults { get }
    var storage: LibraryStorageLocations { get }
    var defaultExportFolder: URL? { get }
    /// nil means cancellation. Accepting a confirmation returns an empty string.
    func prompt(_ request: StudioPrompt) -> String?
    func choose(_ panel: StudioPanel) -> [URL]
    func reveal(_ url: URL)
    func open(_ url: URL)
    func setExportBadge(_ label: String?)
    func requestAttentionIfInactive()
    func observeSourceChanges(_ refresh: @escaping @MainActor @Sendable () -> Void)
}
