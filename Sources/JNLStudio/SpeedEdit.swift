import Observation
import Foundation
import JNLCore

/// A control that can be adjusted directly over the preview. The keyboard
/// binding only becomes an edit after movement, so a tap keeps its ordinary
/// shortcut meaning.
package enum SpeedEditControl: String, Codable, CaseIterable, Sendable {
    case exposure, contrast, temperature, tint, blacks, whites, saturation

    package var adjustmentID: AdjustmentControlSpec.ID {
        switch self {
        case .exposure: .exposure
        case .contrast: .contrast
        case .temperature: .temperature
        case .tint: .tint
        case .blacks: .blacks
        case .whites: .whites
        case .saturation: .saturation
        }
    }

    /// The amount changed by one horizontal screen point.
    package var dragStep: Double {
        switch self {
        case .exposure: 0.005
        case .contrast, .blacks, .whites, .saturation: 0.0025
        case .temperature: 5
        case .tint: 0.5
        }
    }

    /// Arrow-key movement while the binding is held.
    package var arrowStep: Double {
        switch self {
        case .exposure: 0.05
        case .contrast, .blacks, .whites, .saturation: 0.025
        case .temperature: 50
        case .tint: 5
        }
    }
}

extension AdjustmentControlSpec.ID {
    /// The seven global controls exposed by speed edit.
    fileprivate var speedEditControl: SpeedEditControl? {
        switch self {
        case .exposure: .exposure
        case .contrast: .contrast
        case .temperature: .temperature
        case .tint: .tint
        case .blacks: .blacks
        case .whites: .whites
        case .saturation: .saturation
        default: nil
        }
    }
}

package struct SpeedEditReadout: Equatable, Sendable {
    package let control: SpeedEditControl
    package let value: Double
    package let point: NormalizedPoint?

    package init(control: SpeedEditControl, value: Double, point: NormalizedPoint? = nil) {
        self.control = control
        self.value = value
        self.point = point
    }
}

package struct SpeedEditSession: Sendable {
    package let control: SpeedEditControl
    package let group: UUID
    package let starts: [UUID: Double]

    package init(control: SpeedEditControl, group: UUID, starts: [UUID: Double]) {
        self.control = control
        self.group = group
        self.starts = starts
    }
}

package extension LibraryStore {
    /// The binding currently held by a native host. It is intentionally not
    /// persisted and ends when the key or pointer is released.
    @ObservationIgnored var speedEditSession: SpeedEditSession?
    @ObservationIgnored var speedEditPending: (control: SpeedEditControl, key: String)?
    package var speedEditReadout: SpeedEditReadout?

    package var speedEditControlHeld: SpeedEditControl? { speedEditSession?.control }

    package var speedEditPendingControl: SpeedEditControl? { speedEditPending?.control }

    package func beginSpeedEditHold(_ control: SpeedEditControl, key: String) {
        guard canDevelopSelection else { return }
        speedEditPending = (control, key)
    }

    package func beginSpeedEdit(_ control: SpeedEditControl, point: NormalizedPoint? = nil) -> UUID? {
        guard canDevelopSelection, !isSpatialEditing, !isEditingFilmAperture else { return nil }
        let ids = changeable(effectiveSelectionIDs, orSay: true)
        guard !ids.isEmpty else { return nil }
        let starts = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            asset(withID: id).map { (id, speedEditValue(control, in: $0)) }
        })
        guard !starts.isEmpty else { return nil }
        let group = UUID()
        speedEditSession = SpeedEditSession(control: control, group: group, starts: starts)
        speedEditReadout = SpeedEditReadout(control: control, value: starts[selectedAssetID ?? ids[0]] ?? 0, point: point)
        return group
    }

    /// Applies an offset from the values at the beginning of the hold to every
    /// editable selected photo. One held gesture shares one undo step.
    @discardableResult
    package func speedEdit(_ control: SpeedEditControl, offset: Double, group: UUID? = nil,
                           reset: Bool = false, point: NormalizedPoint? = nil) -> Bool {
        let session: SpeedEditSession
        if let current = speedEditSession, current.control == control {
            session = current
        } else if let newGroup = beginSpeedEdit(control, point: point), let current = speedEditSession {
            session = current
            if group != nil, group != newGroup { /* the shared host owns the gesture id */ }
        } else { return false }
        let changed = session.starts.compactMap { id, start -> (UUID, Double)? in
            guard let asset = asset(withID: id) else { return nil }
            let value = reset ? speedEditDefault(control, for: asset) : start + offset
            let spec = control.adjustmentID
            let clamped = min(spec.sliderRange.upperBound, max(spec.sliderRange.lowerBound, value))
            guard abs(speedEditValue(control, in: asset) - clamped) > 0.000_000_5 else { return nil }
            return (id, clamped)
        }
        guard !changed.isEmpty,
              registerUndo(speedEditTitle(control), coalescing: "speedEdit.\(control.rawValue)", changing: changed.map(\.0)) else {
            speedEditReadout = speedEditReadout.map { SpeedEditReadout(control: control, value: $0.value, point: point ?? $0.point) }
            return false
        }
        isShowingOriginal = false
        for (id, value) in changed {
            mutateAsset(id) { asset in
                setSpeedEditValue(control, value: value, in: &asset)
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
        let selected = selectedAssetID.flatMap { asset(withID: $0) }.map { speedEditValue(control, in: $0) } ?? changed[0].1
        speedEditReadout = SpeedEditReadout(control: control, value: selected, point: point ?? speedEditReadout?.point)
        return true
    }

    package func endSpeedEdit() {
        speedEditSession = nil
        speedEditReadout = nil
    }

    package func endSpeedEditHold() {
        speedEditPending = nil
        endSpeedEdit()
    }

    package func speedEditValue(_ control: SpeedEditControl, in asset: FilmAsset) -> Double {
        switch control {
        case .exposure: asset.adjustments.exposure
        case .contrast: asset.adjustments.contrast
        case .temperature: asset.adjustments.temperature
        case .tint: asset.adjustments.tint
        case .blacks: asset.adjustments.blacks
        case .whites: asset.adjustments.whites
        case .saturation: asset.adjustments.saturation
        }
    }

    private func speedEditDefault(_ control: SpeedEditControl, for asset: FilmAsset) -> Double {
        speedEditValue(control, in: asset.startingAdjustments)
    }

    private func speedEditValue(_ control: SpeedEditControl, in adjustments: FilmAdjustments) -> Double {
        switch control {
        case .exposure: adjustments.exposure
        case .contrast: adjustments.contrast
        case .temperature: adjustments.temperature
        case .tint: adjustments.tint
        case .blacks: adjustments.blacks
        case .whites: adjustments.whites
        case .saturation: adjustments.saturation
        }
    }

    private func setSpeedEditValue(_ control: SpeedEditControl, value: Double, in asset: inout FilmAsset) {
        switch control {
        case .exposure: asset.adjustments.exposure = value
        case .contrast: asset.adjustments.contrast = value
        case .temperature: asset.adjustments.temperature = value
        case .tint: asset.adjustments.tint = value
        case .blacks: asset.adjustments.blacks = value
        case .whites: asset.adjustments.whites = value
        case .saturation: asset.adjustments.saturation = value
        }
        if control == .blacks || control == .whites { asset.adjustments.toneModel = .levelsV1 }
    }

    private func speedEditTitle(_ control: SpeedEditControl) -> String {
        switch control {
        case .exposure: "曝光"
        case .contrast: "对比度"
        case .temperature: "色温"
        case .tint: "色调"
        case .blacks: "黑色色阶"
        case .whites: "白色色阶"
        case .saturation: "饱和度"
        }
    }
}
