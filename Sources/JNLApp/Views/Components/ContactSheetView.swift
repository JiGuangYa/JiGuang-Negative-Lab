import JNLStudio
import AppKit
import JNLCore
import SwiftUI

struct ContactSheetView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(UpdateController.self) private var updater
    @FocusState private var focusedPhoto: UUID?
    // jnl-feature: contact.size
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
            VStack(spacing: 0) {
                if !store.searchText.trimmingCharacters(in: .whitespaces).isEmpty, store.canPerform(.newAlbum) {
                    // jnl-feature: album.save-search
                    HStack {
                        Text(L10n.catalogueTitle("album.searchResults", fallback: "搜索结果"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Button(L10n.catalogueTitle("windows.album.save-search", fallback: "存为相簿")) { store.perform(.newAlbum) }
                            .textControlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                }
                if let roll = store.rollInView, let hint = store.exposureHintMessage(of: roll) {
                    // jnl-feature: library.roll-exposure-hint
                    Button { store.showConsistency(ofRoll: roll.id) } label: {
                        Label(hint.text, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .help(hint.text)
                }
                if store.isLibraryWriteProtected {
                    readOnlyBanner
                }
                if let warning = store.backupStatus.warning {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(warning)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button("关闭", systemImage: "xmark") { store.backupStatus.warning = nil }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.glass)
                            .textControlSize(.small)
                    }
                    .padding(10)
                    .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 12))
                    .padding(10)
                }
                if let progress = updater.shownProgress {
                    UpdateProgressBanner(progress: progress, hide: updater.hideProgress)
                } else if let update = updater.readyUpdate, !updater.isBannerDismissed {
                    UpdateBanner(
                        update: update,
                        currentVersion: updater.currentVersion,
                        needsPassword: updater.needsPassword,
                        canRestart: !store.blocksUpdateRestart,
                        restart: updater.restartToUpdate,
                        dismiss: { updater.isBannerDismissed = true }
                    )
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            footer
        }
        .navigationSplitViewColumnWidth(min: 280, ideal: AppTheme.contactSheetIdealWidth, max: 900)
        .navigationTitle(store.collectionTitle)
        .navigationSubtitle(store.collectionSubtitle)
        .toolbar {
            ToolbarItemGroup {
                if store.selectedSection == .missingOriginals {
                    // jnl-feature: library.find-originals
                    Button(store.title(for: .findOriginals), systemImage: "folder.badge.questionmark") {
                        store.perform(.findOriginals)
                    }
                    .disabled(!store.canPerform(.findOriginals))
                    .help(store.refusal(of: .findOriginals)?.text ?? store.title(for: .findOriginals))
                }
                filterMenu
                sortMenu
            }
        }
    }

    // MARK: Grid

    // jnl-feature: contact.grid
    // jnl-feature: contact.all
    // jnl-feature: contact.clear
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
            // The up and down keys follow the rows on screen.
            .background(WidthReader { width in
                store.contactColumns = max(1, Int((width - 24 + 10) / (thumbnailSize + 10)))
            })
            .onChange(of: store.selectedAssetID) { _, id in
                guard let id else { return }
                if focusedPhoto != nil { focusedPhoto = id }
                withAnimation(.snappy(duration: 0.2)) {
                    proxy.scrollTo(id)
                }
            }
            // Another collection may go on with the photo that is selected.
            .onChange(of: store.collectionKey, initial: true) {
                if let id = store.selectedAssetID { proxy.scrollTo(id) }
            }
        }
    }

    // jnl-feature: contact.select
    private func cell(_ asset: FilmAsset, index: Int) -> some View {
        let selected = store.selectedAssetIDs.contains(asset.id)
        return Button {
            let mode = currentSelectionMode()
            Task { await store.selectAsset(asset.id, mode: mode) }
        } label: {
            ContactSheetCell(
                asset: asset,
                index: index + 1,
                selected: selected,
                isPrimary: store.selectedAssetID == asset.id,
                // jnl-feature: contact.offline
                sourceMissing: store.isSourceMissing(asset),
                changedSinceExport: store.exportState(of: asset) == .changed,
                scanWarning: store.scanWarningText(of: asset),
                rollName: store.rollName(besides: asset)
            )
        }
        .buttonStyle(.plain)
        .dragsOut(asset)
        // The second click of a double click opens the photo large.
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard currentSelectionMode() == .single else { return }
            store.perform(.lightbox)
        })
        .focused($focusedPhoto, equals: asset.id)
        .accessibilityLabel(store.assetDescription(asset, index: index))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu { contextMenu(for: asset) }
    }

    @ViewBuilder
    // jnl-feature: contact.menu
    private func contextMenu(for asset: FilmAsset) -> some View {
        if store.selectedSection == .trash {
            // jnl-feature: contact.restore
            photoCommand(.restore, asset)
            // jnl-feature: contact.restore-roll
            if store.canPerform(.restoreRoll, source: .photo(asset.id)) { photoCommand(.restoreRoll, asset) }
            Divider()
            Button(store.title(for: .emptyTrash), role: .destructive) { store.perform(.emptyTrash) }
                .disabled(!store.canPerform(.emptyTrash))
        } else {
            // jnl-feature: contact.favorite
            photoCommand(.favorite, asset)
            Menu("评分") {
                ForEach(StudioOptions.ratings, id: \.self) { value in
                    // jnl-feature: contact.rating
                    photoCommand(.rate(value), asset)
                }
            }
            Menu("色标") {
                ForEach(StudioOptions.colorLabels) { label in
                    Button {
                        // jnl-feature: contact.label
                        store.perform(.label(label), source: .photo(asset.id))
                    } label: {
                        Label(label.title, systemImage: label == .none ? "circle.dashed" : "circle.fill")
                    }
                    .tint(label.color)
                }
            }
            Divider()
            photoCommand(.copyPhotos, asset)
            photoCommand(.copy, asset)
            photoCommand(.paste, asset)
            Menu(StudioMenu.Family.filmKind.title) {
                photoKind(.treatAsNegative, asset, isOn: asset.filmKind == .negative)
                photoKind(.treatAsBlackAndWhite, asset, isOn: asset.filmKind == .blackAndWhite)
                photoKind(.treatAsSlide, asset, isOn: asset.filmKind == .slide)
                Divider()
                photoCommand(.lock, asset)
            }
            Menu(StudioMenu.Family.photoAlbums.title) {
                photoCommand(.albumFromSelection, asset)
                if !store.photoAlbums.isEmpty { Divider() }
                ForEach(store.photoAlbums) { album in
                    let command = StudioCommand.toggleAlbum(album.id)
                    photoKind(command, asset, isOn: store.isOn(command, source: .photo(asset.id)) == true)
                }
                Divider()
                photoCommand(.removeFromAlbum, asset)
                Divider()
                ForEach(AlbumStep.allCases, id: \.self) { step in photoCommand(.arrange(step), asset) }
            }
            photoCommand(.reuse, asset)
            photoCommand(.autoBalance, asset)
            photoCommand(.matchReference, asset)
            FilmEdgeSourceButton(asset: asset)
            Divider()
            Menu(L10n.catalogueTitle("windows.menu.output", fallback: "修图与打印")) {
                photoCommand(.externalEdit, asset)
                photoCommand(.composeFrames, asset)
                photoCommand(.printPhotos, asset)
            }
            if store.canPerform(.relinkPhoto, source: .photo(asset.id)) {
                photoCommand(.relinkPhoto, asset)
            } else {
                if store.canPerform(.split, source: .photo(asset.id)) {
                    photoCommand(.split, asset)
                }
                // jnl-feature: photo.stitch
                if store.canPerform(.stitch, source: .photo(asset.id)) {
                    photoCommand(.stitch, asset)
                }
                photoCommand(.threeLight, asset)
                    .help(store.threeLightRefusal?.text ?? store.title(for: .threeLight))
                photoCommand(.virtualCopy, asset)
                // jnl-feature: contact.reveal
                photoCommand(.reveal, asset)
                Menu(L10n.catalogueTitle("windows.menu.photoOutput", fallback: "导出")) {
                    photoCommand(.exportSelection, asset)
                    photoCommand(.exportPrevious, asset)
                    // jnl-feature: export.changed
                    if store.canPerform(.reexportChanged, source: .photo(asset.id)) {
                        photoCommand(.reexportChanged, asset)
                    }
                }
            }
            Divider()
            // jnl-feature: photo.show-roll
            photoCommand(.goToRoll, asset)
            photoCommand(.moveToRoll, asset)
            photoCommand(.splitRoll, asset)
            Divider()
            // jnl-feature: contact.trash
            photoCommand(.trash, asset, role: .destructive)
        }
    }

    private func photoCommand(_ command: StudioCommand, _ asset: FilmAsset, role: ButtonRole? = nil) -> some View {
        let source = StudioCommand.Source.photo(asset.id)
        return Button(store.title(for: command, source: source), role: role) {
            store.perform(command, source: source)
        }
        .disabled(!store.canPerform(command, source: source))
    }

    private func photoKind(_ command: StudioCommand, _ asset: FilmAsset, isOn: Bool) -> some View {
        let source = StudioCommand.Source.photo(asset.id)
        return Toggle(store.title(for: command, source: source), isOn: Binding(
            get: { isOn }, set: { _ in store.perform(command, source: source) }
        ))
        .disabled(!store.canPerform(command, source: source))
    }

    // jnl-feature: contact.toggle
    // jnl-feature: contact.range
    private func currentSelectionMode() -> AssetSelectionMode {
        let modifiers = NSEvent.modifierFlags
        return .resolve(shift: modifiers.contains(.shift), command: modifiers.contains(.command))
    }

    // MARK: Toolbar menus

    // jnl-feature: contact.filter
    // jnl-feature: contact.min
    private var filterMenu: some View {
        @Bindable var store = store
        return Menu {
            Picker("最低评分", selection: $store.libraryFilter.minimumRating) {
                Text("不限评分").tag(0)
                ForEach(StudioOptions.minimumRatings, id: \.self) { value in
                    Text("≥ " + String(repeating: "★", count: value)).tag(value)
                }
            }
            Picker("色标", selection: $store.libraryFilter.colorLabel) {
                // jnl-feature: contact.color
                Text("不限色标").tag(FilmColorLabel?.none)
                ForEach(StudioOptions.colorLabels) { label in
                    Text(label.title).tag(FilmColorLabel?.some(label))
                }
            }
            Picker("显影状态", selection: $store.libraryFilter.developmentState) {
                // jnl-feature: contact.state
                ForEach(StudioOptions.developmentStates) { state in
                    Text(state.title).tag(state)
                }
            }
            // jnl-feature: contact.exported
            Picker(L10n.catalogueTitle("windows.contact.exported", fallback: "导出状态"), selection: $store.libraryFilter.exportState) {
                Text("全部状态").tag(ExportState?.none)
                ForEach(ExportState.allCases) { state in
                    Text(state.title).tag(ExportState?.some(state))
                }
            }
            // jnl-feature: contact.favorites
            Toggle("仅显示收藏", isOn: $store.libraryFilter.favoritesOnly)
            // jnl-feature: contact.locked-only
            Toggle(L10n.catalogueTitle("windows.contact.locked-only", fallback: "仅显示锁定"), isOn: Binding {
                store.libraryFilter.lockedOnly == true
            } set: { store.libraryFilter.lockedOnly = $0 ? true : nil })
            Divider()
            // jnl-feature: contact.reset
            Button(store.title(for: .clearFilter)) { store.perform(.clearFilter) }
                .disabled(!store.canPerform(.clearFilter))
        } label: {
            Label(
                "筛选",
                systemImage: store.libraryFilter.isActive
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .badge(store.libraryFilter.activeCount)
        .help(store.libraryFilter.isActive ? "已启用 \(store.libraryFilter.activeCount) 个筛选条件" : "按评分、色标、收藏、显影或导出状态筛选")
    }

    // jnl-feature: contact.sort
    private var sortMenu: some View {
        Menu {
            Picker("排序", selection: Binding<AssetSortOrder?>(
                get: { store.showsAlbumOrder ? nil : store.sortOrder }, set: { store.sort(by: $0) }
            )) {
                if store.selectedPhotoAlbum != nil {
                    // jnl-feature: album.order
                    Text(L10n.catalogueTitle("windows.album.order", fallback: "自定顺序")).tag(AssetSortOrder?.none)
                }
                ForEach(StudioOptions.sortOrders) { order in
                    Text(order.title).tag(AssetSortOrder?.some(order))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("排序", systemImage: "arrow.up.arrow.down")
        }
        .help("照片排序：\(store.showsAlbumOrder ? L10n.catalogueTitle("windows.album.order", fallback: "自定顺序") : store.sortOrder.title)")
    }

    // MARK: Footer and empty states

    private var readOnlyBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 1) {
                Text("图库只读")
                    .font(.callout.weight(.semibold))
                Text(store.libraryLockMessage ?? L10n.text("原图库文件无法读取，本次修改不会保存。"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if store.canRecoverLibrary {
                Button("恢复图库…") { store.presentLibraryRecovery() }
                    .buttonStyle(.glassProminent)
                    .textControlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.orange.opacity(0.12)), in: .rect(cornerRadius: 12))
        .padding(10)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text(store.selectionSummary)
                .font(.callout)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
                .contentTransition(.numericText())
            Spacer(minLength: 8)
            Image(systemName: "photo")
                .font(.caption2)
                .foregroundStyle(AppTheme.tertiaryLabel)
            Slider(value: $thumbnailSize, in: 72...220)
                .textControlSize(.mini)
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

    @ViewBuilder
    // jnl-feature: contact.empty
    private var emptyState: some View {
        if store.unfilteredCollectionCount > 0 {
            ContentUnavailableView {
                Label("没有符合条件的照片", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("当前搜索或筛选条件隐藏了这个相簿中的 \(store.unfilteredCollectionCount) 张照片。")
            } actions: {
                Button("清除筛选与搜索") {
                    store.clearFilterAndSearch()
                }
                .buttonStyle(.glassProminent)
            }
        } else {
            ContentUnavailableView {
                Label(store.emptyStateTitle, systemImage: emptyStateSymbol)
            } description: {
                Text(store.emptyStateDescription)
            } actions: {
                if store.selectedSection != .trash, store.selectedPhotoAlbum == nil {
                    HStack(spacing: 10) {
                        Button("导入胶片…") { store.importWithPanel() }
                            .buttonStyle(.glassProminent)
                            .disabled(store.isBatchRunning || store.isImporting)
                        if store.activeRolls.isEmpty {
                            Button(L10n.catalogueTitle("tether.copyingGuide", fallback: "查看完整翻拍要点")) { store.openGuide("copying") }
                                .buttonStyle(.link)
                        }
                    }
                }
            }
        }
    }

    private var emptyStateSymbol: String {
        switch store.selectedSection {
        case .trash: "trash"
        case .missingOriginals: "externaldrive.badge.checkmark"
        case .unconverted: "checkmark.circle"
        case .favorites: "heart"
        case .smartAlbum where store.selectedPhotoAlbum != nil: "rectangle.stack"
        default: "film"
        }
    }

}

// jnl-feature: contact.degraded
private struct ContactSheetCell: View {
    let asset: FilmAsset
    let index: Int
    let selected: Bool
    let isPrimary: Bool
    let sourceMissing: Bool
    let changedSinceExport: Bool
    let scanWarning: String?
    let rollName: String?

    var body: some View {
        VStack(spacing: 5) {
            ThumbnailImageView(
                asset: asset,
                sourceMissing: sourceMissing,
                // jnl-feature: contact.negative
                badgeNegative: !asset.isDeveloped
            )
            .aspectRatio(1.34, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(alignment: .topTrailing) {
                if let copy = asset.copyIndex {
                    // jnl-feature: version.badge
                    Label(String(copy), systemImage: "square.on.square")
                        .labelStyle(.titleAndIcon)
                        .labelIconToTitleSpacing(2)
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .frame(height: CGFloat(15).withText)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(5)
                        .help("虚拟副本 \(copy)")
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if changedSinceExport {
                    // jnl-feature: contact.changed
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 18, height: 15)
                        .background(.black.opacity(0.62), in: Capsule())
                        .padding(5)
                        .help(ExportState.changed.title)
                }
            }

            HStack(spacing: 4) {
                Text(String(format: "%03d", index))
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(selected ? AppTheme.accent : AppTheme.secondaryLabel)
                    .lineLimit(1)
                    .fixedSize()
                if let scanWarning {
                    // jnl-feature: contact.scan-warning
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 9))
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .help(scanWarning)
                }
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
                if asset.isLocked == true {
                    // jnl-feature: contact.locked
                    Image(systemName: "lock.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .help(L10n.catalogueTitle("windows.contact.locked", fallback: "已锁定"))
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
        .help([asset.filename, rollName].compactMap { $0 }.joined(separator: " · "))
    }
}

/// Reports the width on screen. A split view column also lays its content out
/// at trial widths, and `onGeometryChange` may end on one of those.
private struct WidthReader: NSViewRepresentable {
    let report: (CGFloat) -> Void

    final class Reader: NSView {
        var report: ((CGFloat) -> Void)?
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            report?(newSize.width)
        }
    }

    func makeNSView(context: Context) -> Reader { Reader() }

    func updateNSView(_ view: Reader, context: Context) {
        view.report = report
        report(view.frame.width)
    }
}
