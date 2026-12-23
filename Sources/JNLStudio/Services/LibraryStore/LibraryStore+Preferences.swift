import Foundation

// MARK: - Preferences

package extension LibraryStore {
    /// Re-renders the large preview after the preview-quality preference changes.
    func previewQualityDidChange() {
        guard selectedAsset != nil else { return }
        Task { await renderSelectedPreview() }
    }

    func toggleClippingOverlay() {
        showsClippingOverlay.toggle()
        statusNotice = showsClippingOverlay
            ? StudioMessage("studio.clippingOn", L10n.catalogueTitle("studio.clippingOn", fallback: "溢出警告已开启：红色为高光，蓝色为暗部"))
            : StudioMessage("studio.clippingOff", L10n.catalogueTitle("studio.clippingOff", fallback: "溢出警告已关闭"))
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
