import SwiftUI

struct AppShellView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        GeometryReader { proxy in
            let targetScale = min(proxy.size.width / 1_487, proxy.size.height / 1_058)
            let sidebarWidth = min(AppTheme.sidebarWidth, max(194, AppTheme.sidebarWidth * targetScale))
            let inspectorWidth = min(AppTheme.inspectorWidth, max(226, AppTheme.inspectorWidth * targetScale))
            let availableCenter = proxy.size.width - sidebarWidth - inspectorWidth
            let contactWidth = min(
                AppTheme.contactSheetWidth,
                max(356, min(AppTheme.contactSheetWidth * targetScale, availableCenter * 0.486))
            )
            let toolbarHeight = min(AppTheme.toolbarHeight, max(43, AppTheme.toolbarHeight * targetScale))
            let bottomStripHeight = min(AppTheme.bottomStripHeight, max(156, AppTheme.bottomStripHeight * targetScale))

            VStack(spacing: 0) {
                AppToolbarView(sidebarWidth: sidebarWidth)
                    .frame(height: toolbarHeight)

                Divider().overlay(AppTheme.divider)

                HStack(spacing: 0) {
                    SidebarView()
                        .frame(width: sidebarWidth)

                    Divider().overlay(AppTheme.divider)

                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            ContactSheetView()
                                .frame(width: contactWidth)

                            Divider().overlay(AppTheme.divider)

                            FilmPreviewView()
                        }

                        Divider().overlay(AppTheme.divider)

                        BottomFilmstripView()
                            .frame(height: bottomStripHeight)
                    }

                    Divider().overlay(AppTheme.divider)

                    InspectorView()
                        .frame(width: inspectorWidth)
                }
            }
            .background(AppTheme.canvas)
        }
        .ignoresSafeArea(.container, edges: .top)
        .alert(
            "JiGuang Negative Lab",
            isPresented: Binding(
                get: { store.showingError != nil },
                set: { if !$0 { store.showingError = nil } }
            )
        ) {
            Button("好") { store.showingError = nil }
        } message: {
            Text(store.showingError ?? "")
        }
        .dropDestination(for: URL.self) { urls, _ in
            Task { await store.importURLs(urls) }
            return true
        }
    }
}

private struct AppToolbarView: View {
    @EnvironmentObject private var store: LibraryStore
    let sidebarWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("JiGuang Negative Lab")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(AppTheme.label)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .padding(.leading, 76)
            .frame(width: sidebarWidth, alignment: .leading)

            Divider().overlay(AppTheme.divider)

            HStack(spacing: 10) {
                if let roll = store.selectedRoll {
                    Text(roll.name)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Text("·")
                        .foregroundStyle(AppTheme.tertiaryLabel)
                    Text("\(roll.assets.count) 张")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }

                Spacer()

                GlassEffectContainer(spacing: 7) {
                    HStack(spacing: 7) {
                        toolbarButton("waveform.path.ecg", help: "直方图") {
                            store.showHistogram.toggle()
                        }
                        toolbarButton("circle.lefthalf.filled", help: "对比原片") { }
                        toolbarButton("info.circle", help: "图像信息") { }
                        toolbarButton("square.and.arrow.down", help: "导入") {
                            store.importWithPanel()
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .background(.ultraThinMaterial)
    }

    private func toolbarButton(
        _ symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 24)
        }
        .buttonStyle(.glass)
        .help(help)
    }
}
