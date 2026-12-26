import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ value: Any? = nil) -> String {
    L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map { "\($0)" } ?? "")
}

/// An album for the browser: the page on the left, what goes into it on the
/// right.
// jnl-feature: webalbum.show
struct WebAlbumView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        if let session = store.webAlbum {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    WebAlbumPreview(session: session, style: store.webAlbumRecipe.style)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    settings($store.webAlbumRecipe, session)
                        .frame(width: CGFloat(348).withText)
                        .disabled(session.isWriting)
                }
                Divider()
                footer(session)
            }
            .frame(width: 960, height: 680)
            .background(.ultraThinMaterial)
            .interactiveDismissDisabled(session.isWriting)
        }
    }

    private func settings(_ recipe: Binding<WebAlbumRecipe>, _ session: WebAlbumSession) -> some View {
        Form {
            Section {
                // jnl-feature: webalbum.title
                TextField(text("windows.webalbum.title", "标题"), text: Binding(
                    get: { store.webAlbum?.title ?? "" },
                    set: { store.describeWebAlbum(title: $0, note: store.webAlbum?.note ?? "") }
                ))
                // jnl-feature: webalbum.note
                TextField(text("windows.webalbum.note", "前言"), text: Binding(
                    get: { store.webAlbum?.note ?? "" },
                    set: { store.describeWebAlbum(title: store.webAlbum?.title ?? "", note: $0) }
                ), prompt: Text(text("webalbum.noteHint", "写给看照片的人，可以留空")), axis: .vertical)
                .lineLimit(3...6)
                // jnl-feature: webalbum.style
                Picker(text("windows.webalbum.style", "底色"), selection: recipe.style) {
                    ForEach(StudioOptions.webAlbumStyles) { Text($0.title).tag($0) }
                }
            }
            // jnl-feature: webalbum.captions
            Section(text("windows.webalbum.captions", "照片说明")) {
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                          spacing: 8) {
                    ForEach(StudioOptions.webAlbumCaptions) { field in
                        Toggle(field.title, isOn: Binding(
                            get: { recipe.wrappedValue.captions.contains(field) },
                            set: { shown in
                                var value = recipe.wrappedValue
                                value.captions = value.captions.filter { $0 != field } + (shown ? [field] : [])
                                recipe.wrappedValue = value.normalized
                            }
                        ))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Section {
                // jnl-feature: webalbum.packaging
                Picker(text("windows.webalbum.packaging", "存为"), selection: recipe.packaging) {
                    ForEach(StudioOptions.webAlbumPackagings) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                // jnl-feature: webalbum.size
                Picker(text("windows.webalbum.size", "照片长边"), selection: recipe.longEdge) {
                    ForEach(StudioOptions.webAlbumLongEdges, id: \.self) { Text(verbatim: "\($0) px").tag($0) }
                }
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(recipe.wrappedValue.packaging == .folder
                        ? text("webalbum.folderHint", "网页和照片放在一个文件夹里，适合上传到自己的网站，或拷到移动硬盘。")
                        : text("webalbum.fileHint", "照片都装进一个 HTML 文件，适合直接发给朋友，双击即可观看。"))
                    if session.leftOut > 0 {
                        Text(text("webalbum.leftOut", "另有 %@ 张没有去色罩或原片离线，不会放入相册。", session.leftOut))
                    }
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func footer(_ session: WebAlbumSession) -> some View {
        HStack(spacing: 12) {
            if let written = session.written {
                // jnl-feature: webalbum.progress
                ProgressView(value: session.fraction) {
                    Text(text("windows.webalbum.progress", "正在制作网页相册") + "  \(written) / \(session.assetIDs.count)")
                        .font(.callout)
                        .monospacedDigit()
                }
                // jnl-feature: webalbum.cancel
                Button("取消") { store.cancelWebAlbum() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button(session.file == nil ? "取消" : "完成") { store.endWebAlbum() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if let file = session.file {
                    Label(file.lastPathComponent == "index.html" ? file.deletingLastPathComponent().lastPathComponent
                        : file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green, .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    // jnl-feature: webalbum.reveal
                    Button("在访达中显示") { store.revealWebAlbum() }
                }
                // jnl-feature: webalbum.save
                Button {
                    store.writeWebAlbumWithPanel()
                } label: {
                    Label(text("windows.webalbum.save", "导出相册…"), systemImage: "square.and.arrow.down")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}

/// The top of the page, drawn from the thumbnails of the library.
// jnl-feature: webalbum.preview
private struct WebAlbumPreview: View {
    @Environment(LibraryStore.self) private var store
    @Environment(ThumbnailCache.self) private var cache
    @Environment(\.colorScheme) private var colorScheme
    let session: WebAlbumSession
    let style: WebAlbumStyle

    var body: some View {
        let isDark = style == .dark || (style == .system && colorScheme == .dark)
        let ink = isDark ? Color(white: 0.925) : Color(white: 0.11)
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 8) {
                    Text(session.title.isEmpty ? " " : session.title)
                        .font(.system(size: 26, weight: .semibold))
                        .multilineTextAlignment(.center)
                    if !session.details.isEmpty {
                        Text(session.details).font(.callout).opacity(0.62).multilineTextAlignment(.center)
                    }
                    if !session.note.isEmpty {
                        Text(session.note).frame(maxWidth: 400, alignment: .leading).padding(.top, 8)
                    }
                }
                .foregroundStyle(ink)
                .padding(EdgeInsets(top: 44, leading: 24, bottom: 4, trailing: 24))
                PhotoWall(rowHeight: 118, spacing: 5) {
                    ForEach(session.assetIDs.prefix(24).compactMap { store.asset(id: $0) }) { asset in
                        ThumbnailImageView(asset: asset, sourceMissing: false, inset: 0)
                            .photoShape(cache.images[asset.id].map { $0.size.width / max(1, $0.size.height) } ?? 1.5)
                    }
                }
                .padding(.horizontal, 5)
                if session.assetIDs.count > 24 {
                    Text(text("webalbum.more", "还有 %@ 张", session.assetIDs.count - 24))
                        .font(.callout)
                        .foregroundStyle(ink.opacity(0.62))
                }
            }
            .padding(.bottom, 24)
        }
        .background(isDark ? Color(red: 17 / 255, green: 17 / 255, blue: 18 / 255) : Color(red: 251 / 255, green: 250 / 255, blue: 248 / 255))
        .environment(\.colorScheme, isDark ? .dark : .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text("windows.webalbum.preview", "相册预览"))
    }
}

/// Rows of one height that fill the width, as the page lays them out.
private struct PhotoWall: Layout {
    let rowHeight: CGFloat
    let spacing: CGFloat

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var result = [CGRect]()
        var row = [CGFloat]()
        var y: CGFloat = 0
        func close(isLast: Bool) {
            guard !row.isEmpty else { return }
            let room = width - spacing * CGFloat(row.count - 1)
            let full = room / row.reduce(0, +)
            let height = isLast ? min(rowHeight, full) : full
            var x: CGFloat = 0
            for shape in row {
                result.append(CGRect(x: x, y: y, width: shape * height, height: height))
                x += shape * height + spacing
            }
            y += height + spacing
            row.removeAll()
        }
        for subview in subviews {
            let shape = subview[PhotoShape.self]
            // As in the page: a photo that does not fit starts the next row.
            if (row.reduce(0, +) + shape) * rowHeight + spacing * CGFloat(row.count) > width { close(isLast: false) }
            row.append(shape)
        }
        close(isLast: true)
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions(by: CGSize(width: 560, height: 0)).width
        return CGSize(width: width, height: frames(width, subviews).last?.maxY ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}

private struct PhotoShape: LayoutValueKey {
    static let defaultValue: CGFloat = 1.5
}

private extension View {
    func photoShape(_ value: CGFloat) -> some View { layoutValue(key: PhotoShape.self, value: value) }
}
