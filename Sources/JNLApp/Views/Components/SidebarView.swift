import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sidebarSection("图库") {
                        libraryRow(.allPhotos, count: store.allAssetCount)
                        libraryRow(.recentImports, count: store.recentImportCount)
                        libraryRow(.recentlyEdited, count: store.editedCount)
                        libraryRow(.trash, count: store.trashCount)
                    }

                    sidebarSection("胶卷", trailingAction: store.importWithPanel) {
                        ForEach(store.rolls) { roll in
                            Button {
                                Task { await store.selectRoll(roll.id) }
                            } label: {
                                SidebarRow(
                                    symbol: "film.stack",
                                    title: roll.name,
                                    count: roll.assets.filter { $0.trashedAt == nil }.count,
                                    selected: store.selectedSection == .roll && store.selectedRollID == roll.id,
                                    showsWarning: roll.assets.contains(where: store.isSourceMissing)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("胶卷 \(roll.name)，\(roll.assets.filter { $0.trashedAt == nil }.count) 张")
                            .accessibilityHint("打开胶卷；更多操作请使用快捷菜单")
                            .contextMenu {
                                Button("重命名…") { store.renameRollWithPrompt(roll.id) }
                                Button("重新定位原片文件夹…") { store.relinkRollWithPanel(roll.id) }
                                Divider()
                                Button("从图库移除…", role: .destructive) {
                                    store.removeRollWithConfirmation(roll.id)
                                }
                            }
                        }
                    }

                    sidebarSection("智能相簿") {
                        libraryRow(.unconverted, count: store.unconvertedCount)
                        libraryRow(.missingOriginals, count: store.missingOriginalCount)
                    }

                    sidebarSection("收藏") {
                        libraryRow(.favorites, count: store.favoriteCount)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 18)
            }

            Divider().overlay(AppTheme.divider)

            Button(action: store.importWithPanel) {
                Label("导入胶片", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 32)
            }
            .buttonStyle(.glass)
            .padding(12)
            .accessibilityLabel("导入胶片")
        }
        .background(.thinMaterial)
    }

    private func libraryRow(_ section: LibrarySection, count: Int) -> some View {
        Button {
            Task { await store.selectSection(section) }
        } label: {
            SidebarRow(
                symbol: section.symbol,
                title: section.title,
                count: count,
                selected: store.selectedSection == section
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(section.title)，\(count) 张")
        .contextMenu {
            if section == .trash, store.trashCount > 0 {
                Button("清空回收站…", role: .destructive) {
                    store.emptyTrashWithConfirmation()
                }
            }
        }
    }

    @ViewBuilder
    private func sidebarSection<Content: View>(
        _ title: String,
        trailingAction: (() -> Void)? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                if let trailingAction {
                    Button(action: trailingAction) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.horizontal, 6)

            VStack(spacing: 2, content: content)
        }
    }
}

private struct SidebarRow: View {
    let symbol: String
    let title: String
    let count: Int
    let selected: Bool
    var showsWarning = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(selected ? .white : AppTheme.secondaryLabel)
                .frame(width: 17)
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? AppTheme.label : AppTheme.secondaryLabel)
                .lineLimit(1)
            Spacer(minLength: 4)
            if showsWarning {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            if count > 0 {
                Text(count.formatted())
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(selected ? .white.opacity(0.76) : AppTheme.tertiaryLabel)
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(AppTheme.accent.opacity(0.30))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
            }
        }
        .contentShape(Rectangle())
    }
}
