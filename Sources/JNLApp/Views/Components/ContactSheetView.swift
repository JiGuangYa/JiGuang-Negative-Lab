import AppKit
import SwiftUI

struct ContactSheetView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    Text(store.collectionTitle)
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
                    Menu {
                        Picker("排序", selection: $store.sortOrder) {
                            ForEach(AssetSortOrder.allCases) { order in
                                Text(order.title).tag(order)
                            }
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .frame(width: 22, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .help("照片排序")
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
                    Label(emptyStateTitle, systemImage: emptyStateSymbol)
                } description: {
                    Text(emptyStateDescription)
                } actions: {
                    if store.selectedSection != .trash {
                        Button("导入胶片") { store.importWithPanel() }
                            .buttonStyle(.glassProminent)
                    }
                }
            } else {
                GeometryReader { proxy in
                    let columnCount = proxy.size.width >= 330 ? 4 : 3
                    let columns = Array(
                        repeating: GridItem(.flexible(minimum: 68), spacing: 8),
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
                                        selected: store.selectedAssetIDs.contains(asset.id),
                                        sourceMissing: store.isSourceMissing(asset)
                                    )
                                }
                                .buttonStyle(.plain)
                                .task(
                                    id: ContactThumbnailTaskID(
                                        assetID: asset.id,
                                        isMissing: store.thumbnails[asset.id] == nil
                                    )
                                ) {
                                    await store.loadThumbnail(for: asset)
                                }
                                .accessibilityLabel("第 \(index + 1) 张，\(asset.filename)")
                                .accessibilityAddTraits(store.selectedAssetIDs.contains(asset.id) ? .isSelected : [])
                                .contextMenu {
                                    if store.selectedSection == .trash {
                                        Button("恢复到图库") {
                                            Task {
                                                await store.selectAsset(asset.id)
                                                store.restoreSelectionFromTrash()
                                            }
                                        }
                                    } else {
                                        Button(asset.isFavorite ? "取消收藏" : "收藏") {
                                            store.toggleFavorite(asset.id)
                                        }
                                        if store.isSourceMissing(asset) {
                                            Button("重新定位所在胶卷…") {
                                                store.relinkRollContainingAsset(asset.id)
                                            }
                                        } else {
                                            if !asset.isVirtualFrame {
                                                Button("分割长条底片…") {
                                                    Task {
                                                        await store.selectAsset(asset.id)
                                                        store.beginFilmStripSplit()
                                                    }
                                                }
                                            }
                                            Button("在访达中显示") {
                                                Task {
                                                    await store.selectAsset(asset.id)
                                                    store.revealSelectedOriginal()
                                                }
                                            }
                                            Button("导出") {
                                                Task {
                                                    await store.selectAsset(asset.id)
                                                    store.exportSelected()
                                                }
                                            }
                                        }
                                        Divider()
                                        Button("移到回收站", role: .destructive) {
                                            Task {
                                                if !store.selectedAssetIDs.contains(asset.id) {
                                                    await store.selectAsset(asset.id)
                                                }
                                                store.moveSelectionToTrash()
                                            }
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

    private var emptyStateTitle: String {
        switch store.selectedSection {
        case .trash: "回收站为空"
        case .missingOriginals: "所有原片都在线"
        case .unconverted: "所有负片都已校正"
        default: "没有胶片"
        }
    }

    private var emptyStateSymbol: String {
        switch store.selectedSection {
        case .trash: "trash"
        case .missingOriginals: "externaldrive.badge.checkmark"
        case .unconverted: "checkmark.circle"
        default: "film"
        }
    }

    private var emptyStateDescription: String {
        switch store.selectedSection {
        case .trash: "移到回收站的照片会显示在这里，原片不会被删除。"
        case .missingOriginals: "当前图库没有需要重新定位的文件。"
        case .unconverted: "当前图库没有待去色罩的负片。"
        default: "导入 RAW 或扫描文件以开始显影。"
        }
    }
}

private struct ContactThumbnailTaskID: Hashable {
    var assetID: UUID
    var isMissing: Bool
}

private struct ContactSheetCell: View {
    let asset: FilmAsset
    let index: Int
    let image: NSImage?
    let selected: Bool
    let sourceMissing: Bool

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
                    if sourceMissing {
                        Image(systemName: "externaldrive.badge.exclamationmark")
                            .font(.system(size: 20, weight: .medium))
                            .foregroundStyle(.orange)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .tint(AppTheme.secondaryLabel)
                    }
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
                if asset.trashedAt != nil {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 7))
                        .foregroundStyle(AppTheme.tertiaryLabel)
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
