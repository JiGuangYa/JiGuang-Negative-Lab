import AppKit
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
    /// Fitted (zoom 1) size of the photo; bounds panning at higher zooms.
    var fittedSize: CGSize = .zero

    /// Keeps the zoomed photo covering its fitted frame so it can never be
    /// dragged or scrolled out of view.
    func clampedPan(_ offset: CGSize, zoom: CGFloat? = nil) -> CGSize {
        let scale = zoom ?? zoomScale
        guard scale > 1, fittedSize.width > 0, fittedSize.height > 0 else { return .zero }
        let maxX = fittedSize.width * (scale - 1) / 2
        let maxY = fittedSize.height * (scale - 1) / 2
        return CGSize(
            width: min(maxX, max(-maxX, offset.width)),
            height: min(maxY, max(-maxY, offset.height))
        )
    }
}

struct FilmPreviewView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.displayScale) private var displayScale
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
            .padding(14)
        }
        .clipped()
        .onChange(of: store.selectedAssetID) { _, _ in resetViewport() }
        .onChange(of: store.isEditingFilmAperture) { _, isEditing in
            if isEditing { resetViewport() }
        }
        .onChange(of: store.spatialEditingMode) { _, mode in
            if mode != .none { resetViewport() }
        }
        // Sharper zoom: once the zoom settles, ask for a render whose pixels
        // match what is on screen (bounded in the store); drop it at fit.
        .task(id: DetailRequest(zoom: viewport.zoomScale, preview: store.previewImage.map(ObjectIdentifier.init))) {
            let zoom = viewport.zoomScale
            guard zoom > 1.25 else {
                store.clearDetailPreview()
                return
            }
            try? await Task.sleep(for: .milliseconds(280))
            guard !Task.isCancelled else { return }
            let fittedLongEdge = max(viewport.fittedSize.width, viewport.fittedSize.height)
            store.requestDetailPreview(targetLongEdge: fittedLongEdge * zoom * displayScale)
        }
        .onChange(of: store.zoomToggleRequest) { _, _ in
            withAnimation(.snappy(duration: 0.22)) {
                if viewport.zoomScale > 1.01 {
                    resetViewport()
                } else {
                    setZoom(2)
                }
            }
        }
        .onExitCommand {
            if store.isSpatialEditing {
                store.finishSpatialEditing()
            } else if store.isEditingFilmAperture {
                store.finishManualApertureEditing()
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
                        Image(nsImage: store.detailPreviewImage ?? image)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: fittedSize.width, height: fittedSize.height)

                        if let guide = analysisGuideRect {
                            // Straightening and keystone push the frame edge
                            // past the crop; keep the guide on the photo
                            // except while its handles are being dragged.
                            if store.previewCoordinateMapper.hasKeystone {
                                keystoneGuide(guide, canvas: fittedSize)
                                    .clipped()
                            } else if store.isEditingFilmAperture {
                                analysisGuide(guide, canvas: fittedSize)
                            } else {
                                analysisGuide(guide, canvas: fittedSize)
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                                    .clipped()
                            }
                        }

                        if store.spatialEditingMode == .colorChecker {
                            ColorCheckerOverlay(canvas: fittedSize, corners: $store.colorCheckerCorners)
                        }

                        if store.spatialEditingMode == .straightenLine {
                            StraightenLineOverlay(canvas: fittedSize) { dx, dy in
                                store.applyStraightenLine(dx: dx, dy: dy)
                            }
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
                                    setZoom(2)
                                }
                            }
                        }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                .shadow(color: .black.opacity(0.48), radius: 18, y: 7)
                .onChange(of: fittedSize, initial: true) { _, size in
                    viewport.fittedSize = size
                    viewport.panOffset = viewport.clampedPan(viewport.panOffset)
                    viewport.committedPanOffset = viewport.panOffset
                }
            }
            .background(PreviewScrollMonitor(handler: handleScroll))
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
            if store.rolls.isEmpty {
                ContentUnavailableView {
                    Label("导入一卷翻拍底片", systemImage: "film.stack")
                } description: {
                    Text("支持 NEF、CR3、ARW、DNG 等相机 RAW 以及 TIFF、JPEG、PNG、HEIC。可直接把文件夹拖进窗口。")
                } actions: {
                    Button("导入胶片…") { store.importWithPanel() }
                        .buttonStyle(.glassProminent)
                }
            } else {
                ContentUnavailableView {
                    Label("选择一张底片", systemImage: "photo")
                } description: {
                    Text("在接触印样中点按照片，或使用 ← → 浏览")
                }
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
        // Points cropped away by straightening are not on the photo.
        .opacity((0...1).contains(display.x) && (0...1).contains(display.y) ? 1 : 0)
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
        // Points cropped away by straightening are not on the photo.
        .opacity((0...1).contains(display.x) && (0...1).contains(display.y) ? 1 : 0)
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
            ),
            at: adjustment.mask.center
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
            .rotationEffect(.radians(mapper.straightenRadians))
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
                    forSourceRadii: NormalizedPoint(x: start.radiusX, y: start.radiusY),
                    at: start.center
                )
                // Work in points: the ellipse's axes are turned by the
                // straighten angle (clockwise on screen, y pointing down).
                let angle = mapper.straightenRadians
                let cosine = cos(angle)
                let sine = sin(angle)
                let centerPoint = CGPoint(x: center.x * canvas.width, y: center.y * canvas.height)
                let handleOffset = CGPoint(
                    x: startRadii.x * canvas.width,
                    y: startRadii.y * canvas.height
                )
                let handle = CGPoint(
                    x: centerPoint.x + handleOffset.x * cosine - handleOffset.y * sine,
                    y: centerPoint.y + handleOffset.x * sine + handleOffset.y * cosine
                )
                let handleDistance = hypot(
                    value.startLocation.x - handle.x,
                    value.startLocation.y - handle.y
                )
                let isResizing = handleDistance <= 26

                if isResizing {
                    let vx = value.location.x - centerPoint.x
                    let vy = value.location.y - centerPoint.y
                    let alongX = vx * cosine + vy * sine
                    let alongY = -vx * sine + vy * cosine
                    let display = NormalizedPoint(
                        x: max(0.015, abs(Double(alongX / max(canvas.width, 1)))),
                        y: max(0.015, abs(Double(alongY / max(canvas.height, 1))))
                    )
                    store.setLocalMaskRadii(mapper.sourceRadii(forDisplayRadii: display, at: start.center))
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

    /// With keystone the aperture is a quadrilateral on screen; it is drawn
    /// through its mapped corners. Editing always uses the unwarped frame.
    private func keystoneGuide(_ rect: NormalizedRect, canvas: CGSize) -> some View {
        let mapper = store.previewCoordinateMapper
        let corners = [
            NormalizedPoint(x: rect.x, y: rect.y),
            NormalizedPoint(x: rect.x + rect.width, y: rect.y),
            NormalizedPoint(x: rect.x + rect.width, y: rect.y + rect.height),
            NormalizedPoint(x: rect.x, y: rect.y + rect.height)
        ].map { point -> CGPoint in
            let display = mapper.displayPoint(forOrientedPoint: point)
            return CGPoint(x: display.x * canvas.width, y: display.y * canvas.height)
        }
        let outline = Path { path in
            path.move(to: corners[0])
            corners.dropFirst().forEach { path.addLine(to: $0) }
            path.closeSubpath()
        }
        return ZStack(alignment: .topLeading) {
            outline.fill(AppTheme.accent.opacity(0.055))
            outline.stroke(AppTheme.accent.opacity(0.95), style: StrokeStyle(lineWidth: 1.5, dash: [7, 4]))
            Text(analysisGuideLabel)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(height: 19)
                .background(AppTheme.accent.opacity(0.86), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .position(x: min(max(corners[0].x + 50, 50), canvas.width - 50), y: min(max(corners[0].y + 16, 16), canvas.height - 16))
        }
        .frame(width: canvas.width, height: canvas.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func analysisGuide(_ rect: NormalizedRect, canvas: CGSize) -> some View {
        // `rect` is in oriented (pre-straighten) space; straightening scales
        // it by the crop and turns it with the photo.
        let mapper = store.previewCoordinateMapper
        let scale = mapper.straightenScale
        let width = max(1, canvas.width * rect.width / scale)
        let height = max(1, canvas.height * rect.height / scale)
        let center = mapper.displayPoint(
            forOrientedPoint: NormalizedPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2)
        )
        let centerX = canvas.width * center.x
        let centerY = canvas.height * center.y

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
        .rotationEffect(.radians(mapper.straightenRadians))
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
                // The handle lives inside the rotated guide, so the translation
                // is already along the oriented axes; undo the crop scale.
                let scale = store.previewCoordinateMapper.straightenScale
                let horizontalDelta = Double(value.translation.width / max(canvas.width, 1)) * scale
                let verticalDelta = Double(value.translation.height / max(canvas.height, 1)) * scale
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
        HStack(alignment: .top, spacing: 8) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    if let asset = store.selectedAsset {
                        Label(
                            store.isShowingOriginal ? "未调整原片" : (asset.isConverted ? "JNL 正片" : "原始负片"),
                            systemImage: store.isShowingOriginal ? "eye" : (asset.isConverted ? "sparkles" : "film")
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(store.isShowingOriginal ? .orange : AppTheme.label)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .glassEffect(.regular, in: .capsule)
                    }

                    if store.spatialEditingMode != .none || store.isEditingFilmAperture {
                        HStack(spacing: 8) {
                            Label(spatialEditingTitle, systemImage: "scope")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AppTheme.accent)
                                .lineLimit(1)
                                .fixedSize()
                            if store.spatialEditingMode == .colorChecker {
                                colorCheckerControls
                            } else {
                                Button(store.isEditingFilmAperture || store.spatialEditingMode == .radialMask ? "完成" : "取消") {
                                    if store.isEditingFilmAperture {
                                        store.finishManualApertureEditing()
                                    } else {
                                        store.finishSpatialEditing()
                                    }
                                }
                                .buttonStyle(.glassProminent)
                                .controlSize(.small)
                                .keyboardShortcut(.cancelAction)
                            }
                        }
                        .padding(.leading, 10)
                        .padding(.trailing, 4)
                        .frame(height: 30)
                        .glassEffect(.regular.tint(AppTheme.accent.opacity(0.10)), in: .capsule)
                    }
                }
            }

            Spacer(minLength: 12)

            if store.isBatchRunning {
                HStack(spacing: 8) {
                    ProgressView(value: store.batchState.fractionCompleted)
                        .frame(width: 90)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(store.batchState.progressLabel)
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(store.batchState.currentFilename)
                            .font(.system(size: 9.5))
                            .foregroundStyle(AppTheme.secondaryLabel)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: 150, alignment: .leading)
                    Button("取消") { store.cancelBatchOperation() }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(store.batchState.isCancelling)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // While a tool is active its chip already carries the instruction.
            if store.spatialEditingMode == .none && !store.isEditingFilmAperture {
                statusChip
            }
        }
        .animation(.snappy(duration: 0.2), value: store.isBatchRunning)
        .animation(.snappy(duration: 0.2), value: store.spatialEditingMode)
    }

    @ViewBuilder
    private var colorCheckerControls: some View {
        Button {
            store.rotateColorCheckerCorners()
        } label: {
            Image(systemName: "rotate.right")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .help("色卡横放或倒置时，把四个角的对应关系转 90°")
        .accessibilityLabel("旋转色卡方向")
        Button("取消") { store.finishSpatialEditing() }
            .buttonStyle(.glass)
            .controlSize(.small)
            .keyboardShortcut(.cancelAction)
        Button {
            store.applyColorCheckerCalibration()
        } label: {
            if store.isCalibratingColorChecker {
                ProgressView().controlSize(.mini)
            } else {
                Text("校准")
            }
        }
        .buttonStyle(.glassProminent)
        .controlSize(.small)
        .keyboardShortcut(.defaultAction)
        .disabled(store.isCalibratingColorChecker)
    }

    private var spatialEditingTitle: String {
        if store.isEditingFilmAperture { return "拖动四边微调画幅" }
        switch store.spatialEditingMode {
        case .densityFilmBase: return "点选 Dmin · 透明橙色片基"
        case .densityMaximum: return "点选 Dmax · 充分曝光的最深区域"
        case .neutralWhiteBalance: return "点选中性灰或白色区域"
        case .radialMask: return "拖动蒙版中心与右下控制点"
        case .straightenLine: return "沿地平线或垂直边缘拖一条线"
        case .colorChecker: return "四个角对准色卡 1·6·24·19 号色块"
        case .none: return ""
        }
    }

    private var statusChip: some View {
        HStack(spacing: 7) {
            if store.isRendering || store.isImportingFlatField || store.isAnalyzingFilmStrip {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Text(store.isRendering ? "显影中…" : store.statusMessage)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(AppTheme.secondaryLabel)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .frame(maxWidth: 300, alignment: .trailing)
        .glassEffect(.regular, in: .capsule)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("状态：\(store.isRendering ? "显影中" : store.statusMessage)")
    }

    private var previewControls: some View {
        ViewThatFits(in: .horizontal) {
            previewControlRow(showSlider: true, showGeometry: true, showMarks: true)
            previewControlRow(showSlider: false, showGeometry: true, showMarks: true)
            previewControlRow(showSlider: false, showGeometry: false, showMarks: true)
            previewControlRow(showSlider: false, showGeometry: false, showMarks: false)
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private var editingLocked: Bool {
        store.isRendering
            || store.isBatchRunning
            || store.selectedSection == .trash
            || store.isEditingFilmAperture
            || store.isSpatialEditing
    }

    private func previewControlRow(showSlider: Bool, showGeometry: Bool, showMarks: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    controlButton("chevron.left", help: "上一张（←）") {
                        Task { await store.selectAdjacentAsset(offset: -1) }
                    }
                    .disabled(!store.hasPreviousAsset)
                    controlButton("chevron.right", help: "下一张（→）") {
                        Task { await store.selectAdjacentAsset(offset: 1) }
                    }
                    .disabled(!store.hasNextAsset)
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(store.isEditingFilmAperture || store.isSpatialEditing)

                if showGeometry {
                    HStack(spacing: 2) {
                        controlButton("rotate.left", help: "逆时针旋转（⌘[）") {
                            store.rotateSelection(clockwise: false)
                        }
                        controlButton("rotate.right", help: "顺时针旋转（⌘]）") {
                            store.rotateSelection(clockwise: true)
                        }
                        controlButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "水平翻转") {
                            store.flipSelectionHorizontally()
                        }
                        controlButton("level", help: "画线拉直") {
                            store.beginStraightenLine()
                        }
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 34)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(editingLocked)
                }

                HStack(spacing: 2) {
                    controlButton("minus.magnifyingglass", help: "缩小") {
                        setZoom(viewport.zoomScale - 0.5)
                    }
                    .disabled(viewport.zoomScale <= 1)

                    if showSlider {
                        Slider(
                            value: Binding(
                                get: { viewport.zoomScale },
                                set: { setZoom($0) }
                            ),
                            in: 1...6
                        )
                        .controlSize(.mini)
                        .frame(width: 84)
                        .accessibilityLabel("缩放")
                    }

                    controlButton("plus.magnifyingglass", help: "放大") {
                        setZoom(viewport.zoomScale + 0.5)
                    }
                    .disabled(viewport.zoomScale >= 6)

                    Button {
                        withAnimation(.snappy(duration: 0.22)) {
                            if viewport.zoomScale > 1.01 { resetViewport() } else { setZoom(2) }
                        }
                    } label: {
                        Text(zoomLabel)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .frame(minWidth: 40)
                            .frame(height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("在适合窗口与 2× 之间切换（Z 或双击预览）")
                    .accessibilityLabel("缩放 \(zoomLabel)")
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)

                if showMarks, store.selectedSection != .trash, store.selectedAsset != nil {
                    HStack(spacing: 8) {
                        StarRatingControl(rating: store.selectedAsset?.rating ?? 0, size: 11.5) {
                            store.setRating($0)
                        }
                        colorLabelMenu
                        Button {
                            store.toggleFavoriteForSelection()
                        } label: {
                            Image(systemName: store.selectionIsFavorite ? "heart.fill" : "heart")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(store.selectionIsFavorite ? Color.red : AppTheme.secondaryLabel)
                                .frame(width: 22, height: 26)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(store.selectionIsFavorite ? "取消收藏（.）" : "收藏（.）")
                        .accessibilityLabel(store.selectionIsFavorite ? "取消收藏" : "收藏")
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 34)
                    .glassEffect(.regular.interactive(), in: .capsule)
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var colorLabelMenu: some View {
        let current = store.selectionColorLabel ?? .none
        return Menu {
            ForEach(FilmColorLabel.allCases) { label in
                Button {
                    store.setColorLabel(label)
                } label: {
                    if let digit = label.keyboardDigit {
                        Text("\(label.title)（\(String(digit))）")
                    } else {
                        Text(label.title)
                    }
                }
            }
        } label: {
            ColorLabelDot(label: current, size: 12)
                .frame(width: 22, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("色标：\(current.title)")
        .accessibilityLabel("色标：\(current.title)")
    }

    private var zoomLabel: String {
        viewport.zoomScale <= 1.01 ? "适合" : String(format: "%.1f×", viewport.zoomScale)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                viewport.zoomScale = min(6, max(1, viewport.committedZoomScale * value.magnification))
                viewport.panOffset = viewport.clampedPan(viewport.committedPanOffset)
            }
            .onEnded { _ in
                viewport.committedZoomScale = viewport.zoomScale
                viewport.panOffset = viewport.clampedPan(viewport.panOffset)
                viewport.committedPanOffset = viewport.panOffset
            }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard viewport.zoomScale > 1,
                      !store.isEditingFilmAperture,
                      !store.isSpatialEditing else { return }
                viewport.panOffset = viewport.clampedPan(CGSize(
                    width: viewport.committedPanOffset.width + value.translation.width,
                    height: viewport.committedPanOffset.height + value.translation.height
                ))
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
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func setZoom(_ value: CGFloat) {
        viewport.zoomScale = min(6, max(1, value))
        viewport.committedZoomScale = viewport.zoomScale
        viewport.panOffset = viewport.clampedPan(viewport.panOffset)
        viewport.committedPanOffset = viewport.panOffset
    }

    /// Trackpad two-finger scrolling pans a zoomed photo; ⌘-scroll or a
    /// mouse wheel zooms. Unzoomed trackpad scrolling is left to the system.
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard store.previewImage != nil,
              !store.isEditingFilmAperture,
              store.spatialEditingMode != .radialMask else { return false }
        let commandHeld = event.modifierFlags.contains(.command)
        if commandHeld || !event.hasPreciseScrollingDeltas {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 12
            guard delta != 0 else { return true }
            setZoom(viewport.zoomScale * exp(delta))
            return true
        }
        guard viewport.zoomScale > 1.01 else { return false }
        viewport.panOffset = viewport.clampedPan(CGSize(
            width: viewport.panOffset.width + event.scrollingDeltaX,
            height: viewport.panOffset.height + event.scrollingDeltaY
        ))
        viewport.committedPanOffset = viewport.panOffset
        return true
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

private struct DetailRequest: Equatable {
    var zoom: CGFloat
    var preview: ObjectIdentifier?
}

/// Delivers scroll-wheel and trackpad scroll events that land on the preview.
/// SwiftUI has no scroll-wheel modifier on macOS, so a local monitor is
/// scoped to this view's window and bounds; unhandled events pass through.
private struct PreviewScrollMonitor: NSViewRepresentable {
    let handler: @MainActor (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = handler
    }

    final class MonitorView: NSView {
        var handler: (@MainActor (NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                nonisolated(unsafe) let event = event
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, let window = self.window, event.window === window,
                          window.attachedSheet == nil else { return false }
                    let point = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(point) else { return false }
                    return self.handler?(event) ?? false
                }
                return handled ? nil : event
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        isolated deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}

/// Draws a guide line along a horizon or vertical edge; releasing it levels
/// the photo. A fine grid helps judge the result.
private struct StraightenLineOverlay: View {
    let canvas: CGSize
    let commit: (Double, Double) -> Void
    @State private var start: CGPoint?
    @State private var end: CGPoint?

    var body: some View {
        ZStack {
            Canvas { context, size in
                var grid = Path()
                let columns = 6
                let rows = 4
                for index in 1..<columns {
                    let x = size.width * CGFloat(index) / CGFloat(columns)
                    grid.move(to: CGPoint(x: x, y: 0))
                    grid.addLine(to: CGPoint(x: x, y: size.height))
                }
                for index in 1..<rows {
                    let y = size.height * CGFloat(index) / CGFloat(rows)
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.32)), lineWidth: 0.6)

                if let start, let end {
                    var line = Path()
                    line.move(to: start)
                    line.addLine(to: end)
                    context.stroke(line, with: .color(.black.opacity(0.55)), lineWidth: 3.5)
                    context.stroke(line, with: .color(.accentColor), lineWidth: 1.8)
                    for point in [start, end] {
                        let dot = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
                        context.fill(dot, with: .color(.white))
                    }
                }
            }
            .allowsHitTesting(false)
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    start = value.startLocation
                    end = value.location
                }
                .onEnded { value in
                    commit(
                        Double(value.location.x - value.startLocation.x),
                        Double(value.location.y - value.startLocation.y)
                    )
                    start = nil
                    end = nil
                }
        )
        .accessibilityLabel("拉直参考线")
        .accessibilityHint("沿地平线或垂直边缘拖动，松开即拉直")
        .help("沿地平线或垂直边缘拖一条线，松开即拉直；按 Esc 取消")
    }
}

/// The 24-patch grid of a ColorChecker over the preview. Each corner handle
/// sits on a named corner patch; the swatches show the reference colours so
/// the grid is easy to line up with the photographed chart.
private struct ColorCheckerOverlay: View {
    let canvas: CGSize
    @Binding var corners: [NormalizedPoint]

    private static let handles = [("1", "深肤色"), ("6", "蓝绿"), ("24", "黑"), ("19", "白")]
    private static let space = "colorCheckerOverlay"

    var body: some View {
        let points = corners.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        let centers = ColorChecker.patchCenters(corners: corners).map {
            CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height)
        }
        let spacing = centers.count == ColorChecker.patchCount
            ? min(
                hypot(centers[1].x - centers[0].x, centers[1].y - centers[0].y),
                hypot(centers[6].x - centers[0].x, centers[6].y - centers[0].y)
            )
            : 0
        ZStack {
            Canvas { context, _ in
                guard points.count == 4 else { return }
                var outline = Path()
                outline.move(to: points[0])
                points.dropFirst().forEach { outline.addLine(to: $0) }
                outline.closeSubpath()
                context.stroke(outline, with: .color(.black.opacity(0.5)), lineWidth: 3)
                context.stroke(outline, with: .color(.white.opacity(0.85)), lineWidth: 1)
                // The sampled square inside each patch, filled with the
                // reference colour it will be matched to.
                let half = max(3, spacing * 0.22)
                for (index, center) in centers.enumerated() {
                    let reference = ColorChecker.referenceSRGB8[index]
                    let square = Path(CGRect(x: center.x - half, y: center.y - half, width: half * 2, height: half * 2))
                    context.fill(square, with: .color(Color(
                        .sRGB,
                        red: reference.red / 255,
                        green: reference.green / 255,
                        blue: reference.blue / 255
                    )))
                    context.stroke(square, with: .color(.white.opacity(0.9)), lineWidth: 1)
                }
            }
            .allowsHitTesting(false)

            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                handle(index, at: point)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .coordinateSpace(.named(Self.space))
    }

    private func handle(_ index: Int, at point: CGPoint) -> some View {
        let (number, name) = Self.handles[index]
        return ZStack {
            Circle()
                .fill(AppTheme.accent.opacity(0.42))
            Circle()
                .strokeBorder(.white, lineWidth: 2)
            Text(number)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: 24, height: 24)
        .shadow(color: .black.opacity(0.6), radius: 2)
        .contentShape(Circle().inset(by: -10))
        .position(point)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                .onChanged { value in
                    guard corners.indices.contains(index) else { return }
                    corners[index] = NormalizedPoint(
                        x: min(1, max(0, Double(value.location.x / max(canvas.width, 1)))),
                        y: min(1, max(0, Double(value.location.y / max(canvas.height, 1))))
                    )
                }
        )
        .help("拖到色卡第 \(number) 号色块（\(name)）的中心")
        .accessibilityLabel("色卡角点 \(number) 号 \(name)")
    }
}
