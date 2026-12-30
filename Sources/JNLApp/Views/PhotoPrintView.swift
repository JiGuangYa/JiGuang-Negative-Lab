import JNLCore
import JNLStudio
import SwiftUI

/// The selected photos on printer paper, one to a page.
// jnl-feature: photoprint.show
struct PhotoPrintView: View {
    @Environment(LibraryStore.self) private var store
    @State private var page = 0

    var body: some View {
        @Bindable var store = store
        if let session = store.photoPrint, let draft = session.sequence {
            FrameSequenceView(draft: draft, printed: session.printed)
        } else if let session = store.photoPrint {
            let pages = session.assetIDs.count
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    VStack(spacing: 10) {
                        // jnl-feature: photoprint.preview
                        PhotoPrintPreview(settings: store.photoPrintSettings, page: min(page, pages - 1), paper: store.printerPaper)
                        // jnl-feature: photoprint.page
                        pager(pages)
                    }
                    .padding(18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.black.opacity(0.18))
                    Divider()
                    settings($store.photoPrintSettings, session)
                        .frame(width: 320)
                        .disabled(session.isPrinting)
                }
                Divider()
                footer(session)
            }
            .frame(width: 780, height: 600)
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

    private func text(_ key: String, _ fallback: String) -> String { L10n.catalogueTitle("windows.photoprint." + key, fallback: fallback) }

    private func settings(_ settings: Binding<PhotoPrintSettings>, _ session: PhotoPrintSession) -> some View {
        Form {
            Section {
                // jnl-feature: sequence.compose
                Button {
                    store.beginFrameSequence()
                } label: {
                    Label(store.title(for: .composeFrames), systemImage: "rectangle.split.3x1")
                }
                .disabled(store.sequenceBlock != nil)
                .accessibilityHint(store.sequenceBlock?.text ?? "")
            } footer: {
                if let block = store.sequenceBlock { Text(block.text) }
            }
            Section {
                // jnl-feature: photoprint.fit
                Picker(text("fit", "照片大小"), selection: settings.fit) {
                    Text(text("fit.paper", "适合纸张")).tag(PrintFit.paper)
                    Text(text("fit.fill", "填满")).tag(PrintFit.fill)
                }
                .pickerStyle(.segmented)
                // jnl-feature: photoprint.margin
                LabeledContent(text("margin", "边距")) {
                    Slider(value: settings.margin, in: PhotoPrintSettings.marginRange, step: 1)
                        .labelsHidden()
                        .accessibilityLabel(text("margin", "边距"))
                    Text(text("marginValue", "%@ 毫米").replacingOccurrences(of: "%@", with: "\(Int(settings.wrappedValue.margin))"))
                        .monospacedDigit()
                        .frame(width: 58, alignment: .trailing)
                }
                LabeledContent(text("paper", "预览纸张")) { Text(store.printerPaper.title) }
            } footer: {
                if settings.wrappedValue.fit == .fill {
                    Text(text("fillHint", "照片会铺满边距以内的整张纸，放不下的部分会被裁掉。"))
                        .foregroundStyle(.secondary)
                }
            }
            // jnl-feature: photoprint.left
            if !session.offline.isEmpty || !session.undeveloped.isEmpty {
                Section {
                    if !session.offline.isEmpty { left("offline", "原片已离线，不会打印：%@", session.offline) }
                    if !session.undeveloped.isEmpty { left("undeveloped", "还没有显影，不会打印：%@", session.undeveloped) }
                }
            }
            Section {
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text(text("hint", "每页一张，自动选择横竖方向。打印机、纸张和份数在下一步的系统打印窗口里选择。"))
                    Text(text("colour", "照片以 sRGB 发送，颜色由打印机驱动管理，不保证与屏幕一致。"))
                }
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func left(_ key: String, _ fallback: String, _ names: [String]) -> some View {
        Label(text(key, fallback).replacingOccurrences(of: "%@", with: names.joined(separator: ", ")), systemImage: "exclamationmark.triangle")
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func footer(_ session: PhotoPrintSession) -> some View {
        HStack(spacing: 12) {
            if let printed = session.printed {
                // jnl-feature: photoprint.progress
                ProgressView(value: session.fraction) {
                    Text(StudioMessage("photoprint.progress", "正在打印 %@ / %@", printed, session.assetIDs.count).text)
                        .font(.callout)
                        .monospacedDigit()
                }
                // jnl-feature: photoprint.cancel
                Button("取消") { store.cancelPhotoPrint() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("取消") { store.endPhotoPrint() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Text(StudioMessage("photoprint.count", "共 %@ 页", session.assetIDs.count).text)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                // jnl-feature: photoprint.print
                Button {
                    store.printPhotos()
                } label: {
                    Label(text("print", "打印…"), systemImage: "printer")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

private struct PhotoPrintPreview: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let settings: PhotoPrintSettings
    let page: Int
    let paper: PrinterPaper
    @State private var picture: StudioImage?

    private struct Input: Equatable {
        let settings: PhotoPrintSettings
        let page: Int
        let paper: PrinterPaper
        let edge: CGFloat
    }

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / paper.width, proxy.size.height / paper.height)
            let size = CGSize(width: paper.width * scale, height: paper.height * scale)
            ZStack {
                Rectangle().fill(.white)
                if let picture {
                    Image(nsImage: picture.nsImage)
                        .resizable()
                        .interpolation(.high)
                }
            }
            .frame(width: size.width, height: size.height)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Input(settings: settings, page: page, paper: paper, edge: max(size.width, size.height))) {
                guard size.width > 1 else { return }
                if let image = try? await store.photoPrintPreview(
                    settings, page: page, maxDimension: Int(max(size.width, size.height) * displayScale)
                ), !Task.isCancelled { picture = image }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.catalogueTitle("windows.photoprint.preview", fallback: "打印预览") + ", \(page + 1)")
    }
}
