import JNLStudio
import SwiftUI

private func label(_ key: String, _ values: CVarArg...) -> String {
    String(format: L10n.catalogueTitle(key, fallback: key), arguments: values)
}

// jnl-feature: rig.focus
struct CopyCheckButton: View {
    @Environment(LibraryStore.self) private var store
    var tethered = false

    var body: some View {
        Button(label("rig.focus"), systemImage: "viewfinder") {
            store.openCopyCheck(tethered: tethered)
        }
    }
}

struct CopyCheckView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let check = store.copyCheck {
            let running = check.total > 0 && check.result == nil
            let summary = result(check)
            VStack(alignment: .leading, spacing: 14) {
                Text(label("rig.focus")).font(.headline)
                Text(verbatim: check.filename).lineLimit(1).truncationMode(.middle)
                Text(label("copyCheck.hint")).font(.callout).foregroundStyle(.secondary)
                Divider()
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                    ForEach(["focus", "blank"], id: \.self) { key in
                        GridRow {
                            Text(label("copyCheck." + key + "Hint")).fixedSize(horizontal: false, vertical: true)
                            Button(label("copyCheck." + key)) { store.measureCopy(blank: key == "blank") }
                                .accessibilityHint(label("copyCheck." + key + "Hint"))
                                .disabled(running)
                        }
                    }
                }
                Divider()
                if running {
                    let progress = label("copyCheck.progress", String(min(check.completed + 1, check.total)), String(check.total))
                    HStack {
                        ProgressView(value: Double(check.completed), total: Double(check.total)) {
                            Text(progress).monospacedDigit()
                        }.controlSize(.small)
                        Button(label("windows.cancel")) { store.cancelCopyCheck() }
                    }
                } else if !summary.isEmpty {
                    Text(verbatim: summary)
                        .fixedSize(horizontal: false, vertical: true)
                        .monospacedDigit()
                        .textSelection(.enabled)
                }
                HStack {
                    Spacer()
                    Button(label("windows.done")) { store.closeCopyCheck() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .buttonStyle(.glass)
            .padding(20)
            .frame(width: 548)
            .background(.ultraThinMaterial)
            .onChange(of: summary) { _, message in
                if !message.isEmpty { AccessibilityNotification.Announcement(message).post() }
            }
        }
    }

    private func result(_ check: CopyCheck) -> String {
        guard let key = check.result else { return "" }
        var details = check.locations.map { label($0) }
        if let ev = check.differenceEV { details.append(ev + " EV") }
        var lines = details.isEmpty ? [] : [details.joined(separator: " · ")]
        lines.append(label(key))
        if let count = check.compared { lines.append(label("copyCheck.compared", String(count))) }
        if check.unreadable > 0 { lines.append(label("copyCheck.skipped", String(check.unreadable))) }
        return lines.joined(separator: "\n")
    }
}
