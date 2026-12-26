import JNLStudio
import JNLCore
import SwiftUI

/// The exposure notes of a roll as a table that is filled in like a
/// spreadsheet: Return goes down, Tab to the right, ⌘D repeats downwards.
// jnl-feature: record.table
struct FrameLogView: View {
    @Environment(LibraryStore.self) private var store
    @State private var draft: Draft?
    @State private var rollDate = ""
    /// Buttons do not take the focus, but still act on the cell in use.
    @State private var current: Cell?
    @FocusState private var focus: Cell?

    private struct Cell: Hashable {
        let id: UUID
        let field: FrameRecordField
    }

    private struct Draft: Equatable {
        let cell: Cell
        var text: String
    }

    var body: some View {
        if let session = store.frameLog {
            let rows = store.frameLogRows
            VStack(spacing: 0) {
                header(session)
                Divider()
                table(rows)
                Divider()
                footer(session)
            }
            .frame(width: 1_040, height: 660)
            .background(.ultraThinMaterial)
            .onAppear { current = rows.first.map { Cell(id: $0.id, field: .number) } }
            .onChange(of: focus) { _, cell in
                if let draft, draft.cell != cell { commit() }
                if let cell { current = cell }
            }
            .onDisappear(perform: commit)
        }
    }

    // MARK: Tools

    private func header(_ session: FrameLogSession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.catalogueTitle("windows.record.table", fallback: "拍摄记录表")).font(.headline)
                Text(store.rolls.first { $0.id == session.rollID }?.name ?? "")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            // jnl-feature: record.numbering
            HStack(spacing: 8) {
                Text(L10n.catalogueTitle("record.start", fallback: "起始帧号"))
                TextField(L10n.catalogueTitle("record.start", fallback: "起始帧号"), value: Binding(
                    get: { session.numbering.start },
                    set: { if $0 != session.numbering.start { renumber(session, start: $0) } }
                ), format: .number.grouping(.never))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .frame(width: 48)
                Stepper("", value: Binding(get: { session.numbering.start }, set: { renumber(session, start: $0) }),
                        in: FrameNumbering.startRange)
                    .labelsHidden()
                Toggle(L10n.catalogueTitle("record.descending", fallback: "从卷尾倒数"), isOn: Binding(
                    get: { session.numbering.isDescending },
                    set: { renumber(session, isDescending: $0) }
                ))
                .toggleStyle(.checkbox)
                .help(L10n.catalogueTitle("record.descendingHelp", fallback: "扫描时从胶卷末尾开始，帧号依次递减"))
                Button(L10n.catalogueTitle("windows.record.numbering", fallback: "依次编号")) { renumber(session) }
            }
            Divider().frame(height: 20)
            // jnl-feature: record.fill-dates
            HStack(spacing: 6) {
                TextField(FrameRecordField.date.title, text: $rollDate, prompt: Text("2026-10-03"))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: CGFloat(112).withText)
                    .onSubmit { applyDay() }
                Button(L10n.catalogueTitle("record.fill-dates", fallback: "补齐本卷日期")) { applyDay() }
                    .disabled(rollDate.isEmpty)
            }
            .help(L10n.catalogueTitle("record.fillDatesHelp", fallback: "输入日期，只填写本卷空白的拍摄日期"))
            // jnl-feature: record.fill
            Button(L10n.catalogueTitle("windows.record.fill", fallback: "向下填充"), systemImage: "arrow.down.to.line") { fill() }
                .keyboardShortcut("d")
                .disabled(current == nil)
                .help(L10n.catalogueTitle("record.fillHelp", fallback: "把当前格子的内容重复到下面所有画格（⌘D），帧号则依次递增"))
        }
        .disabled(!store.canEditRecords)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func renumber(_ session: FrameLogSession, start: Int? = nil, isDescending: Bool? = nil) {
        commit()
        store.numberFrames(FrameNumbering(start: start ?? session.numbering.start,
                                          isDescending: isDescending ?? session.numbering.isDescending))
    }

    private func applyDay() {
        commit()
        store.fillMissingDates(rollDate)
    }

    private func fill() {
        commit()
        if let current { store.fillRecords(current.field, from: current.id) }
    }

    // MARK: Table

    private func width(_ field: FrameRecordField) -> CGFloat? {
        switch field {
        case .number: 54
        case .date: 142
        case .aperture: 66
        case .shutter: 74
        case .lens: 150
        case .place: 150
        case .note: nil
        }
    }

    private struct Column: ViewModifier {
        let width: CGFloat?

        func body(content: Content) -> some View {
            if let width {
                content.frame(width: width, alignment: .leading)
            } else {
                content.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func table(_ rows: [FrameLogRow]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0, pinnedViews: .sectionHeaders) {
                Section {
                    ForEach(rows) { row in
                        HStack(spacing: 6) {
                            photo(row)
                            ForEach(Array(FrameRecordField.allCases.enumerated()), id: \.element) { index, field in
                                input(Cell(id: row.id, field: field), stored: row.values[index], rows: rows)
                                    .modifier(Column(width: width(field)))
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 3)
                        .background(current?.id == row.id ? AppTheme.accent.opacity(0.10) : .clear)
                    }
                } header: {
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 54, height: 1)
                        ForEach(FrameRecordField.allCases) { field in
                            Text(field.title)
                                .padding(.leading, 6)
                                .modifier(Column(width: width(field)))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 7)
                    .background(.bar)
                }
            }
        }
        .disabled(!store.canEditRecords)
    }

    @ViewBuilder
    private func photo(_ row: FrameLogRow) -> some View {
        if let asset = store.asset(withID: row.id) {
            ThumbnailImageView(asset: asset, sourceMissing: store.isSourceMissing(asset), inset: 1)
                .frame(width: 54, height: 36)
                .clipShape(.rect(cornerRadius: 4))
                .help(row.filename)
                .onTapGesture { Task { await store.selectAsset(row.id) } }
        }
    }

    private func input(_ cell: Cell, stored: String, rows: [FrameLogRow]) -> some View {
        TextField(cell.field.title, text: Binding(
            get: { draft.flatMap { $0.cell == cell ? $0.text : nil } ?? stored },
            set: { draft = Draft(cell: cell, text: $0) }
        ), prompt: Text(verbatim: ""))
        .labelsHidden()
        .textFieldStyle(.roundedBorder)
        .lineLimit(1)
        .monospacedDigit()
        .focused($focus, equals: cell)
        .onSubmit { move(from: cell, by: 1, in: rows) }
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            move(from: cell, by: press.key == .upArrow ? -1 : 1, in: rows)
            return .handled
        }
        .onKeyPress(.escape) {
            guard draft?.cell == cell else { return .ignored }
            draft = nil
            return .handled
        }
        .help(cell.field == .lens || cell.field == .place || cell.field == .note ? stored : cell.field.example)
    }

    private func move(from cell: Cell, by step: Int, in rows: [FrameLogRow]) {
        commit()
        guard let index = rows.firstIndex(where: { $0.id == cell.id }), rows.indices.contains(index + step) else { return }
        focus = Cell(id: rows[index + step].id, field: cell.field)
    }

    private func commit() {
        guard let draft else { return }
        self.draft = nil
        store.setRecord(draft.cell.field, draft.text, for: [draft.cell.id])
    }

    // MARK: Files

    private func footer(_ session: FrameLogSession) -> some View {
        HStack(spacing: 10) {
            // jnl-feature: record.import
            Button(L10n.catalogueTitle("windows.record.import", fallback: "导入 CSV…")) {
                commit()
                store.importFrameLog()
            }
            .disabled(!store.canEditRecords)
            .help(L10n.catalogueTitle("record.importHelp", fallback: "读取手机记录应用或表格软件导出的拍摄记录，按帧号对应"))
            // jnl-feature: record.export
            Button(L10n.catalogueTitle("windows.record.export", fallback: "导出 CSV…")) {
                commit()
                store.exportFrameLog()
            }
            Spacer()
            // jnl-feature: record.notice
            if let notice = session.notice {
                Label(notice.text, systemImage: session.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(session.isWarning ? Color.orange : .secondary)
                    .lineLimit(2)
                    .font(.callout)
            }
            Button("完成") {
                commit()
                store.endFrameLog()
            }
            .buttonStyle(.glassProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

/// The notes of the photo in the Info tab.
// jnl-feature: record.photo
struct FrameRecordSection: View {
    @Environment(LibraryStore.self) private var store
    let asset: FilmAsset

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(L10n.catalogueTitle("windows.record.photo", fallback: "拍摄记录"), systemImage: "note.text")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let value = store.selectedExposureValue {
                    // jnl-feature: record.ev
                    Text(value)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .help(L10n.catalogueTitle("record.evHelp", fallback: "按光圈、快门和本卷感光度算出的现场亮度；晴天正午约 EV 15"))
                }
                // jnl-feature: record.open
                Button(L10n.catalogueTitle("windows.record.open", fallback: "整卷…")) { store.perform(.frameLog) }
                    .textControlSize(.small)
                    .disabled(!store.canPerform(.frameLog))
            }
            if store.hasMultipleSelection {
                Text(L10n.catalogueTitle("record.selection", fallback: "除帧号外，修改会写到所选的全部照片"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Input(field: .number, stored: asset.record?.text(.number) ?? "").frame(width: 74)
                Input(field: .date, stored: asset.record?.text(.date) ?? "")
            }
            HStack(spacing: 8) {
                Input(field: .aperture, stored: asset.record?.text(.aperture) ?? "")
                Input(field: .shutter, stored: asset.record?.text(.shutter) ?? "")
            }
            ForEach([FrameRecordField.lens, .place, .note]) { field in
                Input(field: field, stored: asset.record?.text(field) ?? "")
            }
        }
        .id(asset.id)
        .padding(11)
        .jnlGlass(cornerRadius: 11)
        .disabled(!store.canEditRecords)
    }

    private struct Input: View {
        @Environment(LibraryStore.self) private var store
        let field: FrameRecordField
        let stored: String
        @State private var draft: String?
        /// The photo may change before the text is committed.
        @State private var target = Set<UUID>()
        @FocusState private var focused: Bool

        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(field.title).font(.caption).foregroundStyle(.secondary)
                TextField(field.title, text: Binding(get: { draft ?? stored }, set: { text in
                    if draft == nil, let id = store.selectedAssetID { target = field == .number ? [id] : store.effectiveSelectionIDs }
                    draft = text
                }), prompt: Text(field.example), axis: field == .note ? .vertical : .horizontal)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(field == .note ? 4 : 1)
                    .focused($focused)
                    .onSubmit {
                        commit()
                        focused = false
                    }
                    .onChange(of: focused) { _, active in if !active { commit() } }
                    .onDisappear(perform: commit)
            }
        }

        private func commit() {
            guard let text = draft else { return }
            draft = nil
            store.setRecord(field, text, for: target)
        }
    }
}
