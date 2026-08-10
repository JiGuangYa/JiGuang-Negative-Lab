import AppKit
import SwiftUI

struct ContactSheetView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text(store.selectedRoll?.name ?? "未选择胶卷")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(AppTheme.label)
                    Text("·")
                        .foregroundStyle(AppTheme.tertiaryLabel)
                    Text("\(store.filteredAssets.count) 张")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                    Spacer()
                    Image(systemName: "square.grid.2x2")
                    Image(systemName: "line.3.horizontal.decrease")
                    Image(systemName: "arrow.up.arrow.down")
                }
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryLabel)

                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                    TextField("搜索", text: $store.searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .onSubmit { Task { await store.loadThumbnails() } }
                    if !store.searchText.isEmpty {
                        Button {
                            store.searchText = ""
                            Task { await store.loadThumbnails() }
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 28)
                .jnlGlass(cornerRadius: 7, interactive: true)
            }
            .padding(.horizontal, 12)
            .padding(.top, 16)
            .padding(.bottom, 12)

            Divider().overlay(AppTheme.divider)

            if store.filteredAssets.isEmpty {
                ContentUnavailableView {
                    Label("没有胶片", systemImage: "film")
                } description: {
                    Text("导入 RAW 或扫描文件以开始显影")
                } actions: {
                    Button("导入胶片") { store.importWithPanel() }
                        .buttonStyle(.glassProminent)
                }
            } else {
                GeometryReader { proxy in
                    let columnCount = proxy.size.width >= 360 ? 4 : 3
                    let columns = Array(
                        repeating: GridItem(.flexible(minimum: 78), spacing: 8),
                        count: columnCount
                    )

                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 9) {
                            ForEach(Array(store.filteredAssets.enumerated()), id: \.element.id) { index, asset in
                                Button {
                                    let mode = currentSelectionMode()
                                    Task { await store.selectAsset(asset.id, mode: mode) }
                                } label: {
                                    ContactSheetCell(
                                        asset: asset,
                                        index: index + 1,
                                        image: store.thumbnails[asset.id],
                                        selected: store.selectedAssetIDs.contains(asset.id)
                                    )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("第 \(index + 1) 张，\(asset.filename)")
                                .accessibilityAddTraits(store.selectedAssetIDs.contains(asset.id) ? .isSelected : [])
                                .contextMenu {
                                    Button(asset.isFavorite ? "取消收藏" : "收藏") {
                                        store.toggleFavorite(asset.id)
                                    }
                                    Button("导出") {
                                        Task {
                                            await store.selectAsset(asset.id)
                                            store.exportSelected()
                                        }
                                    }
                                }
                            }
                        }
                        .padding(12)
                    }
                }
            }
        }
        .background(AppTheme.panel.opacity(0.92))
    }

    private func currentSelectionMode() -> AssetSelectionMode {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift) { return .range }
        if modifiers.contains(.command) { return .toggle }
        return .single
    }
}

private struct ContactSheetCell: View {
    let asset: FilmAsset
    let index: Int
    let image: NSImage?
    let selected: Bool

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                Color.black.opacity(0.78)
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .tint(AppTheme.secondaryLabel)
                }
            }
            .aspectRatio(1.34, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))

            HStack(spacing: 3) {
                Text(String(format: "%03d", index))
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondaryLabel)
                Spacer()
                if asset.rating > 0 {
                    HStack(spacing: 0) {
                        ForEach(0..<min(5, asset.rating), id: \.self) { _ in
                            Image(systemName: "star.fill")
                                .font(.system(size: 6))
                        }
                    }
                    .foregroundStyle(.white.opacity(0.90))
                }
                if asset.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(.red.opacity(0.88))
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(selected ? 0.58 : 0.32))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(selected ? AppTheme.accent : Color.white.opacity(0.035), lineWidth: selected ? 2 : 0.5)
        }
        .contentShape(Rectangle())
    }
}
