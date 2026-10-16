import AppKit
import JNLCore
import SwiftUI

struct ContactSheetView: View {
    @EnvironmentObject private var store: LibraryStore
    @AppStorage("JNLThumbnailSize") private var thumbnailSize: Double = 104

    var body: some View {
        Group {
            if store.filteredAssets.isEmpty {
                emptyState
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.panel)
        .safeAreaInset(edge: .top, spacing: 0) {
            if store.isLibraryWriteProtected {
                readOnlyBanner
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
        }
        .navigationSplitViewColumnWidth(min: 280, ideal: AppTheme.contactSheetIdealWidth, max: 900)
        .navigationTitle(store.collectionTitle)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItemGroup {
                filterMenu
                sortMenu
            }
        }
    }

    private var subtitle: String {
        let visible = store.filteredAssets.count
        let total = store.unfilteredCollectionCount
        if visible != total { return "\(visible) / \(total) 张" }
        return "\(visible) 张"
    }

    // MARK: Grid

    private var grid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: thumbnailSize, maximum: thumbnailSize * 1.6), spacing: 10)],
                    spacing: 12
                ) {
                    ForEach(Array(store.filteredAssets.enumerated()), id: \.element.id) { index, asset in
                        cell(asset, index: index)
                            .id(asset.id)
                    }
                }
                .padding(12)
            }
            .scrollEdgeEffectStyle(.soft, for: .all)
            .onChange(of: store.selectedAssetID) { _, id in
                guard let id else { return }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(id)
                }
            }
        }
    }

    private func cell(_ asset: FilmAsset, index: Int) -> some View {
        let selected = store.selectedAssetIDs.contains(asset.id)
        return Button {
            let mode = currentSelectionMode()
            Task { await store.selectAsset(asset.id, mode: mode) }
        } label: {
            ContactSheetCell(
                asset: asset,
                index: index + 1,
                image: store.thumbnails[asset.id],
                selected: selected,
                isPrimary: store.selectedAssetID == asset.id,
                sourceMissing: store.isSourceMissing(asset)
            )
        }
        .buttonStyle(.plain)
        // Selection, not keyboard focus, is the meaningful state here; the
        // arrow keys move the selection through the window key monitor.
        .focusEffectDisabled()
        .task(
            id: ContactThumbnailTaskID(
                assetID: asset.id,
                isMissing: store.thumbnails[asset.id] == nil
            )
        ) {
            await store.loadThumbnail(for: asset)
        }
        .accessibilityLabel(accessibilityLabel(asset, index: index))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { contextMenu(for: asset) }
    }

    private func accessibilityLabel(_ asset: FilmAsset, index: Int) -> String {
        var parts = ["第 \(index + 1) 张", asset.filename]
        if asset.rating > 0 { parts.append("\(asset.rating) 星") }
        if asset.isFavorite { parts.append("已收藏") }
        let label = FilmColorLabel(storedValue: asset.colorLabel)
        if label != .none { parts.append("\(label.title)色标") }
        parts.append(asset.isConverted ? "已去色罩" : "原始负片")
        return parts.joined(separator: "，")
    }

    @ViewBuilder
    private func contextMenu(for asset: FilmAsset) -> some View {
        if store.selectedSection == .trash {
            Button("恢复到图库") {
                Task {
                    await ensureSelected(asset)
                    store.restoreSelectionFromTrash()
                }
            }
        } else {
            Button(asset.isFavorite ? "取消收藏" : "收藏") {
                Task {
                    await ensureSelected(asset)
                    store.toggleFavoriteForSelection()
                }
            }
            Menu("评分") {
                ForEach(0...5, id: \.self) { value in
                    Button(value == 0 ? "无评分" : String(repeating: "★", count: value)) {
                        Task {
                            await ensureSelected(asset)
                            store.setRating(value)
                        }
                    }
                }
            }
            Menu("色标") {
                ForEach(FilmColorLabel.allCases) { label in
                    Button {
                        Task {
                            await ensureSelected(asset)
                            store.setColorLabel(label)
                        }
                    } label: {
                        Label(label.title, systemImage: label == .none ? "circle.dashed" : "circle.fill")
                    }
                    .tint(label.color)
                }
            }
            Divider()
            Button("拷贝显影设置") {
                Task {
                    await store.selectAsset(asset.id)
                    store.copyAdjustments()
                }
            }
            Button("粘贴显影设置") {
                Task {
                    await ensureSelected(asset)
                    store.pasteAdjustments()
                }
            }
            .disabled(store.adjustmentClipboard == nil)
            Divider()
            if store.isSourceMissing(asset) {
                Button("重新定位所在胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
            } else {
                if !asset.isVirtualFrame {
                    Button("分割长条底片…") {
                        Task {
                            await ensureSelected(asset)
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
                Button("导出…") {
                    Task {
                        await ensureSelected(asset)
                        store.exportSelection()
                    }
                }
            }
            Divider()
            Button("移到回收站", role: .destructive) {
                Task {
                    await ensureSelected(asset)
                    store.moveSelectionToTrash()
                }
            }
        }
    }

    /// Context-menu actions apply to the whole selection when the clicked
    /// photo is part of it, otherwise to the clicked photo alone.
    private func ensureSelected(_ asset: FilmAsset) async {
        if !store.selectedAssetIDs.contains(asset.id) {
            await store.selectAsset(asset.id)
        }
    }

    private func currentSelectionMode() -> AssetSelectionMode {
        let modifiers = NSEvent.modifierFlags
        if modifiers.contains(.shift) { return .range }
        if modifiers.contains(.command) { return .toggle }
        return .single
    }

    // MARK: Toolbar menus

    private var filterMenu: some View {
        Menu {
            Picker("最低评分", selection: $store.libraryFilter.minimumRating) {
                Text("不限评分").tag(0)
                ForEach(1...5, id: \.self) { value in
                    Text("≥ " + String(repeating: "★", count: value)).tag(value)
                }
            }
            Picker("色标", selection: $store.libraryFilter.colorLabel) {
                Text("不限色标").tag(FilmColorLabel?.none)
                ForEach(FilmColorLabel.allCases) { label in
                    Text(label.title).tag(FilmColorLabel?.some(label))
                }
            }
            Picker("显影状态", selection: $store.libraryFilter.developmentState) {
                ForEach(DevelopmentStateFilter.allCases) { state in
                    Text(state.title).tag(state)
                }
            }
            Toggle("仅显示收藏", isOn: $store.libraryFilter.favoritesOnly)
            Divider()
            Button("清除筛选") { store.clearLibraryFilter() }
                .disabled(!store.libraryFilter.isActive)
        } label: {
            Label(
                "筛选",
                systemImage: store.libraryFilter.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .badge(store.libraryFilter.activeCount)
        .help(store.libraryFilter.isActive ? "已启用 \(store.libraryFilter.activeCount) 个筛选条件" : "按评分、色标、收藏或显影状态筛选")
    }

    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: $store.sortOrder) {
                ForEach(AssetSortOrder.allCases) { order in
                    Text(order.title).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        .help("照片排序：\(store.sortOrder.title)")
    }

    // MARK: Footer and empty states

    private var readOnlyBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("图库只读")
                    .font(.callout.weight(.semibold))
                Text("原图库文件无法读取，本次修改不会保存。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Spacer(minLength: 8)
            Button("恢复图库…") { store.presentLibraryRecovery() }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 12))
        .padding(10)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(selectionSummary)
                .font(.callout)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            Image(systemName: "photo")
                .font(.caption2)
                .foregroundStyle(AppTheme.tertiaryLabel)
            Slider(value: $thumbnailSize, in: 72...220)
                .controlSize(.mini)
                .frame(width: 96)
                .accessibilityLabel("缩略图大小")
            Image(systemName: "photo")
                .font(.body)
                .foregroundStyle(AppTheme.tertiaryLabel)
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(.bar)
    }

    private var selectionSummary: String {
        let count = store.selectedAssetCount
        if count > 1 { return "已选择 \(count) 张" }
        if let asset = store.selectedAsset { return asset.filename }
        return "未选择"
    }

    @ViewBuilder
    private var emptyState: some View {
        if store.unfilteredCollectionCount > 0 {
            ContentUnavailableView {
                Label("没有符合条件的照片", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("当前搜索或筛选条件隐藏了这个相簿中的 \(store.unfilteredCollectionCount) 张照片。")
            } actions: {
                Button("清除筛选与搜索") {
                    store.clearLibraryFilter()
                    store.searchText = ""
                }
                .buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView {
                Label(emptyStateTitle, systemImage: emptyStateSymbol)
            } description: {
                Text(emptyStateDescription)
            } actions: {
                if store.selectedSection != .trash {
                    Button("导入胶片…") { store.importWithPanel() }
                        .buttonStyle(.glassProminent)
                        .disabled(store.isBatchRunning)
                }
            }
        }
    }

    private var emptyStateTitle: String {
        switch store.selectedSection {
        case .trash: "回收站为空"
        case .missingOriginals: "所有原片都在线"
        case .unconverted: "所有负片都已校正"
        case .favorites: "还没有收藏"
        case .recentlyEdited: "最近没有编辑"
        default: store.rolls.isEmpty ? "欢迎使用 JiGuang Negative Lab" : "没有胶片"
        }
    }

    private var emptyStateSymbol: String {
        switch store.selectedSection {
        case .trash: "trash"
        case .missingOriginals: "externaldrive.badge.checkmark"
        case .unconverted: "checkmark.circle"
        case .favorites: "heart"
        default: "film"
        }
    }

    private var emptyStateDescription: String {
        switch store.selectedSection {
        case .trash: "移到回收站的照片会显示在这里，原片不会被删除。"
        case .missingOriginals: "当前图库没有需要重新定位的文件。"
        case .unconverted: "当前图库没有待去色罩的负片。"
        case .favorites: "选中照片后按 . 或 P 即可收藏。"
        default: "把 RAW、TIFF、JPEG 或整个翻拍文件夹拖到窗口中，或点按“导入胶片”。JNL 只链接原片，不复制也不修改它们。"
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
    let isPrimary: Bool
    let sourceMissing: Bool

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                AppTheme.mat
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(3)
                } else if sourceMissing {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .font(.title3)
                        .foregroundStyle(.orange)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .aspectRatio(1.34, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                if !asset.isConverted && image != nil {
                    Text("负片")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .frame(height: 15)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(5)
                        .help("尚未去色罩")
                        .accessibilityHidden(true)
                }
            }

            HStack(spacing: 4) {
                Text(String(format: "%03d", index))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondaryLabel)
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 2)
                if asset.rating > 0 {
                    HStack(spacing: 0) {
                        ForEach(0..<min(5, asset.rating), id: \.self) { _ in
                            Image(systemName: "star.fill")
                                .font(.system(size: 6.5))
                        }
                    }
                    .foregroundStyle(.yellow)
                    .layoutPriority(-1)
                }
                if asset.isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(.red)
                }
                let label = FilmColorLabel(storedValue: asset.colorLabel)
                if label != .none {
                    ColorLabelDot(label: label, size: 7)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(5)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(selected ? AppTheme.selectedFill : Color.clear)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    selected ? AppTheme.accent.opacity(isPrimary ? 1 : 0.55) : Color.clear,
                    lineWidth: isPrimary ? 2 : 1.5
                )
        }
        .contentShape(Rectangle())
        .help(asset.filename)
    }
}
