import SwiftUI
import JNLStudio

// jnl-feature: rig.retakes
struct RetakesView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.retakes {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(text("retake.title")).font(.headline)
                    Text(session.name).foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    if !session.groups.isEmpty {
                        Text("\(session.reviewed + 1) / \(session.groups.count + session.reviewed)").monospacedDigit()
                    }
                }
                if let progress = session.progress {
                    ProgressView(text("retake.busy"), value: Double(progress.completed), total: Double(progress.total ?? 1))
                    Text(progress.filename).lineLimit(1).foregroundStyle(.secondary)
                } else if let group = session.groups.first {
                    RetakeReview(group: group, canEdit: session.canEdit).id(group.id)
                } else {
                    Text(text(session.reviewed == 0 ? "retake.none" : "retake.reviewed"))
                }
                HStack {
                    if session.skipped > 0 {
                        Text(text("retake.skipped", String(session.skipped))).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(text(session.progress == nil ? "windows.done" : "windows.cancel")) { store.closeRetakes() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .buttonStyle(.glass)
            .padding(20)
            .frame(width: 616)
            .background(.ultraThinMaterial)
        }
    }
}

private func text(_ key: String, _ value: String = "") -> String {
    L10n.catalogueTitle(key, fallback: key).replacingOccurrences(of: "%@", with: value)
}

private struct RetakeReview: View {
    @Environment(LibraryStore.self) private var store
    let group: RetakeGroup
    let canEdit: Bool
    @State private var keep: UUID?
    @State private var source: UUID?

    var body: some View {
        Text(text(canEdit ? "retake.hint" : "retake.readOnly"))
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        ScrollView {
            VStack(spacing: 6) {
                ForEach(group.shots) { shot in
                    if let asset = store.asset(withID: shot.id) {
                        Button {
                            keep = shot.id
                            source = nil
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: keep == shot.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(keep == shot.id ? Color.accentColor : Color.secondary)
                                    .accessibilityHidden(true)
                                ThumbnailImageView(asset: asset, sourceMissing: store.isSourceMissing(asset))
                                    .frame(width: 114, height: 76).clipShape(.rect(cornerRadius: 5))
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(asset.filename).lineLimit(1).truncationMode(.middle)
                                    Text(asset.capturedAt?.formatted(date: .abbreviated, time: .standard) ?? text("retake.unknown"))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 5) {
                                    Text(text("retake.focus", String(shot.focus))).monospacedDigit()
                                    if shot.id == group.shots.first?.id { Text(text("retake.best")).foregroundStyle(.tint) }
                                }
                            }
                            .padding(8)
                            .background(keep == shot.id ? Color.accentColor.opacity(0.1) : Color.secondary.opacity(0.06),
                                        in: .rect(cornerRadius: 10))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .disabled(!canEdit)
                        .accessibilityAddTraits(keep == shot.id ? .isSelected : [])
                    }
                }
            }
        }
        .frame(height: min(284, CGFloat(group.shots.count * 98)))
        if let keep, let asset = store.asset(withID: keep) {
            Picker(text("retake.transfer"), selection: $source) {
                Text(text("retake.own")).tag(nil as UUID?)
                ForEach(group.shots.filter { $0.id != keep }) { shot in
                    if let other = store.asset(withID: shot.id) {
                        Text(other.filename).tag(Optional(shot.id))
                    }
                }
            }
            .disabled(store.isHeld(keep))
            if source != nil { Text(text("retake.local")).font(.caption).foregroundStyle(.secondary) }
            if group.shots.contains(where: { store.isHeld($0.id) }) {
                Text(text("retake.locked")).font(.caption).foregroundStyle(.secondary)
            }
            Text(text("retake.confirm", asset.filename)).fixedSize(horizontal: false, vertical: true)
        }
        HStack {
            Button(text("retake.survey")) { store.surveyRetakes(group.id) }
                .disabled(group.shots.count > 9)
                .help(text(group.shots.count > 9 ? "retake.tooMany" : "retake.survey"))
            Button(text("retake.all")) { store.dismissRetakeGroup(group.id) }
            Spacer()
            Button(text("retake.trash"), role: .destructive) {
                if let keep { store.keepRetake(group: group.id, keep: keep, adjustmentsFrom: source) }
            }
            .disabled(!canEdit || keep == nil || group.shots.allSatisfy { $0.id == keep || store.isHeld($0.id) })
        }
    }
}
