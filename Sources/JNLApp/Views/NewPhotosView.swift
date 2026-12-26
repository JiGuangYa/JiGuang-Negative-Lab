import SwiftUI
import JNLStudio

/// Files that joined the folder of a roll since its import.
// jnl-feature: library.new-photos
struct NewPhotosView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let draft = store.newPhotosDraft {
            let count = draft.chosen.count
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.isSearching ? text("newPhotos.searching", "正在查找新照片…")
                        : draft.files.count == 1 ? text("newPhotos.one", "发现 1 张新照片")
                        : text("newPhotos.found", "发现 %@ 张新照片", draft.files.count))
                        .font(.headline)
                    Text(draft.rollName).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                if draft.isSearching {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 80)
                } else {
                    List(draft.files) { file in
                        Toggle(isOn: Binding(get: { !draft.leftOut.contains(file.id) }, set: { _ in store.toggleNewPhoto(file.id) })) {
                            HStack {
                                Text(file.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(file.modified, format: .dateTime.year().month().day())
                                    .foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .help(file.id)
                    }
                    .frame(height: 240)
                    Text(text("newPhotos.hint", "只会加入本卷，不移动磁盘上的文件。已导出的照片和 RAW 旁边的 JPEG 不在其中。"))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("取消") { store.closeNewPhotos() }.keyboardShortcut(.cancelAction)
                    if !draft.isSearching {
                        Button(count == 1 ? text("newPhotos.addOne", "添加 1 张") : text("newPhotos.add", "添加 %@ 张", count)) {
                            Task { await store.addNewPhotos() }
                        }
                        .keyboardShortcut(.defaultAction)
                        .disabled(count == 0)
                    }
                }
            }
            .padding(20)
            .frame(width: CGFloat(480).withText)
        }
    }

    private func text(_ key: String, _ fallback: String, _ count: Int? = nil) -> String {
        let text = L10n.catalogueTitle("windows." + key, fallback: fallback)
        return count.map { text.replacingOccurrences(of: "%@", with: String($0)) } ?? text
    }
}
