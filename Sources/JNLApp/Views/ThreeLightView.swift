import JNLStudio
import SwiftUI

// jnl-feature: photo.three-light
struct ThreeLightView: View {
    @Environment(LibraryStore.self) private var store
    let draft: ThreeLightDraft
    @State private var orders: [String]
    @State private var levels = ["", "", ""]

    init(draft: ThreeLightDraft) {
        self.draft = draft
        _orders = State(initialValue: Array(repeating: "", count: draft.ids.count / 3))
    }

    private func text(_ key: String, _ fallback: String, _ argument: String = "") -> String {
        L10n.catalogueTitle("windows.rgb." + key, fallback: fallback).replacingOccurrences(of: "%@", with: argument)
    }

    var body: some View {
        let gains = levels.compactMap { Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }
        let ready = draft.accepts(orders, gains: gains)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(text("title", "合成 RGB 底片")).font(.headline)
                Spacer()
                GuideButton("three-light")
            }
            Text(text("hint", "按文件名排序。逐组核对同一画面的三张翻拍并选择亮灯顺序。缺片或混入别的照片时，请取消后重新选择。"))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            List {
                ForEach(orders.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 5) {
                        Picker(text("order", "第 %@ 组灯光顺序", String(i + 1)), selection: $orders[i]) {
                            Text(text("choose", "选择顺序")).tag("")
                            ForEach(draft.orders, id: \.self) { Text($0).tag($0) }
                        }
                        ForEach(0..<3, id: \.self) { j in
                            HStack(spacing: 8) {
                                Text(orders[i].isEmpty ? "–" : String(Array(orders[i])[j]))
                                    .font(.body.monospaced().weight(.semibold)).frame(width: 20)
                                Text(verbatim: draft.names[3 * i + j]).textSelection(.enabled)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }.padding(.vertical, 5)
                }
            }
            .frame(height: CGFloat(orders.count == 1 ? 146 : 248).withText)
            Text(text("reference", "用同一套设备测量中性参考。各通道增益为目标值除以实测线性值（0.0625 至 16）。已校准到一致时填 1。"))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 16) {
                ForEach(0..<3, id: \.self) { i in
                    let name = text("gain", "%@ 通道增益", ["R", "G", "B"][i])
                    LabeledContent(name) {
                        TextField(name, text: $levels[i]).labelsHidden().monospacedDigit().frame(minWidth: 65)
                            .accessibilityLabel(name)
                    }
                }
            }
            Text(text("target", "每组生成一张 16 位线性 TIFF，存入原片旁的新文件夹。"))
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("取消") { store.closeThreeLight() }.keyboardShortcut(.cancelAction)
                Button(text("combine", "确认并合成")) { store.combineThreeLight(draft.id, orders: orders, gains: gains) }
                    .keyboardShortcut(.defaultAction).disabled(!ready)
                    .help(ready ? text("target", "每组生成一张 16 位线性 TIFF，存入原片旁的新文件夹。")
                          : text("check", "请核对每组文件和灯光顺序，填写三个校准增益。"))
            }
        }
        .padding(20)
        .frame(width: CGFloat(560).withText)
    }
}
