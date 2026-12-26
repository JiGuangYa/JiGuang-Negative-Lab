import JNLStudio
import JNLCore
import SwiftUI

/// The roll on darkroom paper: the page as it will be printed on the left,
/// the paper and the film on the right.
// jnl-feature: print.sheet
struct PrintSheetView: View {
    @Environment(LibraryStore.self) private var store
    @State private var page = 0

    var body: some View {
        @Bindable var store = store
        if let session = store.contactSheet {
            let recipe = store.contactSheetRecipe.normalized
            let pages = recipe.pageCount(for: session.assetIDs.count)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 10) {
                        // jnl-feature: print.preview
                        PrintSheetPreview(recipe: recipe, page: min(page, pages - 1), session: session)
                        // jnl-feature: print.page
                        pager(pages)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.18))
                    Divider()
                    settings($store.contactSheetRecipe, session, pages)
                        .frame(width: CGFloat(348).withText)
                        .disabled(session.isPrinting)
                }
                Divider()
                footer(session)
            }
            .frame(width: 880, height: 680)
            .background(.ultraThinMaterial)
            .interactiveDismissDisabled(session.isPrinting)
        }
    }

    private func pager(_ pages: Int) -> some View {
        let shown = min(page, pages - 1)
        return HStack(spacing: 12) {
            Button("上一页", systemImage: "chevron.left") { page = shown - 1 }
                .disabled(shown == 0)
            Text("第 \(shown + 1) / \(pages) 页")
                .monospacedDigit()
                .foregroundStyle(.secondary)
            Button("下一页", systemImage: "chevron.right") { page = shown + 1 }
                .disabled(shown == pages - 1)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.glass)
        .textControlSize(.small)
    }

    private func settings(_ recipe: Binding<ContactSheetRecipe>, _ session: ContactSheetSession, _ pages: Int) -> some View {
        Form {
            Section("版面") {
                // jnl-feature: print.layout
                Picker("版式", selection: recipe.layout) {
                    ForEach(StudioOptions.contactSheetLayouts) { Text($0.title).tag($0) }
                }
                // jnl-feature: print.size
                Picker("相纸尺寸", selection: recipe.size) {
                    ForEach(StudioOptions.contactSheetSizes) { Text($0.title).tag($0) }
                }
                // jnl-feature: print.paper
                Picker("相纸底色", selection: recipe.paper) {
                    ForEach(StudioOptions.contactSheetPapers) { Text($0.title).tag($0) }
                }
                // jnl-feature: print.film
                Toggle("胶片齿孔与边字", isOn: recipe.showsFilm)
            }
            // jnl-feature: print.texts
            Section("标注") {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          spacing: 8) {
                    ForEach(StudioOptions.contactSheetAnnotations) { field in
                        Toggle(field.title, isOn: Binding(
                            get: { recipe.wrappedValue.annotations.contains(field) },
                            set: { shown in
                                var value = recipe.wrappedValue
                                value.annotations = value.annotations.filter { $0 != field } + (shown ? [field] : [])
                                recipe.wrappedValue = value.normalized
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Section {
                // jnl-feature: print.format
                Picker("文件格式", selection: recipe.format) {
                    ForEach(StudioOptions.contactSheetFormats) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                // jnl-feature: print.resolution
                Picker("分辨率", selection: recipe.pixelsPerInch) {
                    ForEach(StudioOptions.contactSheetResolutions, id: \.self) { Text("\($0) ppi").tag($0) }
                }
                LabeledContent("内容") {
                    Text("\(session.assetIDs.count) 张 · \(pages) 页")
                        .monospacedDigit()
                }
            } header: {
                Text("输出文件")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                if pages > 1, recipe.wrappedValue.format != .pdf {
                    Text("每页保存为一个文件，不会覆盖已有的文件。")
                }
                Text(L10n.catalogueTitle(
                    "windows.print.sendHint",
                    fallback: "打印机、纸张和份数在系统打印窗口里选择。纸张放不下时整页缩小，不会裁切；颜色由打印机驱动管理。"
                ))
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func footer(_ session: ContactSheetSession) -> some View {
        HStack(spacing: 12) {
            if let printed = session.printed {
                // jnl-feature: print.progress
                ProgressView(value: session.fraction) {
                    Text("正在冲印 \(printed) / \(session.assetIDs.count)")
                        .font(.callout)
                        .monospacedDigit()
                }
                // jnl-feature: print.cancel
                Button("取消") { store.cancelContactSheet() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(session.files.isEmpty && session.sent == nil ? "取消" : "完成") { store.endContactSheet() }
                    .keyboardShortcut(.cancelAction)
                GuideButton("contact-sheet")
                Spacer()
                if let file = session.files.first {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green, .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // jnl-feature: print.reveal
                    Button("在访达中显示") { store.revealContactSheet() }
                }
                // jnl-feature: print.sent
                if let sent = session.sent {
                    Label(sent.text, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green, .primary)
                        .lineLimit(2)
                }
                // jnl-feature: print.send
                Button {
                    store.sendContactSheetToPrinter()
                } label: {
                    Label(L10n.catalogueTitle("windows.print.send", fallback: "打印…"), systemImage: "printer")
                }
                // jnl-feature: print.save
                Button {
                    store.printContactSheetWithPanel()
                } label: {
                    Label("导出印样…", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

private struct PrintSheetPreview: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let recipe: ContactSheetRecipe
    let page: Int
    let session: ContactSheetSession
    @State private var picture: StudioImage?

    /// Pictures that became ready in the background are a new revision.
    private struct Input: Equatable {
        let recipe: ContactSheetRecipe
        let page: Int
        let revision: Int
        let height: CGFloat
    }

    var body: some View {
        GeometryReader { proxy in
            let shape = CGSize(width: recipe.size.width, height: recipe.size.height)
            let height = min(proxy.size.height, proxy.size.width * shape.height / shape.width)
            ZStack {
                Rectangle().fill(recipe.paper == .black ? Color(white: 0.06) : .white)
                if let picture {
                    Image(nsImage: picture.nsImage)
                        .resizable()
                        .interpolation(.high)
                }
            }
            .frame(width: height * shape.width / shape.height, height: height)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Input(recipe: recipe, page: page, revision: session.previewRevision, height: height)) {
                guard height > 1 else { return }
                if let image = try? await store.contactSheetPreview(
                    recipe, page: page, maxDimension: Int(height * displayScale)
                ), !Task.isCancelled { picture = image }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("印样预览，第 \(page + 1) 页")
    }
}
