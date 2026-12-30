import Foundation
import JNLCore

// MARK: - Developing with a key held down: wheel, drag or arrows change the value

/// What a held key changes. A tap of the same key keeps its other meaning.
package enum SpeedEditControl: String, Codable, CaseIterable, Sendable {
    case exposure, contrast, temperature, tint, blacks, whites, saturation

    package var id: AdjustmentControlSpec.ID {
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

    /// One arrow key or one notch of the wheel. Shift takes a quarter.
    package var step: Double {
        switch self {
        case .exposure: 0.05
        case .contrast, .blacks, .whites, .saturation: 0.02
        case .temperature: 50
        case .tint: 2
        }
    }

    /// The last digit the slider shows, so that the values stay round.
    fileprivate var grain: Double {
        switch self {
        case .exposure, .contrast, .blacks, .whites, .saturation: 0.01
        case .temperature: 10
        case .tint: 1
        }
    }

    fileprivate var path: WritableKeyPath<FilmAdjustments, Double> {
        switch self {
        case .exposure: \.exposure
        case .contrast: \.contrast
        case .temperature: \.temperature
        case .tint: \.tint
        case .blacks: \.blacks
        case .whites: \.whites
        case .saturation: \.saturation
        }
    }

    /// So many points of a drag, or of a trackpad, are one step.
    package static let pointsPerStep = 8.0
}

/// One hold of a key. Every photo keeps its distance to the others: all of
/// them move by the same amount from where they were.
struct SpeedEditSession {
    let control: SpeedEditControl
    /// One hold is one undo step.
    let hold: UUID
    let selection: Set<UUID>
    /// As shown, not as stored: a warmer picture has the larger number.
    let starts: [UUID: Double]
    var offset = 0.0
}

/// The key that is down, for a host that passes on its keyboard.
package struct SpeedEditHold {
    package let control: SpeedEditControl
    package let key: String
    package let id = UUID()
    let since: ContinuousClock.Instant
    var hasMoved = false
}

package extension LibraryStore {
    /// Tools, the lightbox, the test strip and the printer keys need the
    /// letters for themselves.
    var canSpeedEdit: Bool {
        canDevelopSelection && !isLibraryWriteProtected && lightbox == nil && testStrip == nil && !showsPrinterKeys
            && !isSpatialEditing && !isEditingFilmAperture
    }

    /// Moves the value of every selected photo that may change. All calls
    /// with the same `hold` are one undo step.
    func speedEdit(_ control: SpeedEditControl, by delta: Double, hold: UUID) {
        guard delta.isFinite, var session = speedEditSession(control, hold: hold) else { return }
        let range = self.control(control.id).sliderRange
        // Past the end the way back starts at once. Of several photos the
        // last one to arrive decides.
        let least = range.lowerBound - (session.starts.values.max() ?? 0)
        let most = range.upperBound - (session.starts.values.min() ?? 0)
        session.offset = min(max(most, 0), max(min(least, 0), session.offset + delta))
        speedEditSession = session
        let offset = (session.offset / control.grain).rounded() * control.grain
        apply(session) { start in
            // Photos that begin outside the range only move towards it.
            guard offset != 0 else { return start }
            let value = ((start + offset) * 1e6).rounded() / 1e6
            return min(max(range.upperBound, start), max(min(range.lowerBound, start), value))
        }
    }

    /// Back to where a new photo starts, as a double click on the slider does.
    func resetSpeedEdit(_ control: SpeedEditControl, hold: UUID) {
        // A double tap has no movement session yet. Starting one here makes
        // the reset a real, undoable edit instead of a no-op.
        guard let session = speedEditSession(control, hold: hold) else { return }
        apply(session, isReset: true) { $0 }
        // What follows in the same hold starts from here.
        speedEditSession = nil
    }

    private func speedEditSession(_ control: SpeedEditControl, hold: UUID) -> SpeedEditSession? {
        guard canSpeedEdit else { return nil }
        let selection = effectiveSelectionIDs
        if let session = speedEditSession, session.control == control, session.hold == hold,
           session.selection == selection { return session }
        let spec = self.control(control.id)
        var free = changeable(selection, orSay: true)
        // Adjustments only exist for developed positives. Keep the selection
        // intact so the next photo can join the same hold, while leaving the
        // undeveloped frames alone with the usual conversion notice.
        let developed = free.filter { asset(withID: $0)?.isDeveloped == true }
        if developed.count != free.count {
            statusNotice = StudioMessage("studio.convertFirst", "先为未显影的底片去色罩")
        }
        free = developed
        if control == .saturation, !free.isEmpty {
            free.removeAll { asset(withID: $0)?.adjustments.monochrome?.isEnabled == true }
            if free.isEmpty {
                statusNotice = StudioMessage("studio.speedEditMono", "黑白照片没有饱和度可调")
            }
        }
        guard !free.isEmpty else { return nil }
        let starts = free.compactMap { id in
            asset(withID: id).map { (id, spec.shown($0.adjustments[keyPath: control.path])) }
        }
        let session = SpeedEditSession(control: control, hold: hold, selection: selection,
                                       starts: Dictionary(uniqueKeysWithValues: starts))
        speedEditSession = session
        return session
    }

    private func apply(_ session: SpeedEditSession, isReset: Bool = false, _ value: (Double) -> Double) {
        let spec = self.control(session.control.id), path = session.control.path
        let changes = session.starts.compactMap { id, start -> (id: UUID, value: Double)? in
            guard let asset = asset(withID: id) else { return nil }
            let fresh: FilmAdjustments = asset.isSlide == true ? .neutral : FilmAdjustments()
            let target = isReset ? fresh[keyPath: path] : spec.shown(value(start))
            return asset.adjustments[keyPath: path] == target ? nil : (id, target)
        }
        guard !changes.isEmpty else { return }
        activeDragID = session.hold
        defer { activeDragID = nil }
        // A held key is one gesture even when a busy render takes longer than
        // the normal slider coalescing window.
        guard registerUndo(spec.editAction, coalescing: "speedEdit:\(session.hold.uuidString)", changing: changes.map(\.id)) else { return }
        isShowingOriginal = false
        let adoptsLevels = session.control == .blacks || session.control == .whites
        for change in changes {
            mutateAsset(change.id) {
                $0.adjustments[keyPath: path] = change.value
                if adoptsLevels { $0.adjustments.toneModel = .levelsV1 }
                $0.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }
}

// MARK: - The key itself, for the native keyboard

package extension LibraryStore {
    /// The second tap within this time puts the value back.
    nonisolated static let doubleTap = Duration.milliseconds(400)

    func speedEditControl(for key: String) -> SpeedEditControl? {
        speedEditShortcuts.first { $0.hasKey && $0.key == key }?.speedEdit
    }

    /// True when the key now waits for a movement or its release.
    func pressSpeedEdit(_ key: String, repeating: Bool = false) -> Bool {
        if let held = speedEditHold {
            // A second speed-edit letter never replaces the first one. The
            // host consumes it so its tap command cannot fire accidentally.
            return held.key == key || speedEditControl(for: key) != nil
        }
        guard !repeating, canSpeedEdit, let control = speedEditControl(for: key) else { return false }
        speedEditHold = SpeedEditHold(control: control, key: key, since: inputTime())
        guard let id = speedEditHold?.id else { return false }
        // Held a little longer it shows where the value is.
        speedEditTask?.cancel()
        speedEditReadout = nil
        speedEditTask = Task { [weak self] in
            try? await Task.sleep(for: Self.holdDuration)
            guard !Task.isCancelled, let self, self.speedEditHold?.id == id else { return }
            self.speedEditReadout = control
        }
        return true
    }

    /// A drag or trackpad in points, the wheel and arrows in steps.
    func turnSpeedEdit(bySteps steps: Double, fine: Bool = false) {
        guard let hold = speedEditHold else { return }
        noteSpeedEdit()
        speedEdit(hold.control, by: steps * hold.control.step * (fine ? 0.25 : 1), hold: hold.id)
    }

    func resetHeldSpeedEdit() {
        guard let hold = speedEditHold else { return }
        noteSpeedEdit()
        resetSpeedEdit(hold.control, hold: hold.id)
    }

    private func noteSpeedEdit() {
        speedEditHold?.hasMoved = true
        speedEditTap = nil
        speedEditReadout = speedEditHold?.control
    }

    /// True when the key was held for speed edit. A tap does what the key
    /// does otherwise; where it does nothing, two of them reset the value.
    func releaseSpeedEdit(_ key: String) -> Bool {
        guard let hold = speedEditHold else { return false }
        // A key-up for another speed-edit letter belongs to the ignored
        // second key, not to this hold.
        guard hold.key == key else { return speedEditControl(for: key) != nil }
        let now = inputTime()
        let isTap = !hold.hasMoved && hold.since.duration(to: now) < Self.holdDuration
        if isTap {
            let last = speedEditTap
            endSpeedEdit()
            if workspaceShortcuts.contains(where: { $0.scope == .workspace && $0.key == key && $0.modifiers.isEmpty }) {
                routeShortcut(key)
            } else if let last, last.key == key, last.at.duration(to: now) < Self.doubleTap {
                resetSpeedEdit(hold.control, hold: hold.id)
                speedEditReadout = hold.control
                fadeSpeedEdit()
            } else {
                speedEditTap = (key, now)
            }
        } else {
            speedEditHold = nil
            speedEditSession = nil
            fadeSpeedEdit()
        }
        return true
    }

    /// The key is released in another window then, or the photo is another.
    func endSpeedEdit() {
        speedEditTask?.cancel()
        speedEditHold = nil
        speedEditSession = nil
        speedEditReadout = nil
        speedEditTap = nil
    }

    private func fadeSpeedEdit() {
        speedEditTask?.cancel()
        speedEditTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { self?.speedEditReadout = nil }
        }
    }

    /// What stands next to the picture.
    var speedEditText: (title: String, value: String)? {
        guard let control = speedEditReadout, let adjustments = selectedAsset?.adjustments else { return nil }
        let spec = self.control(control.id)
        return (spec.title, spec.format.display(spec.shown(adjustments[keyPath: control.path])))
    }

    /// How many photos the held key changes.
    var speedEditCount: Int {
        let free = changeable(effectiveSelectionIDs)
        return free.count { id in
            guard let asset = asset(withID: id), asset.isDeveloped else { return false }
            return speedEditReadout != .saturation || asset.adjustments.monochrome?.isEnabled != true
        }
    }
}
