import JNLStudio
import SwiftUI

// jnl-feature: settings.library-check
struct LibraryCheckSettings: View {
    @Environment(LibraryStore.self) private var store
    @State private var folder: UUID?
    @State private var full = false
    @State private var preview: LibraryCheckChange?
    @State private var filter = ""

    private func label(_ key: String) -> String { safetyText("check." + key, key) }

    var body: some View {
        let report = store.libraryCheck
        let busy = report?.phase == .checking || report?.phase == .saving
        Section(safetyText("settings.library-check", "图库检查")) {
            Text(label("help")).font(.caption).foregroundStyle(.secondary)
            Picker(label("scope"), selection: $folder) {
                Text(label("none")).tag(nil as UUID?)
                ForEach(store.activeRolls) { roll in
                    Text(roll.name).tag(Optional(roll.id))
                }
            }
            .disabled(busy || preview != nil)
            Toggle(label("full"), isOn: $full).disabled(busy || preview != nil)
            Text(label("hint")).font(.caption).foregroundStyle(.secondary)
            if busy, let report {
                HStack {
                    let title = label(report.phase.rawValue)
                    if report.total > 0 {
                        ProgressView(title, value: Double(report.completed), total: Double(report.total))
                            .accessibilityValue("\(report.completed) / \(report.total)")
                    } else { ProgressView(title).controlSize(.small) }
                    Spacer()
                    Button(L10n.text("取消")) { store.cancelLibraryCheck() }
                }
            } else if preview == nil {
                HStack {
                    Button(label(report == nil ? "start" : "retry")) {
                        filter = ""
                        store.startLibraryCheck(rollID: store.activeRoll(folder)?.id, checksums: full)
                    }
                    if report != nil {
                        Button(label("close")) { store.closeLibraryCheck() }
                    }
                }
            }
            if let report, !busy {
                Text(label(report.phase.rawValue)).bold()
                if report.phase == .ready { results(report) }
                if let backup = report.backup {
                    Text(label("restore")).font(.caption)
                    Text(backup).textSelection(.enabled).font(.caption.monospaced())
                }
            }
        }
        .onChange(of: report?.id) { preview = nil; filter = "" }
        .onChange(of: report?.phase) { if report?.phase != .ready { preview = nil } }
    }

    @ViewBuilder private func results(_ report: LibraryCheckReport) -> some View {
        let groups = Dictionary(grouping: report.items, by: { $0.kind.rawValue })
        let rows = preview.map { change in report.items.filter { $0.change == change } } ?? groups[filter] ?? report.items
        if let preview {
            Text("\(label(preview.rawValue)) · \(rows.count)").bold()
            Text(label("consent")).font(.caption)
        } else {
            Text(label(report.blocked ? "blocked" : "guidance")).font(.caption)
            Picker(label("all"), selection: $filter) {
                Text("\(label("all")) · \(report.items.count)").tag("")
                ForEach(groups.keys.sorted(), id: \.self) { key in
                    Text("\(label(key)) · \(groups[key]?.count ?? 0)").tag(key)
                }
            }
        }
        if !rows.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(rows.indices, id: \.self) { index in
                        let item = rows[index]
                        VStack(alignment: .leading, spacing: 3) {
                            Text([item.roll, label(item.kind.rawValue)].compactMap { $0 }.joined(separator: " · ")).bold()
                            Text(item.path).foregroundStyle(.secondary)
                            if let value = item.value { Text(value).monospaced() }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
            }
            .font(.caption).frame(height: 148)
            .id((preview?.rawValue ?? "") + filter)
            .accessibilityLabel(label("all"))
        }
        if let change = preview {
            HStack {
                Button(label("apply")) {
                    preview = nil
                    store.applyLibraryCheck(report.id, change: change)
                }
                Button(L10n.text("取消")) { preview = nil }
            }
        } else if !report.blocked {
            ForEach(LibraryCheckChange.allCases, id: \.self) { change in
                let count = report.items.count { $0.change == change }
                if count > 0 {
                    Button("\(label("review")) · \(label(change.rawValue)) (\(count))") { preview = change }
                }
            }
        }
    }
}
