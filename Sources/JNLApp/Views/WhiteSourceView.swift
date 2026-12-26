import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ value: Any? = nil) -> String {
    L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map { "\($0)" } ?? "")
}

/// The rolls that can lend their white, and three photos before and after.
// jnl-feature: white.source
struct WhiteSourceView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.whiteSource {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("whiteSource.title", "白点取自另一卷")).font(.headline)
                    Text(session.current.map { session.title + " · " + text("whiteSource.current", "现在取自「%@」", $0) } ?? session.title)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
                Divider()
                HStack(alignment: .top, spacing: 20) {
                    list(session)
                    samples(session)
                }
                .padding(20)
                Divider()
                footer(session)
            }
            .frame(width: 760, height: 560)
            .background(.ultraThinMaterial)
        }
    }

    // jnl-feature: white.choice
    private func list(_ session: WhiteSourceSession) -> some View {
        List(selection: Binding(get: { session.selected }, set: { if let id = $0 { store.chooseWhiteSource(id) } })) {
            ForEach(session.choices) { choice in
                VStack(alignment: .leading, spacing: 1) {
                    Text(choice.white.name).lineLimit(1)
                    Text(choice.filmStock + " · " + text("whiteSource.frames", "%@ 张一致", choice.white.frames))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if !choice.hasSameCamera {
                        Label(text("whiteSource.camera", "另一台相机翻拍，颜色可能不准"), systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else if !choice.hasSameStock {
                        Label(text("whiteSource.stock", "另一种胶片，颜色可能不准"), systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
                .tag(choice.id)
            }
        }
        .scrollContentBackground(.hidden)
        .frame(width: 270)
        .accessibilityLabel(text("whiteSource.list", "可用的胶卷"))
        .overlay { if session.isSearching { ProgressView().controlSize(.small) } }
    }

    // jnl-feature: white.picture
    private func samples(_ session: WhiteSourceSession) -> some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 10) {
            GridRow {
                Text(text("whiteSource.before", "现在"))
                Text(text("whiteSource.after", "之后"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            ForEach(session.samples, id: \.self) { id in
                let name = store.asset(id: id)?.filenameStem ?? ""
                GridRow {
                    WhitePicture(id: id, picture: .before, choice: nil).accessibilityLabel(name + " " + text("whiteSource.before", "现在"))
                    WhitePicture(id: id, picture: .after, choice: session.selected).accessibilityLabel(name + " " + text("whiteSource.after", "之后"))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .opacity(session.samples.isEmpty ? 0 : 1)
    }

    private func footer(_ session: WhiteSourceSession) -> some View {
        HStack(spacing: 12) {
            Text(store.whiteSourceSummary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            Spacer()
            if session.current != nil {
                // jnl-feature: white.remove
                Button(text("windows.white.remove", "恢复本卷")) { store.removeWhiteSource() }
            }
            Button("取消") { store.endWhiteSource() }
                .keyboardShortcut(.cancelAction)
            // jnl-feature: white.apply
            Button(text("windows.white.apply", "使用")) { store.applyWhiteSource() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(session.selected == nil)
        }
        .padding(16)
    }
}

private struct WhitePicture: View {
    @Environment(LibraryStore.self) private var store
    let id: UUID
    let picture: MatchPicture
    let choice: UUID?
    @State private var image: StudioImage?

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(AppTheme.mat)
            .overlay {
                if let image {
                    Image(decorative: image.cgImage, scale: 1).resizable().interpolation(.high).scaledToFit().padding(4)
                }
            }
            .frame(height: 118)
            .accessibilityElement()
            .task(id: choice) {
                guard let new = try? await store.whiteSourcePicture(picture, of: id), !Task.isCancelled else { return }
                image = new
            }
    }
}
