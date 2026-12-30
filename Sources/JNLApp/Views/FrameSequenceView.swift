import JNLCore
import JNLStudio
import SwiftUI

struct FrameSequenceView: View {
    @Environment(LibraryStore.self) private var store
    let draft: FrameSequenceSession
    let printed: Int?
    @State private var picture: StudioImage?
    @State private var shownRevision: Int?
    @State private var previewFailed = false
    @State private var margin: Double?
    @State private var gapGesture: UUID?

    private func text(_ key: String, _ fallback: String) -> String {
        L10n.catalogueTitle("windows." + key, fallback: fallback)
    }

    private func binding<T>(_ key: WritableKeyPath<FrameSequenceSettings, T>) -> Binding<T> {
        Binding(get: { draft.settings[keyPath: key] }, set: { value in
            guard var settings = store.photoPrint?.sequence?.settings else { return }
            settings[keyPath: key] = value
            store.changeSequence(settings, group: gapGesture)
        })
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 12) {
                    preview
                    if let layout = draft.layout {
                        Text(verbatim: "\(layout.width) × \(layout.height) px")
                            .monospacedDigit()
                    }
                    if let problem = draft.problem { Text(problem.text) }
                    if let issue = store.exportQueueProtectionNotice { Text(issue.text) }
                    Text(text("sequence.hint", "导出为一个新文件，不含原片信息。打印时整张适合纸张，颜色由打印机管理。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black.opacity(0.16))
                Divider()
                Form {
                    order
                    controls
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .frame(width: CGFloat(350).withText)
                .disabled(printed != nil || draft.preparing || draft.failure != nil)
            }
            Divider()
            footer
        }
        .frame(width: 888, height: 650)
        .background(.ultraThinMaterial)
        .interactiveDismissDisabled(printed != nil)
    }

    private var preview: some View {
        ZStack {
            if let picture {
                Image(nsImage: picture.nsImage).resizable().interpolation(.high).scaledToFit()
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    .accessibilityLabel(text("sequence.preview", "拼图预览"))
                    .accessibilityValue(draft.order.compactMap { store.asset(id: $0)?.filename }.joined(separator: ", "))
            } else if previewFailed {
                Text(text("unavailable", "不可用"))
            } else if draft.problem == nil { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: draft.revision + (draft.preparing ? -1 : 0)) {
            guard !draft.preparing, draft.failure == nil else { return }
            do {
                let image = try await store.sequencePreview(token: draft.token, revision: draft.revision,
                    maxDimension: FrameSequenceSettings.previewEdge)
                try Task.checkCancellation()
                picture = image
                shownRevision = draft.revision
                previewFailed = false
            } catch {
                if !Task.isCancelled {
                    picture = nil
                    previewFailed = true
                }
            }
        }
    }

    private var order: some View {
        Section(text("sequence.order", "照片顺序")) {
            ForEach(draft.order, id: \.self) { id in
                let index = draft.order.firstIndex(of: id) ?? 0
                let name = store.asset(id: id)?.filename ?? ""
                HStack {
                    Text(verbatim: "\(index + 1)").foregroundStyle(.secondary).monospacedDigit()
                    Text(name).lineLimit(1).truncationMode(.middle).help(name)
                    Spacer()
                    ForEach([true, false], id: \.self) { earlier in
                        let label = earlier ? StudioMessage("sequence.earlier", "前移 %@", name)
                            : StudioMessage("sequence.later", "后移 %@", name)
                        Button(label.text, systemImage: earlier ? "chevron.up" : "chevron.down") {
                            store.moveSequenceFrame(id, earlier: earlier)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.glass)
                        .help(label.text)
                        .accessibilityValue(StudioMessage("sequence.position", "第 %@ 张，共 %@ 张", index + 1, draft.order.count).text)
                        .disabled(earlier ? index == 0 : index == draft.order.count - 1)
                    }
                }
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Section {
            Picker(text("sequence.layout", "排列方向"), selection: binding(\.vertical)) {
                Text(text("sequence.row", "横排")).tag(false)
                Text(text("sequence.column", "竖排")).tag(true)
            }
            .pickerStyle(.segmented)
            let gap = binding(\.gap)
            let bounds = FrameSequenceSettings.gaps
            LabeledContent(text("sequence.gap", "间距 (%)")) {
                Slider(value: Binding(get: { Double(gap.wrappedValue) }, set: { gap.wrappedValue = Int($0.rounded()) }),
                       in: Double(bounds.lowerBound)...Double(bounds.upperBound), step: 1,
                       onEditingChanged: { gapGesture = $0 ? UUID() : nil })
                    .accessibilityLabel(text("sequence.gap", "间距 (%)"))
                    .accessibilityValue("\(gap.wrappedValue)%")
                Text(verbatim: "\(gap.wrappedValue)%").monospacedDigit()
            }
            Picker(text("sequence.background", "背景色"), selection: binding(\.background)) {
                ForEach(StudioOptions.frameMattes) { Text($0.title).tag($0) }
            }
        }
        Section {
            Picker(text("export.size", "输出尺寸"), selection: binding(\.longEdge)) {
                Text(text("full", "完整尺寸")).tag(Int?.none)
                ForEach(StudioOptions.longEdges, id: \.self) { edge in
                    Text(verbatim: "\(edge) px").tag(Optional(edge))
                }
            }
            Picker(text("export.format", "文件格式"), selection: binding(\.format)) {
                ForEach(FrameSequenceSettings.formats) { format in
                    Text(verbatim: format == .jpeg ? "JPEG" : "TIFF · 16-bit").tag(format)
                }
            }
            Picker(text("export.colorspace", "色彩空间"), selection: binding(\.colorSpace)) {
                ForEach(StudioOptions.colorSpaces) { Text($0.title).tag($0) }
            }
            let mm = Binding(get: { margin ?? store.photoPrintSettings.margin }, set: { margin = $0 })
            LabeledContent(text("photoprint.margin", "边距")) {
                Slider(value: mm, in: PhotoPrintSettings.marginRange, step: 1)
                    .accessibilityLabel(text("photoprint.margin", "边距"))
                    .accessibilityValue("\(Int(mm.wrappedValue)) mm")
                Text(verbatim: "\(Int(mm.wrappedValue)) mm").monospacedDigit()
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if draft.preparing || printed != nil {
                let value = printed ?? draft.prepared
                let label = draft.preparing
                    ? StudioMessage("sequence.preparing", "正在准备 %@ / %@", value, draft.order.count)
                    : StudioMessage("photoprint.progress", "正在打印 %@ / %@", value, draft.order.count)
                ProgressView(value: Double(value), total: Double(draft.order.count)) { Text(label.text) }
                Button("取消") {
                    if draft.preparing { store.endPhotoPrint() } else { store.cancelPhotoPrint() }
                }.keyboardShortcut(.cancelAction)
            } else {
                Button("取消") { store.endPhotoPrint() }.keyboardShortcut(.cancelAction)
                Button(text("sequence.undo", "撤销拼图调整"), systemImage: "arrow.uturn.backward") {
                    store.undoSequenceChange()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!draft.canUndo)
                Spacer()
                let blocked = draft.problem != nil || shownRevision != draft.revision || previewFailed
                Button(text("photoprint.print", "打印…"), systemImage: "printer") {
                    store.printSequence(margin: margin ?? store.photoPrintSettings.margin)
                }
                .disabled(blocked)
                Button(text("sequence.export", "导出拼图…"), systemImage: "square.and.arrow.down") {
                    store.exportSequence()
                }
                .disabled(blocked || store.exportQueueProtectionNotice != nil)
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}
