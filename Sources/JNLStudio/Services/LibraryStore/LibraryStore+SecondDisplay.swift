import Foundation
import JNLCore

/// A display of this computer, as the platform names it.
package struct ConnectedDisplay: Codable, Equatable, Sendable {
    /// Stays the same when the display is unplugged and connected again.
    package let id: String
    package let name: String
    /// The workspace is there, so the photo goes to another one.
    package let hasWorkspace: Bool

    package init(id: String, name: String, hasWorkspace: Bool) {
        self.id = id
        self.name = name
        self.hasWorkspace = hasWorkspace
    }
}

package enum SecondDisplayContent: String, Codable, CaseIterable, Sendable {
    /// Nothing but the photo.
    case photo
    /// Before and after, or what the workspace compares.
    case comparison
    /// With the backdrop and the facts of the lightbox. Several selected
    /// photos are seen side by side.
    case lightbox

    package var title: String {
        switch self {
        case .photo: L10n.catalogueTitle("command.secondDisplayContent.photo", fallback: "只看照片")
        case .comparison: L10n.catalogueTitle("command.secondDisplayContent.comparison", fallback: "前后对比")
        case .lightbox: L10n.catalogueTitle("command.secondDisplayContent.lightbox", fallback: "灯箱")
        }
    }
}

/// Remembered between launches, for this computer only.
package struct SecondDisplaySettings: Codable, Equatable, Sendable {
    package var displayID: String?
    package var content = SecondDisplayContent.photo
    /// Whether the second display should come back when the library starts.
    /// Older settings have no key and therefore remain closed.
    package var enabled = false
    package init() {}

    private enum CodingKeys: String, CodingKey { case displayID, content, enabled }

    package init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        displayID = try values.decodeIfPresent(String.self, forKey: .displayID)
        content = try values.decodeIfPresent(SecondDisplayContent.self, forKey: .content) ?? .photo
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
    }
}

/// The full-screen photo on another display. Never saved.
package struct SecondDisplaySession: Equatable, Sendable {
    package fileprivate(set) var displayID: String
    /// The photo that stays while the selection goes on.
    fileprivate var lockedID: UUID?
}

package extension LibraryStore {
    static let secondDisplayDefaultsKey = "JNLSecondDisplay"

    internal static func storedSecondDisplaySettings(_ defaults: UserDefaults) -> SecondDisplaySettings {
        defaults.data(forKey: secondDisplayDefaultsKey)
            .flatMap { try? JSONDecoder().decode(SecondDisplaySettings.self, from: $0) } ?? SecondDisplaySettings()
    }

    internal func secondDisplaySettingsDidChange(from old: SecondDisplaySettings) {
        guard old != secondDisplaySettings else { return }
        platform.defaults.set(try? JSONEncoder().encode(secondDisplaySettings), forKey: Self.secondDisplayDefaultsKey)
    }

    // MARK: Which display

    /// Where the photo can go.
    var otherDisplays: [ConnectedDisplay] { displays.filter { !$0.hasWorkspace } }

    /// The one used last if it is connected.
    internal var preferredDisplay: ConnectedDisplay? {
        otherDisplays.first { $0.id == secondDisplaySettings.displayID } ?? otherDisplays.first
    }

    internal var secondDisplayRefusal: StudioMessage? {
        if otherDisplays.isEmpty { return StudioMessage("studio.noSecondDisplay", "连接另一台显示器后才能使用") }
        return selectedAsset == nil ? StudioMessage("studio.selectFirst", "先选择一张照片") : nil
    }

    /// A display came or went, or the workspace moved to another one.
    internal func displaysDidChange() {
        let connected = platform.displays
        if displays != connected { displays = connected }
        guard let session = secondDisplay else {
            restoreSecondDisplay()
            return
        }
        guard let display = displays.first(where: { $0.id == session.displayID }) else {
            endSecondDisplay()
            statusNotice = StudioMessage("studio.secondDisplayGone", "第二显示器已断开，照片窗口已关闭")
            return
        }
        // The workspace must not end up beneath the photo.
        if display.hasWorkspace {
            guard let next = preferredDisplay else { return endSecondDisplay() }
            secondDisplay?.displayID = next.id
        }
        // The size or the place of the display may be another one.
        platform.showSecondDisplay(on: secondDisplay?.displayID)
    }

    // MARK: Opening and closing

    /// At the start, or when its display is connected again. Only there: the
    /// photo must not turn up on a projector by itself.
    internal func restoreSecondDisplay() {
        guard secondDisplaySettings.enabled, secondDisplay == nil,
              let id = secondDisplaySettings.displayID, otherDisplays.contains(where: { $0.id == id }) else { return }
        openSecondDisplay()
    }

    func toggleSecondDisplay() {
        if secondDisplay == nil { openSecondDisplay() } else { closeSecondDisplay() }
    }

    /// On this display, or on the one used last. The choice is remembered.
    func openSecondDisplay(on id: String? = nil) {
        guard secondDisplay != nil || secondDisplayRefusal == nil,
              let display = id.map({ id in otherDisplays.first { $0.id == id } }) ?? preferredDisplay else { return }
        if id != nil || secondDisplaySettings.displayID == nil { secondDisplaySettings.displayID = display.id }
        secondDisplaySettings.enabled = true
        guard secondDisplay?.displayID != display.id else { return }
        if secondDisplay == nil { secondDisplay = SecondDisplaySession(displayID: display.id) }
        else { secondDisplay?.displayID = display.id }
        platform.showSecondDisplay(on: display.id)
    }

    func closeSecondDisplay() {
        secondDisplaySettings.enabled = false
        endSecondDisplay()
    }

    /// Ends the native window while retaining the user's start-up choice.
    /// Used when a monitor is unplugged or the application is quitting.
    func endSecondDisplay() {
        guard secondDisplay != nil else { return }
        secondDisplay = nil
        platform.showSecondDisplay(on: nil)
    }

    internal func showOnSecondDisplay(_ content: SecondDisplayContent) {
        secondDisplaySettings.content = content
        openSecondDisplay()
    }

    // MARK: Which photo

    /// Nil when the display follows the selection, also after the locked
    /// photo went to the trash or left the library.
    var secondDisplayLock: FilmAsset? {
        secondDisplay?.lockedID.flatMap(asset(withID:)).flatMap { $0.trashedAt == nil ? $0 : nil }
    }

    internal var canLockSecondDisplay: Bool {
        secondDisplay != nil && (secondDisplayLock != nil || selectedAsset.map { $0.trashedAt == nil } == true)
    }

    internal func toggleSecondDisplayLock() {
        guard canLockSecondDisplay else { return }
        let locked = secondDisplayLock == nil ? selectedAssetID : nil
        secondDisplay?.lockedID = locked
    }

    /// One photo, or the ones looked at side by side.
    var secondDisplayPhotos: [UUID] {
        guard secondDisplay != nil else { return [] }
        if let locked = secondDisplayLock { return [locked.id] }
        if secondDisplaySettings.content == .lightbox {
            if lightbox?.isSurvey == true { return lightboxPhotos }
            if lightbox == nil, (2...9).contains(selectedAssetCount) {
                let visible = filteredAssets.map(\.id).filter(selectedAssetIDs.contains)
                if visible.count > 1 { return visible }
            }
        }
        return selectedAsset.map { [$0.id] } ?? []
    }

    /// The two sides from left to right, nil being the photo as developed.
    /// A locked photo is not the one the workspace compares.
    var secondDisplaySides: [ComparisonReference?] {
        guard secondDisplayLock == nil, let reference = comparisonReference else { return [.original, nil] }
        return comparisonShowsReferenceFirst ? [reference, nil] : [nil, reference]
    }
}

package extension LibraryStore {
    /// The developed photo if the workspace already has it, also while it is
    /// being changed there. A tool may show more of the scan than belongs here.
    func secondDisplayPicture(of asset: FilmAsset) -> StudioImage? {
        if previewAssetID == asset.id, let previewImage, !renderedPreviewGeometry.isOriginal, !renderedPreviewGeometry.isCropFrame {
            return previewImage
        }
        return previewPage(for: asset)
    }
}
