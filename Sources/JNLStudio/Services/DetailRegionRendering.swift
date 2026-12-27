import Foundation
import JNLCore

/// Scales are relative to fit. A small scan can reach actual pixels below fit.
package struct PreviewZoom: Equatable {
    package let fittedPixels: CGFloat
    package let nativePixels: CGFloat
    package let actualPixels: CGFloat

    package init(fittedSize: CGSize, displayScale: CGFloat, nativeSize: CGSize) {
        fittedPixels = max(fittedSize.width, fittedSize.height) * displayScale
        nativePixels = max(nativeSize.width, nativeSize.height)
        actualPixels = fittedPixels > 0 && nativePixels > 0 ? nativePixels / fittedPixels : 1
    }

    package var range: ClosedRange<CGFloat> { min(1, actualPixels)...max(6, 2 * actualPixels) }

    package func label(at scale: CGFloat) -> String {
        scale == 1 ? L10n.text("适合") : String(format: "%.0f%%", scale / actualPixels * 100)
    }
}

package struct PreviewViewport: Equatable {
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fittedSize.width == rhs.fittedSize.width && lhs.fittedSize.height == rhs.fittedSize.height
            && lhs.containerSize.width == rhs.containerSize.width && lhs.containerSize.height == rhs.containerSize.height
            && lhs.panOffset.width == rhs.panOffset.width && lhs.panOffset.height == rhs.panOffset.height
            && lhs.zoomScale == rhs.zoomScale && lhs.isActualPixels == rhs.isActualPixels
    }

    package var fittedSize: CGSize = CGSize()
    package var containerSize: CGSize = CGSize()
    package var zoomScale: CGFloat = 1
    package var panOffset: CGSize = CGSize()
    package private(set) var isActualPixels = false

    package var isFit: Bool { zoomScale == 1 && !isActualPixels }

    package func detailTarget(for zoom: PreviewZoom) -> CGFloat? {
        guard zoom.fittedPixels > 0 else { return nil }
        if isActualPixels { return zoom.nativePixels }
        let target = zoom.fittedPixels * zoomScale
        return !isFit || target > StudioDetailRegion<StudioImage>.baseLimit ? target : nil
    }

    package mutating func zoomToActualPixels(_ zoom: PreviewZoom, at anchor: CGSize = CGSize()) {
        self.zoom(to: zoom.actualPixels, within: zoom.range, at: anchor)
        // Fit can be exactly 100% while the regular preview is still smaller.
        isActualPixels = true
    }

    /// Z and double-click: every pixel of the spot under the pointer, and back
    /// to the whole photo. A photo that is already shown pixel for pixel
    /// doubles instead, so the key always does something.
    package mutating func toggleZoom(_ zoom: PreviewZoom, at anchor: CGSize = CGSize()) {
        if !isFit { reset() }
        else if zoom.actualPixels > 1.05 { zoomToActualPixels(zoom, at: anchor) }
        else { self.zoom(to: 2, within: zoom.range, at: anchor) }
    }

    package mutating func reset() {
        zoomScale = 1
        isActualPixels = false
        panOffset = CGSize()
    }

    /// Where a point of the unzoomed frame lies on the photo as it is shown.
    package func photoPoint(_ location: CGPoint) -> CGPoint {
        CGPoint(
            x: (location.x - fittedSize.width / 2 - panOffset.width) / zoomScale + fittedSize.width / 2,
            y: (location.y - fittedSize.height / 2 - panOffset.height) / zoomScale + fittedSize.height / 2
        )
    }

    /// Keep the zoomed photo covering its fitted frame.
    package func clampedPan(_ offset: CGSize) -> CGSize {
        let limit = max(0, zoomScale - 1) / 2
        let x = fittedSize.width * limit
        let y = fittedSize.height * limit
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    /// `anchor` is measured from the centre of the frame. The part of the photo
    /// under it stays there until an edge stops us.
    package mutating func zoom(to scale: CGFloat, within range: ClosedRange<CGFloat>,
                       from start: (scale: CGFloat, offset: CGSize)? = nil, at anchor: CGSize = CGSize()) {
        let (previous, offset) = start ?? (zoomScale, panOffset)
        isActualPixels = false
        zoomScale = min(range.upperBound, max(range.lowerBound, scale))
        let ratio = zoomScale / previous
        panOffset = clampedPan(CGSize(
            width: anchor.width - (anchor.width - offset.width) * ratio,
            height: anchor.height - (anchor.height - offset.height) * ratio
        ))
    }

    /// Place a point of the whole photo at the centre of the stage.
    package mutating func navigate(to point: CGPoint) {
        panOffset = clampedPan(CGSize(
            width: (0.5 - point.x) * fittedSize.width * zoomScale,
            height: (0.5 - point.y) * fittedSize.height * zoomScale
        ))
    }

    /// Top-left, normalized to the whole displayed image, excluding letterboxing.
    package var visibleRect: CGRect {
        let width = fittedSize.width * zoomScale
        let height = fittedSize.height * zoomScale
        guard width > 0, height > 0, containerSize.width > 0, containerSize.height > 0 else { return CGRect() }
        let pan = clampedPan(panOffset)
        return studioRect(
            x: 0.5 - (containerSize.width / 2 + pan.width) / width,
            y: 0.5 - (containerSize.height / 2 + pan.height) / height,
            width: containerSize.width / width, height: containerSize.height / height
        ).clipped(to: studioRect(x: 0, y: 0, width: 1, height: 1))
    }

    package init(fittedSize: CGSize = CGSize(), containerSize: CGSize = CGSize()) {
        self.fittedSize = fittedSize
        self.containerSize = containerSize
    }
}

package struct DetailRegionPlan: Equatable {
    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rect.studioMinX == rhs.rect.studioMinX && lhs.rect.studioMinY == rhs.rect.studioMinY
            && lhs.rect.size.width == rhs.rect.size.width && lhs.rect.size.height == rhs.rect.size.height && lhs.longEdge == rhs.longEdge
    }

    package let rect: CGRect
    package let longEdge: CGFloat

    package init(visible: CGRect, nativeSize: CGSize, target: CGFloat) {
        rect = visible.insetRect(dx: -visible.size.width / 4, dy: -visible.size.height / 4)
            .clipped(to: studioRect(x: 0, y: 0, width: 1, height: 1))
        longEdge = StudioDetailRegion<StudioImage>.limitedLongEdge(target, size: nativeSize, rect: rect)
    }

    package func covers(_ visible: CGRect, required: CGFloat, native: CGFloat) -> Bool {
        // Keep the usual tolerance when the pixel budget limits the request.
        let minimum = required >= native ? native - 1e-6 : 0.9 * required
        // Normalizing the last pixel at the far edge may lose one ulp.
        return longEdge >= minimum && rect.insetRect(dx: -1e-12, dy: -1e-12).encloses(visible)
    }

    package init(_ region: StudioDetailRegion<StudioImage>) {
        rect = region.rect
        longEdge = region.targetLongEdge
    }
}

/// The source includes the asset ID, URL, virtual frame and RAW coordinates.
/// Only the applicable roll base affects pixels, not the contributor count.
package struct PreviewRenderFingerprint: Equatable {
    package let source: PreviewSourceIdentity
    package let isConverted: Bool
    package let isSlide: Bool?
    package let adjustments: FilmAdjustments
    package let analysis: FilmAnalysis?
    package let colorLookImportedAt: Date?
    package let flatFieldRevision: UUID?
    package let rollBase: RGBValue?

    package init(source: PreviewSourceIdentity, render: ThumbnailRenderFingerprint) {
        self.source = source
        isConverted = render.isConverted
        isSlide = render.isSlide
        adjustments = render.adjustments
        analysis = isConverted ? render.analysis : nil
        colorLookImportedAt = render.colorLookImportedAt
        flatFieldRevision = render.flatFieldRenderRevision
        if let reference = render.rollDensityReference, let statistics = analysis?.densityStatistics,
           reference.applies(to: statistics, flatFieldRevision: flatFieldRevision,
                             decoder: {
                                 #if os(Windows)
                                 .portable
                                 #else
                                 .coreImage
                                 #endif
                             }()) {
            rollBase = reference.filmBaseLinear
        } else {
            rollBase = nil
        }
    }
}

/// Both detail layers must belong to this same preview and render variant.
package struct DetailRenderInput {
    package let preview: StudioImage
    package let original: Bool
    package let asset: FilmAsset
    package let look: ColorLook?
    package let flat: FlatFieldProfile?
    package let reference: RollDensityReference?
}

package extension LibraryStore {
    func requestDetailRegion(_ input: DetailRenderInput, visible: CGRect, target: CGFloat, nativeSize: CGSize) {
        let plan = DetailRegionPlan(visible: visible, nativeSize: nativeSize, target: target)
        guard plan.longEdge > Self.detailPreviewLimit, !visible.hasNoArea else {
            clearDetailRegion()
            return
        }
        let native = max(nativeSize.width, nativeSize.height)
        if let region = detailRegion, DetailRegionPlan(region).covers(visible, required: plan.longEdge, native: native) {
            cancelPendingRegion()
            return
        }
        if let pendingRegion, pendingRegion.covers(visible, required: plan.longEdge, native: native) { return }
        cancelPendingRegion()
        detailRegionGeneration &+= 1
        let generation = detailRegionGeneration
        pendingRegion = plan
        pagePauses += 1
        pageTask?.cancel()
        detailRegionTask = Task { [weak self] in
            guard let self else { return }
            defer {
                resumePages()
                if generation == detailRegionGeneration {
                    pendingRegion = nil
                    detailRegionTask = nil
                }
            }
            do {
                let region = try await detailPipeline.detailRegion(
                    for: input.asset, colorLook: input.look, flatFieldProfile: input.flat,
                    rollDensityReference: input.reference, maxDimension: plan.longEdge, rect: plan.rect, allowFallback: false
                )
                #if JNL_STORE_DIAGNOSTICS
                await beforeDetailRegionCommit?()
                #endif
                guard !Task.isCancelled, generation == detailRegionGeneration,
                      acceptsDetail(input, source: region.sourceIdentity) else { return }
                detailRegion = region
            } catch {
                // Keep the previous region and the full-frame fallback.
            }
        }
    }

    private func cancelPendingRegion() {
        guard let task = detailRegionTask else { return }
        task.cancel()
        detailRegionTask = nil
        pendingRegion = nil
        detailRegionGeneration &+= 1
    }

    func clearDetailRegion() {
        cancelPendingRegion()
        if detailRegion != nil { detailRegion = nil }
    }
}
