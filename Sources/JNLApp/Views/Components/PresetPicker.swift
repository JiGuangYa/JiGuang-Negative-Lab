import AppKit
import JNLCore
import JNLStudio
import SwiftUI

/// The presets with a small picture of the photo in front. The pointer or the
/// arrow keys show one on the photo; a click or Return uses it.
// jnl-feature: preset.preview
struct PresetPicker: View {
    @Environment(LibraryStore.self) private var store
    @State private var isOpen = false

    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "camera.filters")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(store.activeDevelopmentPreset.map { L10n.text($0.name) } ?? L10n.text("选择显影外观"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.label)
                        .lineLimit(1)
                    Text(store.partiallyAppliedPresetID != nil
                         ? L10n.text("LUT 不可用，已按无 LUT 套用")
                         : store.activeDevelopmentPreset.map { L10n.text($0.summary) } ?? L10n.text("调整后可存为个人预设"))
                        .font(.system(size: 10))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .contentShape(.rect)
            .jnlGlass(cornerRadius: 9, interactive: true)
        }
        .buttonStyle(.plain)
        .disabled(!store.control(.preset).isEnabled(in: store))
        .accessibilityLabel("显影预设：\(store.activeDevelopmentPreset.map { L10n.text($0.name) } ?? "未选择")")
        // Below the button, so that the photo stays in view.
        .popover(isPresented: $isOpen, arrowEdge: .bottom) {
            PresetList { isOpen = false }
        }
        .onChange(of: isOpen) { _, open in if !open { store.endPresetPreview() } }
        .onChange(of: store.selectedAssetID) { _, _ in isOpen = false }
        .onDisappear { store.endPresetPreview() }
    }
}

private struct PresetList: View {
    @Environment(LibraryStore.self) private var store
    let close: () -> Void
    @State private var highlighted: UUID?
    @FocusState private var isFocused: Bool
    /// Where the pointer rested when an arrow key moved the list below it.
    @State private var resting: CGPoint?

    private var presets: [DevelopmentPreset] { store.builtInDevelopmentPresets + store.customDevelopmentPresets }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    heading("windows.preset.builtIn", "内置外观")
                    ForEach(store.builtInDevelopmentPresets) { row($0) }
                    heading("windows.preset.custom", "自定义").padding(.top, 6)
                    if store.customDevelopmentPresets.isEmpty {
                        Text(L10n.catalogueTitle("windows.preset.none", fallback: "尚无自定义预设"))
                            .font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 8)
                    }
                    ForEach(store.customDevelopmentPresets) { row($0) }
                }
                .padding(8)
            }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                move(press.key == .upArrow ? -1 : 1, reader)
                return .handled
            }
            .onKeyPress(.return) {
                guard let highlighted else { return .ignored }
                choose(highlighted)
                return .handled
            }
        }
        .frame(width: 280, height: min(460, CGFloat(presets.count) * 50 + 90))
        .onAppear {
            highlighted = store.activeDevelopmentPresetID
            isFocused = true
        }
    }

    private func heading(_ key: String, _ fallback: String) -> some View {
        Text(L10n.catalogueTitle(key, fallback: fallback))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ preset: DevelopmentPreset) -> some View {
        Button { choose(preset.id) } label: {
            HStack(spacing: 9) {
                PresetThumbnail(id: preset.id)
                VStack(alignment: .leading, spacing: 1) {
                    Text(L10n.text(preset.name)).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(L10n.text(preset.summary)).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                if store.activeDevelopmentPresetID == preset.id {
                    Image(systemName: "checkmark").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tint)
                } else if store.partiallyAppliedPresetID == preset.id {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 48)
            .background(highlighted == preset.id ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(L10n.text(preset.summary))
        .id(preset.id)
        .onHover { inside in
            if inside {
                guard resting != NSEvent.mouseLocation else { return }
                highlighted = preset.id
                store.previewPreset(preset.id)
            } else if highlighted == preset.id {
                highlighted = nil
                store.previewPreset(nil)
            }
        }
        .accessibilityLabel(L10n.text(preset.name))
        .accessibilityHint(L10n.text(preset.summary))
        .accessibilityAddTraits(store.activeDevelopmentPresetID == preset.id ? .isSelected : [])
    }

    private func move(_ step: Int, _ reader: ScrollViewProxy) {
        guard !presets.isEmpty else { return }
        let index = presets.firstIndex { $0.id == highlighted }
        let next = index.map { min(presets.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : presets.count - 1)
        resting = NSEvent.mouseLocation
        highlighted = presets[next].id
        store.previewPreset(presets[next].id)
        reader.scrollTo(presets[next].id)
    }

    private func choose(_ id: UUID) {
        store.applyPresetFromList(id)
        close()
    }
}

private struct PresetThumbnail: View {
    @Environment(LibraryStore.self) private var store
    let id: UUID
    @State private var image: StudioImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
            if let image { Image(decorative: image.cgImage, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .frame(width: 58, height: 40)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: store.selectedAsset?.adjustments) {
            if let picture = try? await store.presetPicture(id, maxDimension: LibraryStore.presetThumbnailDimension),
               !Task.isCancelled { image = picture }
        }
    }
}
