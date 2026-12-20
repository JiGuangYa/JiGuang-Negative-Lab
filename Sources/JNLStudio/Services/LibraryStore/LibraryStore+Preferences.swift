import Foundation

// MARK: - Preferences

package extension LibraryStore {
    /// Re-renders the large preview after the preview-quality preference changes.
    func previewQualityDidChange() {
        guard selectedAsset != nil else { return }
        Task { await renderSelectedPreview() }
    }

    var libraryFolderURL: URL {
        storage.library.deletingLastPathComponent()
    }
}

package extension LibraryStore {
    var lastRAWPolicy: RAWOrientationPolicy {
        get {
            platform.defaults.string(forKey: RAWOrientationPolicy.defaultsKey)
                .flatMap(RAWOrientationPolicy.init(rawValue:)) ?? .camera
        }
        set { platform.defaults.set(newValue.rawValue, forKey: RAWOrientationPolicy.defaultsKey) }
    }
}
