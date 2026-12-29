import JNLStudio
import AppKit
import SwiftUI

// jnl-feature: shell.filmstrip
/// Horizontal strip of the visible photos below the preview. It mirrors the
/// contact-sheet selection, so it is most useful when that column is hidden.
struct BottomFilmstripView: View {
    @Environment(LibraryStore.self) private var store
    @FocusState private var focusedPhoto: UUID?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(store.filteredAssets.enumerated()), id: \.element.id) { index, asset in
                        Button {
                            let mode = currentSelectionMode()
                            Task { await store.selectAsset(asset.id, mode: mode) }
                        } label: {
                            FilmstripCell(
                                index: index + 1,
                                selected: store.selectedAssetIDs.contains(asset.id),
                                isPrimary: store.selectedAssetID == asset.id,
                                asset: asset,
                                sourceMissing: store.isSourceMissing(asset)
                            )
                        }
                        .buttonStyle(.plain)
                        .dragsOut(asset)
                        .focused($focusedPhoto, equals: asset.id)
                        .id(asset.id)
                        .accessibilityLabel(store.assetDescription(asset, index: index))
                        .accessibilityAddTraits(store.selectedAssetIDs.contains(asset.id) ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .onChange(of: store.selectedAssetID) { _, id in
                guard let id else { return }
                if focusedPhoto != nil { focusedPhoto = id }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            }
            .onChange(of: store.collectionKey, initial: true) {
                if let id = store.selectedAssetID { proxy.scrollTo(id, anchor: .center) }
            }
        }
        .frame(height: AppTheme.filmstripHeight)
        .background(.bar)
        .overlay(alignment: .top) {
            Divider()
        }
    }

    private func currentSelectionMode() -> AssetSelectionMode {
        let modifiers = NSEvent.modifierFlags
        return .resolve(shift: modifiers.contains(.shift), command: modifiers.contains(.command))
    }
}

private struct FilmstripCell: View {
    let index: Int
    let selected: Bool
    let isPrimary: Bool
    let asset: FilmAsset
    let sourceMissing: Bool

    var body: some View {
        VStack(spacing: 3) {
            ThumbnailImageView(
                asset: asset,
                sourceMissing: sourceMissing,
                inset: 2
            )
            .frame(width: 92, height: 66)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            HStack(spacing: 3) {
                Text(String(format: "%03d", index))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondaryLabel)
                Spacer(minLength: 0)
                if asset.rating > 0 {
                    Text("\(asset.rating)★")
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.yellow)
                }
                let label = FilmColorLabel(storedValue: asset.colorLabel)
                if label != .none {
                    ColorLabelDot(label: label, size: 6)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? AppTheme.selectedFill : Color.clear)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    selected ? AppTheme.accent.opacity(isPrimary ? 1 : 0.55) : Color.clear,
                    lineWidth: isPrimary ? 2 : 1.5
                )
        }
        .contentShape(Rectangle())
        .help(asset.filename)
    }
}
