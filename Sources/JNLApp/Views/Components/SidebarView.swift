import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    sidebarSection("图库") {
                        libraryRow(.allPhotos, count: store.allAssetCount)
                        libraryRow(.recentImports, count: store.allAssetCount)
                        libraryRow(.recentlyEdited, count: store.editedCount)
                        libraryRow(.trash, count: 0)
                    }

                    sidebarSection("胶卷", trailingAction: store.importWithPanel) {
                        ForEach(store.rolls) { roll in
                            Button {
                                Task { await store.selectRoll(roll.id) }
                            } label: {
                                SidebarRow(
                                    symbol: "film.stack",
                                    title: roll.name,
                                    count: roll.assets.count,
                                    selected: store.selectedRollID == roll.id
                                )
                            }
                            .buttonStyle(.plain)
                        }

                        SidebarRow(
                            symbol: "archivebox",
                            title: "更多胶卷",
                            count: max(0, store.rolls.count - 4),
                            selected: false
                        )
                    }

                    sidebarSection("智能相簿", trailingAction: {}) {
                        SidebarRow(symbol: "circle.dotted", title: "未处理胶卷", count: unprocessedCount, selected: false)
                        SidebarRow(symbol: "checkmark.circle", title: "未校正负片", count: unconvertedCount, selected: false)
                        SidebarRow(symbol: "sun.max.trianglebadge.exclamationmark", title: "高曝光风险", count: 0, selected: false)
                        SidebarRow(symbol: "moon.stars", title: "低曝光风险", count: 0, selected: false)
                        SidebarRow(symbol: "circle.lefthalf.filled", title: "高对比度", count: 0, selected: false)
                    }

                    sidebarSection("收藏") {
                        Button {
                            store.selectedSection = .favorites
                        } label: {
                            SidebarRow(
                                symbol: "star",
                                title: "五星",
                                count: store.favoriteCount,
                                selected: store.selectedSection == .favorites
                            )
                        }
                        .buttonStyle(.plain)
                        SidebarRow(symbol: "heart", title: "人像精选", count: 0, selected: false)
                        SidebarRow(symbol: "suitcase", title: "旅行", count: 0, selected: false)
                        SidebarRow(symbol: "building.2", title: "街拍", count: 0, selected: false)
                    }

                    sidebarSection("导入", trailingAction: store.importWithPanel) {
                        SidebarRow(symbol: "calendar", title: "今天", count: store.allAssetCount, selected: false)
                        SidebarRow(symbol: "calendar.badge.clock", title: "昨天", count: 0, selected: false)
                        SidebarRow(symbol: "calendar.day.timeline.leading", title: "本周", count: store.allAssetCount, selected: false)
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
        }
        .background(.thinMaterial)
    }

    private var unprocessedCount: Int {
        store.rolls.filter { $0.assets.allSatisfy { !$0.isConverted } }.count
    }

    private var unconvertedCount: Int {
        store.rolls.flatMap(\.assets).filter { !$0.isConverted }.count
    }

    private func libraryRow(_ section: LibrarySection, count: Int) -> some View {
        Button {
            store.selectedSection = section
            Task { await store.loadThumbnails() }
        } label: {
            SidebarRow(
                symbol: section.symbol,
                title: section.title,
                count: count,
                selected: store.selectedSection == section
            )
        }
        .buttonStyle(.plain)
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

