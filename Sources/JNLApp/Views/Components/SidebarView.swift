import SwiftUI

/// Identity of one row in the source list.
enum SidebarItem: Hashable {
    case section(LibrarySection)
    case roll(UUID)
}

struct SidebarView: View {
    @Environment(LibraryStore.self) private var store

    private var selection: Binding<SidebarItem?> {
        Binding(
            get: {
                if store.selectedSection == .roll {
                    return store.selectedRollID.map(SidebarItem.roll)
                }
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
                }
            }
        )
    }

    var body: some View {
        List(selection: selection) {
            Section("图库") {
                libraryRow(.allPhotos, count: store.allAssetCount)
                libraryRow(.recentImports, count: store.recentImportCount)
                libraryRow(.recentlyEdited, count: store.editedCount)
                libraryRow(.favorites, count: store.favoriteCount)
            }

            Section("胶卷") {
                if store.rolls.isEmpty {
                    Button {
                        store.importWithPanel()
                    } label: {
                        Label("导入第一卷胶片…", systemImage: "plus.circle")
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(store.rolls) { roll in
                    rollRow(roll)
                }
            }

            Section("智能相簿") {
                libraryRow(.unconverted, count: store.unconvertedCount)
                libraryRow(.missingOriginals, count: store.missingOriginalCount)
            }

            Section {
                libraryRow(.trash, count: store.trashCount)
            }
        }
        .listStyle(.sidebar)
        .navigationSplitViewColumnWidth(min: 190, ideal: AppTheme.sidebarIdealWidth, max: 320)
        .toolbar {
            ToolbarItem {
                Button {
                    store.importWithPanel()
                } label: {
                    Label("导入胶片", systemImage: "plus")
                }
                .help(store.isBatchRunning ? "批量去色罩进行中，完成后再导入" : "导入胶片（⌘I）")
                .disabled(store.isBatchRunning)
            }
        }
        .dropDestination(for: URL.self, isEnabled: !store.isBatchRunning) { urls, _ in
            Task { await store.importURLs(urls) }
        }
    }

    private func libraryRow(_ section: LibrarySection, count: Int) -> some View {
        Label(section.title, systemImage: section.symbol)
            .badge(count)
            .tag(SidebarItem.section(section))
            .accessibilityLabel("\(section.title)，\(count) 张")
            .contextMenu {
                if section == .trash {
                    Button("清空回收站…", role: .destructive) {
                        store.emptyTrashWithConfirmation()
                    }
                    .disabled(store.trashCount == 0 || store.isBatchRunning)
                }
            }
    }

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
        .badge(activeCount)
        .tag(SidebarItem.roll(roll.id))
        .accessibilityLabel("胶卷 \(roll.name)，\(activeCount) 张\(hasMissing ? "，部分原片离线" : "")")
        .accessibilityHint("打开胶卷；更多操作请使用快捷菜单")
        .contextMenu {
            Button("导入照片到本卷…") { store.importWithPanel(into: roll.id) }
                .disabled(store.isBatchRunning)
            Menu("RAW 方向") {
                ForEach(RAWOrientationPolicy.allCases, id: \.self) { policy in
                    Button {
                        store.setRAWOrientationPolicy(policy, for: roll.id)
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
            .disabled(store.isBatchRunning)
            Button("批量去色罩本卷") {
                Task { await store.convertRoll(roll.id) }
            }
            .disabled(store.isBatchRunning || !roll.assets.contains { $0.trashedAt == nil && !$0.isConverted })
            Button("导出整卷…") {
                Task { await store.exportRoll(roll.id) }
            }
            .disabled(store.isBatchRunning || !roll.assets.contains { $0.trashedAt == nil && $0.isConverted })
            Divider()
            Button("重命名…") { store.renameRollWithPrompt(roll.id) }
                .disabled(store.isBatchRunning)
            Button("重新定位原片文件夹…") { store.relinkRollWithPanel(roll.id) }
                .disabled(store.isBatchRunning)
            if let folder = roll.sourceFolder {
                Button("在访达中显示文件夹") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            }
            Divider()
            Button("从图库移除…", role: .destructive) {
                store.removeRollWithConfirmation(roll.id)
            }
            .disabled(store.isBatchRunning)
        }
    }
}
