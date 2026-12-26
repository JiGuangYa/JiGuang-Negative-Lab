import SwiftUI
import JNLCore
import JNLStudio

/// How the film was developed and where its negatives are kept. Folded until
/// there is something to show.
// jnl-feature: inspector.info.processing
struct ProcessingSection: View {
    @Environment(LibraryStore.self) private var store
    let roll: FilmRoll
    @State private var isOpen: Bool?

    var body: some View {
        DisclosureGroup(isExpanded: Binding(get: { isOpen ?? (roll.processing != nil) }, set: { isOpen = $0 })) {
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 8) {
                    input(.sleeve)
                    input(.date)
                }
                HStack(spacing: 8) {
                    input(.process)
                    input(.developer)
                }
                HStack(spacing: 8) {
                    input(.time)
                    input(.temperature)
                    input(.push)
                }
                input(.lab)
                let source = store.processingSource(for: roll.id)
                // jnl-feature: inspector.info.repeat-processing
                Button(L10n.catalogueTitle("windows.inspector.info.repeat-processing", fallback: "沿用上一卷"),
                       systemImage: "arrow.down.doc") {
                    isOpen = true
                    store.repeatProcessing(for: roll.id)
                }
                .textControlSize(.small)
                .disabled(source == nil)
                .help(source.map {
                    L10n.catalogueTitle("processing.repeatHelp", fallback: "用“%@”的冲洗记录补上空着的项目，底片编号除外")
                        .replacingOccurrences(of: "%@", with: $0.name)
                } ?? L10n.catalogueTitle("processing.repeatNone", fallback: "前面的胶卷没有可以补上的冲洗记录"))
            }
            .padding(.top, 8)
        } label: {
            Label(L10n.catalogueTitle("windows.inspector.info.processing", fallback: "冲洗记录"), systemImage: "drop")
                .font(.system(size: 13, weight: .semibold))
        }
        .padding(11)
        .jnlGlass(cornerRadius: 11)
        .disabled(!store.canEditRecords)
    }

    private func input(_ field: ProcessingField) -> some View {
        Input(rollID: roll.id, field: field, stored: roll.processing?[field] ?? "") { isOpen = true }
    }

    private struct Input: View {
        @Environment(LibraryStore.self) private var store
        let rollID: UUID
        let field: ProcessingField
        let stored: String
        /// Clearing the last entry must not fold the section under the pointer.
        let onEdit: () -> Void
        @State private var draft: String?
        @FocusState private var focused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 4) {
                    TextField(field.title, text: Binding(get: { draft ?? stored }, set: { draft = $0 }), prompt: Text(field.example))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .focused($focused)
                        .onSubmit {
                            commit()
                            focused = false
                        }
                        .onChange(of: focused) { _, active in if !active { commit() } }
                        .onDisappear(perform: commit)
                    let known = store.processingEntries(field)
                    if !known.isEmpty {
                        Menu(L10n.catalogueTitle("windows.inspector.info.processing-entries", fallback: "选用以前填写的内容"), systemImage: "chevron.down") {
                            ForEach(known, id: \.self) { entry in
                                Button(entry) {
                                    draft = nil
                                    onEdit()
                                    store.setProcessing(field, entry, for: rollID)
                                }
                            }
                        }
                        // jnl-feature: inspector.info.processing-entries
                        .labelStyle(.iconOnly)
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help(L10n.catalogueTitle("windows.inspector.info.processing-entries", fallback: "选用以前填写的内容"))
                    }
                }
            }
        }

        private func commit() {
            guard let text = draft else { return }
            draft = nil
            guard text != stored else { return }
            onEdit()
            store.setProcessing(field, text, for: rollID)
        }
    }
}
