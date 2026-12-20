import Foundation
import JNLCore

/// Scales are relative to fit. A small scan can reach actual pixels below fit.
struct PreviewZoom: Equatable {
    let fittedPixels: CGFloat
    let nativePixels: CGFloat
    let actualPixels: CGFloat

    init(fittedSize: CGSize, displayScale: CGFloat, nativeSize: CGSize) {
        fittedPixels = max(fittedSize.width, fittedSize.height) * displayScale
        nativePixels = max(nativeSize.width, nativeSize.height)
        actualPixels = fittedPixels > 0 && nativePixels > 0 ? nativePixels / fittedPixels : 1
    }

    var range: ClosedRange<CGFloat> { min(1, actualPixels)...max(6, 2 * actualPixels) }

    func label(at scale: CGFloat) -> String {
        scale == 1 ? "适合" : String(format: "%.0f%%", scale / actualPixels * 100)
    }
}

struct PreviewViewport: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.fittedSize.width == rhs.fittedSize.width && lhs.fittedSize.height == rhs.fittedSize.height
            && lhs.containerSize.width == rhs.containerSize.width && lhs.containerSize.height == rhs.containerSize.height
            && lhs.panOffset.width == rhs.panOffset.width && lhs.panOffset.height == rhs.panOffset.height
            && lhs.zoomScale == rhs.zoomScale && lhs.isActualPixels == rhs.isActualPixels
    }

    var fittedSize: CGSize = CGSize()
    var containerSize: CGSize = CGSize()
    var zoomScale: CGFloat = 1
    var panOffset: CGSize = CGSize()
    private(set) var isActualPixels = false

    var isFit: Bool { zoomScale == 1 && !isActualPixels }

    func detailTarget(for zoom: PreviewZoom) -> CGFloat? {
        guard zoom.fittedPixels > 0 else { return nil }
        if isActualPixels { return zoom.nativePixels }
        let target = zoom.fittedPixels * zoomScale
        return !isFit || target > StudioDetailRegion<StudioImage>.baseLimit ? target : nil
    }

    mutating func zoomToActualPixels(_ zoom: PreviewZoom) {
        self.zoom(to: zoom.actualPixels, within: zoom.range)
        // Fit can be exactly 100% while the regular preview is still smaller.
        isActualPixels = true
    }

    /// Keep the zoomed photo covering its fitted frame.
    func clampedPan(_ offset: CGSize) -> CGSize {
        let limit = max(0, zoomScale - 1) / 2
        let x = fittedSize.width * limit
        let y = fittedSize.height * limit
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    mutating func zoom(to scale: CGFloat, within range: ClosedRange<CGFloat>,
                       from start: (scale: CGFloat, offset: CGSize)? = nil) {
        let (previous, offset) = start ?? (zoomScale, panOffset)
        isActualPixels = false
        zoomScale = min(range.upperBound, max(range.lowerBound, scale))
        // Preserve the image point under the viewport centre until an edge stops us.
        let ratio = zoomScale / previous
        panOffset = clampedPan(CGSize(width: offset.width * ratio, height: offset.height * ratio))
    }

    /// Top-left, normalized to the whole displayed image, excluding letterboxing.
    var visibleRect: CGRect {
        let width = fittedSize.width * zoomScale
        let height = fittedSize.height * zoomScale
        guard width > 0, height > 0, containerSize.width > 0, containerSize.height > 0 else { return CGRect() }
        let pan = clampedPan(panOffset)
        return CGRect(
            x: 0.5 - (containerSize.width / 2 + pan.width) / width,
            y: 0.5 - (containerSize.height / 2 + pan.height) / height,
            width: containerSize.width / width, height: containerSize.height / height
        ).intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }
}

struct DetailRegionPlan: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.rect.minX == rhs.rect.minX && lhs.rect.minY == rhs.rect.minY
            && lhs.rect.width == rhs.rect.width && lhs.rect.height == rhs.rect.height && lhs.longEdge == rhs.longEdge
    }

    let rect: CGRect
    let longEdge: CGFloat

    init(visible: CGRect, nativeSize: CGSize, target: CGFloat) {
        rect = visible.insetBy(dx: -visible.width / 4, dy: -visible.height / 4)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        longEdge = StudioDetailRegion<StudioImage>.limitedLongEdge(target, size: nativeSize, rect: rect)
    }

    func covers(_ visible: CGRect, required: CGFloat, native: CGFloat) -> Bool {
        // Keep the usual tolerance when the pixel budget limits the request.
        let minimum = required >= native ? native - 1e-6 : 0.9 * required
        // Normalizing the last pixel at the far edge may lose one ulp.
        return longEdge >= minimum && rect.insetBy(dx: -1e-12, dy: -1e-12).contains(visible)
    }

    init(_ region: StudioDetailRegion<StudioImage>) {
        rect = region.rect
        longEdge = region.targetLongEdge
    }
}

/// The source includes the asset ID, URL, virtual frame and RAW coordinates.
/// Only the applicable roll base affects pixels, not the contributor count.
struct PreviewRenderFingerprint: Equatable {
    let source: PreviewSourceIdentity
    let isConverted: Bool
    let adjustments: FilmAdjustments
    let analysis: FilmAnalysis?
    let colorLookImportedAt: Date?
    let flatFieldRevision: UUID?
    let rollBase: RGBValue?

    init(source: PreviewSourceIdentity, render: ThumbnailRenderFingerprint) {
        self.source = source
        isConverted = render.isConverted
        adjustments = render.adjustments
        analysis = isConverted ? render.analysis : nil
        colorLookImportedAt = render.colorLookImportedAt
        flatFieldRevision = render.flatFieldRenderRevision
        if let reference = render.rollDensityReference, let statistics = analysis?.densityStatistics,
           reference.applies(to: statistics, flatFieldRevision: flatFieldRevision) {
            rollBase = reference.filmBaseLinear
        } else {
            rollBase = nil
        }
    }
}

/// Both detail layers must belong to this same preview and render variant.
struct DetailRenderInput {
    let preview: StudioImage
    let original: Bool
    let asset: FilmAsset
    let look: ColorLook?
    let flat: FlatFieldProfile?
    let reference: RollDensityReference?
}

extension LibraryStore {
    func requestDetailRegion(_ input: DetailRenderInput, visible: CGRect, target: CGFloat, nativeSize: CGSize) {
        let plan = DetailRegionPlan(visible: visible, nativeSize: nativeSize, target: target)
        guard plan.longEdge > Self.detailPreviewLimit, !visible.isEmpty else {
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
        detailRegionTask = Task { [weak self] in
            guard let self else { return }
            defer {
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
