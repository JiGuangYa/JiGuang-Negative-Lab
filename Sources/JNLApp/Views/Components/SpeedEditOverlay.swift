import Accessibility
import AppKit
import JNLStudio
import SwiftUI

/// The value of a held key, large and calm above the lower edge of the photo.
struct SpeedEditReadout: View {
    let title: String
    let value: String
    let count: Int

    var body: some View {
        // jnl-feature: edit.speed-edit
        VStack(spacing: 1) {
            Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.identity)
            if count > 1 {
                Text(L10n.catalogueTitle("windows.speedEdit.count", fallback: "%@ 张").replacingOccurrences(of: "%@", with: "\(count)"))
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 10)
        .frame(minWidth: 140)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
        .padding(.bottom, 76)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .onChange(of: value) { _, value in
            AccessibilityNotification.Announcement(title + " " + value).post()
        }
    }
}

/// While a key is held down, the wheel and a drag anywhere on the photo belong
/// to its value. A monitor sees them before the photo, its tools and buttons.
struct SpeedEditPointer: NSViewRepresentable {
    let store: LibraryStore

    func makeNSView(context: Context) -> PointerView {
        let view = PointerView()
        view.store = store
        return view
    }

    func updateNSView(_ view: PointerView, context: Context) { view.store = store }

    static func dismantleNSView(_ view: PointerView, coordinator: ()) { view.stop() }

    final class PointerView: NSView {
        var store: LibraryStore?
        private var monitor: Any?
        /// The button went down on the photo with a key held.
        private var dragged: NSPoint?
        /// A trackpad goes on by itself after the fingers and the key are up.
        private var ownsMomentum = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(
                matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged, .leftMouseUp]
            ) { [weak self] event in
                nonisolated(unsafe) let event = event
                return MainActor.assumeIsolated { self?.takes(event) == true } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            dragged = nil
        }

        private func takes(_ event: NSEvent) -> Bool {
            guard let store, let window, event.window === window else { return false }
            let isFine = event.modifierFlags.contains(.shift)
            switch event.type {
            // The rest of a drag stays here after the key is up, or the photo
            // would get a release without a press.
            case .leftMouseDragged where dragged != nil:
                // Up and to the right is more.
                let from = dragged!, to = event.locationInWindow
                dragged = to
                store.turnSpeedEdit(bySteps: Double(to.x - from.x + to.y - from.y) / SpeedEditControl.pointsPerStep, fine: isFine)
                return true
            case .leftMouseUp where dragged != nil:
                dragged = nil
                return true
            case .scrollWheel where !event.momentumPhase.isEmpty:
                return ownsMomentum
            default: break
            }
            if event.type == .scrollWheel { ownsMomentum = false }
            guard store.speedEditHold != nil, window.attachedSheet == nil,
                  bounds.contains(convert(event.locationInWindow, from: nil)) else { return false }
            switch event.type {
            case .leftMouseDown:
                dragged = event.locationInWindow
                if event.clickCount == 2 { store.resetHeldSpeedEdit() }
                return true
            case .scrollWheel:
                // Shift turns a mouse wheel sideways.
                ownsMomentum = event.hasPreciseScrollingDeltas
                let delta = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
                guard delta != 0 else { return true }
                // Natural scrolling must not turn the value round.
                let up = Double(event.isDirectionInvertedFromDevice ? -delta : delta)
                store.turnSpeedEdit(bySteps: event.hasPreciseScrollingDeltas ? up / SpeedEditControl.pointsPerStep
                                        : up > 0 ? max(1, up.rounded()) : min(-1, up.rounded()), fine: isFine)
                return true
            default: return false
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
