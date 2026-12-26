import Foundation
import JNLCore

/// The photo window shown on another display.  The window is a presentation
/// surface only.  Selection and editing remain owned by the main workspace.
package enum SecondDisplayMode: String, Codable, Equatable, Sendable {
    case follow
    case locked
}

package enum SecondDisplayContent: String, Codable, Equatable, Sendable {
    case current
    case comparison
    case lightbox
}

/// Settings remembered between launches.  An absent display ID means the
/// system's current external display and keeps a portable library portable.
package struct SecondDisplaySettings: Codable, Equatable, Sendable {
    package var displayID: String?
    package var mode: SecondDisplayMode

    package init(displayID: String? = nil, mode: SecondDisplayMode = .follow) {
        self.displayID = displayID
        self.mode = mode
    }
}

/// State sent to the platform presentation window.  It is intentionally
/// session-only and is never written into library.json.
package struct SecondDisplayState: Codable, Equatable, Sendable {
    package let displayID: String?
    package let mode: SecondDisplayMode
    package let assetID: UUID
    package let content: SecondDisplayContent
    package let showsOriginal: Bool
    package let isFullscreen: Bool
}

package extension LibraryStore {
    static let secondDisplayDefaultsKey = "JNLSecondDisplay"

    static func storedSecondDisplaySettings(_ defaults: UserDefaults) -> SecondDisplaySettings {
        defaults.data(forKey: Self.secondDisplayDefaultsKey)
            .flatMap { try? JSONDecoder().decode(SecondDisplaySettings.self, from: $0) }
            ?? SecondDisplaySettings()
    }

    /// Opens or closes the presentation window for the selected photo.
    func toggleSecondDisplay() {
        if secondDisplay == nil { openSecondDisplay() } else { closeSecondDisplay() }
    }

    func openSecondDisplay() {
        guard secondDisplay == nil, let asset = selectedAsset, asset.trashedAt == nil else { return }
        secondDisplay = makeSecondDisplayState(assetID: asset.id, mode: secondDisplaySettings.mode)
    }

    func closeSecondDisplay() {
        secondDisplay = nil
    }

    /// Switches between following the workspace and keeping the current photo.
    /// Locking always captures the photo currently shown in the presentation.
    func setSecondDisplayMode(_ mode: SecondDisplayMode) {
        guard secondDisplay != nil else { return }
        secondDisplaySettings.mode = mode
        guard let current = secondDisplay else { return }
        let id = mode == .follow ? selectedAsset?.id ?? current.assetID : current.assetID
        secondDisplay = makeSecondDisplayState(assetID: id, mode: mode)
    }

    /// Called by the host when the remembered monitor disappears.  Closing the
    /// surface avoids a hidden window and leaves the main workspace untouched.
    func secondDisplayDidRemove(displayID: String?) {
        guard let current = secondDisplay else { return }
        if displayID == nil || current.displayID == displayID { closeSecondDisplay() }
    }

    func secondDisplayDidChangeSelection() {
        guard let current = secondDisplay, current.mode == .follow,
              let id = selectedAsset?.id, selectedAsset?.trashedAt == nil else { return }
        secondDisplay = makeSecondDisplayState(assetID: id, mode: .follow)
    }

    func secondDisplayDidChangeContext() {
        guard let current = secondDisplay else { return }
        secondDisplay = makeSecondDisplayState(assetID: current.assetID, mode: current.mode)
    }

    private func makeSecondDisplayState(assetID: UUID, mode: SecondDisplayMode) -> SecondDisplayState {
        let content: SecondDisplayContent
        let original: Bool
        if let lightbox {
            content = .lightbox
            original = lightbox.showsOriginal
        } else if isShowingOriginal {
            content = .comparison
            original = true
        } else {
            content = .current
            original = false
        }
        return SecondDisplayState(displayID: secondDisplaySettings.displayID, mode: mode,
                                  assetID: assetID, content: content, showsOriginal: original,
                                  isFullscreen: true)
    }

    func secondDisplaySettingsDidChange(from old: SecondDisplaySettings) {
        guard old != secondDisplaySettings else { return }
        platform.defaults.set(try? JSONEncoder().encode(secondDisplaySettings), forKey: Self.secondDisplayDefaultsKey)
        guard let current = secondDisplay else { return }
        secondDisplay = makeSecondDisplayState(assetID: current.assetID, mode: secondDisplaySettings.mode)
    }
}
