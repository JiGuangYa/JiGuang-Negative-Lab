import Foundation

package extension LibraryStore {
    internal func togglePhotoOnly() {
        isPhotoOnly.toggle()
        guard isPhotoOnly, !hasExplainedPhotoOnly,
              let spec = workspaceShortcuts.first(where: { $0.command == .photoOnly }), spec.hasKey else { return }
        hasExplainedPhotoOnly = true
        let notice = StudioMessage("studio.photoOnly", L10n.catalogueTitle("windows.studio.photoOnly", fallback: "按 %@ 恢复面板"),
                                   spec.key.uppercased())
        statusNotice = notice
        platform.announce(notice.text)
    }

    /// A panel was called back by its own command. The host shows it alone.
    func endPhotoOnly() { isPhotoOnly = false }
}
