@testable import JNLStudio
import AppKit
import Foundation
import ImageIO
import JNLCore
import UniformTypeIdentifiers

// A successful queue transition alone does not prove we wrote a usable TIFF.
func checkTIFF(_ url: URL, size: FrameSize) throws {
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 128
    ]
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          CGImageSourceGetType(source) as String? == UTType.tiff.identifier,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          properties[kCGImagePropertyDepth] as? Int == 16,
          properties[kCGImagePropertyPixelWidth] as? Int == size.width,
          properties[kCGImagePropertyPixelHeight] as? Int == size.height,
          let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw BenchmarkError("\(url.lastPathComponent) 不是可解码的 \(size) 16 位 TIFF") }
    try checkPixels(thumbnail)
}

func checkPixels(_ image: CGImage) throws {
    let stride = image.bitsPerPixel / 8
    guard image.width > 1, image.height > 1, stride > 0, image.bitsPerPixel % 8 == 0,
          image.bytesPerRow / stride >= image.width,
          let data = image.dataProvider?.data, CFDataGetLength(data) / image.bytesPerRow >= image.height,
          let bytes = CFDataGetBytePtr(data) else {
        throw BenchmarkError("无法读取像素")
    }
    defer { withExtendedLifetime(data) {} }
    let middle = bytes + (image.height / 2) * image.bytesPerRow
    guard (1..<image.width).contains(where: { memcmp(middle, middle + $0 * stride, stride) != 0 }) else {
        throw BenchmarkError("输出缺少图像内容")
    }
}

@main
@MainActor
struct JNLPerfBenchmark {
    static func main() async {
        do {
            let plan = try BenchmarkPlan()
            let args = CommandLine.arguments
            guard args.count > 1 else { throw BenchmarkError("缺少基准项目") }
            let scenario = args[1]
            let region = plan.regions.first { $0.id == scenario }
            let usesLibrary = region != nil || ["roll", "library"].contains(scenario)
            let folder = usesLibrary ? plan.root.appendingPathComponent(scenario) : plan.root
            try isolateStore(in: folder)
            let results: [Measurement]
            switch scenario {
            case "prepare":
                print("准备合成负片和隔离图库…")
                try await plan.prepare()
                return
            case "report" where args.count == 4:
                try BenchmarkReport(plan: plan).write(to: args[2], compare: args[3])
                return
            case "roll":
                results = try await runRoll(plan, folder)
            case "library":
                results = try await runLibrary(plan, folder)
            default:
                if let region {
                    results = [try await runRegion(plan, region)]
                } else if let render = plan.renders.first(where: { $0.id == scenario }) {
                    results = [try await runRender(plan, render)]
                } else {
                    throw BenchmarkError("未知场景 \(scenario)")
                }
            }
            try JSONEncoder().encode(results).write(to: plan.root.appendingPathComponent("\(scenario)-result.json"))
        } catch {
            FileHandle.standardError.write(Data("基准未完成：\(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func isolateStore(in folder: URL) throws {
        let files = [
            "JNL_DEFAULTS_SUITE": "com.jiguang.negative-lab.perf.\(UUID().uuidString)",
            "JNL_LIBRARY_PATH": "library.json",
            "JNL_PRESETS_PATH": "presets.json",
            "JNL_FILM_STRIP_TEMPLATES_PATH": "templates.json",
            "JNL_COLOR_LOOKS_PATH": "looks.json",
            "JNL_EXPORT_QUEUE_PATH": "queue.json",
            "JNL_EXPORT_DESTINATION_PATH": "exports"
        ]
        for (key, name) in files {
            let path = folder.appendingPathComponent(name).path
            guard setenv(key, path, 1) == 0, ProcessInfo.processInfo.environment[key] == path else {
                throw BenchmarkError("无法隔离 \(key)")
            }
        }
        let defaults = AppDefaults.store
        guard defaults !== UserDefaults.standard else { throw BenchmarkError("偏好域未隔离") }
        defaults.set(folder.path, forKey: "JNLBenchmarkRoot")
        let plist = folder.appendingPathComponent(files["JNL_DEFAULTS_SUITE"]!).appendingPathExtension("plist")
        guard defaults.synchronize(),
              let saved = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil)
                as? [String: Any], saved["JNLBenchmarkRoot"] as? String == folder.path else {
            throw BenchmarkError("偏好未写入临时目录")
        }
    }

    static func waitFor(_ store: LibraryStore, _ label: String, seconds: Int = 180,
                        until done: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while true {
            if let error = store.showingError ?? store.libraryLockMessage ?? store.libraryLoadFailure?.message {
                throw BenchmarkError("\(label)失败，\(error)")
            }
            if store.isExportQueuePausedForSave { throw BenchmarkError("导出队列保存失败") }
            if done() { return }
            guard ContinuousClock.now < deadline else { throw BenchmarkError("\(label)超时") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func runRoll(_ plan: BenchmarkPlan, _ folder: URL) async throws -> [Measurement] {
        let store = LibraryStore()
        try await waitFor(store, "胶卷载入") {
            store.previewShowsSelectedPhoto && !store.isRendering && store.thumbnails.count >= min(36, plan.count)
        }
        let ids = store.rolls.flatMap { $0.assets.map(\.id) }
        guard ids.count == plan.count, store.previewMissingStep == nil,
              store.customColorLooks.first?.cube.size == 33, store.flushPendingSave() else {
            throw BenchmarkError("胶卷、LUT 或预览准备不完整")
        }
        var results: [Measurement] = []
        let scale = "\(plan.count) 张 \(plan.rollSize)"
        if plan.items.contains("export") {
            store.selectAllVisible()
            store.exportRecipe = .archivalTIFF
            store.exportSelection()
            guard store.exportDraftAssetCount == plan.count,
                  store.exportDestinationFolder?.standardizedFileURL.path == folder.appendingPathComponent("exports").path
            else { throw BenchmarkError("导出草稿或目标目录有误") }
            var export = try await Measurement.measure("export", "整卷导出 \(scale)") {
                store.enqueueExportDraft()
                guard store.exportJobs.count == plan.count else { throw BenchmarkError("入队失败") }
                try await waitFor(store, "导出", seconds: 3600) {
                    store.exportJobs.allSatisfy { $0.status.isFinished }
                }
            }
            let jobs = try JSONDecoder().decode(ExportQueueDocument.self,
                                                from: Data(contentsOf: folder.appendingPathComponent("queue.json"))).jobs
            guard jobs.count == plan.count, jobs.filter({ $0.colorLook?.cube.size == 33 }).count == plan.count / 2 else {
                throw BenchmarkError("磁盘队列中的任务或 LUT 数量有误")
            }
            export.jobs = try jobs.map { job in
                guard job.status == .completed, job.failureMessage == nil,
                      let start = job.startedAt, let finish = job.finishedAt, finish >= start else {
                    throw BenchmarkError("\(job.filename) 导出异常，\(job.failureMessage ?? job.status.rawValue)")
                }
                return Measurement.Job(filename: job.filename, milliseconds: finish.timeIntervalSince(start) * 1000)
            }
            results.append(export)
        }
        if plan.items.contains("preview") {
            var samples: [Measurement.Sample] = []
            let step = plan.quick ? 5 : 50
            var preview = try await Measurement.measure("preview", "预览 \(plan.previews) 次（\(scale)）") {
                for iteration in 1...plan.previews {
                    let id = ids[iteration % ids.count]
                    let previous = store.previewImage
                    // Apply the slider first, then force its debounced render now.
                    // One iteration must produce exactly one finished preview.
                    store.selectedAssetID = id
                    store.selectedAssetIDs = [id]
                    let exposure = store.selectedAsset?.adjustments.exposure == 0.55 ? -0.15 : 0.55
                    store.setExposure(exposure)
                    await store.selectAsset(id)
                    guard store.previewShowsSelectedPhoto, store.previewImage !== previous,
                          store.previewMissingStep == nil, store.selectedAsset?.adjustments.exposure == exposure,
                          !store.isRendering else { throw BenchmarkError("第 \(iteration) 次预览未完成") }
                    if iteration % step == 0 && iteration < plan.previews {
                        samples.append(.init(iteration: iteration, memory: try Memory.read()))
                    }
                }
            }
            samples.insert(.init(iteration: 0, memory: preview.before), at: 0)
            samples.append(.init(iteration: plan.previews, memory: preview.after))
            for sample in samples { preview.peak.include(sample.memory) }
            preview.previewSamples = samples
            guard let image = store.previewImage?.nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                throw BenchmarkError("缺少预览像素")
            }
            try checkPixels(image)
            results.append(preview)
        }
        guard store.flushPendingSave() else { throw BenchmarkError("胶卷保存失败") }
        // Reading back full TIFFs must not inflate the following preview's baseline.
        for job in store.exportJobs {
            try autoreleasepool { try checkTIFF(job.destinationURL, size: plan.rollSize) }
        }
        return results
    }

    private static func runLibrary(_ plan: BenchmarkPlan, _ folder: URL) async throws -> [Measurement] {
        let library = folder.appendingPathComponent("library.json")
        let count = plan.libraryCount
        var opened: LibraryStore?
        let load = try await Measurement.measure("library.load", "加载 \(count) 张") {
            let store = LibraryStore()
            try await waitFor(store, "载入图库") { store.selectedAssetID != nil }
            opened = store
        }
        guard let store = opened, store.rolls.reduce(0, { $0 + $1.assets.count }) == count,
              !store.isLibraryWriteProtected, store.flushPendingSave() else {
            throw BenchmarkError("图库加载失败")
        }

        store.setRating(5)
        var save = try await Measurement.measure("library.save", "完整保存 \(count) 张") {
            guard store.flushPendingSave() else { throw BenchmarkError("保存失败") }
        }
        func verify(_ ratings: ClosedRange<Int>) throws -> Int {
            let data = try Data(contentsOf: library)
            let rolls = try JSONDecoder().decode([FilmRoll].self, from: data)
            guard rolls.reduce(0, { $0 + $1.assets.count }) == count,
                  let rating = rolls.first?.assets.first?.rating, ratings.contains(rating)
            else { throw BenchmarkError("图库记录或评分未落盘") }
            return data.count
        }
        save.libraryBytes = try verify(5...5)

        // The atomic replacement must happen while edits are still arriving.
        func inode() throws -> UInt64 {
            let attrs = try FileManager.default.attributesOfItem(atPath: library.path)
            guard let number = attrs[.systemFileNumber] as? NSNumber else { throw BenchmarkError("无法读取文件编号") }
            return number.uint64Value
        }
        let original = try inode()
        var longest = Duration.zero
        var checkpoint = try await Measurement.measure("library.checkpoint", "连续编辑 \(count) 张") {
            let start = ContinuousClock.now
            var last = start
            var edits = 0
            while true {
                store.setRating(edits % 4 + 1)
                edits += 1
                try await Task.sleep(for: .milliseconds(50))
                let now = ContinuousClock.now
                longest = max(longest, now - last)
                last = now
                if now - start >= .milliseconds(2100), try inode() != original { break }
                guard now - start < .seconds(60) else { throw BenchmarkError("检查点未落盘") }
            }
        }
        checkpoint.longestIntervalMS = longest.milliseconds
        _ = try verify(1...4)
        store.setRating(0)
        guard store.flushPendingSave() else { throw BenchmarkError("退出保存失败") }
        _ = try verify(0...0)
        return [load, save, checkpoint]
    }

    private static func runRender(_ plan: BenchmarkPlan, _ render: BenchmarkPlan.Render) async throws -> Measurement {
        var asset = try plan.renderAsset(render.size)
        let pipeline = ImagePipeline()
        // Observe delayed surface reclamation separately from the original
        // end sample. Keep the pipeline (and returned preview) alive throughout.
        func idleMemory() async throws -> Memory? {
            guard !plan.quick else { return nil }
            try await Task.sleep(for: .seconds(2))
            return try withExtendedLifetime(pipeline) { try Memory.read() }
        }
        if let dust = render.dust {
            asset.adjustments.healSpots = dust.spots
            let destination = plan.root.appendingPathComponent("\(render.id).tif")
            var measurement = try await Measurement.measure(render.id, "\(render.size) \(dust.name)") {
                _ = try await pipeline.export(asset: asset, to: destination, recipe: .archivalTIFF)
            }
            measurement.idle = try await idleMemory()
            try checkTIFF(destination, size: render.size)
            return measurement
        }
        var result: CGImage?
        var measurement = try await Measurement.measure(render.id, "细节 \(render.size) → \(plan.detailEdge)") {
            result = try await pipeline.detailPreview(for: asset, maxDimension: CGFloat(plan.detailEdge), allowFallback: false)
        }
        guard let image = result, max(image.width, image.height) == plan.detailEdge else {
            throw BenchmarkError("细节预览尺寸有误")
        }
        measurement.idle = try await idleMemory()
        try checkPixels(image)
        return measurement
    }
}
