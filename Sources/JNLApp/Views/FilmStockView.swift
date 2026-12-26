import SwiftUI
import JNLStudio
import JNLCore

/// Any film, also one that is not in the list.
// jnl-feature: library.stock
struct FilmStockView: View {
    @Environment(LibraryStore.self) private var store
    @FocusState private var isNaming: Bool

    var body: some View {
        if let draft = store.stockDraft {
            let builtIn = store.filmStockProfiles.first { $0.name.caseInsensitiveCompare(draft.name) == .orderedSame }
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.catalogueTitle("windows.inspector.develop.stock", fallback: "胶片型号")).font(.headline)
                    Text(draft.rollName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                HStack {
                    TextField(L10n.catalogueTitle("windows.film.name", fallback: "型号名称"),
                              text: Binding(get: { draft.name }, set: store.updateFilmStock))
                        .focused($isNaming)
                    Menu(L10n.catalogueTitle("windows.film.choose", fallback: "选择")) {
                        FilmStockMenu(selected: draft.name) { store.updateFilmStock($0) }
                    }
                    .fixedSize()
                }
                Picker(L10n.catalogueTitle("windows.film.kind", fallback: "种类"), selection: Binding(
                    get: { draft.family }, set: { store.stockDraft?.family = $0 }
                )) {
                    ForEach(FilmStockFamily.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(builtIn != nil)
                Text(L10n.catalogueTitle("windows.film.hint", fallback: "只记录型号，不改变画面。留空表示未指定。"))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("取消") { store.stockDraft = nil }.keyboardShortcut(.cancelAction)
                    Button(L10n.catalogueTitle("windows.film.set", fallback: "设定")) { store.applyFilmStock() }
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(20)
            .frame(width: CGFloat(440).withText)
            .onAppear { isNaming = true }
        }
    }
}

/// The films in use come first, then the built-in ones.
struct FilmStockMenu: View {
    @Environment(LibraryStore.self) private var store
    let selected: String?
    let choose: (String) -> Void

    var body: some View {
        let own = store.ownFilmStocks
        if !own.isEmpty {
            Section(L10n.catalogueTitle("windows.film.own", fallback: "自己的型号")) {
                ForEach(own, id: \.name) { row($0.name) }
            }
        }
        ForEach(FilmStockFamily.allCases, id: \.self) { family in
            Section(family.title) {
                ForEach(store.stocks(in: family)) { profile in row(profile.name).help(L10n.text(profile.summary)) }
            }
        }
    }

    private func row(_ name: String) -> some View {
        Button { choose(name) } label: {
            Label(L10n.text(name), systemImage: selected?.caseInsensitiveCompare(name) == .orderedSame ? "checkmark.circle.fill" : "circle")
        }
    }
}
