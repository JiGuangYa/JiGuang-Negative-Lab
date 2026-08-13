import AppKit
import SwiftUI

struct BottomFilmstripView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(selectionLabel)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                Spacer()

                RatingControl(rating: store.selectedAsset?.rating ?? 0) { store.setRating($0) }

                HStack(spacing: 7) {
                    ForEach(0..<6, id: \.self) { index in
                        Circle()
                            .fill(labelColor(index))
                            .frame(width: 10, height: 10)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5))
                    }
                }

                Spacer()

                if store.isBatchRunning {
                    HStack(spacing: 8) {
                        ProgressView(value: store.batchState.fractionCompleted)
                            .frame(width: 96)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(store.batchState.progressLabel)
                            Text(store.batchState.currentFilename)
                                .foregroundStyle(AppTheme.tertiaryLabel)
                                .lineLimit(1)
                        }
                        .font(.system(size: 9.5, weight: .medium))
                        .frame(width: 112, alignment: .leading)

                        Button("取消") { store.cancelBatchOperation() }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                            .disabled(store.batchState.isCancelling)
                    }
                } else {
                    Button(batchButtonLabel) {
                        store.startBatchConversion()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.regular)
                    .disabled(store.batchConversionCandidates.isEmpty)

                    Button {
                        store.exportSelection()
                    } label: {
                        Label(exportLabel, systemImage: "square.and.arrow.up")
                            .frame(minWidth: 76)
                    }
                    .buttonStyle(.glassProminent)
                    .disabled(!store.canExportSelection)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: 48)

            Divider().overlay(AppTheme.divider)

            ScrollView(.horizontal) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(store.filteredAssets.enumerated()), id: \.element.id) { index, asset in
                        Button {
                            let mode = currentSelectionMode()
                            Task { await store.selectAsset(asset.id, mode: mode) }
                        } label: {
                            FilmstripCell(
                                image: store.thumbnails[asset.id],
                                index: index + 1,
                                selected: store.selectedAssetIDs.contains(asset.id),
                                rating: asset.rating,
                                sourceMissing: store.isSourceMissing(asset)
                            )
                        }
                        .buttonStyle(.plain)
                        .task(
                            id: FilmstripThumbnailTaskID(
                                assetID: asset.id,
                                isMissing: store.thumbnails[asset.id] == nil
                            )
                        ) {
                            await store.loadThumbnail(for: asset)
                        }
                        .accessibilityLabel("底部胶片条第 \(index + 1) 张，\(asset.filename)")
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.hidden)
        }
        .background(AppTheme.panel.opacity(0.96))
    }

    private var selectionLabel: String {
        "已选择 \(store.selectedAssetCount) 张（当前 \(store.filteredAssets.count) 张）"
    }

    private var exportLabel: String {
        store.selectedAssetCount > 1 ? "导出 \(store.selectedAssetCount) 张" : "导出"
    }

    private var batchButtonLabel: String {
        if store.selectedAssetIDs.count > 1 { return "处理所选" }
        return store.selectedSection == .roll ? "处理本卷" : "处理当前相簿"
    }

    private func labelColor(_ index: Int) -> Color {
        switch index {
        case 0: .gray.opacity(0.35)
        case 1: .red.opacity(0.85)
        case 2: .orange.opacity(0.85)
        case 3: .yellow.opacity(0.85)
        case 4: .green.opacity(0.85)
        default: AppTheme.accent.opacity(0.85)
        }
    }

    private func currentSelectionMode() -> AssetSelectionMode {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift) { return .range }
        if modifiers.contains(.command) { return .toggle }
        return .single
    }
}

private struct FilmstripThumbnailTaskID: Hashable {
    var assetID: UUID
    var isMissing: Bool
}

private struct RatingControl: View {
    let rating: Int
    let setRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { value in
                Button {
                    setRating(rating == value ? 0 : value)
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .font(.system(size: 11))
                        .foregroundStyle(value <= rating ? Color.white.opacity(0.92) : AppTheme.tertiaryLabel)
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityLabel("评分")
        .accessibilityValue("\(rating) 星")
    }
}

private struct FilmstripCell: View {
    let image: NSImage?
    let index: Int
    let selected: Bool
    let rating: Int
    let sourceMissing: Bool

    var body: some View {
        VStack(spacing: 4) {
            ZStack {
                Color.black.opacity(0.74)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                } else {
                    if sourceMissing {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .foregroundStyle(.orange)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
            }
            .frame(width: 96, height: 73)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            HStack(spacing: 2) {
                Text(String(format: "%03d", index))
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondaryLabel)
                Spacer()
                if rating > 0 {
                    Image(systemName: "star.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(.white.opacity(0.88))
                }
            }
            .padding(.horizontal, 3)
        }
        .padding(4)
        .background(Color.black.opacity(0.30), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? AppTheme.accent : Color.white.opacity(0.04), lineWidth: selected ? 2 : 0.5)
        }
    }
}
