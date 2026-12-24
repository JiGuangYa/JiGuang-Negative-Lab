import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ value: Any? = nil) -> String {
    L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map { "\($0)" } ?? "")
}

/// A roll as it would look level. Pointing at a frame shows it as it is now,
/// with the edges it was judged by.
// jnl-feature: level.show
struct LevelView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.level {
            VStack(spacing: 0) {
                header(session)
                Divider()
                ScrollView {
                    // jnl-feature: level.frame
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 196), spacing: 14)], spacing: 16) {
                        ForEach(session.frames) { frame in
                            if let asset = store.asset(id: frame.id) {
                                LevelCard(session: session, frame: frame, asset: asset)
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

    private func header(_ session: LevelSession) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(text("level.title", "自动扶正")).font(.headline)
                Text(session.title.isEmpty ? " " : session.title)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            // jnl-feature: level.reference
            Picker(text("windows.level.reference", "参考"), selection: Binding(
                get: { store.level?.reference ?? .automatic },
                set: { store.setLevelReference($0) }
            )) {
                ForEach(LevelReference.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help(text("level.referenceHelp", "“自动”先找画面中的地平线和墙角，找不到时改用画格边缘"))
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
    }

    private func footer(_ session: LevelSession) -> some View {
        let included = session.included.count
        let tilted = session.count(.tilted)
        return HStack(spacing: 12) {
            if session.pending > 0 {
                // jnl-feature: level.progress
                ProgressView(value: Double(session.frames.count - session.pending), total: Double(session.frames.count))
                    .frame(width: 120)
                    .accessibilityLabel(text("windows.level.progress", "正在查看画格"))
            }
            Text(store.levelSummary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            Spacer()
            // jnl-feature: level.all
            Button(included == tilted && tilted > 0 ? text("level.none", "全不选") : text("windows.level.all", "全选")) {
                store.includeAllLevelFrames(included != tilted)
            }
            .disabled(tilted == 0)
            Button("取消") { store.endLevel() }
                .keyboardShortcut(.cancelAction)
            // jnl-feature: level.apply
            Button(included == 0 ? text("windows.level.apply", "扶正") : text("level.applyCount", "扶正 %@ 张", included)) {
                store.applyLevel()
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(included == 0)
        }
        .padding(16)
    }
}

private struct LevelCard: View {
    @Environment(LibraryStore.self) private var store
    @Environment(ThumbnailCache.self) private var cache
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isPointed = false
    let session: LevelSession
    let frame: LevelSession.Frame
    let asset: FilmAsset

    var body: some View {
        let status = session.status(frame)
        let isIncluded = session.isIncluded(frame)
        let turn = isIncluded && !isPointed ? (session.reading(frame)?.degrees ?? 0) - frame.current : 0
        Button {
            store.includeLevelFrame(frame.id, !isIncluded)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                ZStack {
                    AppTheme.mat
                    picture(turn)
                        .padding(4)
                }
                .aspectRatio(1.4, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isIncluded ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator), lineWidth: isIncluded ? 2 : 1)
                }
                .overlay(alignment: .topTrailing) {
                    if status == .tilted {
                        Image(systemName: isIncluded ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(.white, isIncluded ? AnyShapeStyle(.tint) : AnyShapeStyle(.white))
                            .shadow(color: .black.opacity(0.5), radius: 2)
                            .padding(8)
                    }
                }
                HStack(spacing: 6) {
                    Text(asset.filenameStem)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if status == .waiting {
                        ProgressView().controlSize(.mini)
                    } else {
                        Text(store.levelLabel(frame))
                            .foregroundStyle(status == .tilted ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                            .monospacedDigit()
                            .fixedSize()
                    }
                }
                .font(.callout)
                .padding(.horizontal, 2)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isPointed = $0 }
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: turn)
        .help(store.levelDetails(frame))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(asset.filenameStem)
        .accessibilityValue(store.levelDetails(frame))
        .accessibilityAddTraits(isIncluded ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.includeLevelFrame(frame.id, !isIncluded) }
    }

    @ViewBuilder
    private func picture(_ turn: Double) -> some View {
        if let size = cache.images[asset.id]?.size, size.width > 0, size.height > 0 {
            let aspect = size.width / size.height
            ThumbnailImageView(asset: asset, sourceMissing: false, inset: 0)
                .overlay {
                    if isPointed { LevelLines(lines: store.levelLines(frame)) }
                }
                .rotationEffect(.degrees(turn))
                .scaleEffect(1 / StraightenGeometry.cropScale(aspect: aspect, degrees: turn))
                .aspectRatio(aspect, contentMode: .fit)
                .clipped()
        } else {
            ThumbnailImageView(asset: asset, sourceMissing: false, inset: 0)
        }
    }
}

private struct LevelLines: View {
    let lines: [LevelLine]

    var body: some View {
        Canvas { context, size in
            var path = Path()
            for line in lines {
                path.move(to: CGPoint(x: line.start.x * size.width, y: line.start.y * size.height))
                path.addLine(to: CGPoint(x: line.end.x * size.width, y: line.end.y * size.height))
            }
            context.stroke(path, with: .color(.black.opacity(0.55)), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            context.stroke(path, with: .color(.yellow), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
