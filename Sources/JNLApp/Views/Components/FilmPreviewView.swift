import JNLCore
import SwiftUI

@MainActor
private final class PreviewViewportState: ObservableObject {
    @Published var zoomScale: CGFloat = 1
    @Published var committedZoomScale: CGFloat = 1
    @Published var panOffset: CGSize = .zero
    @Published var committedPanOffset: CGSize = .zero
    @Published var guideDragStart: NormalizedRect?
    @Published var maskDragStart: RadialMask?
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
        .onChange(of: store.isEditingFilmAperture) { _, isEditing in
            if isEditing { resetViewport() }
        }
        .onChange(of: store.spatialEditingMode) { _, mode in
            if mode != .none { resetViewport() }
        }
        .onExitCommand {
            if store.isSpatialEditing {
                store.finishSpatialEditing()
            }
        }
    }

    @ViewBuilder
    private var previewContent: some View {
        if let image = store.previewImage {
            GeometryReader { proxy in
                let horizontalPadding = max(14, proxy.size.width * 0.035)
                let verticalPadding = max(20, proxy.size.height * 0.08)
                let availableSize = CGSize(
                    width: max(1, proxy.size.width - horizontalPadding * 2),
                    height: max(1, proxy.size.height - verticalPadding * 2)
                )
                let fittedSize = aspectFit(image.size, inside: availableSize)

                ZStack {
                    Color.black.opacity(0.36)

                    ZStack {
                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedSize.width, height: fittedSize.height)

                        if let guide = analysisGuideRect {
                            analysisGuide(guide, canvas: fittedSize)
                        }

                        if let adjustment = store.selectedLocalAdjustment,
                           store.spatialEditingMode == .radialMask {
                            radialMaskGuide(adjustment, canvas: fittedSize)
                        }

                        if let correction = store.selectedAsset?.adjustments.neutralWhiteBalance,
                           store.spatialEditingMode != .radialMask {
                            whiteBalanceMarker(correction.point, canvas: fittedSize)
                        }

                        if let asset = store.selectedAsset,
                           store.spatialEditingMode != .radialMask,
                           let calibration = asset.adjustments.densityCalibration {
                            if let reference = calibration.filmBase,
                               reference.sourceAssetID == asset.id,
                               let point = reference.point {
                                densityMarker(point, label: "Dmin", color: .orange, canvas: fittedSize)
                            }
                            if let reference = calibration.maximumDensity,
                               reference.sourceAssetID == asset.id,
                               let point = reference.point {
                                densityMarker(point, label: "Dmax", color: .cyan, canvas: fittedSize)
                            }
                        }
                    }
                        .frame(width: fittedSize.width, height: fittedSize.height)
                        .scaleEffect(viewport.zoomScale)
                        .offset(viewport.panOffset)
                        .contentShape(Rectangle())
                        .gesture(magnifyGesture)
                        .simultaneousGesture(panGesture)
                        .onTapGesture { location in
                            handlePreviewTap(location, canvas: fittedSize)
                        }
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

    private func handlePreviewTap(_ location: CGPoint, canvas: CGSize) {
        guard store.spatialEditingMode == .neutralWhiteBalance
                || store.spatialEditingMode == .densityFilmBase
                || store.spatialEditingMode == .densityMaximum else { return }
        let display = NormalizedPoint(
            x: Double(location.x / max(canvas.width, 1)),
            y: Double(location.y / max(canvas.height, 1))
        ).clamped()
        let source = store.previewCoordinateMapper.sourcePoint(forDisplayPoint: display)
        if store.spatialEditingMode == .neutralWhiteBalance {
            store.requestNeutralWhiteBalanceSample(at: source)
        } else {
            store.requestDensityReferenceSample(at: source)
        }
    }

    private func densityMarker(
        _ sourcePoint: NormalizedPoint,
        label: String,
        color: Color,
        canvas: CGSize
    ) -> some View {
        let display = store.previewCoordinateMapper.displayPoint(forSourcePoint: sourcePoint)
        return ZStack {
            Circle()
                .fill(.black.opacity(0.62))
                .frame(width: 24, height: 24)
            Circle()
                .stroke(color, lineWidth: 1.5)
                .frame(width: 22, height: 22)
            Text(label)
                .font(.system(size: 6.5, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .shadow(color: .black.opacity(0.75), radius: 2)
        .position(x: canvas.width * display.x, y: canvas.height * display.y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func whiteBalanceMarker(_ sourcePoint: NormalizedPoint, canvas: CGSize) -> some View {
        let display = store.previewCoordinateMapper.displayPoint(forSourcePoint: sourcePoint)
        return ZStack {
            Circle()
                .stroke(.white, lineWidth: 1.5)
                .frame(width: 18, height: 18)
            Circle()
                .stroke(AppTheme.accent.opacity(0.95), lineWidth: 1)
                .frame(width: 8, height: 8)
            Rectangle().fill(.white).frame(width: 22, height: 1)
            Rectangle().fill(.white).frame(width: 1, height: 22)
        }
        .shadow(color: .black.opacity(0.75), radius: 2)
        .position(x: canvas.width * display.x, y: canvas.height * display.y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func radialMaskGuide(
        _ adjustment: RadialLocalAdjustment,
        canvas: CGSize
    ) -> some View {
        let mapper = store.previewCoordinateMapper
        let displayCenter = mapper.displayPoint(forSourcePoint: adjustment.mask.center)
        let displayRadii = mapper.displayRadii(
            forSourceRadii: NormalizedPoint(
                x: adjustment.mask.radiusX,
                y: adjustment.mask.radiusY
            )
        )
        let width = max(30, canvas.width * displayRadii.x * 2)
        let height = max(30, canvas.height * displayRadii.y * 2)

        return ZStack {
            ZStack {
                Ellipse()
                    .fill(AppTheme.accent.opacity(adjustment.isEnabled ? 0.055 : 0.018))
                Ellipse()
                    .stroke(
                        adjustment.isEnabled ? AppTheme.accent : AppTheme.tertiaryLabel,
                        style: StrokeStyle(lineWidth: 1.5, dash: [7, 4])
                    )
                Circle()
                    .fill(.white)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(AppTheme.accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .position(x: width / 2, y: height / 2)
                Circle()
                    .fill(.white)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(AppTheme.accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .position(x: width, y: height)
            }
            .frame(width: width, height: height)
            .position(x: canvas.width * displayCenter.x, y: canvas.height * displayCenter.y)
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Rectangle())
        .gesture(radialMaskDragGesture(adjustment, canvas: canvas))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(adjustment.name)径向蒙版")
        .accessibilityValue("中心横向 \(Int(adjustment.mask.center.x * 100))%，纵向 \(Int(adjustment.mask.center.y * 100))%")
        .help("拖动移动蒙版；右侧滑杆可精确调整中心、大小和羽化")
    }

    private func radialMaskDragGesture(
        _ adjustment: RadialLocalAdjustment,
        canvas: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let start = viewport.maskDragStart ?? adjustment.mask
                if viewport.maskDragStart == nil { viewport.maskDragStart = start }
                let mapper = store.previewCoordinateMapper
                let center = mapper.displayPoint(forSourcePoint: start.center)
                let startRadii = mapper.displayRadii(
                    forSourceRadii: NormalizedPoint(x: start.radiusX, y: start.radiusY)
                )
                let location = NormalizedPoint(
                    x: Double(value.startLocation.x / max(canvas.width, 1)),
                    y: Double(value.startLocation.y / max(canvas.height, 1))
                )
                let edge = NormalizedPoint(x: center.x + startRadii.x, y: center.y + startRadii.y)
                let handleDistance = hypot(
                    (location.x - edge.x) * canvas.width,
                    (location.y - edge.y) * canvas.height
                )
                let isResizing = handleDistance <= 26

                if isResizing {
                    let display = NormalizedPoint(
                        x: max(0.015, abs(Double(value.location.x / max(canvas.width, 1)) - center.x)),
                        y: max(0.015, abs(Double(value.location.y / max(canvas.height, 1)) - center.y))
                    )
                    store.setLocalMaskRadii(mapper.sourceRadii(forDisplayRadii: display))
                } else {
                    let proposedDisplay = NormalizedPoint(
                        x: center.x + Double(value.translation.width / max(canvas.width, 1)),
                        y: center.y + Double(value.translation.height / max(canvas.height, 1))
                    ).clamped()
                    store.setLocalMaskCenter(mapper.sourcePoint(forDisplayPoint: proposedDisplay))
                }
            }
            .onEnded { _ in viewport.maskDragStart = nil }
    }

    private var analysisGuideRect: NormalizedRect? {
        guard
            store.showFilmAnalysisOverlay,
            store.selectedAsset?.adjustments.preserveSprockets == true,
            let analysis = store.filmAnalysis,
            let adjustments = store.selectedAsset?.adjustments
        else { return nil }

        let displayRect = analysis.effectiveAperture.verticallyFlipped()
        return displayRect.oriented(
            quarterTurns: adjustments.rotationQuarterTurns ?? 0,
            horizontallyFlipped: adjustments.isHorizontallyFlipped == true
        )
    }

    private func analysisGuide(_ rect: NormalizedRect, canvas: CGSize) -> some View {
        let width = max(1, canvas.width * rect.width)
        let height = max(1, canvas.height * rect.height)
        let centerX = canvas.width * (rect.x + rect.width / 2)
        let centerY = canvas.height * (rect.y + rect.height / 2)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(AppTheme.accent.opacity(0.055))
                .allowsHitTesting(false)
            Rectangle()
                .strokeBorder(
                    AppTheme.accent.opacity(0.95),
                    style: StrokeStyle(
                        lineWidth: store.isEditingFilmAperture ? 2 : 1.5,
                        dash: store.isEditingFilmAperture ? [] : [7, 4]
                    )
                )
                .allowsHitTesting(false)
            Text(analysisGuideLabel)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(height: 19)
                .background(AppTheme.accent.opacity(0.86), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(6)
                .allowsHitTesting(false)

            if store.isEditingFilmAperture {
                ForEach(FilmApertureEdge.allCases) { edge in
                    apertureHandle(edge, rectSize: CGSize(width: width, height: height), canvas: canvas)
                }
            }
        }
        .frame(width: width, height: height)
        .position(x: centerX, y: centerY)
        .accessibilityHidden(!store.isEditingFilmAperture)
    }

    private var analysisGuideLabel: String {
        guard let analysis = store.filmAnalysis else { return "画幅" }
        if store.isEditingFilmAperture { return "拖动四边微调" }
        if analysis.isManuallyAdjusted { return "手动画幅" }
        return "自动画幅 \(Int((analysis.confidence * 100).rounded()))%"
    }

    private func apertureHandle(
        _ edge: FilmApertureEdge,
        rectSize: CGSize,
        canvas: CGSize
    ) -> some View {
        let position: CGPoint
        switch edge {
        case .left:
            position = CGPoint(x: 0, y: rectSize.height / 2)
        case .top:
            position = CGPoint(x: rectSize.width / 2, y: 0)
        case .right:
            position = CGPoint(x: rectSize.width, y: rectSize.height / 2)
        case .bottom:
            position = CGPoint(x: rectSize.width / 2, y: rectSize.height)
        }

        return ZStack {
            Capsule(style: .continuous)
                .fill(.white)
                .frame(
                    width: edge == .left || edge == .right ? 6 : 22,
                    height: edge == .left || edge == .right ? 22 : 6
                )
                .shadow(color: .black.opacity(0.55), radius: 3, y: 1)
        }
        .frame(width: 30, height: 30)
        .contentShape(Rectangle())
        .position(position)
        .gesture(apertureDragGesture(edge, canvas: canvas))
        .accessibilityLabel("调整\(apertureEdgeTitle(edge))")
    }

    private func apertureDragGesture(
        _ edge: FilmApertureEdge,
        canvas: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard
                    let currentDisplayRect = analysisGuideRect,
                    let adjustments = store.selectedAsset?.adjustments
                else { return }
                let start = viewport.guideDragStart ?? currentDisplayRect
                if viewport.guideDragStart == nil { viewport.guideDragStart = start }

                let startInsets = FilmApertureInsets(aperture: start)
                let horizontalDelta = Double(value.translation.width / max(canvas.width, 1))
                let verticalDelta = Double(value.translation.height / max(canvas.height, 1))
                let startValue: Double
                let proposed: Double
                switch edge {
                case .left:
                    startValue = startInsets.left
                    proposed = startValue + horizontalDelta
                case .top:
                    startValue = startInsets.top
                    proposed = startValue + verticalDelta
                case .right:
                    startValue = startInsets.right
                    proposed = startValue - horizontalDelta
                case .bottom:
                    startValue = startInsets.bottom
                    proposed = startValue - verticalDelta
                }

                let displayed = startInsets.setting(edge, to: proposed).aperture()
                let source = displayed
                    .unoriented(
                        quarterTurns: adjustments.rotationQuarterTurns ?? 0,
                        horizontallyFlipped: adjustments.isHorizontallyFlipped == true
                    )
                    .verticallyFlipped()
                store.setManualAperture(source)
            }
            .onEnded { _ in
                viewport.guideDragStart = nil
            }
    }

    private func apertureEdgeTitle(_ edge: FilmApertureEdge) -> String {
        switch edge {
        case .left: "左边界"
        case .top: "上边界"
        case .right: "右边界"
        case .bottom: "下边界"
        }
    }

    private func aspectFit(_ source: CGSize, inside bounds: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return bounds }
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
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

            if store.spatialEditingMode == .densityFilmBase
                || store.spatialEditingMode == .densityMaximum {
                Label(
                    store.spatialEditingMode == .densityFilmBase
                        ? "取样 Dmin · 透明橙色片基"
                        : "取样 Dmax · 充分曝光最深区域",
                    systemImage: "scope"
                )
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.accent)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .jnlGlass(cornerRadius: 13, interactive: true)

                Button("取消") {
                    store.finishSpatialEditing()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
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
        .disabled(
            store.isRendering
                || store.isBatchRunning
                || store.selectedSection == .trash
                || store.isEditingFilmAperture
                || store.isSpatialEditing
        )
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
                guard viewport.zoomScale > 1,
                      !store.isEditingFilmAperture,
                      !store.isSpatialEditing else { return }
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
        viewport.guideDragStart = nil
        viewport.maskDragStart = nil
    }
}
