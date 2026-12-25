import Accessibility
import JNLStudio
import SwiftUI

/// Which key does what, and where the sliders are now. The keys can also be
/// clicked; Shift takes a third of the step there as well.
struct PrinterKeysLegend: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(store.title(for: .printerKeys)).font(.system(size: 11, weight: .semibold))
                Spacer(minLength: 12)
                // jnl-feature: edit.printer-keys
                Button { store.endPrinterKeys() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(store.title(for: .finishEditing) + "（Esc）")
                    .accessibilityLabel(store.title(for: .finishEditing))
            }
            Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 4) {
                ForEach(FineTuneControl.allCases, id: \.self) { control in
                    GridRow {
                        key(control, up: true)
                        key(control, up: false)
                        value(of: control).gridColumnAlignment(.trailing)
                    }
                }
            }
            Text(L10n.catalogueTitle("windows.printer.third", fallback: "⇧ 三分之一步"))
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(store.title(for: .printerKeys))
        .onChange(of: store.printer) { _, printer in
            guard let control = printer?.changed else { return }
            AccessibilityNotification.Announcement(announcement(control, printer?.isAtLimit == true)).post()
        }
    }

    // jnl-feature: edit.fine-tune
    private func key(_ control: FineTuneControl, up: Bool) -> some View {
        let command = StudioCommand.fineTune(control, up: up)
        let letter = ShortcutSpec.workspace.first { $0.scope == .printer && $0.command == command }?.key.uppercased() ?? ""
        return Button {
            store.fineTune(control, up: up, fine: NSEvent.modifierFlags.contains(.shift))
        } label: {
            HStack(spacing: 5) {
                Text(letter)
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .frame(width: 18, height: 18)
                    .background(.primary.opacity(0.12), in: .rect(cornerRadius: 5))
                Text(store.title(for: command)).font(.system(size: 11))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(store.title(for: command))
        .accessibilityHint(letter)
    }

    private func text(_ control: FineTuneControl) -> String {
        guard let adjustments = store.selectedAsset?.adjustments else { return "" }
        let value = switch control {
        case .exposure: adjustments.exposure
        case .contrast: adjustments.contrast
        case .tint: adjustments.tint
        case .temperature: adjustments.temperature
        }
        return store.control(control.id).format.display(value)
    }

    private func value(of control: FineTuneControl) -> some View {
        let changed = store.printer?.changed == control
        let atLimit = changed && store.printer?.isAtLimit == true
        return HStack(spacing: 4) {
            if atLimit {
                Text(L10n.catalogueTitle("windows.printer.limit", fallback: "到头了")).font(.system(size: 10))
            }
            Text(text(control)).font(.system(size: 11.5, weight: changed ? .bold : .regular)).monospacedDigit()
        }
        .foregroundStyle(atLimit ? AnyShapeStyle(.orange) : changed ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .frame(minWidth: 84, alignment: .trailing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(store.control(control.id).title)
        .accessibilityValue(text(control))
    }

    private func announcement(_ control: FineTuneControl, _ isAtLimit: Bool) -> String {
        store.control(control.id).title + " " + text(control)
            + (isAtLimit ? " " + L10n.catalogueTitle("windows.printer.limit", fallback: "到头了") : "")
    }
}
