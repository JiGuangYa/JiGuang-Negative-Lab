import Foundation

// MARK: - Preferences

extension LibraryStore {
    /// Re-renders the large preview after the preview-quality preference changes.
    func previewQualityDidChange() {
        guard selectedAsset != nil else { return }
        Task { await renderSelectedPreview() }
    }

    var libraryFolderURL: URL {
        storage.library.deletingLastPathComponent()
    }
}
