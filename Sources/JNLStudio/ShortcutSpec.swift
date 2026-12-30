import Foundation

package struct ShortcutSpec: Sendable {
    package struct Modifiers: OptionSet, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let command = Self(rawValue: 1)
        package static let shift = Self(rawValue: 2)
        package static let option = Self(rawValue: 4)
        package static let control = Self(rawValue: 8)
    }
    package enum Scope: Sendable { 
        case menu, workspace, crop, heal
        /// While the key is held down.
        case speedEdit
        /// While the keys of a lab printer are on. Shift takes a third of the step.
        case printer
        /// While the lightbox is open, before the workspace keys.
        case lightbox
    }
    package let command: StudioCommand
    package let key: String
    package let modifiers: Modifiers
    package let scope: Scope
    /// What a held key changes. The command stands for nothing then.
    package let speedEdit: SpeedEditControl?

    init(_ command: StudioCommand, _ key: String, _ modifiers: Modifiers = [], scope: Scope = .menu,
         speedEdit: SpeedEditControl? = nil) {
        self.command = command
        self.key = key
        self.modifiers = modifiers
        self.scope = scope
        self.speedEdit = speedEdit
    }

    package static let menu: [Self] = [
        .init(.importPhotos, "i", [.command]),
        .init(.tether, "t", [.command]),
        .init(.threeLight, "g", [.command, .shift]),
        .init(.exportSelection, "e", [.command, .shift]),
        .init(.exportPrevious, "e", [.command, .shift, .option]),
        .init(.exportQueue, "j", [.command, .shift]),
        .init(.contactSheet, "p", [.command]),
        .init(.printPhotos, "p", [.command, .option]),
        .init(.copyPhotos, "c", [.command, .option]),
        .init(.copy, "c", [.command, .shift]),
        .init(.paste, "v", [.command, .shift]),
        .init(.selectivePaste, "v", [.command, .shift, .option]),
        .init(.reuse, "v", [.command, .option]),
        .init(.inspector, "i", [.command, .option]),
        .init(.filmstrip, "f", [.command, .option]),
        .init(.actualPixels, "0", [.option, .command]),
        .init(.selectAll, "a", [.command]),
        .init(.deselect, "a", [.command, .shift]),
        .init(.palette, "k", [.command]),
        .init(.search, "f", [.command]),
        .init(.filterRolls, "r", [.command, .option]),
        .init(.reveal, "r", [.command, .shift]),
        .init(.trash, "delete", [.command]),
        .init(.convert, "n", [.command]),
        .init(.neutralBalance, "w", [.command, .control]),
        .init(.addMask, "m", [.command, .control]),
        .init(.finishEditing, "escape", []),
        .init(.savePreset, "s", [.command, .shift]),
        .init(.saveSnapshot, "s", [.command]),
        .init(.virtualCopy, "'", [.command]),
        .init(.arrange(.earlier), "left", [.command, .option]),
        .init(.arrange(.later), "right", [.command, .option]),
        .init(.batch, "n", [.command, .shift]),
        .init(.cancelBatch, ".", [.command]),
        .init(.compare, "\\", [.command]),
        .init(.rotateLeft, "[", [.command]),
        .init(.rotateRight, "]", [.command]),
        .init(.level, "l", [.command, .option]),
        .init(.autoLevel, "l", [.command]),
        .init(.levelRoll, "l", [.command, .shift]),
        .init(.fitFrame, "f", [.command, .shift]),
        .init(.shortcuts, "/", [.command]),
        .init(.histogram, "h", [.command, .shift]),
        .init(.consistency, "k", [.command, .shift]),
        .init(.secondDisplay, "d", [.command, .shift]),
        .init(.undo, "z", [.command]),
        .init(.redo, "z", [.command, .shift]),
        .init(.sidebar, "s", [.command, .control]),
        .init(.settings, ",", [.command]),
    ] + StudioCommand.fineTuning.map { .init($0, "") }

    package static let workspace: [Self] = {
        // The keys of an open tool come before the ones for browsing.
        var keys: [Self] = LibraryStore.cropNudges.map { command in
            guard case .nudgeCrop(let dx, let dy) = command else { preconditionFailure() }
            let key = dx < 0 ? "left" : dx > 0 ? "right" : dy < 0 ? "up" : "down"
            return .init(command, key, abs(dx + dy) > 1 ? .shift : [], scope: .crop)
        }
        keys += [
            .init(.cancelCrop, "escape", scope: .crop),
            .init(.previousRow, "up", scope: .workspace), .init(.nextRow, "down", scope: .workspace),
            .init(.previousRow, "up", .shift, scope: .workspace), .init(.nextRow, "down", .shift, scope: .workspace),
            .init(.previous, "left", scope: .workspace), .init(.next, "right", scope: .workspace),
            .init(.previous, "left", .shift, scope: .workspace), .init(.next, "right", .shift, scope: .workspace),
            .init(.first, "home", scope: .workspace), .init(.last, "end", scope: .workspace),
            .init(.first, "home", .shift, scope: .workspace), .init(.last, "end", .shift, scope: .workspace),
            .init(.favorite, ".", scope: .workspace), .init(.favorite, "p", scope: .workspace),
            .init(.compare, "\\", scope: .workspace), .init(.zoom, "z", scope: .workspace),
            .init(.clipping, "j", scope: .workspace), .init(.densitometer, "d", scope: .workspace),
            .init(.castView, "g", scope: .workspace),
            .init(.compareWipe, "y", scope: .workspace),
            .init(.compareSideBySide, "c", scope: .workspace), .init(.lightbox, "f", scope: .workspace),
            .init(.crop, "r", scope: .workspace), .init(.heal, "q", scope: .workspace),
            .init(.reuse, "v", scope: .workspace), .init(.printerKeys, "k", scope: .workspace),
            .init(.testStrip, "t", scope: .workspace), .init(.photoOnly, "h", scope: .workspace),
            .init(.cropOrientation, "x", scope: .crop), .init(.cropGuide(nil), "o", scope: .crop), .init(.finishEditing, "return", scope: .crop),
            .init(.brushSmaller, "[", scope: .heal), .init(.brushLarger, "]", scope: .heal),
            .init(.removeSpot, "delete", scope: .heal), .init(.trash, "delete", scope: .workspace)
        ]
        keys += StudioOptions.ratings.map { .init(.rate($0), String($0), scope: .workspace) }
        for label in StudioOptions.colorLabels {
            if let digit = label.keyboardDigit {
                keys.append(.init(.label(label), String(digit), scope: .workspace))
            }
        }
        // The left hand alone reaches everything next to the ratings, and a
        // presenter's remote sends the page keys.
        keys += [
            .init(.previous, "a", scope: .lightbox), .init(.next, "d", scope: .lightbox),
            .init(.previous, "up", scope: .lightbox), .init(.next, "down", scope: .lightbox),
            .init(.previous, "pageup", scope: .lightbox), .init(.next, "pagedown", scope: .lightbox),
            .init(.favorite, "w", scope: .lightbox), .init(.slideshow, "s", scope: .lightbox),
            .init(.lightboxBackdrop, "b", scope: .lightbox), .init(.lightboxDetails, "i", scope: .lightbox),
            .init(.loupeScale, "z", scope: .lightbox), .init(.lightbox, "escape", scope: .lightbox),
        ]
        // Pairs above each other: up is more, down is less.
        keys += zip(StudioCommand.fineTuning, ["q", "a", "w", "s", "e", "d", "r", "f"]).map { .init($0, $1, scope: .printer) }
        return keys
    }()

    /// Held down, not pressed: a tap keeps the meaning of the letter, so
    /// these may share one with a command. The defaults are free letters.
    package static let speedEdit: [Self] = [
        hold(.exposure, "e"), hold(.contrast, "x"), hold(.temperature, "m"), hold(.tint, "n"),
        hold(.blacks, "b"), hold(.whites, "w"), hold(.saturation, "s"),
    ]

    private static func hold(_ control: SpeedEditControl, _ key: String) -> Self {
        .init(.finishEditing, key, scope: .speedEdit, speedEdit: control)
    }
}

package extension AssetSelectionMode {
    static func resolve(shift: Bool, command: Bool) -> Self {
        if shift { return .range }
        return command ? .toggle : .single
    }
}

/// A release belongs to the view the key actually changed.
struct OriginalHold {
    enum View: Equatable {
        case photo(Bool)
        case lightbox(Bool)
        case comparison(PreviewComparison)
    }
    let key: String
    let since: ContinuousClock.Instant
    let view: View
}

package extension LibraryStore {
    private var originalKeyView: OriginalHold.View? {
        if let lightbox { return .lightbox(lightbox.showsOriginal) }
        if isComparing, let comparison { return .comparison(comparison) }
        guard !isSpatialEditing, !isEditingFilmAperture, testStrip == nil else { return nil }
        return .photo(isShowingOriginal)
    }

    /// A second tap can leave the original, and a hold can return to either side.
    internal var canInterruptOriginal: Bool {
        guard canDevelopSelection, let view = originalKeyView else { return false }
        return view == .photo(true) || originalHold?.view == view
    }

    private func pressOriginal(_ key: String) -> Bool {
        originalHold = nil
        let before = originalKeyView, since = inputTime()
        let handled = perform(.compare, source: .keyboard)
        // A refusal with a message also consumes the key.
        if let shown = originalKeyView, shown != before {
            originalHold = OriginalHold(key: key, since: since, view: shown)
        }
        return handled
    }

    /// The key may have gone up in another window.
    func dropOriginalHold() {
        defer { originalHold = nil }
        guard let hold = originalHold, hold.view == originalKeyView else { return }
        perform(.compare, source: .keyboard)
    }

    /// Return true only for events the host should consume, including repeats
    /// of a destructive action. Text fields and native slider arrows win.
    @discardableResult
    func routeShortcut(_ key: String, modifiers: ShortcutSpec.Modifiers = [], repeating: Bool = false,
                       editingText: Bool = false, adjustable: Bool = false, sheet: Bool = false) -> Bool {
        guard !editingText, !sheet, modifiers.isEmpty || modifiers == .shift else { return false }
        if lightbox != nil { return routeLightboxKey(key, repeating: repeating) }
        if routeTestStripKey(key, repeating: repeating, adjustable: adjustable) { return true }
        if routePrinterKey(key, fine: modifiers == .shift, repeating: repeating) { return true }
        if spatialEditingMode == .greyPair, modifiers.isEmpty, key == "escape" || key == "return" {
            if !repeating { key == "escape" ? discardGreyPair() : finishSpatialEditing() }
            return true
        }
        if spatialEditingMode == .fade, modifiers.isEmpty, key == "escape" || key == "return" {
            if !repeating { key == "escape" ? discardFade() : finishSpatialEditing() }
            return true
        }
        if spatialEditingMode == .greyPair, greyPair?.points.isEmpty == false, !adjustable, modifiers.isEmpty || modifiers == .shift,
           let way = ["left": (-1.0, 0.0), "right": (1, 0), "up": (0, -1), "down": (0, 1)][key] {
            let step = modifiers == .shift ? 0.01 : 0.002
            nudgeGreyPoint(dx: way.0 * step, dy: way.1 * step)
            return true
        }
        // Whatever is open ends first.
        if key == "escape", modifiers.isEmpty, isPhotoOnly, !canPerform(.finishEditing) {
            if !repeating { togglePhotoOnly() }
            return true
        }
        if adjustable && ["left", "right", "up", "down"].contains(key) { return false }
        if let range = focusedColorWheel, ["left", "right", "up", "down", "space"].contains(key) {
            guard control(.colorWheel).isEnabled(in: self),
                  var grade = selectedAsset?.adjustments.resolvedColorGrading[range] else { return true }
            activeColorGradeRange = range
            if key == "space" { return true }
            if key == "left" || key == "right" { grade.hueDegrees += key == "left" ? -1 : 1 }
            else { grade.amount = control(.gradeAmount).stepped(grade.amount, by: key == "up" ? 1 : -1) }
            setColorGrade(grade, range: range)
            return true
        }
        if spatialEditingMode == .colorChecker || spatialEditingMode == .radialMask,
           let handle = focusedCanvasHandle,
           let spec = workspaceShortcuts.first(where: { $0.scope == .crop && $0.key == key && $0.modifiers == modifiers }),
           case .nudgeCrop(let dx, let dy) = spec.command {
            nudgeCanvas(handle, dx: dx, dy: dy)
            return true
        }
        if key == "delete" {
            if repeating { return true }
            if spatialEditingMode == .healSpots {
                if modifiers.isEmpty { perform(.removeSpot, source: .keyboard) }
                return true
            }
            guard !isSpatialEditing, !isEditingFilmAperture else { return false }
        }
        if key == "space", modifiers.isEmpty {
            guard previewImage != nil else { return false }
            isHandHeld = true
            return true
        }
        guard let spec = workspaceShortcuts.first(where: { spec in
            guard spec.key == key, spec.modifiers == modifiers else { return false }
            switch spec.scope {
            case .crop: return spatialEditingMode == .crop
            case .heal: return spatialEditingMode == .healSpots
            case .workspace: return true
            case .menu, .lightbox, .printer, .speedEdit: return false
            }
        }) else { return false }
        switch spec.command {
        case .rate, .label, .favorite:
            if !repeating, !canPerform(spec.command, source: .keyboard) { return perform(spec.command, source: .keyboard) }
            return repeating || mark(with: [spec.command])
        // Browsing, nudging and the brush size run on while the key is down.
        // Anything else would flicker between two states.
        case .previous, .next, .previousRow, .nextRow, .nudgeCrop, .brushSmaller, .brushLarger: break
        case _ where repeating: return true
        case .compare: return pressOriginal(key)
        case .castView: holdCastView(key)
        default: break
        }
        return perform(spec.command, source: .keyboard, extending: modifiers == .shift)
    }

    /// Longer than a tap: the key was held down to look.
    nonisolated static let holdDuration = Duration.milliseconds(350)

    /// Space gives the tool back. The original, when its key was held rather
    /// than tapped, shows only while the key is down.
    @discardableResult
    func routeShortcutRelease(_ key: String) -> Bool {
        if printerHold?.key == key { printerHold = nil }
        if releaseCastView(key) { return true }
        if let hold = originalHold, hold.key == key {
            if hold.since.duration(to: inputTime()) >= Self.holdDuration { dropOriginalHold() }
            else { originalHold = nil }
            return true
        }
        guard key == "space" else { return false }
        defer { isHandHeld = false }
        return isHandHeld
    }

    /// Keys of the hidden workspace are swallowed, so nothing happens out of
    /// sight and the lightbox does not end by accident.
    private func routeLightboxKey(_ key: String, repeating: Bool) -> Bool {
        // Without a loupe, its key zooms as it does in the workspace.
        let keys = workspaceShortcuts.filter { $0.key == key && !(lightbox?.isSurvey == true && $0.command == .loupeScale) }
        guard let command = (keys.first { $0.scope == .lightbox } ?? keys.first { $0.scope == .workspace })?.command
        else { return !keys.isEmpty }
        switch command {
        case .previous, .next: perform(command, source: .keyboard)
        case _ where repeating || !staysInLightbox(command): break
        case .compare: _ = pressOriginal(key)
        case .rate, .label, .favorite: mark(with: [command])
        default: perform(command, source: .keyboard)
        }
        return true
    }
}

package extension ShortcutSpec {
    /// With the glyphs of macOS.
    var display: String {
        guard hasKey else { return L10n.catalogueTitle("shortcut.none", fallback: "未设置") }
        var value = ""
        if modifiers.contains(.control) { value += "⌃" }
        if modifiers.contains(.option) { value += "⌥" }
        if modifiers.contains(.shift) { value += "⇧" }
        if modifiers.contains(.command) { value += "⌘" }
        let glyphs = ["left": "←", "right": "→", "up": "↑", "down": "↓", "return": "↩", "delete": "⌫", "escape": "⎋",
                      "home": "Home", "end": "End", "pageup": "Page Up", "pagedown": "Page Down"]
        return value + (glyphs[key] ?? key.uppercased())
    }
}
