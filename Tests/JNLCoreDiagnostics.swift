import Foundation
import ImageIO
import JNLCore
import UniformTypeIdentifiers

private enum DiagnosticFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): message
        }
    }
}

@main
struct JNLCoreDiagnostics {
    static func main() async throws {
        let adjustments = FilmAdjustments()
        try require(adjustments.preserveSprockets, "默认应保留齿孔")
        try require(adjustments.borderTone == .warmWhite, "默认应使用暖白齿孔")

        for ext in ["nef", "cr3", "arw", "dng", "raf", "jpg", "png", "tiff"] {
            try require(ImagePipeline.supportedExtensions.contains(ext), "未支持格式：\(ext)")
        }

        let source = URL(fileURLWithPath: "/tmp/JNL-test.NEF")
        let roll = FilmRoll(name: "测试胶卷", assets: [FilmAsset(url: source)])
        let data = try JSONEncoder().encode(roll)
        let decoded = try JSONDecoder().decode(FilmRoll.self, from: data)
        try require(decoded == roll, "图库持久化往返不一致")

        var managedAsset = FilmAsset(url: source)
        managedAsset.trashedAt = Date(timeIntervalSince1970: 1_700_000_000)
        managedAsset.adjustments.rotationQuarterTurns = 1
        managedAsset.adjustments.isHorizontallyFlipped = true
        managedAsset.adjustments.neutralWhiteBalance = NeutralWhiteBalance(
            point: NormalizedPoint(x: 0.41, y: 0.62),
            sampledColor: RGBValue(red: 0.52, green: 0.44, blue: 0.38),
            gains: RGBValue(red: 0.91, green: 1.02, blue: 1.13),
            strength: 0.76
        )
        managedAsset.adjustments.localAdjustments = [
            RadialLocalAdjustment(
                id: UUID(uuidString: "14000000-0000-0000-0000-000000000014")!,
                mask: RadialMask(
                    center: NormalizedPoint(x: 0.42, y: 0.58),
                    radiusX: 0.23,
                    radiusY: 0.31,
                    feather: 0.61
                ),
                tone: LocalToneAdjustment(exposure: 0.4, tint: -0.1)
            )
        ]
        managedAsset.adjustments.skinProtection = 0.72
        let managedData = try JSONEncoder().encode(managedAsset)
        let decodedManagedAsset = try JSONDecoder().decode(FilmAsset.self, from: managedData)
        try require(decodedManagedAsset.trashedAt == managedAsset.trashedAt, "回收站状态持久化失败")
        try require(decodedManagedAsset.adjustments.rotationQuarterTurns == 1, "旋转状态持久化失败")
        try require(decodedManagedAsset.adjustments.isHorizontallyFlipped == true, "翻转状态持久化失败")
        try require(
            decodedManagedAsset.adjustments.neutralWhiteBalance
                == managedAsset.adjustments.neutralWhiteBalance,
            "区域白平衡持久化失败"
        )
        try require(
            decodedManagedAsset.adjustments.localAdjustments
                == managedAsset.adjustments.localAdjustments,
            "局部蒙版持久化失败"
        )
        try require(decodedManagedAsset.adjustments.skinProtection == 0.72, "肤色保护持久化失败")

        let sourceAssetID = UUID()
        let virtualCrop = NormalizedRect(x: 0.25, y: 0.10, width: 0.40, height: 0.80)
        let virtualAsset = FilmAsset(
            url: source,
            filename: "JNL-test-帧01.NEF",
            sourceCrop: virtualCrop,
            sourceAssetID: sourceAssetID,
            sourceFrameIndex: 1
        )
        let decodedVirtualAsset = try JSONDecoder().decode(
            FilmAsset.self,
            from: JSONEncoder().encode(virtualAsset)
        )
        try require(decodedVirtualAsset.isVirtualFrame, "虚拟画格标记持久化失败")
        try require(decodedVirtualAsset.sourceCrop == virtualCrop, "虚拟画格裁切框持久化失败")
        try require(decodedVirtualAsset.sourceAssetID == sourceAssetID, "虚拟画格原片关联持久化失败")
        try require(decodedVirtualAsset.filenameStem == "JNL-test-帧01", "虚拟画格导出名称异常")

        let expectedAperture = NormalizedRect(x: 0.18, y: 0.14, width: 0.76, height: 0.73)
        let synthetic = syntheticNegative(width: 160, height: 120, aperture: expectedAperture)
        let syntheticAnalysis = FilmFrameAnalyzer.analyze(rgba8: synthetic, width: 160, height: 120)
        try require(syntheticAnalysis.confidence >= 0.18, "合成底片画幅识别置信度过低")
        try require(abs(syntheticAnalysis.aperture.x - expectedAperture.x) < 0.07, "合成底片左边界识别异常")
        try require(abs(syntheticAnalysis.aperture.y - expectedAperture.y) < 0.07, "合成底片上边界识别异常")
        try require(abs(syntheticAnalysis.aperture.maxX - expectedAperture.maxX) < 0.07, "合成底片右边界识别异常")
        try require(abs(syntheticAnalysis.aperture.maxY - expectedAperture.maxY) < 0.07, "合成底片下边界识别异常")
        try require(syntheticAnalysis.apertureSampleCount > 4_000, "合成底片主体采样不足")

        let flatPixels = [UInt8](repeating: 112, count: 160 * 120 * 4)
        let flatAnalysis = FilmFrameAnalyzer.analyze(rgba8: flatPixels, width: 160, height: 120)
        try require(flatAnalysis.confidence < 0.18, "无边界图像不应报告可靠画幅")
        try require(flatAnalysis.aperture == .nearlyFullFrame, "无边界图像应安全回退为近全画面")

        var analysisAsset = FilmAsset(url: source)
        var manuallyAdjustedAnalysis = syntheticAnalysis
        manuallyAdjustedAnalysis.setManualAperture(
            NormalizedRect(x: 0.20, y: 0.16, width: 0.70, height: 0.68)
        )
        analysisAsset.filmAnalysis = manuallyAdjustedAnalysis
        let analysisData = try JSONEncoder().encode(analysisAsset)
        let decodedAnalysisAsset = try JSONDecoder().decode(FilmAsset.self, from: analysisData)
        try require(decodedAnalysisAsset.filmAnalysis == manuallyAdjustedAnalysis, "片基分析持久化失败")
        try require(
            decodedAnalysisAsset.filmAnalysis?.isManuallyAdjusted == true,
            "手动画幅覆盖持久化失败"
        )

        let batch = BatchOperationState(
            kind: .conversion,
            total: 8,
            completed: 3,
            failed: 1,
            currentFilename: "0004.NEF"
        )
        try require(batch.isRunning, "批处理状态未正确启动")
        try require(abs(batch.fractionCompleted - 0.375) < 0.000_1, "批处理进度计算错误")

        let queuedDestination = URL(fileURLWithPath: "/tmp/JNL-export-JNL.tif")
        let runningJob = ExportJob(
            asset: managedAsset,
            destinationURL: queuedDestination,
            recipe: .archivalTIFF,
            status: .running
        )
        var queueDocument = try JSONDecoder().decode(
            ExportQueueDocument.self,
            from: JSONEncoder().encode(
                ExportQueueDocument(lastRecipe: .archivalTIFF, jobs: [runningJob])
            )
        )
        queueDocument.recoverInterruptedJobs()
        try require(queueDocument.jobs.first?.status == .queued, "中断的导出任务未恢复排队")
        try require(queueDocument.jobs.first?.recipe.bitDepth == .sixteen, "导出任务位深持久化失败")
        try require(queueDocument.lastRecipe.colorSpace == .displayP3, "最近导出配方持久化失败")
        try require(
            queueDocument.jobs.first?.asset.adjustments.localAdjustments
                == managedAsset.adjustments.localAdjustments,
            "导出队列未固定局部蒙版快照"
        )
        var changedAfterQueue = managedAsset
        changedAfterQueue.adjustments.localAdjustments = nil
        try require(
            queueDocument.jobs.first?.asset.adjustments.localAdjustments?.count == 1,
            "照片后续修改不应改变已排队任务快照"
        )

        let sample = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("ShareDesktop/胶卷翻拍/胶卷 001/00_原片/胶卷001-0001.NEF")
        if FileManager.default.fileExists(atPath: sample.path) {
            var asset = FilmAsset(url: sample)
            asset.isConverted = true
            let pipeline = ImagePipeline()
            let thumbnailFrame = try await pipeline.thumbnailFrame(for: asset)
            let frame = try await pipeline.preview(for: asset, maxDimension: 900)
            try require(frame.image.width > 500, "NEF 显影宽度异常")
            try require(frame.image.height > 300, "NEF 显影高度异常")
            try require(frame.histogram.red.contains { $0 > 0 }, "红通道直方图为空")
            try require(frame.histogram.green.contains { $0 > 0 }, "绿通道直方图为空")
            try require(frame.histogram.blue.contains { $0 > 0 }, "蓝通道直方图为空")

            let sourceMetadata = await pipeline.metadata(for: asset)
            var virtualFrameAsset = FilmAsset(
                url: sample,
                filename: "胶卷001-0001-帧01.NEF",
                isConverted: true,
                sourceCrop: NormalizedRect(x: 0.08, y: 0.12, width: 0.42, height: 0.74),
                sourceAssetID: asset.id,
                sourceFrameIndex: 1
            )
            let virtualFrame = try await pipeline.preview(for: virtualFrameAsset, maxDimension: 900)
            let virtualMetadata = await pipeline.metadata(for: virtualFrameAsset)
            let expectedVirtualAspect = (
                Double(sourceMetadata.pixelWidth) * 0.42
            ) / (
                Double(sourceMetadata.pixelHeight) * 0.74
            )
            let virtualAspect = Double(virtualFrame.image.width) / Double(virtualFrame.image.height)
            try require(abs(virtualAspect - expectedVirtualAspect) < 0.03, "虚拟画格预览裁切比例异常")
            try require(
                abs(Double(virtualMetadata.pixelWidth) / Double(sourceMetadata.pixelWidth) - 0.42) < 0.001,
                "虚拟画格宽度元数据异常"
            )
            try require(
                abs(Double(virtualMetadata.pixelHeight) / Double(sourceMetadata.pixelHeight) - 0.74) < 0.001,
                "虚拟画格高度元数据异常"
            )
            virtualFrameAsset.adjustments.rotationQuarterTurns = 1
            let rotatedVirtualMetadata = await pipeline.metadata(for: virtualFrameAsset)
            try require(
                rotatedVirtualMetadata.pixelWidth == virtualMetadata.pixelHeight
                    && rotatedVirtualMetadata.pixelHeight == virtualMetadata.pixelWidth,
                "虚拟画格旋转元数据异常"
            )
            virtualFrameAsset.adjustments.rotationQuarterTurns = nil
            if let analysis = frame.analysis {
                guard let thumbnailAnalysis = thumbnailFrame.analysis else {
                    throw DiagnosticFailure.failed("真实 NEF 缩略图未生成片基分析")
                }
                try require(
                    abs(thumbnailAnalysis.aperture.x - analysis.aperture.x) < 0.04
                        && abs(thumbnailAnalysis.aperture.y - analysis.aperture.y) < 0.04
                        && abs(thumbnailAnalysis.aperture.width - analysis.aperture.width) < 0.04
                        && abs(thumbnailAnalysis.aperture.height - analysis.aperture.height) < 0.04,
                    "缩略图与预览的自动画幅不一致"
                )
                try require(
                    abs(thumbnailAnalysis.low.average - analysis.low.average) < 0.08
                        && abs(thumbnailAnalysis.high.average - analysis.high.average) < 0.08,
                    "缩略图与预览的 Dmin/Dmax 分析不一致"
                )
                try require(analysis.apertureSampleCount > 1_000, "真实 NEF 画幅采样不足")
                try require(analysis.aperture.width > 0.50, "真实 NEF 画幅宽度异常")
                try require(analysis.aperture.height > 0.45, "真实 NEF 画幅高度异常")
                print(
                    String(
                        format: "✓ 自动画幅 %.1f%% × %.1f%%，置信度 %.0f%%，片基采样 %d 点",
                        analysis.aperture.width * 100,
                        analysis.aperture.height * 100,
                        analysis.confidence * 100,
                        analysis.filmBaseSampleCount
                    )
                )

                asset.filmAnalysis = analysis
                asset.adjustments.preserveSprockets = false
                let croppedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
                try require(croppedFrame.image.width < frame.image.width, "关闭齿孔后应按自动画幅收窄图像")
                try require(croppedFrame.image.height < frame.image.height, "关闭齿孔后应按自动画幅降低图像高度")
                let expectedAspect = (
                    Double(frame.image.width) * analysis.aperture.width
                ) / (
                    Double(frame.image.height) * analysis.aperture.height
                )
                let croppedAspect = Double(croppedFrame.image.width) / Double(croppedFrame.image.height)
                try require(abs(croppedAspect - expectedAspect) < 0.03, "自动画幅裁切比例异常")

                var manualAnalysis = analysis
                let automaticInsets = FilmApertureInsets(aperture: analysis.aperture)
                let manualAperture = automaticInsets
                    .setting(.left, to: automaticInsets.left + 0.04)
                    .setting(.right, to: automaticInsets.right + 0.03)
                    .setting(.top, to: automaticInsets.top + 0.02)
                    .aperture()
                manualAnalysis.setManualAperture(manualAperture)
                asset.filmAnalysis = manualAnalysis
                let manuallyCroppedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
                let manualAspect = (
                    Double(frame.image.width) * manualAperture.width
                ) / (
                    Double(frame.image.height) * manualAperture.height
                )
                try require(
                    manuallyCroppedFrame.image.width < croppedFrame.image.width,
                    "手动收紧左右边界后图像宽度未变化"
                )
                try require(
                    abs(Double(manuallyCroppedFrame.image.width) / Double(manuallyCroppedFrame.image.height) - manualAspect) < 0.03,
                    "手动画幅裁切比例异常"
                )
                manualAnalysis.setManualAperture(nil)
                try require(manualAnalysis.effectiveAperture == analysis.aperture, "恢复自动画幅失败")
                asset.filmAnalysis = analysis
                asset.adjustments.preserveSprockets = true
            } else {
                throw DiagnosticFailure.failed("真实 NEF 未生成片基分析")
            }

            asset.adjustments.rotationQuarterTurns = 1
            let rotatedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
            try require(rotatedFrame.image.width == frame.image.height, "90° 旋转后的宽度异常")
            try require(rotatedFrame.image.height == frame.image.width, "90° 旋转后的高度异常")
            asset.adjustments.rotationQuarterTurns = nil

            asset.filmAnalysis = frame.analysis
            let sourceCenter = try sampleRGB(frame.image, x: 0.5, y: 0.5)
            let sourceEdge = try sampleRGB(frame.image, x: 0.01, y: 0.01)
            let whiteBalance = try await pipeline.sampleNeutralWhiteBalance(
                for: asset,
                at: NormalizedPoint(x: 0.5, y: 0.5)
            )
            asset.adjustments.neutralWhiteBalance = whiteBalance
            asset.adjustments.localAdjustments = [
                RadialLocalAdjustment(
                    mask: RadialMask(
                        center: NormalizedPoint(x: 0.5, y: 0.5),
                        radiusX: 0.22,
                        radiusY: 0.28,
                        feather: 0.55
                    ),
                    tone: LocalToneAdjustment(
                        exposure: 0.35,
                        saturation: 0.18,
                        temperature: 0.15
                    )
                )
            ]
            asset.adjustments.skinProtection = 0.72
            let localizedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
            let localizedCenter = try sampleRGB(localizedFrame.image, x: 0.5, y: 0.5)
            let localizedEdge = try sampleRGB(localizedFrame.image, x: 0.01, y: 0.01)
            try require(colorDistance(sourceCenter, localizedCenter) > 4, "GPU 局部调整未改变主体画幅")
            try require(colorDistance(sourceEdge, localizedEdge) <= 2, "GPU 局部调整不应改变齿孔边框")

            asset.adjustments.colorGrading = ThreeWayColorGrading(
                shadows: TonalColorAdjustment(hueDegrees: 215, amount: 0.12),
                midtones: TonalColorAdjustment(hueDegrees: 28, amount: 0.30),
                highlights: TonalColorAdjustment(hueDegrees: 48, amount: 0.10)
            )
            let gradedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
            let gradedCenter = try sampleRGB(gradedFrame.image, x: 0.5, y: 0.5)
            try require(colorDistance(localizedCenter, gradedCenter) > 2, "GPU 三向调色未改变主体画幅")
            let gradedEdge = try sampleRGB(gradedFrame.image, x: 0.01, y: 0.01)
            try require(colorDistance(sourceEdge, gradedEdge) <= 2, "GPU 三向调色不应改变齿孔边框")

            asset.adjustments.colorGrading = nil
            let creativeCube = try diagnosticCube()
            let diagnosticLook = ColorLook(
                name: "Diagnostic LUT",
                sourceFilename: "diagnostic.cube",
                cube: creativeCube
            )
            let lutFrame = try await pipeline.preview(
                for: asset,
                colorLook: diagnosticLook,
                maxDimension: 900
            )
            let lutCenter = try sampleRGB(lutFrame.image, x: 0.5, y: 0.5)
            let lutEdge = try sampleRGB(lutFrame.image, x: 0.01, y: 0.01)
            try require(colorDistance(localizedCenter, lutCenter) > 4, "Cube LUT 未改变主体画幅")
            try require(colorDistance(sourceEdge, lutEdge) <= 2, "Cube LUT 不应改变齿孔边框")

            let exportFolder = FileManager.default.temporaryDirectory
                .appendingPathComponent("JNLDiagnostics-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: exportFolder) }

            let exportURL = exportFolder.appendingPathComponent("diagnostic-JNL.jpg")
            try await pipeline.export(asset: asset, to: exportURL)
            let attributes = try FileManager.default.attributesOfItem(atPath: exportURL.path)
            let exportBytes = attributes[.size] as? NSNumber
            try require(exportBytes?.intValue ?? 0 > 100_000, "全尺寸 JPEG 导出文件异常")

            let lutExportURL = exportFolder.appendingPathComponent("diagnostic-LUT-JNL.jpg")
            try await pipeline.export(
                asset: asset,
                colorLook: diagnosticLook,
                to: lutExportURL
            )
            let lutExportAttributes = try FileManager.default.attributesOfItem(atPath: lutExportURL.path)
            let lutExportBytes = lutExportAttributes[.size] as? NSNumber
            try require(lutExportBytes?.intValue ?? 0 > 100_000, "带 LUT 的全尺寸 JPEG 导出异常")

            let virtualExportURL = exportFolder.appendingPathComponent("diagnostic-帧01-JNL.jpg")
            try await pipeline.export(asset: virtualFrameAsset, to: virtualExportURL)
            guard
                let virtualSource = CGImageSourceCreateWithURL(virtualExportURL as CFURL, nil),
                let virtualProperties = CGImageSourceCopyPropertiesAtIndex(
                    virtualSource,
                    0,
                    nil
                ) as? [CFString: Any]
            else {
                throw DiagnosticFailure.failed("虚拟画格 JPEG 导出无法读取")
            }
            let exportedVirtualWidth = virtualProperties[kCGImagePropertyPixelWidth] as? Int ?? 0
            let exportedVirtualHeight = virtualProperties[kCGImagePropertyPixelHeight] as? Int ?? 0
            try require(
                abs(exportedVirtualWidth - virtualMetadata.pixelWidth) <= 1
                    && abs(exportedVirtualHeight - virtualMetadata.pixelHeight) <= 1,
                "虚拟画格全尺寸导出尺寸异常"
            )
            let tiffExportURL = exportFolder.appendingPathComponent("diagnostic-16bit-P3-JNL.tif")
            try await pipeline.export(
                asset: virtualFrameAsset,
                to: tiffExportURL,
                recipe: .archivalTIFF
            )
            guard
                let tiffSource = CGImageSourceCreateWithURL(tiffExportURL as CFURL, nil),
                let tiffProperties = CGImageSourceCopyPropertiesAtIndex(
                    tiffSource,
                    0,
                    nil
                ) as? [CFString: Any]
            else {
                throw DiagnosticFailure.failed("16-bit TIFF 导出无法读取")
            }
            let tiffDepth = tiffProperties[kCGImagePropertyDepth] as? Int ?? 0
            let tiffProfile = tiffProperties[kCGImagePropertyProfileName] as? String ?? ""
            try require(tiffDepth == 16, "TIFF 导出位深不是 16-bit")
            try require(tiffProfile.localizedCaseInsensitiveContains("P3"), "TIFF 未嵌入 Display P3 配置")
            print("✓ 真实 NEF 解码、去色罩、齿孔保留和直方图检查通过")
            print("✓ GPU 区域白平衡、局部蒙版、肤色保护、三向调色与 Cube LUT 检查通过")
            print("✓ 全尺寸 JPEG 与 16-bit Display P3 TIFF 导出检查通过")
        } else {
            print("– 未找到个人 NEF 样片，跳过真实 RAW 集成检查")
        }

        print("✓ JNL Core Diagnostics 全部通过")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw DiagnosticFailure.failed(message) }
    }

    private static func diagnosticCube() throws -> CubeLUT {
        var values: [RGBValue] = []
        for blue in 0...1 {
            for green in 0...1 {
                for red in 0...1 {
                    values.append(
                        RGBValue(
                            red: min(1, Double(red) * 0.82 + 0.10),
                            green: Double(green) * 0.84,
                            blue: min(1, Double(blue) * 1.06)
                        )
                    )
                }
            }
        }
        return try CubeLUT(title: "Diagnostic LUT", size: 2, values: values)
    }

    private static func sampleRGB(_ image: CGImage, x: Double, y: Double) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法建立像素诊断画布") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let column = min(width - 1, max(0, Int((Double(width - 1) * x).rounded())))
        let row = min(height - 1, max(0, Int((Double(height - 1) * y).rounded())))
        let offset = (row * width + column) * 4
        return Array(pixels[offset..<(offset + 3)])
    }

    private static func colorDistance(_ lhs: [UInt8], _ rhs: [UInt8]) -> Int {
        zip(lhs, rhs).reduce(0) { partial, pair in
            partial + abs(Int(pair.0) - Int(pair.1))
        }
    }

    private static func syntheticNegative(
        width: Int,
        height: Int,
        aperture: NormalizedRect
    ) -> [UInt8] {
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        let minX = Int(aperture.x * Double(width))
        let maxX = Int(aperture.maxX * Double(width))
        let minY = Int(aperture.y * Double(height))
        let maxY = Int(aperture.maxY * Double(height))

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let inAperture = x >= minX && x < maxX && y >= minY && y < maxY
                if inAperture {
                    pixels[offset] = UInt8(75 + (x * 3 + y) % 70)
                    pixels[offset + 1] = UInt8(40 + (x + y * 2) % 58)
                    pixels[offset + 2] = UInt8(62 + (x * 2 + y * 3) % 64)
                } else {
                    let isSprocketBand = y < minY || y >= maxY
                    let isHole = isSprocketBand && x > minX && x < maxX
                        && ((x - minX) / 10) % 2 == 0
                        && (y < max(2, minY - 5) || y > min(height - 3, maxY + 4))
                    if isHole {
                        pixels[offset] = 245
                        pixels[offset + 1] = 245
                        pixels[offset + 2] = 242
                    } else {
                        pixels[offset] = 205
                        pixels[offset + 1] = 112
                        pixels[offset + 2] = 82
                    }
                }
                pixels[offset + 3] = 255
            }
        }
        return pixels
    }
}
