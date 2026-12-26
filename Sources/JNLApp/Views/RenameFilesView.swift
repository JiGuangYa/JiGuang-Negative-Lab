import SwiftUI
import JNLStudio
import JNLCore

// jnl-feature: photo.rename
struct RenameFilesView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let draft = store.renameDraft {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.catalogueTitle("windows.photo.rename", fallback: "重命名文件")).font(.headline)
                HStack {
                    TextField(L10n.catalogueTitle("windows.export.template", fallback: "命名模板"),
                              text: Binding(get: { draft.template }, set: store.updateRename))
                    Menu(L10n.catalogueTitle("windows.export.tokens", fallback: "插入字段")) {
                        ForEach(StudioOptions.namingTokens, id: \.key) { token in
                            Button(L10n.catalogueTitle("windows.token." + token.key, fallback: token.title)) {
                                store.updateRename(draft.template + (draft.template.isEmpty ? "" : "-") + "{\(token.key)}")
                            }
                        }
                    }
                    .fixedSize()
                }
                List(draft.rows) { row in
                    HStack {
                        Text(row.before).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        Text(row.after).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .lineLimit(1).truncationMode(.middle)
                }
                .frame(height: 260)
                if draft.conflict {
                    Text(L10n.catalogueTitle("windows.rename.conflict", fallback: "文件名冲突或原片不可用，请更改模板。"))
                        .foregroundStyle(.red)
                }
                HStack {
                    if draft.offline > 0 {
                        Text(L10n.catalogueTitle("windows.rename.offline", fallback: "跳过离线原片 %@ 个")
                            .replacingOccurrences(of: "%@", with: String(draft.offline))).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("取消") { store.closeRename() }.keyboardShortcut(.cancelAction)
                    Button(L10n.catalogueTitle("windows.photo.rename", fallback: "重命名文件")) { store.applyRename() }
                        .keyboardShortcut(.defaultAction).disabled(!draft.canApply)
                }
            }
            .padding(20)
            .frame(width: CGFloat(560).withText)
        }
    }
}
