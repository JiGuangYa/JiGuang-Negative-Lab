@testable import JNLStudio
import CoreGraphics
import Foundation
import JNLCore

/// Renders the sweep strip through each creative GPU stage on its own.
///
/// Loading a kernel only proves its function exists. If its signature ever
/// stops matching the arguments ImagePipeline passes, `apply` returns nil and
/// the pipeline falls back to the unedited image without any error. So every
/// stage must visibly change the picture area and leave the sprocket edge
/// untouched, on both the density and the legacy development paths.
enum CreativeKernelDiagnostics {
    private struct Failure: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    static func verify() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLCreativeKernels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("sweep-negative.tif")
        try RenderFixtures.writeSweepNegative(to: sourceURL)

        var creative = FilmAsset(url: sourceURL)
        try RenderFixtures.applyCreativeEdits(to: &creative)
        guard let linearMask = try RenderFixtures.linearLocalMask() else {
            throw Failure(message: "新建蒙版未使用线性曝光")
        }
        let edits = creative.adjustments
        let look = ColorLook(
            name: "Creative LUT",
            sourceFilename: "creative.cube",
            cube: try RenderFixtures.creativeCube()
        )
        let pipeline = ImagePipeline()

        for method in [NegativeConversionMethod.densityV1, .adaptiveLegacy] {
            var plain = FilmAsset(url: sourceURL)
            plain.isConverted = true
            plain.adjustments.negativeConversionMethod = method
            // Pin one analysis so every render shares the same aperture.
            let first = try await pipeline.preview(for: plain, maxDimension: 900)
            guard let analysis = first.analysis else {
                throw Failure(message: "合成齿孔条未生成片基分析（\(method.rawValue)）")
            }
            plain.filmAnalysis = analysis
            let reference = try Raster(try await pipeline.preview(for: plain, maxDimension: 900).image)

            // The test strip and the preset list draw from a kept scan.
            var changed = plain
            changed.adjustments.exposure = 0.4
            changed.adjustments.temperature = 500
            let direct = try Raster(try await pipeline.thumbnail(for: changed, maxDimension: 600))
            for _ in 0..<2 {
                let kept = try Raster(try await pipeline.variant(for: changed, sourceDimension: 900, maxDimension: 600))
                guard abs(kept.width - direct.width) <= 1, abs(kept.height - direct.height) <= 1 else {
                    throw Failure(message: "试条与缩略图尺寸不同（\(method.rawValue)）")
                }
                var difference = 0, count = 0
                for y in stride(from: 0.02, through: 0.98, by: 0.02) {
                    for x in stride(from: 0.02, through: 0.98, by: 0.02) {
                        difference += direct.distance(to: kept, x: x, y: y)
                        count += 1
                    }
                }
                guard difference <= count * 6 else { throw Failure(message: "试条与缩略图颜色不同（\(method.rawValue)）") }
            }
            await pipeline.releaseVariants()

            var whiteBalance = plain
            whiteBalance.adjustments.neutralWhiteBalance = edits.neutralWhiteBalance
            var localTone = plain
            localTone.adjustments.localAdjustments = edits.localAdjustments
            var grading = plain
            grading.adjustments.colorGrading = edits.colorGrading
            let stages: [(name: String, asset: FilmAsset)] = [
                ("区域白平衡", whiteBalance),
                ("局部蒙版", localTone),
                ("三向调色", grading)
            ]
            for stage in stages {
                let edited = try Raster(try await pipeline.preview(for: stage.asset, maxDimension: 900).image)
                try requireVisibleEdit(stage.name, method: method, from: reference, to: edited)
            }

            // Exercise the model flag through ImagePipeline, not just the kernel.
            var local = plain
            local.adjustments.localAdjustments = [linearMask]
            let linear = try Raster(try await pipeline.preview(for: local, maxDimension: 900).image)
            try requireVisibleEdit("线性曝光蒙版", method: method, from: reference, to: linear)
            local.adjustments.localAdjustments?[0].tone.exposureModel = nil
            let legacy = try Raster(try await pipeline.preview(for: local, maxDimension: 900).image)
            try requireVisibleEdit("切换局部曝光模型", method: method, from: legacy, to: linear)

            // Skin protection only runs after a creative look, and restores
            // the original colour on skin. Compare the look with and without it.
            let lookOnly = try Raster(
                try await pipeline.preview(for: plain, colorLook: look, maxDimension: 900).image
            )
            var protected = plain
            protected.adjustments.skinProtection = 1
            let protectedLook = try Raster(
                try await pipeline.preview(for: protected, colorLook: look, maxDimension: 900).image
            )
            try requireVisibleEdit("肤色保护", method: method, from: lookOnly, to: protectedLook)
        }
        print("✓ 区域白平衡、局部蒙版、三向调色与肤色保护内核各自改变主体画幅且不触及齿孔边框（密度与旧版路径）")
    }

    /// The picture area must change by more than rounding, the sprocket
    /// bands and side margins by at most 2 levels in total over RGB.
    private static func requireVisibleEdit(
        _ name: String,
        method: NegativeConversionMethod,
        from reference: Raster,
        to edited: Raster
    ) throws {
        guard reference.width == edited.width, reference.height == edited.height else {
            throw Failure(message: "\(name)改变了输出尺寸（\(method.rawValue)）")
        }
        let aperture = RenderFixtures.sweepAperture
        var pictureChange = 0
        for y in stride(from: aperture.y + 0.04, through: aperture.maxY - 0.04, by: 0.01) {
            for x in stride(from: aperture.x + 0.04, through: aperture.maxX - 0.04, by: 0.01) {
                pictureChange = max(pictureChange, reference.distance(to: edited, x: x, y: y))
            }
        }
        var edgeChange = 0
        for x in stride(from: 0.01, through: 0.99, by: 0.01) {
            for y in [aperture.y * 0.25, 1 - aperture.y * 0.25] {
                edgeChange = max(edgeChange, reference.distance(to: edited, x: x, y: y))
            }
        }
        for y in stride(from: aperture.y + 0.04, through: aperture.maxY - 0.04, by: 0.01) {
            for x in [aperture.x * 0.4, 1 - aperture.x * 0.4] {
                edgeChange = max(edgeChange, reference.distance(to: edited, x: x, y: y))
            }
        }
        guard pictureChange > 6 else {
            throw Failure(message: "GPU \(name)未改变主体画幅（\(method.rawValue)，最大变化 \(pictureChange)），内核可能未生效")
        }
        guard edgeChange <= 2 else {
            throw Failure(message: "GPU \(name)不应改变齿孔边框（\(method.rawValue)，最大变化 \(edgeChange)）")
        }
    }

    /// RGBA8 pixels of a rendered preview in its own colour space.
    private struct Raster {
        let width: Int
        let height: Int
        let pixels: [UInt8]

        init(_ image: CGImage) throws {
            width = image.width
            height = image.height
            guard let colorSpace = image.colorSpace,
                  let context = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw Failure(message: "无法读取预览像素")
            }
            context.setBlendMode(.copy)
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let data = context.data else { throw Failure(message: "预览像素为空") }
            pixels = Array(UnsafeBufferPointer(
                start: data.bindMemory(to: UInt8.self, capacity: width * height * 4),
                count: width * height * 4
            ))
        }

        /// Sum of absolute RGB differences at a normalised position.
        func distance(to other: Raster, x: Double, y: Double) -> Int {
            let column = min(width - 1, max(0, Int(x * Double(width))))
            let row = min(height - 1, max(0, Int(y * Double(height))))
            let offset = (row * width + column) * 4
            return (0..<3).reduce(0) { total, channel in
                total + abs(Int(pixels[offset + channel]) - Int(other.pixels[offset + channel]))
            }
        }
    }
}
