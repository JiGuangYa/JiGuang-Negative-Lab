import JNLStudio
import SwiftUI

/// Identity of one row in the source list.
enum SidebarItem: Hashable {
    case section(LibrarySection)
    case roll(UUID)
    case album(UUID)
}

struct SidebarView: View {
    @Environment(LibraryStore.self) private var store
    @FocusState private var isFiltering: Bool

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                if store.selectedSection == .roll {
                    return store.selectedRollID.map(SidebarItem.roll)
                }
                if let album = store.selectedAlbum?.id ?? store.selectedPhotoAlbum?.id { return .album(album) }
                return .section(store.selectedSection)
            },
            set: { item in
                guard let item else { return }
                switch item {
                case let .section(section):
                    guard section != store.selectedSection else { return }
                    Task { await store.selectSection(section) }
                case let .roll(id):
                    guard store.selectedSection != .roll || store.selectedRollID != id else { return }
                    Task { await store.selectRoll(id) }
                case let .album(id):
                    guard store.selectedSection != .smartAlbum || store.selectedAlbumID != id else { return }
                    Task {
                        if store.photoAlbums.contains(where: { $0.id == id }) { await store.selectPhotoAlbum(id) } else { await store.selectAlbum(id) }
                    }
                }
            }
        )
    }

    var body: some View {
        ScrollViewReader { scroll in
            list
                .onChange(of: store.wantsRollFilter, initial: true) { _, wanted in
                    guard wanted else { return }
                    store.wantsRollFilter = false
                    scroll.scrollTo(Self.filterRow, anchor: .center)
                    isFiltering = true
                }
        }
    }

    private static let filterRow = "rollFilter"

    private var list: some View {
        List(selection: selection) {
            Section("图库") {
                // jnl-feature: library.all
                libraryRow(.allPhotos, count: store.allAssetCount)
                // jnl-feature: library.imports
                libraryRow(.recentImports, count: store.recentImportCount)
                // jnl-feature: library.edited
                libraryRow(.recentlyEdited, count: store.editedCount)
                // jnl-feature: library.favorites
                libraryRow(.favorites, count: store.favoriteCount)
            }

            Section {
                if store.activeRolls.isEmpty {
                    Button {
                        store.importWithPanel()
                    } label: {
                        Label("导入第一卷胶片…", systemImage: "plus.circle")
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                    .buttonStyle(.plain)
                }
                rollList
            } header: {
                HStack {
                    Text("胶卷")
                    Spacer()
                    if store.canArrangeRolls { groupingMenu }
                }
            }

            Section {
                // jnl-feature: album.own
                ForEach(store.photoAlbums) { album in
                    photoAlbumRow(album)
                }
            } header: {
                HStack {
                    Text(L10n.catalogueTitle("windows.menu.photoAlbums", fallback: "相簿"))
                    Spacer()
                    Button(store.title(for: .newPhotoAlbum), systemImage: "plus") { store.perform(.newPhotoAlbum) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .disabled(!store.canPerform(.newPhotoAlbum))
                        .help(store.title(for: .newPhotoAlbum))
                        .padding(.trailing, 8)
                }
            }

            Section {
                // jnl-feature: album.open
                ForEach(store.smartAlbums) { album in
                    albumRow(album)
                }
                // jnl-feature: library.unconverted
                libraryRow(.unconverted, count: store.unconvertedCount)
                // jnl-feature: library.missing
                libraryRow(.missingOriginals, count: store.missingOriginalCount)
            } header: {
                HStack {
                    Text("智能相簿")
                    Spacer()
                    Button(store.title(for: .newAlbum), systemImage: "plus") { store.perform(.newAlbum) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .disabled(!store.canPerform(.newAlbum))
                        .help(store.albumEditRefusal?.text ?? store.title(for: .newAlbum))
                        .padding(.trailing, 8)
                }
            }

            Section {
                // jnl-feature: library.trash
                libraryRow(.trash, count: store.trashCount)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: CGFloat(190).withText, ideal: AppTheme.sidebarIdealWidth.withText, max: 320)
        .toolbar {
            ToolbarItem {
                Button {
                    store.importWithPanel()
                } label: {
                    Label("导入胶片", systemImage: "plus")
                }
                .help(store.isBatchRunning ? L10n.text("批量去色罩进行中，完成后再导入") : store.isImporting
                    ? L10n.catalogueTitle("windows.studio.importBusy", fallback: "正在导入照片，请在完成或取消后再导入。") : L10n.text("导入胶片（⌘I）"))
                .disabled(store.isBatchRunning || store.isImporting)
            }
        }
        .dropDestination(for: URL.self, isEnabled: !store.isBatchRunning) { urls, _ in
            Task { await store.importURLs(urls) }
        }
    }

    // MARK: The rolls

    // jnl-feature: library.group-none
    // jnl-feature: library.group-year
    // jnl-feature: library.group-stock
    private var groupingMenu: some View {
        Menu(StudioMenu.Family.rollList.title, systemImage: "line.3.horizontal.decrease") {
            ForEach(RollGrouping.allCases, id: \.self) { grouping in
                Toggle(grouping.title, isOn: Binding(
                    get: { store.rollGrouping == grouping }, set: { _ in store.perform(.groupRolls(grouping), source: .sidebar) }
                ))
            }
        }
        .labelStyle(.iconOnly)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(StudioMenu.Family.rollList.title)
        .padding(.trailing, 8)
    }

    @ViewBuilder
    private var rollList: some View {
        let list = store.rollList
        let rolls = Dictionary(store.activeRolls.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if store.canArrangeRolls { rollFilter }
        ForEach(list.groups) { group in
            if list.grouping != .none { heading(group) }
            ForEach(group.rolls, id: \.self) { id in
                if let roll = rolls[id] { rollRow(roll) }
            }
        }
        if list.groups.isEmpty, !list.filter.isEmpty {
            // jnl-feature: library.roll-none
            Text(L10n.catalogueTitle("windows.library.roll-none", fallback: "没有符合的胶卷"))
                .font(.callout)
                .foregroundStyle(AppTheme.secondaryLabel)
                .selectionDisabled()
        }
        if let other = list.other.flatMap({ rolls[$0] }) {
            // jnl-feature: library.roll-other
            Text(L10n.catalogueTitle("windows.library.roll-other", fallback: "当前打开，不符合筛选"))
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(2)
                .selectionDisabled()
            rollRow(other)
        }
    }

    // jnl-feature: library.roll-filter
    private var rollFilter: some View {
        let title = store.title(for: .filterRolls)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(AppTheme.secondaryLabel)
                .accessibilityHidden(true)
            TextField(title, text: Binding(get: { store.rollFilter }, set: { store.filterRolls($0) }))
                .textFieldStyle(.plain)
                .focused($isFiltering)
                .onSubmit {
                    store.openFirstRollFound()
                    isFiltering = false
                }
                .onExitCommand {
                    store.filterRolls("")
                    isFiltering = false
                }
                .accessibilityLabel(title)
            if !store.rollFilter.isEmpty {
                Button(L10n.catalogueTitle("windows.library.roll-clear", fallback: "清除胶卷筛选"), systemImage: "xmark.circle.fill") {
                    store.filterRolls("")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.secondaryLabel)
                .help(L10n.catalogueTitle("windows.library.roll-clear", fallback: "清除胶卷筛选"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.quaternary, in: .capsule)
        .selectionDisabled()
        .id(Self.filterRow)
    }

    // jnl-feature: library.roll-group
    private func heading(_ group: RollGroup) -> some View {
        Button {
            store.toggleRollGroup(group.id)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .rotationEffect(.degrees(group.isFolded ? 0 : 90))
                    .accessibilityHidden(true)
                Text(group.heading).lineLimit(1)
                Spacer(minLength: 4)
                Text(group.count, format: .number).monospacedDigit()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(AppTheme.secondaryLabel)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(group.heading)
        .disabled(!store.rollFilter.isEmpty)
        .selectionDisabled()
        .accessibilityLabel("\(group.heading)，\(group.count) 卷")
        .accessibilityValue(group.isFolded ? L10n.catalogueTitle("windows.rolls.folded", fallback: "已收起") : L10n.catalogueTitle("windows.rolls.unfolded", fallback: "已展开"))
    }

    // jnl-feature: library.counts
    private func libraryRow(_ section: LibrarySection, count: Int) -> some View {
        Label(section.title, systemImage: section.symbol)
            .sidebarText()
            .badge(count)
            .tag(SidebarItem.section(section))
            .accessibilityLabel("\(section.title)，\(count) 张")
            .contextMenu {
                if section == .trash {
                    // jnl-feature: library.empty
                    Button("清空回收站…", role: .destructive) {
                        store.perform(.emptyTrash, source: .sidebar)
                    }
                    .disabled(!store.canPerform(.emptyTrash, source: .sidebar))
                }
            }
    }

    private func albumRow(_ album: SmartAlbum) -> some View {
        let count = store.photoCount(ofAlbum: album.id)
        return Label(album.name, systemImage: LibrarySection.smartAlbum.symbol)
            .sidebarText()
            .lineLimit(1)
            .badge(count)
            .tag(SidebarItem.album(album.id))
            .accessibilityLabel("\(album.name)，\(count) 张")
            .contextMenu {
                albumCommand(.editAlbum, album.id)
                Divider()
                // jnl-feature: album.delete
                albumCommand(.deleteAlbum, album.id, role: .destructive)
            }
    }

    private func photoAlbumRow(_ album: PhotoAlbum) -> some View {
        let count = store.photoCount(ofAlbum: album.id)
        return Label(album.name, systemImage: "rectangle.stack")
            .sidebarText()
            .lineLimit(1)
            // jnl-feature: album.drop
            .takesPhotos(.album(album.id))
            .badge(count)
            .tag(SidebarItem.album(album.id))
            .accessibilityLabel("\(album.name)，\(count) 张")
            .contextMenu {
                // jnl-feature: album.rename
                albumCommand(.renameAlbum, album.id)
                Divider()
                albumCommand(.deleteAlbum, album.id, role: .destructive)
            }
    }

    private func albumCommand(_ command: StudioCommand, _ album: UUID, role: ButtonRole? = nil) -> some View {
        Button(store.title(for: command, source: .album(album)), role: role) {
            store.perform(command, source: .album(album))
        }
        .disabled(!store.canPerform(command, source: .album(album)))
    }

    // jnl-feature: library.roll
    private func rollRow(_ roll: FilmRoll) -> some View {
        let activeCount = roll.assets.filter { $0.trashedAt == nil }.count
        let hasMissing = roll.assets.contains(where: store.isSourceMissing)
        return Label {
            HStack(spacing: 6) {
                Text(roll.name)
                    .lineLimit(1)
                if hasMissing {
                    Image(systemName: "externaldrive.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .help("部分原片离线，可在快捷菜单中重新定位")
                }
                if roll.flatFieldProfile?.isEnabled == true {
                    Image(systemName: "light.overhead.right")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .help("本卷已启用平场校正")
                }
            }
        } icon: {
            Image(systemName: "film.stack")
        }
        .sidebarText()
        // jnl-feature: library.drop
        .takesPhotos(.roll(roll.id))
        .badge(activeCount)
        .tag(SidebarItem.roll(roll.id))
        .accessibilityLabel("胶卷 \(roll.name)，\(activeCount) 张\(hasMissing ? "，部分原片离线" : "")")
        .accessibilityHint("打开胶卷；更多操作请使用快捷菜单")
        .contextMenu {
            // jnl-feature: library.roll-menu
            // jnl-feature: library.add
            rollCommand(.importRoll, roll)
            Menu(StudioMenu.Family.copyStand.title) {
                // jnl-feature: library.tether
                rollCommand(.tether, roll)
                rollCommand(.scanRigs, roll)
                Divider()
                rollCommand(.retakes, roll)
                // jnl-feature: library.fixed-dust
                rollCommand(.fixedDust, roll)
            }
            Menu("RAW 方向") {
                ForEach(StudioOptions.orientationPolicies, id: \.self) { policy in
                    Button {
                        // jnl-feature: library.orientation
                        store.perform(.rawPolicy(policy), source: .roll(roll.id))
                    } label: {
                        if roll.resolvedRAWOrientationPolicy == policy {
                            Label(policy.title, systemImage: "checkmark")
                        } else {
                            Text(policy.title)
                        }
                    }
                }
                Divider()
                Text("翻拍台模式按传感器方向显示，保留手动调整。")
                Text("新胶卷沿用上次选择。")
                if roll.containsLegacyRAW {
                    Text("此前导入的照片保持原方向，可手动旋转。")
                }
            }
            .disabled(!store.canPerform(.rawPolicy(.camera), source: .roll(roll.id)))
            Menu(StudioMenu.Family.rollFilmKind.title) {
                // jnl-feature: library.negatives
                rollKind(.treatAsNegative, roll)
                // jnl-feature: library.black-and-white
                rollKind(.treatAsBlackAndWhite, roll)
                // jnl-feature: library.slides
                rollKind(.treatAsSlide, roll)
                Divider()
                rollCommand(.filmStock, roll)
            }
            Divider()
            // jnl-feature: library.batch
            rollCommand(.convertRoll, roll)
            // jnl-feature: library.level
            rollCommand(.levelRoll, roll)
            Menu(StudioMenu.Family.evenness.title) {
                // jnl-feature: library.consistency
                rollCommand(.consistency, roll)
                Divider()
                // jnl-feature: library.whites
                rollCommand(.rollWhites, roll)
                // jnl-feature: library.white-source
                rollCommand(.whiteSource, roll)
                // jnl-feature: library.shared-range
                Toggle(store.title(for: .sharedRange), isOn: Binding(
                    get: { store.isOn(.sharedRange, source: .roll(roll.id)) == true },
                    set: { _ in store.perform(.sharedRange, source: .roll(roll.id)) }
                ))
                .disabled(!store.canPerform(.sharedRange, source: .roll(roll.id)))
            }
            Divider()
            Menu(StudioMenu.Family.rollOutput.title) {
                // jnl-feature: library.export
                rollCommand(.exportRoll, roll)
                // jnl-feature: library.export-changed
                rollCommand(.reexportChanged, roll)
                // jnl-feature: lightbox.video
                Button(L10n.catalogueTitle("windows.video.export", fallback: "导出无声视频"), systemImage: "film") {
                    store.startSlideshowVideo(ids: store.videoSourceIDs(rollID: roll.id))
                }
                .disabled(store.platform.videoEncoder == nil)
                Divider()
                // jnl-feature: library.contact-sheet
                rollCommand(.contactSheet, roll)
                // jnl-feature: library.web-album
                rollCommand(.webAlbum, roll)
                Divider()
                // jnl-feature: library.package
                rollCommand(.packageRoll, roll)
            }
            // jnl-feature: library.records
            rollCommand(.frameLog, roll)
            Divider()
            // jnl-feature: library.rename
            rollCommand(.renameRoll, roll)
            rollCommand(.findNewPhotos, roll)
            Menu(StudioMenu.Family.sources.title) {
                // jnl-feature: library.relink
                rollCommand(.relinkRoll, roll)
                // jnl-feature: library.folder
                if roll.sourceFolder != nil { rollCommand(.revealRoll, roll) }
            }
            // jnl-feature: library.history
            rollCommand(.rollHistory, roll)
            Divider()
            // jnl-feature: library.remove
            rollCommand(.removeRoll, roll, role: .destructive)
        }
    }

    private func rollKind(_ command: StudioCommand, _ roll: FilmRoll) -> some View {
        let source = StudioCommand.Source.roll(roll.id)
        return Toggle(store.title(for: command, source: source), isOn: Binding(
            get: { store.isOn(command, source: source) == true }, set: { _ in store.perform(command, source: source) }
        ))
        .disabled(!store.canPerform(command, source: source))
    }

    private func rollCommand(_ command: StudioCommand, _ roll: FilmRoll, role: ButtonRole? = nil) -> some View {
        let source = StudioCommand.Source.roll(roll.id)
        return Button(store.title(for: command, source: source), role: role) {
            store.perform(command, source: source)
        }
        .disabled(!store.canPerform(command, source: source))
    }
}
