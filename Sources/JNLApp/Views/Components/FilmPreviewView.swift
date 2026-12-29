import JNLStudio
import AppKit
import JNLCore
import SwiftUI

extension DragGesture {
    @MainActor
    func editing<Origin>(
        _ session: GestureState<JNLStudio.DragSession<Origin>?>, in store: LibraryStore,
        startingAt origin: @escaping (Value) -> Origin, _ update: @escaping (Value, Origin) -> Void
    ) -> some Gesture {
        updating(session) { value, drag, _ in
            store.updateDrag(&drag, startingAt: origin(value)) { update(value, $0) }
        }
    }
}

struct FilmPreviewView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    @State private var viewport = PreviewViewport()
    @State private var castReading: CastReading?
    @GestureState private var maskDrag: JNLStudio.DragSession<RadialMask>?
    @GestureState private var panStart: CGSize?
    @GestureState private var zoomStart: (scale: CGFloat, offset: CGSize)?

    private func menuCommand(_ command: StudioCommand) -> some View {
        Button(store.title(for: command)) { store.perform(command) }
            .disabled(!store.canPerform(command))
    }

    private var renamedFolderRollID: UUID? {
        store.selectedAsset.flatMap { asset in
            store.rolls.first(where: { $0.assets.contains(where: { $0.id == asset.id }) })?.id
        }
    }

    private var renamedFolderCandidates: [(RenamedFolderCandidate, RenamedFolderRollMatch)] {
        guard let rollID = renamedFolderRollID, let offer = store.renamedFolderOffer else { return [] }
        return offer.candidates.compactMap { candidate in
            candidate.matches.first(where: { $0.rollID == rollID }).map { (candidate, $0) }
        }
        .enumerated()
        // The likely folders first, otherwise as they were found.
        .sorted { a, b in
            let likely = (a.element.0.likelyRollIDs.contains(rollID), b.element.0.likelyRollIDs.contains(rollID))
            return likely.0 == likely.1 ? a.offset < b.offset : likely.0
        }
        .map(\.element)
    }

    private func renamedFolderAlsoFits(_ candidate: RenamedFolderCandidate, rollID: UUID) -> Int {
        candidate.matches.count { $0.rollID != rollID && $0.isFull }
    }

    var body: some View {
        ZStack {
            AppTheme.canvas

            if store.testStrip != nil {
                TestStripStage()
            } else if store.isComparing, store.previewImage != nil {
                ComparisonStage()
            } else {
                previewContent
            }

            VStack(spacing: 0) {
                previewHeader
                if let step = store.previewMissingStep {
                    let name = step.prefix { $0 != "（" }
                    Label("预览未应用\(name)", systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                        .allowsHitTesting(false)
                }
                if viewport.zoomScale > 1, !store.isComparing, store.testStrip == nil, let image = store.stagePicture {
                    GeometryReader { proxy in
                        navigator(image, available: proxy.size)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.vertical, 10)
                } else {
                    Spacer()
                }
                if store.testStrip != nil {
                    TestStripBar()
                } else if store.stagePicture != nil, !store.isComparing {
                    previewControls
                }
            }
            .padding(14)

            if let preset = store.shownPresetPreview, let name = store.developmentPreset(withID: preset.presetID)?.name {
                Text(L10n.catalogueTitle("windows.preset.previewing", fallback: "预设预览") + " · " + name)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 52)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }

            if store.showsPrinterKeys {
                PrinterKeysLegend()
                    .padding(.top, 52)
                    .padding(.leading, 14)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .transition(.opacity)
            }
            if let text = store.speedEditText {
                SpeedEditReadout(title: text.title, value: text.value, count: store.speedEditCount)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: store.showsPrinterKeys)
        .animation(.easeOut(duration: 0.18), value: store.speedEditReadout)
        .clipped()
        .onChange(of: store.isEditingFilmAperture) { _, isEditing in
            if isEditing { resetViewport() }
        }
        .onChange(of: store.spatialEditingMode) { _, mode in
            // Dust is hunted and grey is picked zoomed in; keep the zoom.
            if ![.none, .healSpots, .neutralWhiteBalance, .greyPair, .fade].contains(mode) { resetViewport() }
        }
        .task(id: DetailRequest(
            viewport: viewport, displayScale: displayScale,
            preview: store.previewImage.map(ObjectIdentifier.init),
            enabled: store.canRequestDetail && !store.isComparing && store.lightbox == nil && store.testStrip == nil
        )) {
            guard store.canRequestDetail, !store.isComparing, store.lightbox == nil, store.testStrip == nil, let target = viewport.detailTarget(for: zoom) else {
                store.clearDetailPreview()
                return
            }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            store.requestDetailPreview(targetLongEdge: target, visibleRect: viewport.visibleRect)
        }
        .onChange(of: zoom) { _, current in
            // Browsing keeps the zoom and the place, so sharpness can be
            // compared from frame to frame. The size of the next one is not
            // known at once.
            guard current.nativePixels > 0 else { return }
            if viewport.isActualPixels {
                viewport.zoomToActualPixels(current)
            } else {
                setZoom(viewport.zoomScale)
            }
        }
        .onChange(of: store.actualPixelsRequest) { _, _ in
            if !store.isComparing { zoomToActualPixels() }
        }
        .onChange(of: store.zoomToggleRequest) { _, _ in
            guard !store.isComparing else { return }
            toggleZoom()
        }
        .onExitCommand {
            if store.testStrip != nil {
                store.cancelTestStrip()
            } else if store.spatialEditingMode == .crop {
                store.cancelCropEditing()
            } else if store.spatialEditingMode == .greyPair {
                store.discardGreyPair()
            } else if store.spatialEditingMode == .fade {
                store.discardFade()
            } else if store.isSpatialEditing {
                store.finishSpatialEditing()
            } else if store.isEditingFilmAperture {
                store.finishManualApertureEditing()
            } else if store.showsPrinterKeys {
                store.endPrinterKeys()
            } else if store.isComparing {
                store.endComparison()
            }
        }
    }

    @ViewBuilder
    // jnl-feature: preview.select
    // jnl-feature: preview.degraded
    private var previewContent: some View {
        @Bindable var store = store
        // jnl-feature: preview.ahead
        // A photo rendered ahead stands in until its preview is there. Its
        // details and measurements are still those of the photo before.
        let isAhead = store.pictureInAdvance != nil
        if let image = store.stagePicture {
            GeometryReader { proxy in
                let horizontalPadding = max(14, proxy.size.width * 0.035)
                // Edges and corners must not lie under the floating bars,
                // where no hand reaches them.
                let hasEdges = store.isEditingFilmAperture || [.crop, .colorChecker].contains(store.spatialEditingMode)
                let verticalPadding = max(hasEdges ? 60 : 20, proxy.size.height * 0.08)
                let availableSize = CGSize(
                    width: max(1, proxy.size.width - horizontalPadding * 2),
                    height: max(1, proxy.size.height - verticalPadding * 2)
                )
                // The film of the roll lies around the picture, which keeps
                // the middle of the stage and all of its coordinates.
                let edge = isAhead ? nil : store.stageFilmEdge
                let reach = edge?.reach ?? (x: 1, y: 1)
                let fittedSize = aspectFit(image.size, inside: CGSize(
                    width: availableSize.width / reach.x, height: availableSize.height / reach.y
                ))
                // The whole stage takes the hand, also beside the photo.
                let stage = CGRect(
                    x: (fittedSize.width - proxy.size.width) / 2, y: (fittedSize.height - proxy.size.height) / 2,
                    width: proxy.size.width, height: proxy.size.height
                )

                ZStack {
                    Color.black.opacity(0.36)

                    ZStack {
                        ZStack {
                            Image(nsImage: ((isAhead ? nil : store.detailPreviewImage) ?? image).nsImage)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: fittedSize.width, height: fittedSize.height)

                            if store.showsDustView, !isAhead {
                                DustOverlayImage(image: store.detailPreviewImage ?? image, sensitivity: store.dustDetectionSensitivity)
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                            }
                            if store.isCastViewOn && !store.showsDustView {
                                CastOverlayImage(image: (isAhead ? nil : store.detailPreviewImage) ?? image) { castReading = $0 }
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                            }
                            if !isAhead, let region = store.detailRegion {
                                let rect = region.rect
                                Image(decorative: region.image.cgImage, scale: 1)
                                    .resizable()
                                    .interpolation(.high)
                                    .overlay {
                                        if store.showsDustView {
                                            DustOverlayImage(image: region.image, sensitivity: store.dustDetectionSensitivity)
                                        } else if store.isCastViewOn {
                                            CastOverlayImage(image: region.image)
                                        }
                                    }
                                    .frame(width: rect.width * fittedSize.width, height: rect.height * fittedSize.height)
                                    .offset(
                                        x: (rect.midX - 0.5) * fittedSize.width,
                                        y: (rect.midY - 0.5) * fittedSize.height
                                    )
                                    .allowsHitTesting(false)
                            }

                            if store.showsClippingOverlay && !store.showsDustView {
                                ClippingOverlayImage(image: (isAhead ? nil : store.detailPreviewImage) ?? image)
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                            }
                            if store.showsDensitometer, !isAhead { DensitometerTint() }
                        }
                        // Beside a tilted scan there is no photo.
                        .clipShape(ScanShape(corners: isAhead ? nil : store.scanOutline))
                        .background {
                            if let edge { FilmEdgeCanvas(mount: edge, tone: store.selectedAsset?.adjustments.borderTone, picture: fittedSize) }
                        }

                        if let preset = store.shownPresetPreview {
                            Image(nsImage: preset.image.nsImage)
                                .resizable()
                                .interpolation(.high)
                                .overlay { if store.isCastViewOn { CastOverlayImage(image: preset.image) } }
                                .aspectRatio(contentMode: .fit)
                                .frame(width: fittedSize.width, height: fittedSize.height)
                                .background(AppTheme.canvas)
                                .allowsHitTesting(false)
                        }

                        if !isAhead, let guide = store.analysisGuideRect {
                            // Straightening and keystone push the frame edge
                            // past the crop; keep the guide on the photo.
                            // Editing waits for the whole, upright scan.
                            if store.isEditingFilmAperture {
                                if store.renderedPreviewGeometry.order == .wholeScan {
                                    ApertureOverlay(guide: guide, canvas: fittedSize, zoom: viewport.zoomScale)
                                }
                            } else if store.previewCoordinateMapper.hasKeystone {
                                keystoneGuide(guide, canvas: fittedSize)
                                    .clipped()
                            } else {
                                analysisGuide(guide, canvas: fittedSize)
                                    .frame(width: fittedSize.width, height: fittedSize.height)
                                    .clipped()
                            }
                        }

                        // Tools draw on, and take their coordinates from, the
                        // selected photo's own preview; right after a
                        // selection change the previous photo is still shown.
                        if store.previewShowsSelectedPhoto {
                            if store.spatialEditingMode == .colorChecker {
                                ColorCheckerOverlay(canvas: fittedSize, corners: $store.colorCheckerCorners)
                            }

                            if let session = store.greyPair {
                                GreyPairOverlay(session: session, canvas: fittedSize, zoom: viewport.zoomScale)
                            }

                            if store.spatialEditingMode == .straightenLine {
                                StraightenLineOverlay(canvas: fittedSize) { dx, dy in
                                    store.applyStraightenLine(dx: dx, dy: dy)
                                }
                            }

                            if store.spatialEditingMode == .healSpots {
                                HealSpotOverlay(canvas: fittedSize, zoom: viewport.zoomScale)
                            }

                            if store.spatialEditingMode == .crop, store.renderedPreviewGeometry.isCropFrame {
                                if let corners = store.perspectiveCorners {
                                    PerspectiveGuide(corners: corners, canvas: fittedSize)
                                } else {
                                    CropOverlay(canvas: fittedSize, stage: stage)
                                }
                            }

                            if let adjustment = store.selectedLocalAdjustment,
                               store.spatialEditingMode == .radialMask {
                                if store.showsMaskOverlay {
                                    MaskTint(entry: adjustment)
                                        .frame(width: fittedSize.width, height: fittedSize.height)
                                }
                                if let part = store.selectedPart {
                                    if part.kind == .linear {
                                        GradientGuide(part: part, canvas: fittedSize)
                                    } else if part.kind == .radial {
                                        radialMaskGuide(adjustment, shape: part.shape, canvas: fittedSize)
                                    }
                                }
                            }
                        }

                        if let correction = store.selectedAsset?.adjustments.neutralWhiteBalance,
                           correction.isAutomatic != true,
                           store.previewShowsSelectedPhoto,
                           !store.isEditingFilmAperture,
                           store.spatialEditingMode != .radialMask,
                           store.spatialEditingMode != .healSpots,
                           store.spatialEditingMode != .crop {
                            whiteBalanceMarker(correction.point, canvas: fittedSize)
                        }

                        // Samples are often taken on the film edge, right
                        // where the handles of the frame are.
                        if let asset = store.selectedAsset,
                           store.previewShowsSelectedPhoto,
                           !store.isEditingFilmAperture,
                           store.spatialEditingMode != .radialMask,
                           store.spatialEditingMode != .healSpots,
                           store.spatialEditingMode != .crop,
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
                        .allowsHitTesting(!store.isHandHeld)
                        .frame(width: fittedSize.width, height: fittedSize.height)
                        .scaleEffect(viewport.zoomScale)
                        .offset(viewport.panOffset)
                        .contentShape(Path(stage))
                        .gesture(magnifyGesture)
                        .simultaneousGesture(panGesture)
                        .onTapGesture { location in
                            guard !store.isHandHeld else { return }
                            // The photo is drawn zoomed and moved inside this frame.
                            let point = viewport.photoPoint(location)
                            guard CGRect(origin: .zero, size: fittedSize).contains(point) else { return }
                            store.handlePreviewTap(point, canvas: fittedSize)
                        }
                        .gesture(SpatialTapGesture(count: 2).onEnded { value in
                            if !store.isSpatialEditing, !store.isDensitometerReady { toggleZoom(at: value.location) }
                        })
                        .pointerStyle(store.isHandHeld ? .grabIdle : store.isDensitometerReady ? .rectSelection : nil)
                        // jnl-feature: preview.menu
                        .contextMenu {
                            // The tools have the photo to themselves.
                            if !store.isSpatialEditing, !store.isEditingFilmAperture, !store.showsDensitometer {
                                menuCommand(.copyPhotos)
                                menuCommand(.copy)
                                menuCommand(.paste)
                                if let asset = store.selectedAsset { FilmEdgeSourceButton(asset: asset) }
                                Divider()
                                menuCommand(.exportSelection)
                                menuCommand(.reveal)
                            }
                        }

                    if let channel = store.curveTool, !store.isHandHeld, !store.isSpatialEditing,
                       !store.isEditingFilmAperture, !store.isShowingOriginal, !store.showsDensitometer {
                        CurveTargetOverlay(viewport: viewport, stage: stage, channel: channel)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .id(channel)
                    }
                    if store.isDensitometerReady {
                        DensitometerOverlay(viewport: viewport, stage: stage)
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .allowsHitTesting(!store.isHandHeld)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onContinuousHover { phase in
                    guard store.showsDensitometer else { return }
                    guard case .active(let location) = phase, !store.isHandHeld else { return store.moveDensitometer(to: nil) }
                    let point = viewport.photoPoint(CGPoint(x: location.x + stage.minX, y: location.y + stage.minY))
                    store.moveDensitometer(to: NormalizedPoint(
                        x: Double(point.x / max(1, fittedSize.width)), y: Double(point.y / max(1, fittedSize.height))
                    ))
                }
                .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                .shadow(color: .black.opacity(0.48), radius: 18, y: 7)
                .onChange(of: fittedSize, initial: true) { _, size in
                    viewport.fittedSize = size
                    viewport.panOffset = viewport.clampedPan(viewport.panOffset)
                }
                .onChange(of: proxy.size, initial: true) { _, size in
                    viewport.containerSize = size
                }
            }
            .background(PreviewScrollMonitor(handler: handleScroll))
            .background(SpeedEditPointer(store: store))
        // jnl-feature: preview.offline
        } else if let asset = store.selectedAsset, store.isSourceMissing(asset) {
            ContentUnavailableView {
                Label("原片已离线", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                if let offer = store.renamedFolderOffer {
                    let selectedOffline = renamedFolderRollID.map { offer.offlineRollIDs.contains($0) } ?? offer.offlineVolume
                    if selectedOffline {
                        Text(L10n.catalogueTitle("windows.preview.offlineVolume", fallback: "存放原片的磁盘未连接。连接后才能查找原片。"))
                    } else if offer.searchIncomplete {
                        Text(L10n.catalogueTitle("windows.preview.renamedFolderIncomplete", fallback: "附近查找尚未完成，暂不确定文件夹。"))
                    } else if renamedFolderCandidates.isEmpty {
                        Text("原片文件夹可能被移动或外置硬盘尚未连接。")
                    } else if let candidate = renamedFolderCandidates.first(where: { $0.1.isFull })?.0 {
                        let name = URL(fileURLWithPath: candidate.folder).lastPathComponent
                        Text(String(format: L10n.catalogueTitle("windows.preview.renamedFolder", fallback: "这个文件夹似乎改名为 %@。"), name))
                    } else {
                        Text(L10n.catalogueTitle("windows.preview.renamedFolderPartial", fallback: "附近找到了一部分原片，但还不完整。"))
                    }
                } else {
                    Text("原片文件夹可能被移动或外置硬盘尚未连接。")
                }
            } actions: {
                // jnl-feature: library.renamed-folder-relink
                if let offer = store.renamedFolderOffer,
                   !offer.searchIncomplete,
                   let rollID = renamedFolderRollID {
                    let complete = renamedFolderCandidates.filter { $0.1.isFull }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(complete.enumerated()), id: \.offset) { _, pair in
                            let candidate = pair.0
                            let name = URL(fileURLWithPath: candidate.folder).lastPathComponent
                            let alsoFits = renamedFolderAlsoFits(candidate, rollID: rollID)
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(name).lineLimit(1)
                                    if candidate.likelyRollIDs.contains(rollID) {
                                        Text(L10n.catalogueTitle("windows.preview.likely", fallback: "可能是"))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer(minLength: 4)
                                Button(L10n.catalogueTitle("windows.preview.relink", fallback: "重新关联")) {
                                    Task { await store.relinkRoll(rollID, to: URL(fileURLWithPath: candidate.folder, isDirectory: true)) }
                                }
                                .buttonStyle(.glassProminent)
                                if alsoFits > 0 {
                                    Text(String(format: L10n.catalogueTitle("windows.preview.relinkAlso", fallback: "也适用于其他 %@ 卷"), String(alsoFits)))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        if offer.relinkAllRollIDs.count > 1 && complete.count == 1 {
                            Button(String(format: L10n.catalogueTitle("windows.preview.relinkAll", fallback: "重新关联全部 %@ 卷"), String(offer.relinkAllRollIDs.count))) {
                                let grouped = Dictionary(grouping: offer.relinkAll, by: \.rollID)
                                guard grouped.values.allSatisfy({ $0.count == 1 }) else { return }
                                let targets = grouped.compactMapValues { $0.first.map { URL(fileURLWithPath: $0.folder, isDirectory: true) } }
                                Task { await store.relinkRolls(to: targets) }
                            }
                            .buttonStyle(.glassProminent)
                        }
                    }
                }
                Button("重新定位胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
                .buttonStyle(.glassProminent)
            }
        } else if store.selectedAsset == nil {
            // jnl-feature: preview.welcome
            if store.activeRolls.isEmpty, store.selectedSection != .trash {
                ContentUnavailableView {
                    Label("导入一卷翻拍底片", systemImage: "film.stack")
                } description: {
                    Text("支持 NEF、CR3、ARW、DNG 等相机 RAW 以及 TIFF、JPEG、PNG、HEIC。可直接把文件夹拖进窗口。")
                } actions: {
                    HStack(spacing: 10) {
                        Button("导入胶片…") { store.importWithPanel() }
                            .buttonStyle(.glassProminent)
                            .disabled(store.isImporting)
                        Button(L10n.catalogueTitle("tether.copyingGuide", fallback: "查看完整翻拍要点")) { store.openGuide("copying") }
                            .buttonStyle(.link)
                    }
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

    // jnl-feature: canvas.sample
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

    // jnl-feature: canvas.mask
    private func radialMaskGuide(
        _ adjustment: RadialLocalAdjustment, shape: RadialMask,
        canvas: CGSize
    ) -> some View {
        let mapper = store.previewCoordinateMapper
        let displayCenter = mapper.displayPoint(forSourcePoint: shape.center)
        let displayRadii = mapper.displayRadii(
            forSourceRadii: NormalizedPoint(
                x: shape.radiusX,
                y: shape.radiusY
            ),
            at: shape.center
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
                    .modifier(CanvasKeyboardFocus(handle: .mask, point: displayCenter))
                    .position(x: width / 2, y: height / 2)
                Circle()
                    .fill(.white)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(AppTheme.accent, lineWidth: 2))
                    .shadow(color: .black.opacity(0.55), radius: 2)
                    .modifier(CanvasKeyboardFocus(handle: .radius, point: displayRadii))
                    .position(x: width, y: height)
            }
            .frame(width: width, height: height)
            .rotationEffect(.radians(mapper.straightenRadians))
            .position(x: canvas.width * displayCenter.x, y: canvas.height * displayCenter.y)
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Rectangle())
        .gesture(radialMaskDragGesture(shape, canvas: canvas))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(adjustment.name)径向蒙版")
        .accessibilityValue("中心横向 \(Int(shape.center.x * 100))%，纵向 \(Int(shape.center.y * 100))%")
        .help("拖动移动蒙版；右侧滑杆可精确调整中心、大小和羽化")
    }

    // jnl-feature: canvas.radius
    private func radialMaskDragGesture(
        _ shape: RadialMask,
        canvas: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .editing($maskDrag, in: store, startingAt: { _ in shape }) { value, start in
                store.dragLocalMask(
                    start, startLocation: value.startLocation, location: value.location,
                    translation: value.translation, canvas: canvas
                )
            }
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
            Text(store.analysisGuideLabel)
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
            Rectangle()
                .strokeBorder(
                    AppTheme.accent.opacity(0.95),
                    style: StrokeStyle(lineWidth: 1.5, dash: [7, 4])
                )
            Text(store.analysisGuideLabel)
                .font(.system(size: 9, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(height: 19)
                .background(AppTheme.accent.opacity(0.86), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .padding(6)
        }
        .frame(width: width, height: height)
        .rotationEffect(.radians(mapper.straightenRadians))
        .position(x: centerX, y: centerY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func aspectFit(_ source: CGSize, inside bounds: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return bounds }
        let scale = min(bounds.width / source.width, bounds.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }

    // jnl-feature: preview.navigator
    private func navigator(_ image: StudioImage, available: CGSize) -> some View {
        let size = aspectFit(image.size, inside: CGSize(
            width: max(1, min(156, available.width * 0.32)), height: max(1, min(112, available.height - 10))
        ))
        let rect = viewport.visibleRect
        return Image(nsImage: image.nsImage)
            .resizable()
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topLeading) {
                Rectangle().strokeBorder(.white, lineWidth: 1.5)
                    .shadow(color: .black, radius: 1)
                    .frame(width: rect.width * size.width, height: rect.height * size.height)
                    .offset(x: rect.minX * size.width, y: rect.minY * size.height)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                viewport.navigate(to: CGPoint(x: value.location.x / size.width, y: value.location.y / size.height))
            })
            .padding(5)
            .glassEffect(.regular, in: .rect(cornerRadius: 9))
            .help(L10n.catalogueTitle("windows.preview.navigator", fallback: "拖动查看照片局部"))
    }


    private var previewHeader: some View {
        HStack(alignment: .top, spacing: 8) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    // The fade bar needs the room.
                    if let asset = store.selectedAsset, !store.isComparing, store.spatialEditingMode != .fade {
                        Label(
                            // jnl-feature: preview.compare
                            store.isShowingOriginal ? L10n.text("未调整原片") : (asset.isSlide == true ? asset.positiveTitle : asset.isConverted ? L10n.text("JNL 正片") : L10n.text("原始负片")),
                            systemImage: store.isShowingOriginal ? "eye" : (asset.isDeveloped ? "sparkles" : "film")
                        )
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(store.isShowingOriginal ? .orange : AppTheme.label)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .glassEffect(.regular, in: .capsule)
                    }

                    if store.isCastViewOn {
                        CastBadge(reading: store.testStrip == nil ? castReading : nil)
                    }

                    if store.spatialEditingMode == .fade {
                        ViewThatFits(in: .horizontal) {
                            fadeBar(showsTitle: true)
                            fadeBar(showsTitle: false)
                        }
                    } else if store.spatialEditingMode != .none || store.isEditingFilmAperture {
                        HStack(spacing: 8) {
                            // jnl-feature: canvas.grey-summary
                            Label(store.spatialEditingTitle, systemImage: "scope")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(AppTheme.accent)
                                .lineLimit(1)
                                .fixedSize()
                            if store.spatialEditingMode == .colorChecker {
                                colorCheckerControls
                            } else if store.spatialEditingMode == .crop {
                                cropControls
                            } else if store.spatialEditingMode == .greyPair {
                                greyPairControls
                            } else {
                                Button(
                                    store.isEditingFilmAperture
                                        || store.spatialEditingMode == .radialMask
                                        || store.spatialEditingMode == .healSpots
                                        ? "完成" : "取消"
                                ) {
                                    if store.isEditingFilmAperture {
                                        store.finishManualApertureEditing()
                                    } else {
                                        store.finishSpatialEditing()
                                    }
                                }
                                .buttonStyle(.glassProminent)
                                .textControlSize(.small)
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

            // jnl-feature: batch.progress
            // jnl-feature: batch.failed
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
                        .textControlSize(.small)
                        .disabled(store.batchState.isCancelling)
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // jnl-feature: shell.import-progress
            // jnl-feature: shell.import.words-guide
            if let progress = store.importProgress, !store.isBatchRunning {
                HStack(spacing: 8) {
                    ProgressView(value: progress.fractionCompleted)
                        .progressViewStyle(.linear)
                        .frame(width: 90)
                    VStack(alignment: .leading, spacing: 0) {
                        if progress.total != nil, let activity = progress.activity {
                            Text(safetyText(activity, "正在拷入并核对")).font(.caption2)
                        }
                        Text(progress.total.map { "\(progress.completed) / \($0)" }
                            ?? safetyText(progress.activity ?? "import.searching", "正在查找照片…"))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                        if !progress.filename.isEmpty {
                            Text(progress.filename)
                                .font(.system(size: 9.5))
                                .foregroundStyle(AppTheme.secondaryLabel)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        // jnl-feature: shell.import-package
                        if progress.activity?.hasPrefix("package.") != true {
                            Text(L10n.catalogueTitle("import.guide", fallback: "从 Lightroom 或 Negative Lab 导出 XMP 后，和原片放在同一文件夹；JNL 只读取，不改原片。"))
                                .font(.system(size: 8.5))
                                .foregroundStyle(AppTheme.tertiaryLabel)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: 150, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    // jnl-feature: shell.cancel-import
                    Button("取消") { store.perform(.cancelImport) }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .disabled(!store.canPerform(.cancelImport))
                        .accessibilityLabel(store.title(for: .cancelImport))
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .accessibilityElement(children: .contain)
                .accessibilityLabel(progress.activity.map { safetyText($0, "正在处理文件") } ?? L10n.catalogueTitle("windows.importing", fallback: "正在导入底片…"))
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // jnl-feature: share.progress
            if let progress = store.sharePreparation, !store.isBatchRunning, store.importProgress == nil {
                HStack(spacing: 8) {
                    ProgressView(value: Double(progress.completed), total: Double(max(1, progress.total)))
                        .progressViewStyle(.linear)
                        .frame(width: 90)
                    // jnl-feature: stitch.progress
                    Text(progress.exposureBracket.map {
                        L10n.catalogueTitle("windows.bracket.progress", fallback: "正在合成 %@ 张包围曝光").replacingOccurrences(of: "%@", with: "\($0)")
                            + "  \(progress.completed)%"
                    } ?? progress.threeLight.map {
                        L10n.catalogueTitle("windows.rgb.progress", fallback: "正在合成 %@ 组 RGB 底片").replacingOccurrences(of: "%@", with: "\($0)")
                            + "  \(progress.completed)%"
                    } ?? progress.stitching.map {
                        L10n.catalogueTitle("windows.stitch.progress", fallback: "正在拼接 %@ 张").replacingOccurrences(of: "%@", with: "\($0)")
                            + "  \(progress.completed)%"
                    } ?? L10n.catalogueTitle("windows.share.preparing", fallback: "正在准备照片") + "  \(progress.completed) / \(progress.total)")
                        .font(.system(size: 10.5, weight: .semibold))
                        .monospacedDigit()
                    // jnl-feature: share.cancel
                    Button("取消") { store.perform(.cancelShare) }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .accessibilityLabel(store.title(for: .cancelShare))
                }
                .padding(.horizontal, 10)
                .frame(height: 36)
                .glassEffect(.regular, in: .capsule)
                .accessibilityElement(children: .contain)
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            // While a tool is active its chip already carries the instruction.
            if store.spatialEditingMode == .none && !store.isEditingFilmAperture {
                statusChip
            }
        }
        .animation(.snappy(duration: 0.2), value: store.isBatchRunning)
        .animation(.snappy(duration: 0.2), value: store.importProgress != nil)
        .animation(.snappy(duration: 0.2), value: store.sharePreparation != nil)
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
        .textControlSize(.small)
        .help("色卡横放或倒置时，把四个角的对应关系转 90°")
        .accessibilityLabel("旋转色卡方向")
        Button("取消") { store.finishSpatialEditing() }
            .buttonStyle(.glass)
            .textControlSize(.small)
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
        .textControlSize(.small)
        .keyboardShortcut(.defaultAction)
        .disabled(store.isCalibratingColorChecker)
    }

    @ViewBuilder
    // jnl-feature: canvas.dimensions
    private var cropControls: some View {
        // jnl-feature: canvas.perspective
        Button { store.togglePerspective() } label: {
            Image(systemName: "viewfinder.rectangular")
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .help(L10n.catalogueTitle("windows.canvas.perspective", fallback: "四角裁剪"))
        .accessibilityLabel(L10n.catalogueTitle("windows.canvas.perspective", fallback: "四角裁剪"))
        if store.perspectiveCorners == nil {
            ordinaryCropControls
        } else {
            Text(L10n.catalogueTitle("windows.crop.corners", fallback: "拖动四角对准矩形"))
                .font(.caption)
        }
        // jnl-feature: canvas.cancel
        Button("取消") { store.cancelCropEditing() }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .help(store.title(for: .cancelCrop) + "（Esc）")
        Button("完成") { store.perform(.finishEditing) }
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .keyboardShortcut(.defaultAction)
    }

    /// In a narrow window only the symbol stands for the title, so that the
    /// buttons keep their names.
    private func fadeBar(showsTitle: Bool) -> some View {
        HStack(spacing: 8) {
            Group {
                if showsTitle {
                    Label(store.spatialEditingTitle, systemImage: "scope").lineLimit(1).fixedSize()
                } else {
                    Label(store.spatialEditingTitle, systemImage: "scope").labelStyle(.iconOnly).help(store.spatialEditingTitle)
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(AppTheme.accent)
            fadeControls
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(height: 30)
        .glassEffect(.regular.tint(AppTheme.accent.opacity(0.10)), in: .capsule)
    }

    @ViewBuilder
    private var fadeControls: some View {
        // jnl-feature: canvas.fade-summary
        if let session = store.fade {
            if session.isBusy { ProgressView().controlSize(.mini) }
            if session.phase == .ready, !session.isBusy {
                // jnl-feature: canvas.fade-strength
                let title = L10n.catalogueTitle("windows.canvas.fade-strength", fallback: "强度")
                Slider(value: Binding(get: { session.strength }, set: { store.setFadeStrength($0) }), in: 0...1)
                    .controlSize(.mini)
                    .frame(width: 110)
                    .accessibilityLabel(title)
                    .accessibilityValue(session.strength.formatted(.percent.precision(.fractionLength(0))))
                    .help(title)
                Text(session.strength.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 11).monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
            }
            // jnl-feature: canvas.fade-group
            if !store.fadeGroup.isEmpty, store.fadeTargets.isEmpty {
                Button(store.selectedAssets.count > 1
                    ? L10n.catalogueTitle("fade.group.selection", fallback: "按所选照片估算")
                    : L10n.catalogueTitle("windows.canvas.fade-group", fallback: "按整卷估算")) { store.estimateFadeOfGroup() }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(session.isBusy)
                    .help(L10n.catalogueTitle("fade.group.help", fallback: "取多张照片的中间值，适合一起保存、褪色相同的照片"))
            }
            // jnl-feature: canvas.fade-apply
            if !store.fadeTargets.isEmpty {
                Button(StudioMessage("fade.apply", "应用到 %@ 张", store.fadeTargets.count).text) { store.applyFadeToGroup() }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
            }
        }
        // jnl-feature: canvas.fade-discard
        Button("取消") { store.discardFade() }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .help(L10n.catalogueTitle("windows.canvas.fade-discard", fallback: "放弃还原褪色") + "（Esc）")
        Button("完成") { store.perform(.finishEditing) }
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .keyboardShortcut(.defaultAction)
    }

    @ViewBuilder
    private var greyPairControls: some View {
        // jnl-feature: canvas.grey-apply
        if !store.greyPairTargets.isEmpty {
            Button(L10n.catalogueTitle("windows.canvas.grey-apply", fallback: "应用到所选照片")) { store.applyGreyPairToSelection() }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .help(L10n.catalogueTitle("grey.applyHelp", fallback: "把同样的红、绿、蓝曲线写到其他所选照片，适合同一光线下拍的照片"))
        }
        // jnl-feature: canvas.grey-discard
        Button("取消") { store.discardGreyPair() }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .help(L10n.catalogueTitle("windows.canvas.grey-discard", fallback: "放弃两点校灰") + "（Esc）")
        Button("完成") { store.perform(.finishEditing) }
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .keyboardShortcut(.defaultAction)
    }

    @ViewBuilder
    private var ordinaryCropControls: some View {
        Menu {
            ForEach([true, false], id: \.self) { film in
                Section(film ? L10n.catalogueTitle("windows.crop.film", fallback: "底片画幅")
                             : L10n.catalogueTitle("windows.crop.paper", fallback: "相纸与屏幕")) {
                    ForEach(film ? store.filmRatios : StudioOptions.paperRatios) { preset in
                        let title = store.title(for: .cropRatio(preset))
                        Button {
                            store.perform(.cropRatio(preset))
                        } label: {
                            if store.selectedAsset?.adjustments.crop?.preset == preset {
                                Label(title, systemImage: "checkmark")
                            } else {
                                Text(title)
                            }
                        }
                    }
                }
            }
        } label: {
            Text(store.selectedAsset?.adjustments.crop?.preset.title ?? CropAspectPreset.free.title)
                .font(.system(size: 11, weight: .semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .textControlSize(.small)
        .fixedSize()
        .help("裁剪比例")
        Button {
            store.toggleCropOrientation()
        } label: {
            Image(systemName: store.selectedAsset?.adjustments.crop?.orientation == .portrait
                ? "rectangle.portrait"
                : "rectangle")
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .disabled(!store.cropSupportsOrientation)
        .help("切换横向 / 竖向（X）")
        .accessibilityLabel("切换裁剪方向")
        // jnl-feature: canvas.guide
        Menu {
            ForEach(CropGuide.allCases, id: \.self) { guide in
                Button {
                    store.perform(.cropGuide(guide))
                } label: {
                    if store.cropGuide == guide { Label(guide.title, systemImage: "checkmark") } else { Text(guide.title) }
                }
            }
        } label: {
            Image(systemName: "grid")
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
        .textControlSize(.small)
        .fixedSize()
        .help(StudioMenu.Family.guide.title + "（O）")
        .accessibilityLabel(StudioMenu.Family.guide.title)
        Button("复位") { store.resetCrop() }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .disabled(store.selectedAsset?.adjustments.crop == nil)
    }

    // jnl-feature: preview.status
    private var statusChip: some View {
        HStack(spacing: 7) {
            // jnl-feature: preview.loading
            if store.isRendering || store.isImportingFlatField || store.isAnalyzingFilmStrip {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "checkmark.circle")
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Text(store.isRendering ? L10n.text("显影中…") : store.statusMessage)
                .lineLimit(1)
                .truncationMode(.tail)
            if let notice = store.exportNotice, !store.isRendering {
                // jnl-feature: export.notice
                // jnl-feature: failures.open
                // jnl-feature: shell.convert-import
                Button(notice.title) { store.followExportNotice() }
                    .accessibilityLabel(Text(verbatim: notice == .undo ? store.historyTitle(undo: true) : notice.title))
                    .help(notice == .undo ? store.historyTitle(undo: true) : notice.title)
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                    .pointerStyle(.link)
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(AppTheme.secondaryLabel)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .frame(maxWidth: 300, alignment: .trailing)
        .glassEffect(.regular, in: .capsule)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: store.exportNotice == nil ? .combine : .contain)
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

    private func previewControlRow(showSlider: Bool, showGeometry: Bool, showMarks: Bool) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    // jnl-feature: preview.hud.previous
                    controlButton("chevron.left", help: "上一张（←）") {
                        Task { await store.selectAdjacentAsset(offset: -1) }
                    }
                    .disabled(!store.hasPreviousAsset)
                    // jnl-feature: preview.hud.next
                    controlButton("chevron.right", help: "下一张（→）") {
                        Task { await store.selectAdjacentAsset(offset: 1) }
                    }
                    .disabled(!store.hasNextAsset)
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)
                .disabled(store.previewNavigationLocked)

                if showGeometry {
                    HStack(spacing: 2) {
                        // jnl-feature: preview.hud.rotate-left
                        controlButton("rotate.left", help: "逆时针旋转（⌘[）") {
                            store.rotateSelection(clockwise: false)
                        }
                        // jnl-feature: preview.hud.rotate-right
                        controlButton("rotate.right", help: "顺时针旋转（⌘]）") {
                            store.rotateSelection(clockwise: true)
                        }
                        // jnl-feature: preview.hud.flip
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
                    .disabled(store.previewEditingLocked)

                    HStack(spacing: 2) {
                        controlButton("crop", help: "裁剪（R）") {
                            store.toggleCropEditing()
                        }
                        .disabled(!store.canPerform(.crop))
                        controlButton("bandage", help: "除尘（Q）") {
                            store.toggleHealSpotEditing()
                        }
                        .disabled(!store.canPerform(.heal))
                        // jnl-feature: preview.densitometer
                        controlButton("scope", help: store.title(for: .densitometer) + "（D）") {
                            store.perform(.densitometer)
                        }
                        .disabled(!store.canPerform(.densitometer))
                        .foregroundStyle(store.showsDensitometer ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                        .accessibilityAddTraits(store.showsDensitometer ? .isSelected : [])
                        // jnl-feature: compare.wipe
                        controlButton("square.split.2x1", help: "拉帘对比（Y）") {
                            store.perform(.compareWipe)
                        }
                        .disabled(!store.canPerform(.compareWipe))
                        // jnl-feature: compare.side
                        controlButton("rectangle.split.2x1", help: "并排对比（C）") {
                            store.perform(.compareSideBySide)
                        }
                        .disabled(!store.canPerform(.compareSideBySide))
                        controlButton("rectangle.inset.filled", help: "灯箱看片（F）") {
                            store.perform(.lightbox)
                        }
                        .disabled(!store.canPerform(.lightbox))
                    }
                    .padding(.horizontal, 4)
                    .frame(height: 34)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .disabled(store.previewToolsLocked)
                }

                HStack(spacing: 2) {
                    // jnl-feature: preview.hud.minus
                    controlButton("minus.magnifyingglass", help: "缩小") {
                        setZoom(viewport.zoomScale / 1.3)
                    }
                    .disabled(viewport.zoomScale <= zoom.range.lowerBound)

                    if showSlider {
                        Slider(
                            value: Binding(
                                get: { viewport.zoomScale },
                                set: { setZoom($0) }
                            ),
                            in: zoom.range
                        )
                        .textControlSize(.mini)
                        .frame(width: 84)
                        .accessibilityLabel("缩放")
                        .accessibilityValue(zoomLabel)
                    }

                    // jnl-feature: preview.hud.plus
                    controlButton("plus.magnifyingglass", help: "放大") {
                        setZoom(viewport.zoomScale * 1.3)
                    }
                    .disabled(viewport.zoomScale >= zoom.range.upperBound)

                    Button { toggleZoom() } label: {
                        Text(zoomLabel)
                            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .frame(minWidth: 40)
                            .frame(height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.catalogueTitle("preview.zoomHelp", fallback: "在适合窗口与实际像素之间切换（Z 或双击画面）"))
                    .accessibilityLabel("缩放 \(zoomLabel)")

                    // jnl-feature: preview.hud.zoom
                    Button("1:1", action: zoomToActualPixels)
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .frame(width: 28, height: 26)
                        .help("实际像素（100%，⌥⌘0）")
                        // jnl-feature: preview.hud.rating
                        .accessibilityLabel("实际像素（100%）")
                        .disabled(!store.canPerform(.actualPixels))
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
                            // jnl-feature: preview.hud.favorite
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

    // jnl-feature: preview.hud.label
    private var colorLabelMenu: some View {
        let current = store.selectionColorLabel ?? .none
        return Menu {
            ForEach(StudioOptions.colorLabels) { label in
                Button {
                    store.perform(.label(label))
                } label: {
                    Text(store.title(for: .label(label)))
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

    private var zoom: PreviewZoom {
        PreviewZoom(fittedSize: viewport.fittedSize, displayScale: displayScale, nativeSize: store.detailPixelSize)
    }

    private var zoomLabel: String { viewport.isActualPixels ? "100%" : zoom.label(at: viewport.zoomScale) }

    private func zoomToActualPixels() {
        withAnimation(.snappy(duration: 0.22)) { viewport.zoomToActualPixels(zoom) }
    }

    // jnl-feature: preview.zoom
    private var magnifyGesture: some Gesture {
        MagnifyGesture()
            .updating($zoomStart) { value, start, _ in
                if start == nil { start = (viewport.zoomScale, viewport.panOffset) }
                guard let start else { return }
                viewport.zoom(to: start.scale * value.magnification, within: zoom.range, from: start,
                              at: anchor(value.startLocation))
            }
    }

    // jnl-feature: preview.pan
    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .updating($panStart) { value, start, _ in
                guard viewport.zoomScale > 1, start != nil || store.isHandHeld
                        || (!store.isEditingFilmAperture && !store.isSpatialEditing) else { return }
                if start == nil { start = viewport.panOffset }
                guard let start else { return }
                viewport.panOffset = viewport.clampedPan(CGSize(
                    width: start.width + value.translation.width,
                    height: start.height + value.translation.height
                ))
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
        .help(L10n.text(help))
        .accessibilityLabel(L10n.text(help))
    }

    private func setZoom(_ value: CGFloat, at anchor: CGSize = .zero) {
        viewport.zoom(to: value, within: zoom.range, at: anchor)
    }

    /// From the centre of the frame, where the photo is laid out.
    private func anchor(_ location: CGPoint) -> CGSize {
        CGSize(width: location.x - viewport.fittedSize.width / 2, height: location.y - viewport.fittedSize.height / 2)
    }

    private func toggleZoom(at location: CGPoint? = nil) {
        withAnimation(.snappy(duration: 0.22)) {
            viewport.toggleZoom(zoom, at: location.map(anchor) ?? .zero)
        }
    }

    /// Trackpad two-finger scrolling pans a zoomed photo; ⌘-scroll or a
    /// mouse wheel zooms around the pointer. Unzoomed trackpad scrolling is
    /// left to the system.
    private func handleScroll(_ event: NSEvent, at anchor: CGSize) -> Bool {
        guard store.previewImage != nil,
              // The wheel belongs to the key that is held down.
              store.speedEditHold == nil,
              !store.isEditingFilmAperture,
              store.spatialEditingMode != .radialMask else { return false }
        let commandHeld = event.modifierFlags.contains(.command)
        if commandHeld || !event.hasPreciseScrollingDeltas {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 12
            guard delta != 0 else { return true }
            setZoom(viewport.zoomScale * exp(delta), at: anchor)
            return true
        }
        guard viewport.zoomScale > 1 else { return false }
        viewport.panOffset = viewport.clampedPan(CGSize(
            width: viewport.panOffset.width + event.scrollingDeltaX,
            height: viewport.panOffset.height + event.scrollingDeltaY
        ))
        return true
    }

    private func resetViewport() {
        viewport.reset()
    }
}

// jnl-feature: preview.detail
private struct DetailRequest: Equatable {
    var viewport: PreviewViewport
    var displayScale: CGFloat
    var preview: ObjectIdentifier?
    var enabled: Bool
}

/// Delivers scroll-wheel and trackpad scroll events that land on the preview.
/// SwiftUI has no scroll-wheel modifier on macOS, so a local monitor is
/// scoped to this view's window and bounds; unhandled events pass through.
struct PreviewScrollMonitor: NSViewRepresentable {
    /// Receives where the pointer is, measured from the centre of the view.
    let handler: @MainActor (NSEvent, CGSize) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.handler = handler
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) {
        view.handler = handler
    }

    final class MonitorView: NSView {
        var handler: (@MainActor (NSEvent, CGSize) -> Bool)?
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
                    let down = self.isFlipped ? point.y - self.bounds.midY : self.bounds.midY - point.y
                    return self.handler?(event, CGSize(width: point.x - self.bounds.midX, height: down)) ?? false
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

private struct DustOverlayImage: View {
    let image: StudioImage
    let sensitivity: Double
    @State private var overlay: CGImage?

    private struct Request: Equatable {
        let image: ObjectIdentifier
        let sensitivity: Double
    }

    var body: some View {
        ZStack {
            if let overlay {
                Image(decorative: overlay, scale: 1).resizable().interpolation(.none)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: Request(image: ObjectIdentifier(image), sensitivity: sensitivity)) {
            let source = image.cgImage
            let task = Task.detached(priority: .userInitiated) { [sensitivity] () -> CGImage? in
                guard source.bitsPerPixel == 32, source.bitsPerComponent == 8,
                      source.alphaInfo == .premultipliedLast, let data = source.dataProvider?.data as Data? else { return nil }
                let pixels = data.withUnsafeBytes {
                    DustView.overlay(rgba: $0, width: source.width, height: source.height,
                                     rowBytes: source.bytesPerRow, sensitivity: sensitivity)
                }
                return pixels.isEmpty ? nil : CGImage.overlay(pixels, width: source.width, height: source.height)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { overlay = result }
        }
    }
}

/// Red over blown highlights and blue over blocked shadows of the picture on
/// screen. The scan runs off the main actor; the previous warning stays up
/// until the new one is ready so it does not flicker while a slider moves.
// jnl-feature: preview.clipping
struct ClippingOverlayImage: View {
    let image: StudioImage
    @State private var overlay: CGImage?

    var body: some View {
        ZStack {
            if let overlay {
                Image(decorative: overlay, scale: 1)
                    .resizable()
                    .interpolation(.none)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: ObjectIdentifier(image)) {
            let source = image.cgImage
            let result = await Task.detached(priority: .userInitiated) { source.clippingOverlay()?.image }.value
            guard !Task.isCancelled else { return }
            overlay = result
        }
    }
}

/// Draws a guide line along a horizon or vertical edge; releasing it levels
/// the photo. A fine grid helps judge the result.
// jnl-feature: canvas.line
private struct StraightenLineOverlay: View {
    let canvas: CGSize
    let commit: (Double, Double) -> Void
    @GestureState private var reference: DragGesture.Value?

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

                if let reference {
                    let start = reference.startLocation
                    let end = reference.location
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
                .updating($reference) { value, line, _ in line = value }
                .onEnded { value in
                    commit(
                        Double(value.location.x - value.startLocation.x),
                        Double(value.location.y - value.startLocation.y)
                    )
                }
        )
        .accessibilityLabel("拉直参考线")
        .accessibilityHint("沿地平线或垂直边缘拖动，松开即拉直")
        .help("沿地平线或垂直边缘拖一条线，松开即拉直；按 Esc 取消")
    }
}

/// The scan inside the upright rectangle around it.
private struct ScanShape: Shape {
    let corners: [NormalizedPoint]?

    func path(in rect: CGRect) -> Path {
        guard let corners else { return Path(rect) }
        return Path { path in
            path.addLines(corners.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) })
            path.closeSubpath()
        }
    }
}

/// The film frame with its sides and corners to take hold of, anywhere along
/// their length. The gesture belongs to the photo, which stays put. Measured
/// against the frame, which moves with the pointer, every step would take
/// back the one before and the frame would tremble.
// jnl-feature: canvas.aperture
private struct ApertureOverlay: View {
    @Environment(LibraryStore.self) private var store
    let guide: NormalizedRect
    let canvas: CGSize
    /// The preview's zoom, so the lines and what can be grabbed stay constant on screen.
    let zoom: CGFloat
    @GestureState private var drag: JNLStudio.DragSession<Grip?>?
    @State private var hovered: CropHandle?

    private struct Grip {
        let handle: CropHandle
        let start: NormalizedRect
    }

    var body: some View {
        let rect = CGRect(x: guide.x * canvas.width, y: guide.y * canvas.height,
                          width: guide.width * canvas.width, height: guide.height * canvas.height)
        let unit = 1 / max(zoom, 0.01)
        Canvas { context, _ in
            // Drawn beyond the photo, since a frame may reach its very edge.
            context.translateBy(x: Self.margin, y: Self.margin)
            var shade = ScanShape(corners: store.scanOutline).path(in: CGRect(origin: .zero, size: canvas))
            shade.addRect(rect)
            context.fill(shade, with: .color(.black.opacity(drag?.start == nil ? 0.5 : 0.35)), style: FillStyle(eoFill: true))
            context.stroke(Path(rect), with: .color(.black.opacity(0.35)), lineWidth: 3.2 * unit)
            context.stroke(Path(rect), with: .color(AppTheme.accent), lineWidth: 1.6 * unit)
            let arm = min(16 * unit, rect.width / 4, rect.height / 4)
            var grips = Path()
            for handle in CropHandle.allCases {
                let at = CGPoint(x: rect.minX + rect.width * handle.unitPosition.x, y: rect.minY + rect.height * handle.unitPosition.y)
                if handle.isCorner {
                    let dx = handle.unitPosition.x == 0 ? arm : -arm, dy = handle.unitPosition.y == 0 ? arm : -arm
                    grips.move(to: CGPoint(x: at.x + dx, y: at.y))
                    grips.addLine(to: at)
                    grips.addLine(to: CGPoint(x: at.x, y: at.y + dy))
                } else {
                    let flat = handle == .top || handle == .bottom
                    let bar = min(11 * unit, (flat ? rect.width : rect.height) / 6)
                    grips.move(to: CGPoint(x: at.x - (flat ? bar : 0), y: at.y - (flat ? 0 : bar)))
                    grips.addLine(to: CGPoint(x: at.x + (flat ? bar : 0), y: at.y + (flat ? 0 : bar)))
                }
            }
            context.stroke(grips, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 6 * unit, lineCap: .round, lineJoin: .round))
            context.stroke(grips, with: .color(.white), style: StrokeStyle(lineWidth: 4 * unit, lineCap: .round, lineJoin: .round))
        }
        .frame(width: canvas.width + 2 * Self.margin, height: canvas.height + 2 * Self.margin)
        .allowsHitTesting(false)
        .frame(width: canvas.width, height: canvas.height)
        // jnl-feature: canvas.frame-size
        .overlay {
            OverlayReadout(text: store.apertureSizeLabel)
                .scaleEffect(unit)
                .position(x: rect.midX, y: rect.maxY - 18 * unit)
        }
        // Only the border takes the pointer. The rest of the photo keeps its
        // double click and scrolling.
        .contentShape(Path(rect).strokedPath(StrokeStyle(lineWidth: 32 * unit, lineJoin: .round)))
        .onContinuousHover { phase in
            hovered = if case .active(let location) = phase { handle(at: location) } else { nil }
        }
        .pointerStyle((drag?.start?.handle ?? hovered)?.pointerStyle)
        .gesture(
            DragGesture(minimumDistance: 0)
                .editing($drag, in: store, startingAt: { value in
                    handle(at: value.startLocation).map { Grip(handle: $0, start: guide) }
                }) { value, grip in
                    guard let grip else { return }
                    store.dragAperture(grip.handle, from: grip.start, translation: value.translation, canvas: canvas)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("画幅边界")
        .accessibilityHint("拖动四边或四角调整；也可使用右侧四边滑杆")
    }

    private static let margin: CGFloat = 8

    private func handle(at point: CGPoint) -> CropHandle? {
        store.apertureHandle(at: point, guide: guide, canvas: canvas, zoom: zoom)
    }
}

private extension CropHandle {
    var pointerStyle: PointerStyle {
        switch self {
        case .topLeft: .frameResize(position: .topLeading)
        case .top: .frameResize(position: .top)
        case .topRight: .frameResize(position: .topTrailing)
        case .right: .frameResize(position: .trailing)
        case .bottomRight: .frameResize(position: .bottomTrailing)
        case .bottom: .frameResize(position: .bottom)
        case .bottomLeft: .frameResize(position: .bottomLeading)
        case .left: .frameResize(position: .leading)
        }
    }
}

/// Keep the native focus ring on the visible grip, before its position
/// modifier expands the view to the size of the photo.
private struct CanvasKeyboardFocus: ViewModifier {
    @Environment(LibraryStore.self) private var store
    @FocusState private var focused: Bool
    let handle: CanvasHandle
    let point: NormalizedPoint
    var detail: String = ""

    func body(content: Content) -> some View {
        content
            .focusable(interactions: .edit)
            .focused($focused)
            .onAppear {
                if handle == .move || handle == .perspective(0) || handle == .chart(0) { focused = true }
            }
            .onChange(of: focused) {
                if focused { store.focusedCanvasHandle = handle }
                else if store.focusedCanvasHandle == handle { store.focusedCanvasHandle = nil }
            }
            .onDisappear {
                if store.focusedCanvasHandle == handle { store.focusedCanvasHandle = nil }
            }
            .onKeyPress(.return) {
                guard store.spatialEditingMode == .radialMask else { return .ignored }
                store.finishSpatialEditing()
                return .handled
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(handle.title)
            .accessibilityValue(handle.value(at: point) + (detail.isEmpty ? "" : " · " + detail))
            .accessibilityHint(L10n.catalogueTitle("canvas.handleKeys", fallback: "用方向键微移，按住 Shift 加大步幅。按 Tab 切换到下一个控制点。"))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 1 : -1
                switch handle {
                case .resize(.top), .resize(.bottom): store.nudgeCanvas(handle, dx: 0, dy: step)
                default: store.nudgeCanvas(handle, dx: step, dy: 0)
                }
            }
    }
}

/// The 24-patch grid of a ColorChecker over the preview. Each corner handle
/// sits on a named corner patch; the swatches show the reference colours so
/// the grid is easy to line up with the photographed chart.
// jnl-feature: canvas.chart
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

            // Each handle is identified by the chart patch it sits on.
            ForEach(Array(zip(Self.handles, points).enumerated()), id: \.element.0.0) { index, pair in
                handle(index, at: pair.1)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .coordinateSpace(.named(Self.space))
    }

    private func handle(_ index: Int, at point: CGPoint) -> some View {
        let number = Self.handles[index].0, name = L10n.text(Self.handles[index].1)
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
        .modifier(CanvasKeyboardFocus(handle: .chart(index), point: corners[index]))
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

/// The two places that should be grey. A click on the photo sets them, and
/// each can be dragged. The arrow keys move the last one.
// jnl-feature: canvas.grey-pair
private struct GreyPairOverlay: View {
    @Environment(LibraryStore.self) private var store
    let session: GreyPairSession
    let canvas: CGSize
    let zoom: CGFloat
    private static let space = "greyPairOverlay"

    var body: some View {
        ZStack {
            Color.clear.allowsHitTesting(false)
            ForEach(session.points.indices, id: \.self) { index in marker(index) }
        }
        .frame(width: canvas.width, height: canvas.height)
        .coordinateSpace(.named(Self.space))
    }

    private func marker(_ index: Int) -> some View {
        let mapper = store.previewCoordinateMapper
        let point = mapper.displayPoint(forSourcePoint: session.points[index])
        let isDark = session.darkIndex.map { $0 == index }
        let name = isDark.map {
            $0 ? L10n.catalogueTitle("grey.markDark", fallback: "暗部灰点") : L10n.catalogueTitle("grey.markLight", fallback: "亮部灰点")
        } ?? L10n.catalogueTitle("grey.mark", fallback: "灰点")
        return ZStack {
            Circle().fill(isDark == true ? Color.black.opacity(0.55) : .white.opacity(isDark == false ? 0.55 : 0.15))
            Circle().strokeBorder(session.refusal == nil ? .white : .orange, lineWidth: 2)
            Circle().fill(isDark == false ? .black : .white).frame(width: 3, height: 3)
        }
        .frame(width: 20, height: 20)
        .shadow(color: .black.opacity(0.75), radius: 2)
        .contentShape(Circle().inset(by: -8))
        // The same size on screen at every zoom.
        .scaleEffect(1 / max(zoom, 0.01))
        .position(x: point.x * canvas.width, y: point.y * canvas.height)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space)).onChanged { value in
                let display = NormalizedPoint(x: Double(value.location.x / max(canvas.width, 1)), y: Double(value.location.y / max(canvas.height, 1)))
                store.moveGreyPoint(index, to: mapper.sourcePoint(forDisplayPoint: display.clamped()))
            }
        )
        .help(name)
        .accessibilityElement()
        .accessibilityLabel(name)
        .accessibilityValue(store.greyPairSummary)
    }
}

/// Dust repairs on the preview. Clicking a speck heals it with an
/// automatically chosen source, dragging across empty picture brushes a
/// scratch, dragging a spot moves it (with its source), and dragging the
/// selected spot's source circle chooses the source by hand.
// jnl-feature: canvas.spot
// jnl-feature: heal.ring
private struct HealSpotOverlay: View {
    @Environment(LibraryStore.self) private var store
    let canvas: CGSize
    /// The preview's zoom, so strokes and hit areas stay constant on screen.
    let zoom: CGFloat
    @State private var hover: CGPoint?
    @State private var stroke: [CGPoint] = []
    @GestureState private var drag: JNLStudio.DragSession<HealCanvas.DragKind>?

    var body: some View {
        let geometry = HealCanvas(canvas: canvas, zoom: zoom, mapper: store.previewCoordinateMapper)
        let spots = store.selectedAsset?.adjustments.resolvedHealSpots ?? []
        let shapes = spots.map(geometry.shape)
        let pending = store.pendingHealSpots.map(geometry.shape)
        let selectedID = store.selectedHealSpotID
        let brush = geometry.brushRadius(store.healBrushRadius)
        let unit = geometry.unit

        Canvas { context, _ in
            for shape in shapes where shape.id != selectedID {
                outline(
                    shape.path,
                    radius: shape.radius,
                    in: &context,
                    color: HealSpotOutline(shape.outline).color,
                    width: 1.2 * unit,
                    dash: shape.outline.isDashed ? [3 * unit, 2.5 * unit] : []
                )
            }
            for shape in pending {
                outline(shape.path, radius: shape.radius, in: &context, color: AppTheme.accent, width: 1.4 * unit, dash: [4 * unit, 3 * unit])
            }
            if let selected = shapes.first(where: { $0.id == selectedID }) {
                if let from = selected.source.first, let to = selected.path.first {
                    var link = Path()
                    link.move(to: from)
                    link.addLine(to: to)
                    context.stroke(link, with: .color(.black.opacity(0.5)), lineWidth: 2.6 * unit)
                    context.stroke(link, with: .color(.white.opacity(0.9)), lineWidth: 1 * unit)
                }
                outline(selected.source, radius: selected.radius, in: &context, color: .white, width: 1.3 * unit, dash: [5 * unit, 3 * unit])
                outline(
                    selected.path,
                    radius: selected.radius,
                    in: &context,
                    // jnl-feature: canvas.source
                    color: selected.outline.isDashed ? HealSpotOutline(selected.outline).color : AppTheme.accent,
                    width: 2.2 * unit,
                    dash: selected.outline.isDashed ? [5 * unit, 3 * unit] : []
                )
                if let handle = selected.source.first {
                    // A crosshair, not a dot: a white dot reads as dust.
                    let arm = min(selected.radius * 0.6, 5 * unit)
                    var cross = Path()
                    cross.move(to: CGPoint(x: handle.x - arm, y: handle.y))
                    cross.addLine(to: CGPoint(x: handle.x + arm, y: handle.y))
                    cross.move(to: CGPoint(x: handle.x, y: handle.y - arm))
                    cross.addLine(to: CGPoint(x: handle.x, y: handle.y + arm))
                    context.stroke(cross, with: .color(.black.opacity(0.55)), lineWidth: 2.4 * unit)
                    context.stroke(cross, with: .color(.white), lineWidth: 1 * unit)
                }
            }
            if case .brush? = drag?.start, !stroke.isEmpty {
                var path = Path()
                path.addLines(stroke)
                if stroke.count == 1, let point = stroke.first {
                    path = Path(ellipseIn: CGRect(x: point.x - brush, y: point.y - brush, width: brush * 2, height: brush * 2))
                    context.fill(path, with: .color(AppTheme.accent.opacity(0.28)))
                } else {
                    context.stroke(
                        path,
                        with: .color(AppTheme.accent.opacity(0.32)),
                        style: StrokeStyle(lineWidth: brush * 2, lineCap: .round, lineJoin: .round)
                    )
                }
            }
            if let hover, drag == nil {
                let ring = Path(ellipseIn: CGRect(x: hover.x - brush, y: hover.y - brush, width: brush * 2, height: brush * 2))
                context.stroke(ring, with: .color(.black.opacity(0.55)), lineWidth: 2.4 * unit)
                context.stroke(ring, with: .color(.white), lineWidth: 1 * unit)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let location): hover = location
            case .ended: hover = nil
            }
        }
        .gesture(dragGesture(geometry, shapes: shapes, brush: brush))
        .onChange(of: drag == nil) { _, ended in
            if ended { stroke = [] }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("除尘画布")
        .accessibilityValue("\(spots.count) 处除尘点")
        .accessibilityHint("点按灰尘修复，拖动涂抹划痕；拖动取样圈可手动选源")
        .help("点按灰尘修复，拖动涂抹划痕；拖动修复圈移动，拖动虚线取样圈手动选源；⌫ 删除所选")
    }

    // jnl-feature: canvas.heal
    private func dragGesture(
        _ geometry: HealCanvas, shapes: [HealCanvas.SpotShape], brush: CGFloat
    ) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .editing($drag, in: store, startingAt: { value in
                let start = value.startLocation
                let kind = geometry.hitTest(start, shapes: shapes, selectedID: store.selectedHealSpotID)
                if case .brush = kind { stroke = [start] } else { stroke = [] }
                if case .target(let id, _) = kind { store.selectHealSpot(id) }
                return kind
            }) { value, kind in
                geometry.update(
                    kind, location: value.location, translation: value.translation,
                    brush: brush, stroke: &stroke, in: store
                )
            }
            .onEnded { _ in
                let points = geometry.sourceStroke(stroke, brush: brush)
                if !points.isEmpty { store.addHealSpot(points: points) }
                stroke = []
            }
    }

    private func outline(
        _ path: [CGPoint],
        radius: CGFloat,
        in context: inout GraphicsContext,
        color: Color,
        width: CGFloat,
        dash: [CGFloat] = []
    ) {
        guard let first = path.first else { return }
        if path.count == 1 {
            let shape = Path(ellipseIn: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
            context.stroke(shape, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: width * 2.2, dash: dash))
            context.stroke(shape, with: .color(color), style: StrokeStyle(lineWidth: width, dash: dash))
            return
        }
        // A brush stroke's outline: a wide stroke with a slightly narrower
        // one cut out, which traces the union of the round brush without
        // the joins a stroked path shows.
        var line = Path()
        line.addLines(path)
        let opacity = dash.isEmpty ? 1.0 : 0.7
        context.drawLayer { layer in
            layer.stroke(line, with: .color(.black.opacity(0.5)), style: StrokeStyle(lineWidth: radius * 2 + width * 2.2, lineCap: .round, lineJoin: .round))
            layer.blendMode = .destinationOut
            layer.stroke(line, with: .color(.black), style: StrokeStyle(lineWidth: max(0, radius * 2 - width * 2.2), lineCap: .round, lineJoin: .round))
        }
        context.drawLayer { layer in
            layer.stroke(line, with: .color(color.opacity(opacity)), style: StrokeStyle(lineWidth: radius * 2 + width, lineCap: .round, lineJoin: .round))
            layer.blendMode = .destinationOut
            layer.stroke(line, with: .color(.black), style: StrokeStyle(lineWidth: max(0, radius * 2 - width), lineCap: .round, lineJoin: .round))
        }
    }
}

private struct OverlayReadout: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(.black.opacity(0.55), in: Capsule())
            .fixedSize()
            .allowsHitTesting(false)
    }
}

/// The crop rectangle on the whole picture: darkened outside, lines to
/// compose inside, corner and edge handles. Dragging inside moves it;
/// double-clicking finishes.
// jnl-feature: canvas.crop
private struct CropOverlay: View {
    @Environment(LibraryStore.self) private var store
    let canvas: CGSize
    /// Everything around the picture belongs to the tool: dragging there turns it.
    let stage: CGRect
    @GestureState private var drag: JNLStudio.DragSession<CropDrag>?
    @State private var hovered: CropDragTarget?
    @State private var pointerAt = CGPoint.zero

    private var isTurning: Bool { drag?.start.target == .straighten }

    var body: some View {
        let crop = store.currentCrop
        let rect = CGRect(
            x: crop.rect.x * canvas.width,
            y: crop.rect.y * canvas.height,
            width: crop.rect.width * canvas.width,
            height: crop.rect.height * canvas.height
        )
        ZStack(alignment: .topLeading) {
            Canvas { context, size in
                var shade = Path(CGRect(origin: .zero, size: size))
                shade.addRect(rect)
                context.fill(shade, with: .color(.black.opacity(0.58)), style: FillStyle(eoFill: true))

                // Lines to compose, a fine grid to find the horizon.
                // jnl-feature: canvas.guides
                var guides = Path()
                for line in isTurning ? CropGuide.turning : store.cropGuideLines {
                    guides.move(to: CGPoint(x: rect.minX + rect.width * line.x1, y: rect.minY + rect.height * line.y1))
                    guides.addLine(to: CGPoint(x: rect.minX + rect.width * line.x2, y: rect.minY + rect.height * line.y2))
                }
                context.stroke(guides, with: .color(.black.opacity(0.35)), lineWidth: 1.6)
                context.stroke(guides, with: .color(.white.opacity(0.75)), lineWidth: 0.6)
                context.stroke(Path(rect), with: .color(.black.opacity(0.4)), lineWidth: 2.4)
                context.stroke(Path(rect), with: .color(.white), lineWidth: 1)

                let arm = min(20, rect.width / 4, rect.height / 4)
                var corners = Path()
                for (x, y, dx, dy) in [
                    (rect.minX, rect.minY, 1.0, 1.0), (rect.maxX, rect.minY, -1.0, 1.0),
                    (rect.maxX, rect.maxY, -1.0, -1.0), (rect.minX, rect.maxY, 1.0, -1.0)
                ] {
                    corners.move(to: CGPoint(x: x + arm * dx, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y))
                    corners.addLine(to: CGPoint(x: x, y: y + arm * dy))
                }
                let bar = min(18, rect.width / 5, rect.height / 5)
                for (x, y, horizontal) in [
                    (rect.midX, rect.minY, true), (rect.midX, rect.maxY, true),
                    (rect.minX, rect.midY, false), (rect.maxX, rect.midY, false)
                ] {
                    corners.move(to: CGPoint(x: x - (horizontal ? bar / 2 : 0), y: y - (horizontal ? 0 : bar / 2)))
                    corners.addLine(to: CGPoint(x: x + (horizontal ? bar / 2 : 0), y: y + (horizontal ? 0 : bar / 2)))
                }
                context.stroke(corners, with: .color(.black.opacity(0.45)), style: StrokeStyle(lineWidth: 5.5, lineCap: .round))
                context.stroke(corners, with: .color(.white), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            .allowsHitTesting(false)

            // While something is dragged the number is where the eyes are.
            OverlayReadout(text: isTurning
                ? String(format: "%+.1f°", store.selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0)
                : store.cropSizeLabel(for: crop))
                .position(readoutPosition(rect))
                .accessibilityHidden(true)

            // The outline and eight grips are drawn together by Canvas. Give
            // them individual focus frames without changing pointer hit tests.
            Color.clear
                .frame(width: rect.width, height: rect.height)
                .modifier(CanvasKeyboardFocus(handle: .move, point: .init(x: crop.rect.x, y: crop.rect.y),
                                              detail: store.cropSizeLabel(for: crop)))
                .position(x: rect.midX, y: rect.midY)
            ForEach(CanvasHandle.grips, id: \.self) { grip in
                let unit = grip.unitPosition
                let point = NormalizedPoint(x: crop.rect.x + unit.x * crop.rect.width, y: crop.rect.y + unit.y * crop.rect.height)
                Color.clear
                    .frame(width: 22, height: 22)
                    .modifier(CanvasKeyboardFocus(handle: .resize(grip), point: point))
                    .position(x: point.x * canvas.width, y: point.y * canvas.height)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .contentShape(Path(stage))
        .gesture(dragGesture(rect: rect))
        .simultaneousGesture(TapGesture(count: 2).onEnded { store.finishSpatialEditing() })
        .onContinuousHover { phase in
            guard case .active(let point) = phase else { return hovered = nil }
            hovered = store.cropDragTarget(at: point, rect: rect)
        }
        .pointerStyle(pointer(drag?.start.target ?? hovered))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("裁剪框")
        .accessibilityHint("拖动四角或四边调整，拖动框内移动")
    }

    private func readoutPosition(_ rect: CGRect) -> CGPoint {
        if let drag, drag.start.target != .move {
            let at = pointerAt
            return CGPoint(x: min(max(at.x, stage.minX + 70), stage.maxX - 70),
                           y: at.y - 30 > stage.minY + 12 ? at.y - 30 : at.y + 34)
        }
        return CGPoint(x: min(max(rect.midX, 70), canvas.width - 70),
                       y: rect.maxY + 16 < canvas.height ? rect.maxY + 16 : max(rect.minY + 16, 12))
    }

    private func pointer(_ target: CropDragTarget?) -> PointerStyle? {
        switch target {
        case .handle(let handle): handle.pointerStyle
        case .move: drag == nil ? .grabIdle : .grabActive
        case .straighten: .image(Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90"), hotSpot: .center)
        case nil: nil
        }
    }

    private func dragGesture(rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .editing($drag, in: store, startingAt: { value in
                store.cropDrag(store.cropDragTarget(at: value.startLocation, rect: rect), from: value.startLocation)
            }) { value, origin in
                let keys = NSEvent.modifierFlags
                pointerAt = value.location
                store.dragCrop(origin, to: value.location, canvas: canvas,
                               keepsShape: keys.contains(.shift), fromCenter: keys.contains(.option))
            }
    }
}

private struct CurveTargetOverlay: View {
    @Environment(LibraryStore.self) private var store
    let viewport: PreviewViewport
    let stage: CGRect
    let channel: CurveChannel
    @State private var group: UUID?
    @State private var target: CurveTarget?
    @State private var pointer: CGPoint?
    @State private var delta = 0.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let pointer, let target {
                let point = target.moving(by: delta)[target.index]
                Text("\(ToneCurveSection.level(point.x)) → \(ToneCurveSection.level(point.y))")
                    .font(.caption.monospacedDigit())
                    .padding(6)
                    .background(.regularMaterial, in: Capsule())
                    .position(x: min(stage.maxX - 50, pointer.x + 56), y: max(stage.minY + 18, pointer.y - 22))
            }
        }
        .contentShape(Path(stage))
        .pointerStyle(.rectSelection)
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            if pointer == nil {
                let point = viewport.photoPoint(value.startLocation)
                guard CGRect(origin: .zero, size: viewport.fittedSize).contains(point) else { return }
                let start = NormalizedPoint(x: point.x / viewport.fittedSize.width, y: point.y / viewport.fittedSize.height)
                let id = UUID()
                group = id
                target = nil
                Task {
                    let pick = await store.curveTarget(at: start, channel: channel)
                    guard group == id, store.curveTool == channel else { return }
                    target = pick
                    apply()
                }
            }
            pointer = value.location
            delta = -value.translation.height / max(1, stage.height)
            apply()
        }.onEnded { _ in pointer = nil })
        .onDisappear { group = nil }
    }

    private func apply() {
        guard let target, let group, delta != 0 || store.toneCurve[channel] != target.points else { return }
        if delta == 0, store.toneCurve[channel].count != target.points.count { return }
        store.withBridgeGesture(group.uuidString) {
            store.setCurvePoints(target.moving(by: delta), channel: channel)
        }
    }
}

private struct MaskTint: View {
    @Environment(LibraryStore.self) private var store
    let entry: RadialLocalAdjustment
    @State private var coverage: StudioImage?

    var body: some View {
        ZStack {
            if let coverage {
                Color.red.opacity(0.55).mask {
                    Image(decorative: coverage.cgImage, scale: 1).resizable().luminanceToAlpha()
                }
            }
        }
        .allowsHitTesting(false)
        .task(id: entry) {
            let image = try? await store.maskPreview(for: entry.id, source: false)
            if !Task.isCancelled { coverage = image }
        }
    }
}

// jnl-feature: canvas.gradient
private struct GradientGuide: View {
    @Environment(LibraryStore.self) private var store
    let part: MaskComponent
    let canvas: CGSize
    @GestureState private var drag: JNLStudio.DragSession<MaskComponent>?

    var body: some View {
        let mapper = store.previewCoordinateMapper
        let a = mapper.displayPoint(forSourcePoint: part.shape.center)
        let b = mapper.displayPoint(forSourcePoint: part.end)
        let angle = atan2((b.y - a.y) * canvas.height, (b.x - a.x) * canvas.width)
        ZStack {
            ForEach(0..<3) { i in
                let t = Double(i) / 2
                let x = (a.x + (b.x - a.x) * t) * canvas.width
                let y = (a.y + (b.y - a.y) * t) * canvas.height
                Rectangle().fill(.white.opacity(i == 1 ? 0.5 : 0.9))
                    .frame(width: 1, height: 2 * hypot(canvas.width, canvas.height))
                    .rotationEffect(.radians(angle)).position(x: x, y: y)
                    .allowsHitTesting(false)
                Circle().fill(i == 0 ? Color.white : i == 1 ? AppTheme.accent : Color.black)
                    .overlay(Circle().stroke(.white, lineWidth: 1))
                    .frame(width: 14, height: 14)
                    .modifier(CanvasKeyboardFocus(handle: .gradient(i), point: .init(
                        x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)))
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("gradient"))
                        .editing($drag, in: store, startingAt: { _ in part }) { value, start in
                            func moved(_ p: NormalizedPoint) -> NormalizedPoint {
                                let d = mapper.displayPoint(forSourcePoint: p)
                                return mapper.sourcePoint(forDisplayPoint: .init(
                                    x: d.x + value.translation.width / canvas.width,
                                    y: d.y + value.translation.height / canvas.height))
                            }
                            store.editMaskPart {
                                if i != 2 { $0.shape.center = moved(start.shape.center) }
                                if i != 0 { $0.end = moved(start.end) }
                            }
                        })
                    .position(x: x, y: y)
            }
        }
        .shadow(color: .black, radius: 1)
        .frame(width: canvas.width, height: canvas.height)
        .coordinateSpace(name: "gradient")
        .clipped()
    }
}

private struct PerspectiveGuide: View {
    @Environment(LibraryStore.self) private var store
    let corners: [NormalizedPoint]
    let canvas: CGSize

    var body: some View {
        let points = corners.map { CGPoint(x: $0.x * canvas.width, y: $0.y * canvas.height) }
        ZStack {
            Canvas { context, size in
                var quad = Path()
                quad.addLines(points)
                quad.closeSubpath()
                var shade = Path(CGRect(origin: .zero, size: size))
                shade.addPath(quad)
                context.fill(shade, with: .color(.black.opacity(0.56)), style: FillStyle(eoFill: true))
                context.stroke(quad, with: .color(.white), lineWidth: 1.5)
            }
            ForEach(points.indices, id: \.self) { i in
                Circle().fill(.white)
                    .overlay(Circle().stroke(AppTheme.accent, lineWidth: 2))
                    .frame(width: 14, height: 14)
                    .shadow(radius: 2)
                    .padding(6)
                    .contentShape(Rectangle())
                    .modifier(CanvasKeyboardFocus(handle: .perspective(i), point: corners[i]))
                    .position(points[i])
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("perspective")).onChanged { value in
                        store.perspectiveCorners?[i] = NormalizedPoint(
                            x: value.location.x / canvas.width, y: value.location.y / canvas.height
                        ).clamped()
                    })
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .coordinateSpace(name: "perspective")
    }
}

/// The film around the picture on the stage, in the colours of the export.
// jnl-feature: frame.roll-edge
private struct FilmEdgeCanvas: View {
    let mount: FilmEdgeMount
    let tone: BorderTone?
    let picture: CGSize

    var body: some View {
        let tone = NegativeBorderTone(rawValue: (tone ?? .warmWhite).rawValue) ?? .warmWhite
        let frame = mount.pictureFrame
        let size = CGSize(width: picture.width / frame.width, height: picture.height / frame.height)
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(tone.film)))
            var holes = Path()
            for hole in mount.holes {
                holes.addLines(hole.contour.map { CGPoint(x: $0.x * size.width, y: (1 - $0.y) * size.height) })
                holes.closeSubpath()
            }
            context.fill(holes, with: .color(Color(tone.paper)))
        }
        .frame(width: size.width, height: size.height)
        .offset(x: (0.5 - frame.x - frame.width / 2) * size.width, y: (frame.y + frame.height / 2 - 0.5) * size.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private extension Color {
    init(_ value: RGBValue) { self.init(.sRGB, red: value.red, green: value.green, blue: value.blue) }
}

/// Takes the film edge of this frame for its whole roll.
struct FilmEdgeSourceButton: View {
    @Environment(LibraryStore.self) private var store
    let asset: FilmAsset

    var body: some View {
        if asset.isConverted, asset.isSlide != true, asset.sourceCrop == nil {
            Group {
                Button(L10n.catalogueTitle("filmEdge.usePhoto", fallback: "本卷用这张的片边")) { store.measureFilmEdgeSource(asset.id) }
                Button(L10n.catalogueTitle("filmEdge.usePhoto120", fallback: "本卷用这张 120 的片边")) {
                    store.measureFilmEdgeSource(asset.id, format: .unperforated120)
                }
            }
            .disabled(store.filmEdgeBlock != nil || store.isSourceMissing(asset))
        }
    }
}
