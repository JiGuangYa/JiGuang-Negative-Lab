import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ value: Any? = nil) -> String {
    L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map { "\($0)" } ?? "")
}

/// Photos as they would look next to the one in front. Pointing at one shows
/// it as it is now.
// jnl-feature: match.show
struct MatchView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.match {
            VStack(spacing: 0) {
                header(session)
                Divider()
                ScrollView {
                    // jnl-feature: match.frame
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 14)], spacing: 16) {
                        ForEach(session.frames) { frame in
                            if let asset = store.asset(id: frame.id) {
                                MatchCard(session: session, frame: frame, name: asset.filenameStem)
                            }
                        }
                    }
                    .padding(20)
                }
                Divider()
                footer(session)
            }
            .frame(width: 940, height: 680)
            .background(.ultraThinMaterial)
        }
    }

    private func header(_ session: MatchSession) -> some View {
        HStack(spacing: 16) {
            MatchPictureView(id: session.reference, picture: .before, key: nil)
                .frame(width: 126, height: 90)
                .background(AppTheme.mat)
                .clipShape(.rect(cornerRadius: 8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) {
                    Text(text("match.title", "按参考照片统一")).font(.headline)
                    GuideButton("match")
                }
                Text(text("match.reference", "参考") + " " + (store.asset(id: session.reference)?.filenameStem ?? ""))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(text("match.compare", "指向照片可查看调整前"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            // jnl-feature: match.brightness
            Toggle(text("match.brightness", "亮度"), isOn: Binding(
                get: { store.match?.brightness ?? true }, set: { store.setMatch(brightness: $0) }
            ))
            .toggleStyle(.switch)
            .textControlSize(.small)
            // jnl-feature: match.colour
            Toggle(text("match.colour", "冷暖"), isOn: Binding(
                get: { store.match?.colour ?? true }, set: { store.setMatch(colour: $0) }
            ))
            .toggleStyle(.switch)
            .textControlSize(.small)
            // jnl-feature: match.strength
            HStack(spacing: 8) {
                Text(text("match.strength", "强度"))
                Slider(value: Binding(get: { store.match?.strength ?? 1 }, set: { store.setMatch(strength: $0) }), in: 0...1)
                    .frame(width: 130)
                    .accessibilityLabel(text("match.strength", "强度"))
                    .accessibilityValue(percent(session))
                Text(percent(session))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: CGFloat(42).withText, alignment: .trailing)
            }
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
    }

    private func percent(_ session: MatchSession) -> String { "\(Int((session.strength * 100).rounded()))%" }

    private func footer(_ session: MatchSession) -> some View {
        let count = session.pending == 0 ? session.changes.count : 0
        return HStack(spacing: 12) {
            if session.pending > 0 {
                // jnl-feature: match.progress
                ProgressView(value: Double(session.frames.count - session.pending), total: Double(session.frames.count))
                    .frame(width: 120)
                    .accessibilityLabel(text("match.progress", "正在比较照片"))
            }
            Text(store.matchSummary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            Spacer()
            Button("取消") { store.endMatch() }
                .keyboardShortcut(.cancelAction)
            // jnl-feature: match.apply
            Button(count == 0 ? text("match.apply", "统一") : text("match.applyCount", "统一 %@ 张", count)) { store.applyMatch() }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(count == 0)
        }
        .padding(16)
    }
}

private struct MatchCard: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPointed = false
    let session: MatchSession
    let frame: MatchSession.Frame
    let name: String

    var body: some View {
        let label = store.matchLabel(frame)
        let status = session.status(frame)
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                AppTheme.mat
                MatchPictureView(id: frame.id, picture: .before, key: nil)
                if let full = session.full(frame), full != frame.start {
                    MatchPictureView(id: frame.id, picture: .after, key: full)
                        .opacity(isPointed ? 0 : session.strength)
                }
            }
            .aspectRatio(1.4, contentMode: .fit)
            .clipShape(.rect(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.separator) }
            HStack(spacing: 6) {
                Text(name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if status == .waiting { ProgressView().controlSize(.mini) }
                if status == .light {
                    Text(text("match.status.light", "只统一亮度")).foregroundStyle(.secondary).fixedSize()
                }
            }
            .font(.callout)
            Text(label.isEmpty ? " " : label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .onHover { isPointed = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.18), value: isPointed)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([status == .light ? text("match.status.light", "只统一亮度") : "", label].filter { !$0.isEmpty }.joined(separator: " · "))
    }
}

private struct MatchPictureView: View {
    @Environment(LibraryStore.self) private var store
    let id: UUID
    let picture: MatchPicture
    /// The settings the picture is drawn with.
    let key: LookMatch.Values?
    @State private var image: StudioImage?

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image.cgImage, scale: 1).resizable().interpolation(.high).scaledToFit()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(4)
        .task(id: key) {
            guard let new = try? await store.matchPicture(picture, of: id), !Task.isCancelled else { return }
            image = new
        }
    }
}
