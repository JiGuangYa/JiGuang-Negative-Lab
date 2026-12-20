@testable import JNLStudio
import AppKit
import JNLCore

extension JNLPerfBenchmark {
    static func runRegion(_ plan: BenchmarkPlan, _ scenario: BenchmarkPlan.Region) async throws -> Measurement {
        let store = LibraryStore()
        try await waitFor(store, "区域预览") { store.previewShowsSelectedPhoto && !store.isRendering }
        let size = CGSize(width: scenario.size.width, height: scenario.size.height)
        guard let asset = store.selectedAsset, let preview = store.previewImage,
              store.previewMissingStep == nil, store.detailPixelSize == size,
              (asset.adjustments.healSpots?.count ?? 0) == (scenario.dense ? 20 : 0),
              preview.size.width == PreviewQuality.standard.maxDimension else {
            throw BenchmarkError("普通预览、原片尺寸或除尘笔迹有误")
        }

        // A fixed physical viewport sees half as many source pixels per axis at 200%.
        let zoom = CGFloat(scenario.zoom)
        let target = size.width * zoom
        let width = (plan.quick ? 640 : 1920) / target
        let height = (plan.quick ? 384 : 1280) / (size.height * zoom)
        let centre = CGRect(x: (1 - width) / 2, y: (1 - height) / 2, width: width, height: height)
        let across = centre.offsetBy(dx: width * 0.8, dy: 0)
        func request(_ rect: CGRect) {
            store.requestDetailPreview(targetLongEdge: target, visibleRect: rect)
        }
        func render(_ rect: CGRect) async throws -> (StudioDetailRegion<StudioImage>, Double) {
            let start = ContinuousClock.now
            request(rect)
            guard let task = store.detailRegionTask else { throw BenchmarkError("没有启动区域任务") }
            await task.value
            let elapsed = (ContinuousClock.now - start).milliseconds
            guard let region = store.detailRegion, region.fullSize == size, region.targetLongEdge == size.width,
                  region.rect.contains(rect),
                  region.image.width < Int(size.width), region.image.height < Int(size.height) else {
                throw BenchmarkError("未获得覆盖视口的原生区域")
            }
            return (region, elapsed)
        }

        // Drop the old region before measuring cancellation and the final footprint.
        func pan() async throws -> (Double, Double, Double, Memory, Memory) {
            let (first, firstMS) = try await render(centre)
            try await waitFor(store, "4096 底图") { store.detailPreviewImage != nil }
            guard let base = store.detailPreviewImage, base.size.width == 4096, store.previewImage === preview else {
                throw BenchmarkError("三层预览不完整")
            }
            let layers = try Memory.read()
            let nearby = centre.offsetBy(dx: width / 8, dy: 0)
            let start = ContinuousClock.now
            for i in 0..<100 {
                request(i.isMultiple(of: 2) ? nearby : centre)
                guard store.detailRegionTask == nil, store.detailRegion?.image === first.image else {
                    throw BenchmarkError("预取范围内没有复用区域")
                }
            }
            let reuseUS = (ContinuousClock.now - start).milliseconds * 1000 / 100
            let (next, crossMS) = try await render(across)
            guard next.image !== first.image, store.detailPreviewImage === base, store.previewImage === preview else {
                throw BenchmarkError("跨区后未单独更新区域图像")
            }
            let overlap = try withExtendedLifetime(first) { try Memory.read() }
            return (firstMS, reuseUS, crossMS, layers, overlap)
        }

        var stats: Measurement.Region?
        var measurement = try await Measurement.measure(scenario.id, scenario.name) {
            let (first, reuse, cross, layers, overlap) = try await pan()
            for attempt in 1...3 {
                guard let current = store.detailRegion, let base = store.detailPreviewImage else {
                    throw BenchmarkError("跨区后丢失预览")
                }
                let (events, signal) = AsyncStream<ImagePipeline.RegionEvent>.makeStream()
                ImagePipeline.$regionEvents.withValue(signal) { request(centre) }
                guard let pending = store.detailRegionTask else { throw BenchmarkError("未启动反向平移") }
                var iterator = events.makeAsyncIterator()
                guard case .started = await iterator.next() else { throw BenchmarkError("未进入区域渲染") }

                // The actor can finish before the main actor even sees the start signal.
                let start = ContinuousClock.now
                if store.detailRegionTask != nil { request(across) }
                await pending.value
                let cancel = (ContinuousClock.now - start).milliseconds
                guard case let .finished(cancelled) = await iterator.next() else {
                    throw BenchmarkError("区域任务缺少结束信号")
                }
                if !cancelled {
                    print("· 第\(attempt) 次区域渲染在取消前已结束")
                    guard attempt < 3 else { throw BenchmarkError("三次均未取得在途取消样本") }
                    if !pending.isCancelled {
                        guard store.detailRegion?.image !== current.image else {
                            throw BenchmarkError("反向区域渲染失败")
                        }
                        _ = try await render(across)
                    }
                    continue
                }
                guard pending.isCancelled, store.detailRegionTask == nil, store.detailRegion?.image === current.image,
                      store.detailPreviewImage === base, store.previewImage === preview else {
                    throw BenchmarkError("取消后未保留原有三层图像")
                }
                stats = .init(firstMS: first, reuseUS: reuse, crossMS: cross, cancelMS: cancel,
                              cancelRetries: attempt - 1, layers: layers, overlap: overlap)
                break
            }
        }
        guard let stats, let region = store.detailRegion,
              let ordinary = preview.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let base = store.detailPreviewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw BenchmarkError("无法读取三层预览") }
        measurement.region = stats
        measurement.peak.include(stats.layers)
        measurement.peak.include(stats.overlap)
        try checkPixels(ordinary)
        try checkPixels(base)
        try checkPixels(region.image.cgImage)

        // Re-render outside the measurement. A cancelled task must not have replaced the pixels.
        let expected = DetailRegionPlan(visible: across, nativeSize: size, target: target)
        let reference = try await ImagePipeline().detailRegion(
            for: asset, maxDimension: expected.longEdge, rect: expected.rect
        )
        guard region.rect == reference.rect, region.image.width == reference.image.width,
              region.image.height == reference.image.height,
              let pixels = region.image.cgImage.dataProvider?.data, pixels == reference.image.dataProvider?.data else {
            throw BenchmarkError("取消后区域与独立渲染的像素不同")
        }
        return measurement
    }
}
