import SwiftUI

@MainActor
private final class PreviewViewportState: ObservableObject {
    @Published var zoomScale: CGFloat = 1
    @Published var committedZoomScale: CGFloat = 1
    @Published var panOffset: CGSize = .zero
    @Published var committedPanOffset: CGSize = .zero
}

struct FilmPreviewView: View {
    @EnvironmentObject private var store: LibraryStore
    @StateObject private var viewport = PreviewViewportState()

    var body: some View {
        ZStack {
            AppTheme.canvas

            previewContent

            VStack(spacing: 0) {
                previewHeader
                Spacer()
                if store.previewImage != nil {
                    previewControls
                }
            }
            .padding(12)
        }
        .clipped()
        .onChange(of: store.selectedAssetID) { _, _ in resetViewport() }
    }

    @ViewBuilder
    private var previewContent: some View {
        if let image = store.previewImage {
            GeometryReader { proxy in
                ZStack {
                    Color.black.opacity(0.36)

                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(store.selectedAsset?.adjustments.preserveSprockets == true ? 11 : 0)
                        .scaleEffect(viewport.zoomScale)
                        .offset(viewport.panOffset)
                        .contentShape(Rectangle())
                        .gesture(magnifyGesture)
                        .simultaneousGesture(panGesture)
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy(duration: 0.22)) {
                                if viewport.zoomScale > 1.01 {
                                    resetViewport()
                                } else {
                                    viewport.zoomScale = 2
                                    viewport.committedZoomScale = 2
                                }
                            }
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                .shadow(color: .black.opacity(0.48), radius: 18, y: 7)
                .padding(.horizontal, max(14, proxy.size.width * 0.035))
                .padding(.vertical, max(20, proxy.size.height * 0.08))
            }
        } else if let asset = store.selectedAsset, store.isSourceMissing(asset) {
            ContentUnavailableView {
                Label("原片已离线", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text("原片文件夹可能被移动或外置硬盘尚未连接。")
            } actions: {
                Button("重新定位胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
                .buttonStyle(.glassProminent)
            }
        } else if store.selectedAsset == nil {
            ContentUnavailableView {
                Label("选择一张底片", systemImage: "photo")
            } description: {
                Text("从接触印样表中选择照片")
            }
        } else {
            ProgressView("正在解码 RAW…")
                .controlSize(.small)
                .foregroundStyle(AppTheme.secondaryLabel)
        }
    }

    private var previewHeader: some View {
        HStack(spacing: 8) {
            if let asset = store.selectedAsset {
                Label(
                    store.isShowingOriginal ? "未调整原片" : (asset.isConverted ? "JNL 正片" : "原始负片"),
                    systemImage: store.isShowingOriginal ? "eye" : "sparkles"
                )
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(store.isShowingOriginal ? .orange : AppTheme.secondaryLabel)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .jnlGlass(cornerRadius: 13)
            }

            Spacer()

            if store.isRendering {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text("显影中")
                        .font(.system(size: 10, weight: .medium))
                }
                .padding(.horizontal, 10)
                .frame(height: 26)
                .jnlGlass(cornerRadius: 13)
            }
        }
    }

    private var previewControls: some View {
        ViewThatFits(in: .horizontal) {
            previewControlRow(showSlider: true, showGeometry: true)
            previewControlRow(showSlider: false, showGeometry: false)
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .disabled(store.isRendering || store.isBatchRunning || store.selectedSection == .trash)
    }

    private func previewControlRow(showSlider: Bool, showGeometry: Bool) -> some View {
        HStack(spacing: showSlider ? 7 : 5) {
            if showGeometry {
                controlButton("rotate.left", help: "逆时针旋转") {
                    store.rotateSelection(clockwise: false)
                }
                controlButton("rotate.right", help: "顺时针旋转") {
                    store.rotateSelection(clockwise: true)
                }
                controlButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "水平翻转") {
                    store.flipSelectionHorizontally()
                }

                Divider()
                    .frame(height: 16)
                    .overlay(AppTheme.divider)
            }

            controlButton("minus.magnifyingglass", help: "缩小") {
                setZoom(viewport.zoomScale - 0.25)
            }

            if showSlider {
                Slider(
                    value: Binding(
                        get: { viewport.zoomScale },
                        set: { setZoom($0) }
                    ),
                    in: 1...6
                )
                .controlSize(.mini)
                .frame(width: 88)
            }

            controlButton("plus.magnifyingglass", help: "放大") {
                setZoom(viewport.zoomScale + 0.25)
            }

            Text("\(Int((viewport.zoomScale * 100).rounded()))%")
                .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                .foregroundStyle(AppTheme.secondaryLabel)
                .frame(width: 38, alignment: .trailing)

            controlButton("arrow.down.right.and.arrow.up.left", help: "适合窗口") {
                resetViewport()
            }
                .disabled(viewport.zoomScale == 1 && viewport.panOffset == .zero)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .jnlGlass(cornerRadius: 11)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                viewport.zoomScale = min(6, max(1, viewport.committedZoomScale * value.magnification))
                if viewport.zoomScale <= 1 { viewport.panOffset = .zero }
            }
            .onEnded { _ in
                viewport.committedZoomScale = viewport.zoomScale
                if viewport.zoomScale <= 1 {
                    viewport.panOffset = .zero
                    viewport.committedPanOffset = .zero
                }
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard viewport.zoomScale > 1 else { return }
                viewport.panOffset = CGSize(
                    width: viewport.committedPanOffset.width + value.translation.width,
                    height: viewport.committedPanOffset.height + value.translation.height
                )
            }
            .onEnded { _ in
                viewport.committedPanOffset = viewport.panOffset
            }
    }

    private func controlButton(
        _ symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.glass)
        .help(help)
        .accessibilityLabel(help)
    }

    private func setZoom(_ value: CGFloat) {
        viewport.zoomScale = min(6, max(1, value))
        viewport.committedZoomScale = viewport.zoomScale
        if viewport.zoomScale <= 1 {
            viewport.panOffset = .zero
            viewport.committedPanOffset = .zero
        }
    }

    private func resetViewport() {
        viewport.zoomScale = 1
        viewport.committedZoomScale = 1
        viewport.panOffset = .zero
        viewport.committedPanOffset = .zero
    }
}
