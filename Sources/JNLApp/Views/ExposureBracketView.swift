import JNLStudio
import SwiftUI

// jnl-feature: photo.exposure-bracket
struct ExposureBracketView: View {
    @Environment(LibraryStore.self) private var store
    let draft: ExposureBracketDraft

    private func text(_ key: String, _ fallback: String) -> String {
        L10n.catalogueTitle("windows.bracket." + key, fallback: fallback)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(text("title", "合成包围曝光底片")).font(.headline)
                Spacer()
                GuideButton("exposure-bracket")
            }
            Text(text("hint", "请选择同一张底片的两张或三张整张翻拍。JNL 会预览文件身份，测量重叠线性细节，并保留暗部与高光。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(draft.names.indices, id: \.self) { index in
                    HStack(spacing: 10) {
                        Text("\(index + 1)").font(.body.monospacedDigit().weight(.semibold)).frame(width: 24)
                        Text(verbatim: draft.names[index]).textSelection(.enabled)
                        Spacer()
                        Text(text("identity", "整张原片"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(index + 1), \(draft.names[index])")
                }
            }
            .frame(height: CGFloat(draft.names.count == 2 ? 112 : 154).withText)
            Text(text("measure", "合成前会在场景线性、浮点精度下注册小幅平移和旋转，验证曝光比例，并拒绝移动、溢出、平坦、昏暗、无关或同曝光的画面。原片、编辑和设置都会保留。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("取消") { store.closeExposureBracket() }.keyboardShortcut(.cancelAction)
                Button(text("combine", "确认并合成")) { store.combineExposureBracket(draft.id) }
                    .keyboardShortcut(.defaultAction)
                    .help(text("combineHelp", "测量并写入新的线性底片"))
            }
        }
        .padding(20)
        .frame(width: CGFloat(560).withText)
    }
}
