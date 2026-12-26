import Foundation
import JNLStudio
import SwiftUI

// jnl-feature: rig.setup
struct ScanRigView: View {
    @Environment(LibraryStore.self) private var store
    @State private var name = ""
    @State private var preset: UUID?
    @State private var selected: UUID?
    @State private var deleting = false

    private func text(_ key: String, _ value: String = "") -> String {
        L10n.catalogueTitle(key, fallback: key).replacingOccurrences(of: "%@", with: value)
    }

    private var current: ScanRig? {
        let items = store.scanRigs.items
        return items.first { $0.id == selected } ?? store.scanRigs.current ?? items.last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text("rig.title")).font(.headline)
            if let progress = store.scanRigPanel?.progress {
                ProgressView(text("rig.check"), value: progress.fractionCompleted)
                Text(progress.filename).lineLimit(1)
            } else {
                Form {
                    if let rig = current {
                        Section {
                            Picker(text("rig.new"), selection: Binding(
                                get: { store.scanRigs.defaultID }, set: store.chooseScanRig
                            )) {
                                Text(text("rig.none")).tag(nil as UUID?)
                                ForEach(store.scanRigs.items) { item in Text(item.name).tag(Optional(item.id)) }
                            }.disabled(!store.canManageRigs)
                        }
                        Section {
                            Picker(text("rig.selected"), selection: Binding(get: { rig.id }, set: { selected = $0 })) {
                                ForEach(store.scanRigs.items) { item in Text(item.name).tag(item.id) }
                            }
                            if let target = store.rigTarget { Text(text("rig.changed", target.name)) }
                            Text([text("rig.raw", rig.policy.title), text("rig.rotation", String(rig.turns * 90)),
                                  text(rig.flipped ? "rig.flip" : "rig.normal")].joined(separator: " · "))
                            if let preset = rig.preset { LabeledContent(text("rig.preset"), value: L10n.text(preset.name)) }
                            if let flat = rig.profile {
                                Text(text("rig.flat", flat.sourceFilename)).lineLimit(1)
                                Text(text("rig.saved", flat.createdAt.formatted(date: .abbreviated, time: .omitted)))
                                Text(text("rig.caution")).font(.caption).foregroundStyle(.secondary)
                            }
                            if store.rigTarget != nil && !store.canApplyRig && store.canManageRigs {
                                Text(text("rig.busy")).foregroundStyle(.secondary)
                            }
                            HStack {
                                Button(text("rig.delete"), role: .destructive) { deleting = true }
                                    .disabled(!store.canManageRigs)
                                    .confirmationDialog(text("rig.delete"), isPresented: $deleting) {
                                        Button(text("rig.delete"), role: .destructive) { store.deleteScanRig(rig.id) }
                                    } message: { Text(text("rig.remove")) }
                                Spacer()
                                Button(text("rig.apply")) { store.applyScanRig(rig.id) }
                                    .disabled(!store.canApplyRig)
                            }
                        }
                    }
                    Section {
                        if store.canSaveRig {
                            TextField(text("rig.name"), text: $name)
                            Picker(text("rig.preset"), selection: $preset) {
                                Text(text("rig.none")).tag(nil as UUID?)
                                ForEach(store.allDevelopmentPresets) { item in Text(item.name).tag(Optional(item.id)) }
                            }
                            Text(text("rig.hint")).font(.caption).foregroundStyle(.secondary)
                            Button(text("rig.save")) {
                                store.saveScanRig(name: name, presetID: preset)
                                selected = store.scanRigs.items.last?.id
                                name = ""
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        } else {
                            Text(text(!store.canManageRigs ? "windows.studio.locked"
                                      : store.scanRigs.items.count >= ScanRigCatalog.limit ? "rig.limit" : "rig.require"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .formStyle(.grouped)
                .frame(height: current == nil ? 226 : 490)
            }
            HStack {
                Spacer()
                Button(text(store.scanRigPanel?.progress == nil ? "windows.done" : "windows.cancel")) {
                    store.closeScanRigs()
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(.glass)
            }
        }
        .padding(20)
        .frame(width: 544)
        .background(.ultraThinMaterial)
    }
}
