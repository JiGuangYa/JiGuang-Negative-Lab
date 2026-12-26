import Foundation
import JNLCore

/// A stand is copied into each roll. Neither a later deletion nor a change
/// to the source preset can alter a photo that has already been imported.
package struct ScanRig: Codable, Identifiable, Equatable, Sendable {
    package let id: UUID
    package let name: String
    package let policy: RAWOrientationPolicy
    package let turns: Int
    package let flipped: Bool
    package let profile: FlatFieldProfile?
    package var preset: DevelopmentPreset?

    /// User turns relative to the RAW default. Two scans from the same
    /// setup may have different EXIF orientations.
    init(name: String, roll: FilmRoll, photo: FilmAsset, preset: DevelopmentPreset?) {
        id = UUID()
        self.name = name
        policy = roll.resolvedRAWOrientationPolicy
        let change = photo.defaultOrientation(for: roll.resolvedRAWOrientationPolicy).inverse.followed(by: FrameOrientation(photo.adjustments))
        turns = change.quarterTurns
        flipped = change.isFlipped
        profile = roll.flatFieldProfile.flatMap { $0.isEnabled && $0.isValid ? $0 : nil }
        self.preset = preset
    }

    func apply(to photo: inout FilmAsset, usePreset: Bool = true) {
        guard photo.isSlide != true, !photo.isVirtualFrame, photo.trashedAt == nil else { return }
        let desired = photo.defaultOrientation(for: policy).followed(by: FrameOrientation(turns: turns, flipped: flipped))
        let change = FrameOrientation(photo.adjustments).inverse.followed(by: desired)
        photo.adjustments.applyOrientation(change)
        if usePreset, let preset {
            photo.takeLook(photo.adjustments.applyingPreset(preset.adjustments))
            if !photo.isDeveloped {
                photo.adjustments.negativeConversionMethod = .densityV1
                photo.adjustments.enableAutomaticColourResponse()
            }
            photo.markDeveloped()
            photo.isEdited = true
        }
    }
}

package struct ScanRigCatalog: Codable, Sendable {
    package static let limit = 12
    var version = 1
    package var items: [ScanRig] = []
    package var defaultID: UUID?
    var isReadable: Bool { version == 1 && items.count <= Self.limit && Set(items.map(\.id)).count == items.count }
    package var current: ScanRig? { items.first { $0.id == defaultID } }
}

package struct ScanRigPanel: Sendable {
    package let rollID: UUID?
    package var progress: ImportProgress?
}
