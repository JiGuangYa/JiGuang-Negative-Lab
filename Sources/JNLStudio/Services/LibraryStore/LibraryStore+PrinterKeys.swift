import Foundation
import JNLCore

// MARK: - Developing in fixed steps, like on the keyboard of a lab printer

package enum FineTuneControl: String, Codable, CaseIterable, Sendable {
    case exposure, contrast, tint, temperature

    /// A third of it is still a round number.
    package var step: Double {
        switch self {
        case .exposure: 0.15
        case .contrast: 0.06
        case .tint: 3
        case .temperature: 150
        }
    }

    package func stored(in adjustments: FilmAdjustments) -> Double {
        switch self {
        case .exposure: adjustments.exposure
        case .contrast: adjustments.contrast
        case .tint: adjustments.tint
        case .temperature: adjustments.temperature
        }
    }

    package var id: AdjustmentControlSpec.ID {
        switch self {
        case .exposure: .exposure
        case .contrast: .contrast
        case .tint: .tint
        case .temperature: .temperature
        }
    }
}

/// The mode, and what its last key did.
package struct PrinterKeys: Codable, Equatable, Sendable {
    package var changed: FineTuneControl?
    /// The last key found the slider at its end.
    package var isAtLimit = false
    /// Counts the keys, so that the same answer is given twice.
    package var count = 0

    package init(changed: FineTuneControl? = nil, isAtLimit: Bool = false, count: Int = 0) {
        self.changed = changed
        self.isAtLimit = isAtLimit
        self.count = count
    }
}

extension StudioCommand {
    static let fineTuning = FineTuneControl.allCases.flatMap { [Self.fineTune($0, up: true), .fineTune($0, up: false)] }
}

package extension LibraryStore {
    /// Tools, the lightbox and the test strip need the keys for themselves.
    var showsPrinterKeys: Bool {
        printer != nil && testStrip == nil && lightbox == nil && !isSpatialEditing && !isEditingFilmAperture && canFineTune
    }

    var canFineTune: Bool { canDevelopSelection && !isBatchRunning }

    func togglePrinterKeys() {
        if showsPrinterKeys { return endPrinterKeys() }
        guard canFineTune else { return }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        printer = PrinterKeys()
    }

    func endPrinterKeys() {
        printer = nil
        printerHold = nil
    }

    /// `hold` is one press of a key: all it changes is one undo step.
    func fineTune(_ control: FineTuneControl, up: Bool, fine: Bool = false, hold: UUID? = nil) {
        guard canFineTune, let adjustments = selectedAsset?.adjustments else { return }
        let spec = self.control(control.id), range = spec.sliderRange
        let old = spec.shown(control.stored(in: adjustments))
        // Thirds must add up to zero again.
        let step = control.step / (fine ? 3 : 1) * (up ? 1 : -1)
        var value = ((old + step) * 1e6).rounded() / 1e6
        value = min(range.upperBound, max(range.lowerBound, value))
        let isAtLimit = value == old
        if !isAtLimit {
            activeDragID = hold ?? UUID()
            defer { activeDragID = nil }
            spec.set(value, in: self)
        }
        if printer != nil {
            printer = PrinterKeys(changed: control, isAtLimit: isAtLimit, count: printer!.count + 1)
        } else if isAtLimit {
            statusNotice = up
                ? StudioMessage("studio.atMaximum", "“%@”已到最大", spec.title, keys: ["0": spec.titleKey])
                : StudioMessage("studio.atMinimum", "“%@”已到最小", spec.title, keys: ["0": spec.titleKey])
        } else {
            statusNotice = StudioMessage("studio.fineTuned", "%@ %@", spec.title, spec.format.display(value), keys: ["0": spec.titleKey])
        }
    }

    /// True when the key belongs to the mode.
    internal func routePrinterKey(_ key: String, fine: Bool, repeating: Bool) -> Bool {
        guard showsPrinterKeys else { return false }
        if key == "escape" {
            if !repeating { endPrinterKeys() }
            return true
        }
        guard case .fineTune(let control, let up)? = ShortcutSpec.workspace.first(where: { $0.scope == .printer && $0.key == key })?.command
        else { return false }
        let now = ContinuousClock.now
        if repeating, let hold = printerHold, hold.key == key {
            // The keyboard may repeat faster than an eye can follow.
            guard hold.last.duration(to: now) >= Self.printerRepeat else { return true }
            printerHold?.last = now
        } else {
            printerHold = (key, UUID(), now)
        }
        fineTune(control, up: up, fine: fine, hold: printerHold?.id)
        return true
    }

    nonisolated static let printerRepeat = Duration.milliseconds(90)
}
