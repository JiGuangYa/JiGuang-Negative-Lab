import JNLStudio
import SwiftUI

/// The rules of a smart album, with the number of photos they find.
// jnl-feature: album.edit
struct SmartAlbumView: View {
    @Environment(LibraryStore.self) private var store
    @FocusState private var isNaming: Bool

    var body: some View {
        if let draft = store.albumDraft {
            VStack(alignment: .leading, spacing: 16) {
                Text(draft.isNew ? L10n.catalogueTitle("windows.album.new", fallback: "新建智能相簿")
                    : L10n.catalogueTitle("windows.album.edit", fallback: "编辑相簿条件"))
                    .font(.headline)
                // jnl-feature: album.name
                LabeledContent(L10n.catalogueTitle("windows.album.name", fallback: "相簿名称")) {
                    TextField("", text: album(\.name), prompt: Text(draft.album.suggestedName))
                        .textFieldStyle(.roundedBorder)
                        .focused($isNaming)
                }
                // jnl-feature: album.match
                Picker(L10n.catalogueTitle("windows.album.match", fallback: "照片需要符合"), selection: album(\.matchesAll)) {
                    Text(L10n.catalogueTitle("album.match.all", fallback: "全部条件")).tag(true)
                    Text(L10n.catalogueTitle("album.match.any", fallback: "任一条件")).tag(false)
                }
                .fixedSize()
                rules(draft.album.rules)
                // jnl-feature: album.left-out
                if !draft.leftOut.isEmpty {
                    Label(L10n.catalogueTitle("windows.album.left-out", fallback: "未能完整带入：%@")
                        .replacingOccurrences(of: "%@", with: draft.leftOut.joined(separator: "、")), systemImage: "exclamationmark.circle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                footer(draft)
            }
            .padding(20)
            .frame(width: CGFloat(640).withText)
            .background(.ultraThinMaterial)
            .onAppear { isNaming = true }
        }
    }

    private func album<Value>(_ path: WritableKeyPath<SmartAlbum, Value>) -> Binding<Value> where Value: Equatable {
        Binding(
            get: { (store.albumDraft?.album ?? SmartAlbum(rules: []))[keyPath: path] },
            set: { value in
                guard var album = store.albumDraft?.album, album[keyPath: path] != value else { return }
                album[keyPath: path] = value
                store.updateAlbumDraft(album)
            }
        )
    }

    // MARK: Rules

    // jnl-feature: album.rules
    private func rules(_ rules: [SmartAlbumRule]) -> some View {
        VStack(spacing: 8) {
            ForEach(rules) { rule in
                HStack(spacing: 8) {
                    Picker("", selection: binding(rule, \.field)) {
                        ForEach(SmartAlbumField.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.catalogueTitle("album.what", fallback: "条件"))
                    .frame(width: CGFloat(130).withText, alignment: .leading)
                    Picker("", selection: binding(rule, \.comparison)) {
                        ForEach(rule.field.comparisons, id: \.self) { Text($0.title(for: rule.field)).tag($0) }
                    }
                    .labelsHidden()
                    .accessibilityLabel(L10n.catalogueTitle("album.how", fallback: "比较方式"))
                    .frame(width: CGFloat(100).withText, alignment: .leading)
                    // Without a value the row keeps its columns.
                    HStack(spacing: 0) { value(rule) }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // jnl-feature: album.add
                    ControlGroup {
                        Button(L10n.catalogueTitle("album.remove", fallback: "移除条件"), systemImage: "minus") { remove(rule) }
                            .disabled(rules.count < 2)
                        Button(L10n.catalogueTitle("windows.album.add", fallback: "添加条件"), systemImage: "plus") { add(after: rule) }
                            .disabled(rules.count >= SmartAlbum.ruleLimit)
                    }
                    .labelStyle(.iconOnly)
                    .fixedSize()
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 10))
    }

    private func binding<Value: Equatable>(_ rule: SmartAlbumRule, _ path: WritableKeyPath<SmartAlbumRule, Value>) -> Binding<Value> {
        Binding(
            get: { (store.albumDraft?.album.rules.first { $0.id == rule.id } ?? rule)[keyPath: path] },
            set: { value in
                edit { rules in
                    guard let index = rules.firstIndex(where: { $0.id == rule.id }), rules[index][keyPath: path] != value else { return }
                    rules[index][keyPath: path] = value
                }
            }
        )
    }

    private func edit(_ change: (inout [SmartAlbumRule]) -> Void) {
        guard var album = store.albumDraft?.album else { return }
        change(&album.rules)
        store.updateAlbumDraft(album)
    }

    private func add(after rule: SmartAlbumRule) {
        edit { rules in
            guard let index = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules.insert(SmartAlbumRule(.stock), at: index + 1)
        }
    }

    private func remove(_ rule: SmartAlbumRule) {
        edit { rules in rules.removeAll { $0.id == rule.id } }
    }

    @ViewBuilder
    private func value(_ rule: SmartAlbumRule) -> some View {
        let label = L10n.catalogueTitle("album.value", fallback: "内容")
        if !rule.needsValue {
            EmptyView()
        } else if !rule.field.choices.isEmpty {
            Picker("", selection: binding(rule, \.value)) {
                ForEach(rule.field.choices, id: \.self) { Text(title(of: $0, in: rule.field)).tag($0) }
            }
            .labelsHidden()
            .accessibilityLabel(label)
            .fixedSize()
        } else if rule.field == .iso || (rule.field == .imported && rule.comparison == .within) {
            HStack(spacing: 6) {
                TextField("", text: binding(rule, \.value))
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .accessibilityLabel(label)
                    .frame(width: CGFloat(72).withText)
                if rule.field == .imported { Text(L10n.catalogueTitle("album.days", fallback: "天内")) }
            }
        } else {
            let isDate = rule.field.isDay
            let known = store.albumSuggestions(for: rule.field)
            HStack(spacing: 4) {
                TextField("", text: binding(rule, \.value), prompt: Text(isDate
                    ? L10n.catalogueTitle("album.dateExample", fallback: "2026、2026-10 或 2026-10-03")
                    : L10n.catalogueTitle("album.textExample", fallback: "输入文字")))
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel(label)
                // jnl-feature: album.suggest
                if !known.isEmpty {
                    Menu(L10n.catalogueTitle("windows.album.suggest", fallback: "选用图库中已有的内容"), systemImage: "chevron.down") {
                        ForEach(known, id: \.self) { name in
                            Button(name) { binding(rule, \.value).wrappedValue = name }
                        }
                    }
                    .labelStyle(.iconOnly)
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help(L10n.catalogueTitle("windows.album.suggest", fallback: "选用图库中已有的内容"))
                }
            }
        }
    }

    private func title(of choice: String, in field: SmartAlbumField) -> String {
        switch field {
        case .rating: choice == "0" ? "0" : String(repeating: "★", count: Int(choice) ?? 0)
        case .push: choice
        case .state: SmartAlbumState(rawValue: choice)?.title ?? choice
        default: Int(choice).flatMap(FilmColorLabel.init(rawValue:))?.title ?? choice
        }
    }

    // MARK: Result

    private func footer(_ draft: SmartAlbumDraft) -> some View {
        HStack(spacing: 10) {
            // jnl-feature: album.count
            Label(result(draft), systemImage: "photo.on.rectangle.angled")
                .foregroundStyle(.secondary)
                .monospacedDigit()
            Spacer()
            Button("取消", role: .cancel) { store.albumDraft = nil }
                .keyboardShortcut(.cancelAction)
            // jnl-feature: album.save
            Button(L10n.catalogueTitle("windows.album.save", fallback: "保存相簿")) { Task { await store.saveAlbumDraft() } }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
                .disabled(!store.canSaveAlbumDraft)
        }
    }

    private func result(_ draft: SmartAlbumDraft) -> String {
        if let refusal = store.albumEditRefusal { return refusal.text }
        guard store.canSaveAlbumDraft else { return L10n.catalogueTitle("album.incomplete", fallback: "至少填写一个条件") }
        let count = store.photos(in: draft.album).count
        return count == 1 ? L10n.catalogueTitle("album.one", fallback: "符合 1 张照片")
            : L10n.catalogueTitle("album.matches", fallback: "符合 %@ 张照片").replacingOccurrences(of: "%@", with: String(count))
    }
}
