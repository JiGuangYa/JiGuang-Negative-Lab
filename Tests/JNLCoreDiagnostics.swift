@testable import JNLStudio
import Foundation
import CoreImage
import ImageIO
import JNLCore
import Metal
import Synchronization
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

        let flatFieldProfile = diagnosticFlatFieldProfile(
            sourcePixelWidth: 160,
            sourcePixelHeight: 96
        )
        let calibratedRoll = FilmRoll(
            id: UUID(uuidString: "16000000-0000-0000-0000-000000000016")!,
            name: "含平场的胶卷",
            createdAt: Date(timeIntervalSince1970: 1_710_000_000),
            sourceFolder: URL(fileURLWithPath: "/tmp/JNL-calibrated-roll"),
            filmStock: "Kodak Gold 200",
            flatFieldProfile: flatFieldProfile,
            assets: [FilmAsset(url: source)]
        )
        let calibratedRollData = try JSONEncoder().encode(calibratedRoll)
        let decodedCalibratedRoll = try JSONDecoder().decode(
            FilmRoll.self,
            from: calibratedRollData
        )
        try require(decodedCalibratedRoll == calibratedRoll, "胶卷平场配置持久化往返不一致")
        try require(
            decodedCalibratedRoll.flatFieldProfile?.renderRevision
                == flatFieldProfile.renderRevision,
            "胶卷平场渲染修订号持久化失败"
        )
        try require(
            decodedCalibratedRoll.flatFieldProfile?.log2GainData
                == flatFieldProfile.log2GainData,
            "胶卷平场网格持久化失败"
        )

        var legacyRollObject = try requireValue(
            JSONSerialization.jsonObject(with: calibratedRollData) as? [String: Any],
            "无法构造旧版 FilmRoll JSON"
        )
        legacyRollObject.removeValue(forKey: "flatFieldProfile")
        let legacyRollData = try JSONSerialization.data(withJSONObject: legacyRollObject)
        let decodedLegacyRoll = try JSONDecoder().decode(FilmRoll.self, from: legacyRollData)
        try require(decodedLegacyRoll.id == calibratedRoll.id, "旧 FilmRoll JSON 胶卷标识迁移失败")
        try require(decodedLegacyRoll.assets == calibratedRoll.assets, "旧 FilmRoll JSON 照片迁移失败")
        try require(decodedLegacyRoll.flatFieldProfile == nil, "旧 FilmRoll JSON 应将缺失平场解码为 nil")
        print("✓ FilmRoll 新平场数据与旧版无平场 JSON 兼容性通过")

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
                tone: LocalToneAdjustment(exposure: 0.4, tint: -0.1, exposureModel: nil)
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

        let unavailableKernels = PipelineKernels.shared.unavailableFunctions
        try require(
            unavailableKernels.isEmpty,
            "预编译 Metal Core Image 内核加载失败：\(unavailableKernels.joined(separator: ", "))"
        )
        try require(
            PipelineKernels(metalLibrary: Data([0x4d, 0x54, 0x4c, 0x42])).unavailableFunctions.count == 18,
            "损坏的 Metal 库应让每个内核单独回退"
        )
        print("✓ 18 个预编译 Metal Core Image 内核全部加载，损坏的库逐个回退")
        try await verifyRAWHighlightHeadroom()
        try await verifyRAWOrientationGeometry()
        try await verifyRAWSource()
        try verifyLocalExposure()
        try await CreativeKernelDiagnostics.verify()

        try await verifySyntheticDensityGPUParity()
        try await verifyLongEdgeExport()
        try await verifyGeometryCorrectionAlignment()
        try await verifyDustRemovalAndCrop()
        try await verifyHealGroupsKeepEachOthersRepairs()
        try verifySparseHealPixels()
        try verifyHealPageReplacement()
        try verifyRawHealPrecision()
        try verifyHealBuffers()
        try await verifyHealPreviewReuse()
        try await verifyCropWithFilmEdge()
        try await verifyHealParityAcrossSizes()
        try await verifyColorChartCalibrationParity()
        try verifyFlatFieldRowOrderContract()
        try await verifyFlatFieldEXIFOrientationContract()
        try await verifyFlatFieldPipelineContracts()
        try await verifyCoreImageReadbackRowOrder()
        try await verifyColorLookDomainUsesEncodedValues()
        try await verifyApertureCropUsesWholePixels()
        try await verifyToneLevelsAndHistogram()

        let queuedDestination = URL(fileURLWithPath: "/tmp/JNL-export-JNL.tif")
        let runningJob = ExportJob(
            asset: managedAsset,
            flatFieldProfile: flatFieldProfile,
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
        try require(queueDocument.schemaVersion == 3, "导出队列应使用 schema 3")
        try require(
            queueDocument.jobs.first?.flatFieldProfile == flatFieldProfile,
            "schema 3 导出队列未持久化平场快照"
        )
        var changedAfterQueue = managedAsset
        changedAfterQueue.adjustments.localAdjustments = nil
        try require(
            queueDocument.jobs.first?.asset.adjustments.localAdjustments?.count == 1,
            "照片后续修改不应改变已排队任务快照"
        )
        var replacementProfile = flatFieldProfile
        replacementProfile.renderRevision = UUID()
        replacementProfile.isEnabled = false
        try require(
            queueDocument.jobs.first?.flatFieldProfile?.renderRevision
                == flatFieldProfile.renderRevision,
            "胶卷后续替换或停用平场不应改变已排队快照"
        )
        try require(
            queueDocument.jobs.first?.flatFieldProfile != replacementProfile,
            "导出队列平场快照意外跟随后续修改"
        )

        var legacyQueueObject = try requireValue(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(
                    ExportQueueDocument(
                        schemaVersion: 1,
                        lastRecipe: .archivalTIFF,
                        jobs: [runningJob]
                    )
                )
            ) as? [String: Any],
            "无法构造 schema 1 导出队列 JSON"
        )
        if var jobs = legacyQueueObject["jobs"] as? [[String: Any]], !jobs.isEmpty {
            jobs[0].removeValue(forKey: "flatFieldProfile")
            legacyQueueObject["jobs"] = jobs
        }
        let legacyQueueData = try JSONSerialization.data(withJSONObject: legacyQueueObject)
        var legacyQueue = try JSONDecoder().decode(ExportQueueDocument.self, from: legacyQueueData)
        try require(legacyQueue.schemaVersion == 1, "schema 1 导出队列版本迁移失败")
        try require(legacyQueue.jobs.first?.flatFieldProfile == nil, "schema 1 缺失平场应解码为 nil")
        legacyQueue.recoverInterruptedJobs()
        try require(legacyQueue.jobs.first?.status == .queued, "schema 1 中断任务恢复失败")
        try verifyQueueSnapshots()
        print("✓ ExportQueue schema 1/2/3 兼容、快照去重和引用损坏隔离通过")

        let publicSample = ProcessInfo.processInfo.environment["JNL_PUBLIC_NEGATIVE_SAMPLE"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Tests/.fixture-cache/KodakEktar100GrainScan04-960.png")
        if FileManager.default.fileExists(atPath: publicSample.path) {
            var publicAsset = FilmAsset(url: publicSample)
            publicAsset.isConverted = true
            publicAsset.adjustments.negativeConversionMethod = .densityV1
            let publicPipeline = ImagePipeline()
            let publicFrame = try await publicPipeline.preview(for: publicAsset, maxDimension: 900)
            let publicMetadata = await publicPipeline.metadata(for: publicAsset)
            try require(publicMetadata.pixelWidth == 960, "CC0 Ektar 样片宽度异常")
            try require(publicMetadata.pixelHeight == 625, "CC0 Ektar 样片高度异常")
            try require(publicFrame.image.width >= 850, "CC0 Ektar 预览尺寸异常")
            let publicAnalysis = try requireValue(
                publicFrame.analysis,
                "CC0 Ektar 样片未生成片基分析"
            )
            let density = try requireValue(
                publicAnalysis.densityStatistics,
                "CC0 Ektar 样片未生成 Float32 密度统计"
            )
            try require(density.apertureSampleCount > 1_000, "CC0 Ektar Float32 密度采样不足")
            try require(
                density.filmBaseLinear.red.isFinite
                    && density.maximumDensityLinear.red.isFinite,
                "CC0 Ektar 密度统计含非有限值"
            )
            let reference = try await publicPipeline.sampleDensityReference(
                for: publicAsset,
                at: .center,
                sampleRadius: 0.002
            )
            try require(reference.linearRGB.average > 0, "CC0 Ektar 线性取样失败")
            try require(
                abs(reference.linearRGB.red - 0.4160) < 0.01
                    && abs(reference.linearRGB.green - 0.1453) < 0.01
                    && abs(reference.linearRGB.blue - 0.0993) < 0.01,
                "Ektar 红外第四通道错误地预乘或改变了可见 RGB"
            )
            let rgba = try sampleRGBA(publicFrame.image, x: 0.5, y: 0.5)
            try require(rgba[3] == 255, "Ektar 红外第四通道不应成为显示透明度")
            try require(publicFrame.histogram.red.contains { $0 > 0 }, "CC0 Ektar 红通道直方图为空")
            print("✓ CC0 Kodak Ektar 100 负片的 16-bit/IRα/Float32 密度检查通过")
            try await verifyPublicInfraredDustRemoval(at: publicSample)
        } else if ProcessInfo.processInfo.environment["JNL_REQUIRE_PUBLIC_FIXTURE"] == "1" {
            throw DiagnosticFailure.failed("未找到必需的 CC0 Ektar 样片，请先运行 ./scripts/fetch-public-fixtures.sh")
        } else {
            print("– CC0 公开样片未缓存；可运行 ./scripts/fetch-public-fixtures.sh 启用集成检查")
        }

        let colorCheckerSample = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Tests/.fixture-cache/DirtPath-colorchecker-960.png")
        if FileManager.default.fileExists(atPath: colorCheckerSample.path) {
            try await verifyPublicColorCheckerGroundTruth(at: colorCheckerSample)
        } else if ProcessInfo.processInfo.environment["JNL_REQUIRE_PUBLIC_FIXTURE"] == "1" {
            throw DiagnosticFailure.failed("未找到必需的 CC0 ColorChecker 样片，请先运行 ./scripts/fetch-public-fixtures.sh")
        }

        let sample = ProcessInfo.processInfo.environment["JNL_REAL_RAW_SAMPLE"]
            .map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: "/tmp/JNL-optional-real-negative.NEF")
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
            // A RAW flagged as turned (orientation 5–8) renders in the
            // sensor's proportions; the reported size has to say the same.
            let renderedAspect = Double(frame.image.width) / Double(frame.image.height)
            let reportedAspect = Double(sourceMetadata.pixelWidth) / Double(max(1, sourceMetadata.pixelHeight))
            try require(
                abs(renderedAspect / reportedAspect - 1) < 0.01,
                String(format: "报告的尺寸比例 %.3f 与渲染画面 %.3f 不一致", reportedAspect, renderedAspect)
            )
            var virtualFrameAsset = FilmAsset(
                url: sample,
                filename: "胶卷001-0001-帧01.NEF",
                isConverted: true,
                sourceCrop: NormalizedRect(x: 0.08, y: 0.12, width: 0.42, height: 0.74),
                sourceAssetID: asset.id,
                sourceFrameIndex: 1
            )
            let virtualFrame = try await pipeline.preview(for: virtualFrameAsset, maxDimension: 900)
            // Decoded for the frame, not for the whole original: the long
            // edge reaches the requested size.
            try require(
                max(virtualFrame.image.width, virtualFrame.image.height) >= 880,
                "虚拟画格预览长边仅 \(max(virtualFrame.image.width, virtualFrame.image.height)) px，应接近请求的 900 px"
            )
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
                        temperature: 0.15,
                        exposureModel: nil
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
            print("– 未设置 JNL_REAL_RAW_SAMPLE，跳过可选 RAW 集成检查")
        }

        print("✓ JNL Core Diagnostics 全部通过")
    }

    /// Inject a synthetic DNG into the same RAW configuration used in production.
    /// The filter must keep extended linear output instead of display gamut mapping.
    private static func verifyRAWHighlightHeadroom() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLRAWHeadroom-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = try writeHeadroomDNG(in: folder)
        let raw = try requireValue(CIRAWFilter(imageURL: url), "无法打开合成 DNG")
        ImagePipeline.configureRAWForLinearOutput(raw, revision: .legacy)
        let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
        func maxOutput(_ raw: CIRAWFilter) -> Float {
            guard let image = raw.outputImage else { return 0 }
            let e = image.extent.integral
            let width = max(1, Int(e.width)), height = max(1, Int(e.height))
            var pixels = [Float](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &pixels, rowBytes: width * 16, bounds: e, format: .RGBAf, colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!)
            return pixels.reduce(0) { max($0, $1) }
        }
        let legacyMaximum = maxOutput(raw)
        ImagePipeline.configureRAWForLinearOutput(raw, revision: .extendedHighlights)
        let extendedMaximum = maxOutput(raw)
        print("RAW synthetic maxima legacy=\(legacyMaximum) extended=\(extendedMaximum)")
        ImagePipeline.configureRAWForLinearOutput(raw, revision: .legacy)
        try require(raw.boostAmount == 0, "RAW boost 未关闭")
        try require(raw.localToneMapAmount == 0, "RAW 局部色调映射未关闭")
        try require(raw.extendedDynamicRangeAmount == 0, "旧 RAW 扩展动态范围应关闭")
        ImagePipeline.configureRAWForLinearOutput(raw, revision: .extendedHighlights)
        try require(raw.extendedDynamicRangeAmount == 1, "新 RAW 扩展动态范围未打开")
        try require(raw.isGamutMappingEnabled, "RAW 显示色域映射状态异常")
        print("✓ 合成 DNG 的旧/新 RAW 配置分别保持历史范围和扩展线性高光")
    }

    private static func writeHeadroomDNG(in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent("headroom.dng")
        let width = 768, height = 512
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
            withUnsafeBytes(of: value.littleEndian) { Data($0) }
        }
        var entries = [(tag: Int, type: Int, count: Int, data: Data)]()
        func short(_ tag: Int, _ value: Int) { entries.append((tag, 3, 1, bytes(UInt16(value)))) }
        func long(_ tag: Int, _ value: Int) { entries.append((tag, 4, 1, bytes(UInt32(value)))) }
        long(254, 0); long(256, width); long(257, height); short(258, 16)
        short(259, 1); short(262, 32803); long(273, 0); short(274, 1); short(277, 1)
        long(278, height); long(279, width * height * 2); short(284, 1)
        entries.append((33421, 3, 2, Data([2, 0, 2, 0])))
        entries.append((33422, 1, 4, Data([0, 1, 1, 2])))
        entries.append((50706, 1, 4, Data([1, 4, 0, 0])))
        entries.append((50707, 1, 4, Data([1, 1, 0, 0])))
        entries.append((50708, 2, 8, Data("JNL RAW\0".utf8)))
        long(50717, 1)
        var matrix = Data()
        for i in 0..<9 { matrix += bytes(Int32(i % 4 == 0 ? 1 : 0)) + bytes(Int32(1)) }
        entries.append((50721, 10, 9, matrix))
        entries.append((50728, 5, 3, (0..<6).reduce(into: Data()) { data, _ in data += bytes(UInt32(1)) }))
        short(50778, 21)
        var data = Data([73, 73, 42, 0, 8, 0, 0, 0]) + bytes(UInt16(entries.count))
        let start = data.count + entries.count * 12 + 4
        let offset = start + entries.filter { $0.data.count > 4 }.reduce(0) { $0 + $1.data.count }
        var extra = Data()
        for (tag, type, count, value) in entries {
            data += bytes(UInt16(tag)) + bytes(UInt16(type)) + bytes(UInt32(count))
            if tag == 273 { data += bytes(UInt32(offset)) }
            else if value.count > 4 { data += bytes(UInt32(start + extra.count)); extra += value }
            else { data += value + Data(repeating: 0, count: 4 - value.count) }
        }
        data += bytes(UInt32(0)) + extra
        var samples = Data()
        for y in 0..<height {
            for x in 0..<width {
                let value = UInt16(min(65_535, 60_000 + (x * 5_000 / max(1, width - 1)) + (y * 500 / max(1, height - 1))))
                samples += bytes(value)
            }
        }
        data += samples
        try data.write(to: url)
        return url
    }

    private static func verifyRAWOrientationGeometry() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("sensor.png")
        let w = 384, h = 256
        var pixels = syntheticNegative(width: w, height: h, aperture: .nearlyFullFrame)
        // A dark speck at (1/4, 3/8) in bottom-left source coordinates.
        for y in 157...162 {
            for x in 93...98 {
                let i = (y * w + x) * 4
                pixels[i] = 2
                pixels[i + 1] = 2
                pixels[i + 2] = 2
            }
        }
        try writeRGBA8PNG(pixels, width: w, height: h, to: url)
        let pipeline = ImagePipeline()
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        let sensor = try await pipeline.preview(for: FilmAsset(url: url)).image
        for flag in 1...8 {
            var asset = FilmAsset(url: url, rawSourceOrientation: .sensor, rawEXIFOrientation: flag)
            asset.resetOrientation(for: .camera)
            let result = try await pipeline.preview(for: asset).image
            try comparePixels(result, with: CIImage(cgImage: sensor).oriented(forExifOrientation: Int32(flag)),
                              context: context, message: "EXIF \(flag) 的照片几何不符")
            guard flag == 6 || flag == 8 else { continue }
            let mapper = PreviewCoordinateMapper(
                quarterTurns: asset.adjustments.rotationQuarterTurns ?? 0,
                horizontallyFlipped: asset.adjustments.isHorizontallyFlipped == true
            )
            let spot = flag == 6 ? NormalizedPoint(x: 0.375, y: 0.25) : NormalizedPoint(x: 0.625, y: 0.75)
            asset.adjustments.healSpots = [HealSpot(
                points: [mapper.sourcePoint(forDisplayPoint: spot)], radius: 0.04,
                source: .center, mode: .clone
            )]
            let healed = try await pipeline.preview(for: asset).image
            let before = try sampleRGB(result, x: spot.x, y: spot.y)
            let after = try sampleRGB(healed, x: spot.x, y: spot.y)
            try require(Int(after[0]) > Int(before[0]) + 40, "EXIF \(flag) 屏幕点选未修复目标灰尘")

            asset.isConverted = true
            let plain = try await pipeline.preview(for: asset)
            asset.filmAnalysis = plain.analysis
            let mask = NormalizedPoint(x: 0.35, y: 0.62)
            asset.adjustments.localAdjustments = [RadialLocalAdjustment(
                mask: RadialMask(center: mapper.sourcePoint(forDisplayPoint: mask), radiusX: 0.1, radiusY: 0.08),
                tone: LocalToneAdjustment(exposure: 1.5)
            )]
            let masked = try await pipeline.preview(for: asset).image
            let center = try colorDistance(sampleRGB(plain.image, x: mask.x, y: mask.y),
                                           sampleRGB(masked, x: mask.x, y: mask.y))
            let opposite = try colorDistance(sampleRGB(plain.image, x: 1 - mask.x, y: 1 - mask.y),
                                             sampleRGB(masked, x: 1 - mask.x, y: 1 - mask.y))
            try require(center > 8 && opposite == 0, "EXIF \(flag) 局部蒙版与屏幕点选不符")
        }
        print("✓ EXIF 1–8 照片几何逐像素一致，6/8 的除尘点与径向蒙版对准屏幕位置")
    }

    private static func verifyRAWSource() async throws {
        let pipeline = ImagePipeline()
        var first: (map: FlatFieldProfile, width: Int, height: Int)?
        for key in ["JNL_REAL_RAW_SAMPLE", "JNL_REAL_RAW_SAMPLE_SECOND"] {
            guard let path = ProcessInfo.processInfo.environment[key] else {
                print("– 未设置 \(key)，跳过该 RAW 的方向检查")
                continue
            }
            let url = URL(fileURLWithPath: path)
            guard let raw = CIRAWFilter(imageURL: url) else { throw DiagnosticFailure.failed("无法打开 RAW") }
            let flag = Int(raw.orientation.rawValue)
            let w = Int(raw.nativeSize.width), h = Int(raw.nativeSize.height)
            raw.orientation = .up
            raw.scaleFactor = Float(900.0 / Double(max(w, h)))
            raw.isDraftModeEnabled = true
            ImagePipeline.configureRAWForLinearOutput(raw)
            let context = CIContext(options: [.workingColorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!])
            guard let sensor = raw.outputImage else { throw DiagnosticFailure.failed("无法按传感器方向解码 RAW") }
            var roll = FilmRoll(name: "RAW")
            roll.appendImportedSources(await pipeline.importSources([url]))
            var asset = roll.assets[0]
            try require(asset.rawEXIFOrientation == flag, "RAW 导入标记与解码方向不一致")
            let strip = try await pipeline.analyzeFilmStrip(for: asset, previewMaxDimension: 900).image
            try comparePixels(strip, with: sensor, context: context, message: "EXIF \(flag) 长条分帧未使用传感器坐标")
            let turned = (5...8).contains(flag)
            let metadata = await pipeline.metadata(for: asset)
            try require(metadata.pixelWidth == (turned ? h : w) && metadata.pixelHeight == (turned ? w : h),
                        "EXIF \(flag) 的检查器尺寸错误")
            let nativeEdge = CGFloat(max(w, h))
            let full = try await pipeline.detailPreview(for: asset, maxDimension: nativeEdge)
            try require(full.width == metadata.pixelWidth && full.height == metadata.pixelHeight,
                        "RAW 全尺寸渲染与相机方向尺寸不符")
            let portrait = try await pipeline.preview(for: asset, maxDimension: 900).image
            roll.setRAWOrientationPolicy(.ignore)
            let ignored = try await pipeline.preview(for: roll.assets[0], maxDimension: 900).image
            let pixels = CIContext(options: [.workingColorSpace: NSNull()])
            try comparePixels(portrait, with: CIImage(cgImage: ignored).oriented(forExifOrientation: Int32(flag)),
                              context: pixels, message: "EXIF \(flag) 未恰好转正一次")
            var legacy = FilmAsset(url: url)
            if flag == 6 || flag == 8 { legacy.adjustments.rotationQuarterTurns = 2 }
            let restoredSensor = try await pipeline.preview(for: legacy, maxDimension: 900).image
            try comparePixels(ignored, with: CIImage(cgImage: restoredSensor), context: pixels,
                              message: "EXIF \(flag) 忽略标记后与传感器画面不符")

            let map = try await verifyRAWFlatFields(pipeline, asset: asset, flag: flag,
                                                    width: turned ? h : w, height: turned ? w : h)
            if let first, first.width != w || first.height != h {
                // The synthetic signature has no rig identifiers. Only the native size can reject it.
                do {
                    try await pipeline.validateFlatFieldProfile(first.map, for: [FlatFieldSource(asset)])
                    throw DiagnosticFailure.failed("传感器平场不应接受另一种原生尺寸")
                } catch ImagePipelineError.incompatibleFlatFieldReference {}
                print("✓ \(first.width)×\(first.height) 传感器平场拒绝 \(w)×\(h) RAW")
            }
            first = (map, w, h)
            asset.sourceCrop = NormalizedRect(x: 0.2501, y: 0.1251, width: 0.25, height: 0.625)
            let frame = try await pipeline.preview(for: asset, maxDimension: 900).image
            let frameMetadata = await pipeline.metadata(for: asset)
            let fullFrame = try await pipeline.detailPreview(for: asset, maxDimension: nativeEdge)
            try require(fullFrame.width == frameMetadata.pixelWidth && fullFrame.height == frameMetadata.pixelHeight,
                        "虚拟画格的亚像素边界未按实际解码取整")
            let frameAspect = Double(frame.width) / Double(frame.height)
            let expected = Double(frameMetadata.pixelWidth) / Double(frameMetadata.pixelHeight)
            try require(max(frame.width, frame.height) >= 880 && abs(frameAspect / expected - 1) < 0.01,
                        "EXIF \(flag) 新模型虚拟画格尺寸或解码缩放错误")
            print("✓ RAW EXIF \(flag) 转正一次 \(metadata.pixelWidth)×\(metadata.pixelHeight)，忽略时与传感器画面逐像素一致，分帧比例与解码缩放正确")
        }
    }

    private static func verifyRAWFlatFields(
        _ pipeline: ImagePipeline, asset: FilmAsset, flag: Int, width: Int, height: Int
    ) async throws -> FlatFieldProfile {
        // The same asymmetric light box, measured in each decoder's axes.
        func profile(_ model: RAWSourceOrientation?, orientation: Int?) throws -> FlatFieldProfile {
            let rotate = model == nil && (flag == 6 || flag == 8)
            var pixels: [Float] = []
            for y in 0..<64 {
                for x in 0..<96 {
                    let u = Float(rotate ? 95 - x : x) / 512
                    let v = Float(rotate ? 63 - y : y) / 512
                    pixels.append(contentsOf: [0.25 + u, 0.375 + v, 0.25 + u + v, 1])
                }
            }
            return try FlatFieldCalibrator.build(
                linearRGBA: pixels, width: 96, height: 64, sourceFilename: "reference.arw",
                sourcePixelWidth: width, sourcePixelHeight: height,
                decodeClass: .rawLinearWithLensCorrectionDisabledV1, rawSourceOrientation: model,
                captureSignature: FlatFieldCaptureSignature(sourceOrientation: orientation), targetLongEdge: 24
            )
        }
        let oldMap = try profile(nil, orientation: flag)
        let sensorMap = try profile(.sensor, orientation: flag)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        for target in [FilmAsset(url: asset.url), asset] {
            let old = try await pipeline.preview(for: target, flatFieldProfile: oldMap, maxDimension: 600)
            let new = try await pipeline.preview(for: target, flatFieldProfile: sensorMap, maxDimension: 600)
            try comparePixels(new.image, with: CIImage(cgImage: old.image), context: context,
                              message: "EXIF \(flag) 两种平场的增益网格位置不同")
        }
        // Flipping the flag across the 4/5 boundary without swapping the stored
        // size describes a different sensor raster, even for two sensor models.
        for invalid in [try profile(nil, orientation: nil), try profile(nil, orientation: 9 - flag),
                        try profile(.sensor, orientation: 9 - flag)] {
            do {
                _ = try await pipeline.preview(for: asset, flatFieldProfile: invalid, maxDimension: 600)
                throw DiagnosticFailure.failed("不应接受旧坐标方向缺失、冲突或传感器尺寸不符的平场")
            } catch ImagePipelineError.incompatibleFlatFieldReference {}
        }
        print("✓ EXIF \(flag) 新旧平场 × 新旧照片四种组合像素一致，旧坐标方向异常或传感器尺寸不符被拒绝")
        return sensorMap
    }

    private static func comparePixels(
        _ actual: CGImage, with expected: CIImage, context: CIContext, message: String
    ) throws {
        guard let reference = context.createCGImage(
            expected, from: expected.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!
        ), actual.width == reference.width, actual.height == reference.height,
            actual.bitsPerPixel == 32, reference.bitsPerPixel == 32,
            let lhs = actual.dataProvider?.data, let rhs = reference.dataProvider?.data,
            actual.bytesPerRow / 4 >= actual.width, reference.bytesPerRow / 4 >= reference.width,
            CFDataGetLength(lhs) / actual.bytesPerRow >= actual.height,
            CFDataGetLength(rhs) / reference.bytesPerRow >= reference.height,
            let a = CFDataGetBytePtr(lhs), let b = CFDataGetBytePtr(rhs)
        else { throw DiagnosticFailure.failed("\(message)（尺寸或像素格式）") }
        defer { withExtendedLifetime((lhs, rhs)) {} }
        for y in 0..<actual.height {
            try require(memcmp(a + y * actual.bytesPerRow, b + y * reference.bytesPerRow, actual.width * 4) == 0,
                        "\(message)（第 \(y) 行像素不同）")
        }
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw DiagnosticFailure.failed(message) }
    }

    private static func requireValue<Value>(_ value: Value?, _ message: String) throws -> Value {
        guard let value else { throw DiagnosticFailure.failed(message) }
        return value
    }

    private static func verifyQueueSnapshots() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("queue.json")
        let look = ColorLook(
            name: "Test", sourceFilename: "test.cube",
            cube: try CubeLUT(
                title: "Test", size: 2, domainMin: RGBValue(red: -1, green: 0, blue: 0),
                values: (0..<8).map { RGBValue(red: Double($0) / 7, green: -0.21, blue: 1.2) }
            )
        )
        let profile = diagnosticFlatFieldProfile(sourcePixelWidth: 160, sourcePixelHeight: 96)
        var asset = FilmAsset(url: root.appendingPathComponent("input.png"))
        asset.adjustments.colorLookID = look.id
        var jobs = (1...3).map { index in
            ExportJob(
                asset: asset, colorLook: look, flatFieldProfile: profile,
                destinationURL: root.appendingPathComponent("\(index).jpg"), recipe: .standardJPEG
            )
        }
        // Same catalog IDs, different snapshot contents.
        jobs[2].colorLook?.cube.values[0].red = 0.5
        jobs[2].flatFieldProfile?.setEnabled(false)
        let encoder = JSONEncoder()
        func read() throws -> ExportQueueDocument {
            try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: file))
        }
        try encoder.encode(ExportQueueDocument(schemaVersion: 2, jobs: jobs)).write(to: file)
        let legacy = try read()
        try require(legacy.schemaVersion == 2 && legacy.jobs == jobs, "schema 2 内嵌快照应完整保留")
        try encoder.encode(ExportQueueDocument(jobs: legacy.jobs)).write(to: file)
        let document = try read()
        try require(document.jobs == jobs, "快照往返改变了导出内容")
        let json = try requireValue(
            JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], "队列不是 JSON 对象"
        )
        let entries = try requireValue(json["jobs"] as? [[String: Any]], "缺少任务")
        for (table, key, field, label) in [
            ("colorLooks", "colorLookKey", "colorLook", "LUT"),
            ("flatFieldProfiles", "flatFieldKey", "flatFieldProfile", "平场")
        ] {
            var snapshots = try requireValue(json[table] as? [String: Any], "缺少\(label)快照表")
            let shared = try requireValue(entries[0][key] as? String, "缺少\(label)快照引用")
            try require(
                snapshots.count == 2 && entries[1][key] as? String == shared && entries[2][key] as? String != shared
                    && entries.allSatisfy { $0[field] == nil },
                "\(label)应按值去重，任务中只存引用"
            )
            var damaged = json
            snapshots.removeValue(forKey: shared)
            damaged[table] = snapshots
            try JSONSerialization.data(withJSONObject: damaged).write(to: file)
            let recovered = try read()
            try encoder.encode(recovered).write(to: file)
            let reopened = try read()
            try require(
                reopened.jobs.count == 3 && reopened.jobs[2] == jobs[2] && reopened.jobs.prefix(2).allSatisfy {
                    $0.status == .failed && !$0.canRetry && $0.failureMessage?.contains(label) == true
                },
                "\(label)引用损坏时仅相关任务应失败，重新保存后仍应保留原因"
            )
        }
    }

    private static func diagnosticFlatFieldProfile(
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        sourceFilename: String = "diagnostic-flat-field.tif",
        renderRevision: UUID = UUID(uuidString: "16000000-0000-0000-0000-0000000000F1")!
    ) -> FlatFieldProfile {
        let gridWidth = 32
        let gridHeight = 20
        var data = Data(capacity: gridWidth * gridHeight * 6)
        var maximumEV = 0.0
        for y in 0..<gridHeight {
            let normalizedY = Double(y) / Double(gridHeight - 1) - 0.5
            for x in 0..<gridWidth {
                let normalizedX = Double(x) / Double(gridWidth - 1) - 0.5
                let value = RGBValue(
                    red: 0.62 * normalizedX + 0.28 * normalizedY,
                    green: -0.24 * normalizedX + 0.42 * normalizedY,
                    blue: 0.35 * normalizedX - 0.50 * normalizedY
                )
                maximumEV = max(
                    maximumEV,
                    max(abs(value.red), max(abs(value.green), abs(value.blue)))
                )
                appendFlatFieldEV(value.red, to: &data)
                appendFlatFieldEV(value.green, to: &data)
                appendFlatFieldEV(value.blue, to: &data)
            }
        }
        return FlatFieldProfile(
            id: UUID(uuidString: "16000000-0000-0000-0000-0000000000F0")!,
            renderRevision: renderRevision,
            sourceFilename: sourceFilename,
            sourcePixelWidth: sourcePixelWidth,
            sourcePixelHeight: sourcePixelHeight,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            log2GainData: data,
            diagnostics: FlatFieldDiagnostics(
                centerReference: RGBValue(red: 0.25, green: 0.25, blue: 0.25),
                maximumCompensationEV: maximumEV,
                residualTextureEV: 0,
                validPixelFraction: 1,
                clippedPixelFraction: 0
            ),
            createdAt: Date(timeIntervalSince1970: 1_710_000_016)
        )
    }

    private static func appendFlatFieldEV(_ value: Double, to data: inout Data) {
        let quantized = Int16(
            (min(
                FlatFieldProfile.maximumCompensationEV,
                max(-FlatFieldProfile.maximumCompensationEV, value)
            ) * FlatFieldProfile.quantizationScale).rounded()
        )
        let bits = UInt16(bitPattern: quantized).littleEndian
        data.append(UInt8(bits & 0x00ff))
        data.append(UInt8((bits & 0xff00) >> 8))
    }

    private static func verifyFlatFieldPipelineContracts() async throws {
        let width = 160
        let height = 96
        let linearSignal = 0.18
        let encodedSignal = sRGBByte(linearSignal)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            pixels[offset] = encodedSignal
            pixels[offset + 1] = encodedSignal
            pixels[offset + 2] = encodedSignal
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLFlatFieldGPU-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("uniform-source.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: sourceURL)

        let profile = diagnosticFlatFieldProfile(
            sourcePixelWidth: width,
            sourcePixelHeight: height
        )
        try require(profile.isValid, "GPU 平场诊断配置无效")
        let pipeline = ImagePipeline()
        // Import preflight must force decoder + kernel evaluation, not merely
        // compare metadata before the roll is mutated.
        try await pipeline.validateFlatFieldProfile(profile, for: sourceURL)
        let asset = FilmAsset(url: sourceURL)
        let baseline = try await pipeline.sampleDensityReference(
            for: asset,
            at: .center,
            sampleRadius: 0.012
        )
        try require(baseline.sourceFlatFieldRevision == nil, "未传入平场时不应产生修订号")

        let representativePoints = [
            NormalizedPoint(x: 0.02, y: 0.02),
            NormalizedPoint(x: 0.20, y: 0.15),
            NormalizedPoint(x: 0.50, y: 0.50),
            NormalizedPoint(x: 0.80, y: 0.85),
            NormalizedPoint(x: 0.98, y: 0.98)
        ]
        for point in representativePoints {
            let uncorrected = try await pipeline.sampleDensityReference(
                for: asset,
                at: point,
                sampleRadius: 0.012
            )
            let corrected = try await pipeline.sampleDensityReference(
                for: asset,
                at: point,
                flatFieldProfile: profile,
                sampleRadius: 0.012
            )
            try require(
                corrected.sourceFlatFieldRevision == profile.renderRevision,
                "GPU 平场未标记实际使用的修订号"
            )
            let expectedGain = profile.correcting(
                RGBValue(red: 1, green: 1, blue: 1),
                at: point
            )
            let measuredGain = RGBValue(
                red: corrected.linearRGB.red / uncorrected.linearRGB.red,
                green: corrected.linearRGB.green / uncorrected.linearRGB.green,
                blue: corrected.linearRGB.blue / uncorrected.linearRGB.blue
            )
            try require(
                relativeError(measuredGain.red, expectedGain.red) <= 0.035
                    && relativeError(measuredGain.green, expectedGain.green) <= 0.035
                    && relativeError(measuredGain.blue, expectedGain.blue) <= 0.035,
                String(
                    format: "GPU 平场与 CPU 网格取样在代表点不一致 (%.2f, %.2f): 实测 %.4f/%.4f/%.4f，期望 %.4f/%.4f/%.4f",
                    point.x,
                    point.y,
                    measuredGain.red,
                    measuredGain.green,
                    measuredGain.blue,
                    expectedGain.red,
                    expectedGain.green,
                    expectedGain.blue
                )
            )
        }

        // The outermost half cell (1.6% of a 32-cell grid): the GPU map
        // continues the falloff to the frame edge like the CPU reference,
        // instead of holding the edge cell's gain.
        // Two by two pixels of the 160 × 96 frame, inside the 2.5-pixel half cell.
        let edgeRadius = 0.0104
        for point in [
            NormalizedPoint(x: 1.0 / 160, y: 1.0 / 96),
            NormalizedPoint(x: 159.0 / 160, y: 0.5),
            NormalizedPoint(x: 0.5, y: 95.0 / 96)
        ] {
            let uncorrected = try await pipeline.sampleDensityReference(for: asset, at: point, sampleRadius: edgeRadius)
            let corrected = try await pipeline.sampleDensityReference(
                for: asset,
                at: point,
                flatFieldProfile: profile,
                sampleRadius: edgeRadius
            )
            let expectedGain = profile.correcting(RGBValue(red: 1, green: 1, blue: 1), at: point)
            let errors = [
                relativeError(corrected.linearRGB.red / uncorrected.linearRGB.red, expectedGain.red),
                relativeError(corrected.linearRGB.green / uncorrected.linearRGB.green, expectedGain.green),
                relativeError(corrected.linearRGB.blue / uncorrected.linearRGB.blue, expectedGain.blue)
            ]
            try require(
                (errors.max() ?? 1) <= 0.004,
                String(
                    format: "GPU 平场在画面最外半格 (%.3f, %.3f) 与 CPU 外推不一致：相对误差 %.4f",
                    point.x,
                    point.y,
                    errors.max() ?? 1
                )
            )
        }

        let crop = NormalizedRect(x: 0.25, y: 0.25, width: 0.50, height: 0.50)
        let childPoint = NormalizedPoint(x: 0.20, y: 0.75)
        let parentPoint = NormalizedPoint(
            x: crop.x + crop.width * childPoint.x,
            y: crop.y + crop.height * childPoint.y
        )
        let child = FilmAsset(
            url: sourceURL,
            filename: "uniform-source-帧01.png",
            sourceCrop: crop,
            sourceAssetID: asset.id,
            sourceFrameIndex: 1
        )
        let parentSample = try await pipeline.sampleDensityReference(
            for: asset,
            at: parentPoint,
            flatFieldProfile: profile,
            sampleRadius: 0.012
        )
        let childSample = try await pipeline.sampleDensityReference(
            for: child,
            at: childPoint,
            flatFieldProfile: profile,
            sampleRadius: 0.012
        )
        try require(
            childSample.sourceFlatFieldRevision == profile.renderRevision,
            "虚拟画格裁切前未应用整幅平场"
        )
        try require(
            relativeError(childSample.linearRGB.red, parentSample.linearRGB.red) <= 0.025
                && relativeError(childSample.linearRGB.green, parentSample.linearRGB.green) <= 0.025
                && relativeError(childSample.linearRGB.blue, parentSample.linearRGB.blue) <= 0.025,
            "虚拟画格未遵守‘整幅平场后再裁切’契约"
        )

        var disabledProfile = profile
        disabledProfile.setEnabled(false)
        try require(disabledProfile.isValid, "停用平场后 payload 校验失效")
        let disabledSample = try await pipeline.sampleDensityReference(
            for: asset,
            at: .center,
            flatFieldProfile: disabledProfile,
            sampleRadius: 0.012
        )
        try require(disabledSample.sourceFlatFieldRevision == nil, "停用平场仍泄漏渲染修订号")
        try require(
            relativeError(disabledSample.linearRGB.red, baseline.linearRGB.red) <= 0.005
                && relativeError(disabledSample.linearRGB.green, baseline.linearRGB.green) <= 0.005
                && relativeError(disabledSample.linearRGB.blue, baseline.linearRGB.blue) <= 0.005,
            "停用平场后仍改变源像素"
        )

        let incompatibleProfile = diagnosticFlatFieldProfile(
            sourcePixelWidth: height,
            sourcePixelHeight: width,
            renderRevision: UUID(uuidString: "16000000-0000-0000-0000-0000000000F2")!
        )
        do {
            _ = try await pipeline.sampleDensityReference(
                for: asset,
                at: .center,
                flatFieldProfile: incompatibleProfile,
                sampleRadius: 0.012
            )
            throw DiagnosticFailure.failed("方向不兼容的平场应显式拒绝而非静默跳过")
        } catch ImagePipelineError.incompatibleFlatFieldReference {
            // Expected: an active, incompatible profile must never silently
            // produce an uncorrected preview or export.
        }
        var invalidProfile = profile
        invalidProfile.log2GainData.removeLast()
        do {
            _ = try await pipeline.sampleDensityReference(
                for: asset,
                at: .center,
                flatFieldProfile: invalidProfile,
                sampleRadius: 0.012
            )
            throw DiagnosticFailure.failed("已损坏的平场应显式拒绝而非静默跳过")
        } catch ImagePipelineError.invalidFlatFieldProfile {
            // Expected: corrupt persisted data must be reported rather than
            // silently changing the look of a queued preview or export.
        }
        print("✓ GPU/CPU 平场代表点、启停与兼容性检查通过")
        print("✓ 整幅平场后再虚拟裁切的管线契约通过")
    }

    /// `CIContext.render(_:toBitmap:...)` writes the top row first. The
    /// checks above hand the analyzers bottom-first buffers built in memory,
    /// so only a real file through the real pipeline shows whether picture
    /// apertures, Dmin sampling, film-strip frames and flat-field maps read
    /// from Core Image rasters come out vertically mirrored.
    private static func verifyCoreImageReadbackRowOrder() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLRowOrder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pipeline = ImagePipeline()

        // A frame with a narrow border above the picture and a wide one
        // below it: bottom-left y 0.26 ... 0.92.
        let width = 240
        let height = 160
        let picture = NormalizedRect(x: 0.18, y: 0.26, width: 0.76, height: 0.66)
        // Top-first pixels; every picture channel stays denser (darker) than
        // the orange base so the border qualifies as clear film.
        let memoryPicture = picture.verticallyFlipped()
        var negativePixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let x = Double(column) / Double(width)
                let y = Double(row) / Double(height)
                if x >= memoryPicture.x, x < memoryPicture.maxX, y >= memoryPicture.y, y < memoryPicture.maxY {
                    negativePixels[offset] = UInt8(70 + (column * 3 + row) % 70)
                    negativePixels[offset + 1] = UInt8(35 + (column + row * 2) % 55)
                    negativePixels[offset + 2] = UInt8(20 + (column * 2 + row * 3) % 50)
                } else {
                    negativePixels[offset] = 205
                    negativePixels[offset + 1] = 112
                    negativePixels[offset + 2] = 82
                }
            }
        }
        let negativeURL = folder.appendingPathComponent("asymmetric-frame.png")
        try writeRGBA8PNG(negativePixels, width: width, height: height, to: negativeURL)
        var asset = FilmAsset(url: negativeURL)
        asset.isConverted = true
        asset.adjustments.preserveSprockets = false
        let frame = try await pipeline.preview(for: asset, maxDimension: 900)
        guard let analysis = frame.analysis else {
            throw DiagnosticFailure.failed("非对称画幅诊断没有分析结果")
        }
        let aperture = analysis.aperture
        try require(
            abs(aperture.y - picture.y) < 0.05 && abs(aperture.maxY - picture.maxY) < 0.05,
            String(
                format: "Core Image 栅格按顶行优先读取，自动画幅不应上下镜像（y %.3f–%.3f，应为 %.3f–%.3f）",
                aperture.y, aperture.maxY, picture.y, picture.maxY
            )
        )
        // Density rows: the border is the base, and the picture (denser
        // than the base in every channel) must not include border rows.
        func densityRowsMatch(_ statistics: DensityStatistics?) -> Bool {
            guard let statistics, statistics.filmBaseSource == .filmBorder,
                  let highlight = statistics.apertureHighlightLinear else { return false }
            return highlight.red < statistics.filmBaseLinear.red * 0.8
        }
        try require(
            densityRowsMatch(analysis.densityStatistics),
            "自动画幅的 Dmin 应取自真实片边，画面高光不应混入片基行（\(String(describing: analysis.densityStatistics))）"
        )
        // Without sprockets the output is the picture only: no developed
        // film base (near black) along either edge.
        let pixels = try rgbaPixels(frame.image)
        func meanLevel(rows: Range<Int>) -> Double {
            var sum = 0.0
            var count = 0.0
            for row in rows {
                for column in 0..<frame.image.width {
                    let offset = (row * frame.image.width + column) * 4
                    sum += Double(pixels[offset]) + Double(pixels[offset + 1]) + Double(pixels[offset + 2])
                    count += 3
                }
            }
            return sum / max(1, count)
        }
        let band = max(1, frame.image.height * 6 / 100)
        let middle = meanLevel(rows: (frame.image.height - band) / 2..<(frame.image.height + band) / 2)
        let topEdge = meanLevel(rows: 0..<band)
        let bottomEdge = meanLevel(rows: frame.image.height - band..<frame.image.height)
        try require(
            min(topEdge, bottomEdge) > middle * 0.6,
            String(format: "关闭齿孔时应只输出画面（上沿 %.0f、中部 %.0f、下沿 %.0f）", topEdge, middle, bottomEdge)
        )

        // A manual aperture is in true image coordinates; Dmin must still
        // come from the border around it, not from mirrored rows.
        var manual = analysis
        manual.setManualAperture(picture)
        asset.filmAnalysis = manual
        let manualFrame = try await pipeline.preview(for: asset, maxDimension: 900, forceAnalysis: true)
        try require(
            densityRowsMatch(manualFrame.analysis?.densityStatistics),
            "手动画幅的 Dmin 应取自真实片边，画面高光不应混入片基行（\(String(describing: manualFrame.analysis?.densityStatistics))）"
        )

        // Libraries saved before the fix hold version 1 analyses whose
        // automatic aperture is mirrored. Loading and rendering repair the
        // geometry without re-measuring tones; a manual aperture is kept and
        // only its density statistics are measured again.
        func isClose(_ lhs: NormalizedRect, _ rhs: NormalizedRect) -> Bool {
            abs(lhs.x - rhs.x) < 1e-9 && abs(lhs.y - rhs.y) < 1e-9
                && abs(lhs.width - rhs.width) < 1e-9 && abs(lhs.height - rhs.height) < 1e-9
        }
        var saved = analysis
        saved.version = 1
        saved.aperture = analysis.aperture.verticallyFlipped()
        let upgraded = saved.upgradedFromMirroredCoreImageRows()
        try require(
            upgraded.version == FilmAnalysis.currentVersion
                && isClose(upgraded.aperture, analysis.aperture)
                && upgraded.densityStatistics == analysis.densityStatistics
                && upgraded.low == analysis.low && upgraded.high == analysis.high,
            "旧版分析的镜像画幅应翻转回图像坐标，色调统计保持不变"
        )
        var savedManual = saved
        savedManual.setManualAperture(picture)
        let upgradedManual = savedManual.upgradedFromMirroredCoreImageRows()
        try require(
            upgradedManual.manualAperture == savedManual.manualAperture
                && upgradedManual.densityStatistics == nil,
            "旧版手动画幅应保留，并在下次渲染时重新测量密度"
        )
        var legacyRoll = FilmRoll(name: "旧图库", assets: [FilmAsset(url: negativeURL)])
        legacyRoll.assets[0].filmAnalysis = saved
        try require(
            legacyRoll.upgradeStoredAnalyses()
                && legacyRoll.assets[0].filmAnalysis?.version == FilmAnalysis.currentVersion
                && !legacyRoll.upgradeStoredAnalyses(),
            "载入旧图库时应一次性升级画幅分析"
        )
        var savedAsset = FilmAsset(url: negativeURL)
        savedAsset.isConverted = true
        savedAsset.adjustments.preserveSprockets = false
        savedAsset.filmAnalysis = saved
        let savedFrame = try await pipeline.preview(for: savedAsset, maxDimension: 900)
        try require(
            savedFrame.analysis.map { isClose($0.aperture, analysis.aperture) } == true,
            "带旧版分析的照片渲染时应使用翻转后的画幅"
        )

        // Vertical strip, frames from the top with a wide empty tail: the
        // first frame in reading order is the top one.
        let stripFrames = [
            NormalizedRect(x: 0, y: 0.70, width: 1, height: 0.27),
            NormalizedRect(x: 0, y: 0.42, width: 1, height: 0.24),
            NormalizedRect(x: 0, y: 0.15, width: 1, height: 0.23)
        ]
        let stripWidth = 230
        let stripHeight = 720
        var stripPixels = [UInt8](repeating: 198, count: stripWidth * stripHeight * 4)
        for offset in stride(from: 3, to: stripPixels.count, by: 4) { stripPixels[offset] = 255 }
        for (frameIndex, imageRect) in stripFrames.enumerated() {
            let memoryRect = imageRect.verticallyFlipped()
            for y in Int(memoryRect.y * Double(stripHeight))..<Int(memoryRect.maxY * Double(stripHeight)) {
                for x in Int(memoryRect.x * Double(stripWidth))..<Int(memoryRect.maxX * Double(stripWidth)) {
                    let offset = (y * stripWidth + x) * 4
                    let texture = (x * 7 + y * 11 + frameIndex * 29) % 91
                    stripPixels[offset] = UInt8(45 + texture)
                    stripPixels[offset + 1] = UInt8(32 + (texture * 3) % 103)
                    stripPixels[offset + 2] = UInt8(52 + (texture * 5) % 87)
                }
            }
        }
        let stripURL = folder.appendingPathComponent("vertical-strip.png")
        try writeRGBA8PNG(stripPixels, width: stripWidth, height: stripHeight, to: stripURL)
        let strip = try await pipeline.analyzeFilmStrip(for: FilmAsset(url: stripURL)).segmentation
        try require(strip.frames.count == stripFrames.count, "竖向长条应识别 \(stripFrames.count) 个画格（\(strip.frames.count)）")
        for (found, expected) in zip(strip.frames.map(\.crop), stripFrames) {
            try require(
                abs(found.y - expected.y) < 0.045 && abs(found.maxY - expected.maxY) < 0.045,
                String(
                    format: "竖向长条画格不应上下镜像（y %.3f–%.3f，应为 %.3f–%.3f）",
                    found.y, found.maxY, expected.y, expected.maxY
                )
            )
        }

        // A light box 0.8 EV brighter at the top: the flat field must darken
        // the top, so the corrected reference reads the same at both ends.
        let referenceWidth = 192
        let referenceHeight = 128
        var reference = [UInt8](repeating: 255, count: referenceWidth * referenceHeight * 4)
        for row in 0..<referenceHeight {
            let topness = 1 - Double(row) / Double(referenceHeight - 1)
            let level = sRGBByte(0.25 * pow(2, 0.8 * topness))
            for column in 0..<referenceWidth {
                let offset = (row * referenceWidth + column) * 4
                reference[offset] = level
                reference[offset + 1] = level
                reference[offset + 2] = level
            }
        }
        let referenceURL = folder.appendingPathComponent("light-box-hot-top.png")
        try writeRGBA8PNG(reference, width: referenceWidth, height: referenceHeight, to: referenceURL)
        let profile = try await pipeline.makeFlatFieldProfile(from: referenceURL)
        let referenceAsset = FilmAsset(url: referenceURL)
        let top = try await pipeline.sampleDensityReference(
            for: referenceAsset, at: NormalizedPoint(x: 0.5, y: 0.85), flatFieldProfile: profile
        ).linearRGB.green
        let bottom = try await pipeline.sampleDensityReference(
            for: referenceAsset, at: NormalizedPoint(x: 0.5, y: 0.15), flatFieldProfile: profile
        ).linearRGB.green
        try require(
            abs(log2(top / bottom)) < 0.15,
            String(format: "平场应抵消上亮下暗的灯箱（校正后上/下 %+.2f EV）", log2(top / bottom))
        )

        // The same light box as a pre-fix build stored it: version 2, rows
        // upside down. Rendering turns it upright (with the derived revision
        // the library uses), so it corrects in the right direction too.
        try require(profile.version == FlatFieldProfile.currentVersion, "新平场应写为当前版本")
        let rowLength = profile.gridWidth * 3 * MemoryLayout<Int16>.size
        let gainBytes = [UInt8](profile.log2GainData)
        var upsideDown: [UInt8] = []
        for row in (0..<profile.gridHeight).reversed() {
            upsideDown.append(contentsOf: gainBytes[(row * rowLength)..<((row + 1) * rowLength)])
        }
        let savedRevision = UUID()
        let savedLightBox = FlatFieldProfile(
            version: 2,
            id: profile.id,
            renderRevision: savedRevision,
            domain: profile.domain,
            decodeClass: profile.decodeClass,
            sourceFilename: profile.sourceFilename,
            sourcePixelWidth: profile.sourcePixelWidth,
            sourcePixelHeight: profile.sourcePixelHeight,
            gridWidth: profile.gridWidth,
            gridHeight: profile.gridHeight,
            log2GainData: Data(upsideDown),
            captureSignature: profile.captureSignature,
            diagnostics: profile.diagnostics,
            isEnabled: profile.isEnabled,
            createdAt: profile.createdAt
        )
        let upgradedTop = try await pipeline.sampleDensityReference(
            for: referenceAsset, at: NormalizedPoint(x: 0.5, y: 0.85), flatFieldProfile: savedLightBox
        )
        let upgradedBottom = try await pipeline.sampleDensityReference(
            for: referenceAsset, at: NormalizedPoint(x: 0.5, y: 0.15), flatFieldProfile: savedLightBox
        )
        try require(
            abs(log2(upgradedTop.linearRGB.green / upgradedBottom.linearRGB.green)) < 0.15,
            String(
                format: "旧版（上下颠倒的）平场渲染前应翻正（校正后上/下 %+.2f EV）",
                log2(upgradedTop.linearRGB.green / upgradedBottom.linearRGB.green)
            )
        )
        try require(
            upgradedTop.sourceFlatFieldRevision == FlatFieldProfile.renderRevision(afterRowFixOf: savedRevision),
            "翻正后的平场应使用由旧修订号派生的新修订号"
        )
        try require(
            savedLightBox.upgradedFromMirroredRows().log2GainData == profile.log2GainData,
            "旧版平场应恰好翻正一次"
        )
        print("✓ Core Image 栅格行序：画幅、Dmin 片边、竖向长条与平场均不上下镜像；旧版平场渲染前翻正")
    }

    /// A `.cube` domain describes the values the grid is looked up with,
    /// which on the GPU are sRGB-encoded (`CIColorCubeWithColorSpace`). An
    /// identity grid over 0...2 must therefore halve encoded values exactly
    /// like a 0...1 grid holding u / 2, as `CubeLUT.sample` does.
    private static func verifyColorLookDomainUsesEncodedValues() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLLUTDomain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 64
        let height = 48
        var gray = [UInt8](repeating: 255, count: width * height * 4)
        for offset in stride(from: 0, to: gray.count, by: 4) {
            gray[offset] = 128
            gray[offset + 1] = 160
            gray[offset + 2] = 96
        }
        let url = folder.appendingPathComponent("uniform.png")
        try writeRGBA8PNG(gray, width: width, height: height, to: url)

        func grid(_ transform: (Double) -> Double) -> [RGBValue] {
            (0..<8).map { index in
                RGBValue(
                    red: transform(Double(index & 1)),
                    green: transform(Double(index >> 1 & 1)),
                    blue: transform(Double(index >> 2 & 1))
                )
            }
        }
        let wideIdentity = try CubeLUT(
            title: "Identity over 0...2",
            size: 2,
            domainMin: RGBValue(red: 0, green: 0, blue: 0),
            domainMax: RGBValue(red: 2, green: 2, blue: 2),
            values: grid { $0 }
        )
        let halving = try CubeLUT(title: "Half", size: 2, values: grid { $0 / 2 })
        let pipeline = ImagePipeline()
        let asset = FilmAsset(url: url)
        let wide = try await pipeline.preview(
            for: asset,
            colorLook: ColorLook(name: "Wide", sourceFilename: "wide.cube", cube: wideIdentity),
            maxDimension: 64
        )
        let half = try await pipeline.preview(
            for: asset,
            colorLook: ColorLook(name: "Half", sourceFilename: "half.cube", cube: halving),
            maxDimension: 64
        )
        let wideColor = try sampleRGB(wide.image, x: 0.5, y: 0.5)
        let halfColor = try sampleRGB(half.image, x: 0.5, y: 0.5)
        try require(
            colorDistance(wideColor, halfColor) <= 3,
            "LUT 的 DOMAIN 应作用于 LUT 查表时的 sRGB 编码值（0…2 恒等 \(wideColor)，0…1 减半 \(halfColor)）"
        )
        print("✓ LUT DOMAIN_MIN/MAX 按 sRGB 编码值换算，与 CPU 采样一致")
    }

    /// Read the kernel directly so output encoding cannot hide clipping.
    private static func verifyLocalExposure() throws {
        let device = try requireValue(MTLCreateSystemDefaultDevice(), "局部曝光诊断需要 Metal 设备")
        let linear = try requireValue(CGColorSpace(name: CGColorSpace.extendedLinearSRGB), "缺少扩展线性 sRGB")
        let context = CIContext(mtlDevice: device, options: [
            .workingColorSpace: linear, .workingFormat: CIFormat.RGBAf.rawValue
        ])
        let kernel = try requireValue(PipelineKernels.shared.localTone, "缺少局部影调内核")
        let bounds = CIVector(x: 0, y: 0, z: 1, w: 1)

        func encode(_ value: Double) -> Double {
            abs(value) <= 0.0031308 ? value * 12.92 : copysign(1.055 * pow(abs(value), 1 / 2.4) - 0.055, value)
        }
        func decode(_ value: Double) -> Double {
            abs(value) <= 0.04045 ? value / 12.92 : copysign(pow((abs(value) + 0.055) / 1.055, 2.4), value)
        }
        func check(
            _ tone: LocalToneAdjustment, centerX: Double = 0.5,
            input: [Double] = [0.18, 0.18, 0.18], expected: [Double]? = nil
        ) throws {
            let mask = RadialMask(center: .init(x: centerX, y: 0.5), radiusX: 0.5, radiusY: 0.5, feather: 0.5)
            let cpu = LocalAdjustmentProcessor.apply(
                to: RGBValue(red: encode(input[0]), green: encode(input[1]), blue: encode(input[2])),
                at: .center, adjustments: [RadialLocalAdjustment(mask: mask, tone: tone)], skinProtection: 0.7
            )
            let reference = [cpu.red, cpu.green, cpu.blue].map(decode)
            let rgba = input.map(Float.init) + [1]
            let pixel = CIImage(
                bitmapData: rgba.withUnsafeBytes { Data($0) }, bytesPerRow: 16,
                size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: linear
            )
            let result = try requireValue(kernel.apply(extent: pixel.extent, arguments: [
                pixel, bounds, bounds, 0.0,
                CIVector(x: centerX, y: 0.5, z: 0.5, w: 0.5), mask.feather,
                CIVector(x: tone.exposure, y: tone.contrast, z: tone.saturation, w: tone.temperature),
                tone.tint, 0.7, tone.resolvedExposureModel == .linearV1 ? 1.0 : 0.0
            ]), "局部影调内核参数失配")
            var gpu = [Float](repeating: 0, count: 4)
            context.render(result, toBitmap: &gpu, rowBytes: 16, bounds: pixel.extent, format: .RGBAf, colorSpace: linear)
            // Compare in linear light before output clipping or quantization.
            for channel in 0..<3 {
                let target = expected?[channel] ?? reference[channel]
                try require(
                    abs(reference[channel] - target) < 1e-12 && abs(Double(gpu[channel]) - target) < 0.000_02,
                    "局部曝光 \(tone) 中心 \(centerX) 通道 \(channel) 应为 \(target)，GPU \(gpu)，CPU \(reference)"
                )
            }
        }
        try check(.init(exposure: 0), expected: [0.18, 0.18, 0.18])
        try check(.init(exposure: 1), expected: [0.36, 0.36, 0.36])
        try check(.init(exposure: -1), expected: [0.09, 0.09, 0.09])
        try check(.init(exposure: 4), expected: [2.88, 2.88, 2.88])
        try check(.init(exposure: -4), expected: [0.01125, 0.01125, 0.01125])
        try check(.init(exposure: 1, exposureModel: nil), expected: Array(repeating: 0.833_106_729_079_802, count: 3))
        try check(.init(exposure: 1), centerX: 0.125, expected: Array(repeating: 0.18 * sqrt(2), count: 3))
        try check(.init(exposure: 1), input: [1.5, -0.12, -0.001], expected: [3, -0.24, -0.002])
        try check(
            .init(exposure: 0.6, contrast: 0.3, saturation: 0.4, temperature: 0.2, tint: -0.3),
            input: [1.5, 0.2, -0.12]
        )
        try check(
            .init(exposure: 1, contrast: 0.2, temperature: -0.5, tint: 0.4),
            input: [0.72, 0.45, 0.32].map(decode)
        )
        print("✓ 局部曝光、羽化与扩展范围的 GPU 像素和 CPU 参考一致")
    }

    /// Whites, blacks and positive highlights render as the `ToneLevels`
    /// curve; adjustments from before 0.22 keep the old brightness offset
    /// (whites and blacks interchangeable, positive highlights ignored). The
    /// histogram counts the encoded values on screen, not linear light.
    private static func verifyToneLevelsAndHistogram() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLToneLevels-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Three grey bands, left to right.
        let bands: [UInt8] = [40, 128, 220]
        let width = 96
        let height = 48
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let value = bands[min(2, column * 3 / width)]
                let offset = (row * width + column) * 4
                pixels[offset] = value
                pixels[offset + 1] = value
                pixels[offset + 2] = value
            }
        }
        let url = folder.appendingPathComponent("bands.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: url)
        let pipeline = ImagePipeline()

        func render(_ edit: (inout FilmAdjustments) -> Void) async throws -> (grey: [Int], frame: RenderedFrame) {
            var adjustments = FilmAdjustments.neutral
            edit(&adjustments)
            let frame = try await pipeline.preview(
                for: FilmAsset(url: url, adjustments: adjustments),
                maxDimension: 96
            )
            let grey = try [1.0 / 6, 0.5, 5.0 / 6].map { Int(try sampleRGB(frame.image, x: $0, y: 0.5)[1]) }
            return (grey, frame)
        }
        func expected(_ levels: ToneLevels) -> [Int] {
            bands.map { Int((min(1, max(0, levels.apply(Double($0) / 255))) * 255).rounded()) }
        }
        func close(_ lhs: [Int], _ rhs: [Int], tolerance: Int = 2) -> Bool {
            zip(lhs, rhs).allSatisfy { abs($0 - $1) <= tolerance }
        }

        let neutral = try await render { _ in }
        try require(close(neutral.grey, bands.map(Int.init)), "中性调整不应改变灰阶：\(neutral.grey)")

        let whites = try await render { $0.whites = 1 }
        try require(
            close(whites.grey, expected(ToneLevels(highlights: 0, whites: 1, blacks: 0))),
            "白色色阶 +100 应按色阶曲线提亮高光：\(whites.grey)"
        )
        try require(
            whites.grey[2] - neutral.grey[2] >= 25 && whites.grey[0] - neutral.grey[0] <= 3,
            "白色色阶应主要作用于高光、几乎不动暗部：\(neutral.grey) → \(whites.grey)"
        )

        let blacks = try await render { $0.blacks = -1 }
        try require(
            close(blacks.grey, expected(ToneLevels(highlights: 0, whites: 0, blacks: -1))),
            "黑色色阶 −100 应按色阶曲线压暗暗部：\(blacks.grey)"
        )
        try require(
            neutral.grey[0] - blacks.grey[0] >= 15 && neutral.grey[2] - blacks.grey[2] <= 2,
            "黑色色阶应主要作用于暗部、几乎不动高光：\(neutral.grey) → \(blacks.grey)"
        )

        let highlights = try await render { $0.highlights = 1 }
        try require(
            close(highlights.grey, expected(ToneLevels(highlights: 1, whites: 0, blacks: 0))),
            "高光 +100 应提亮中高调：\(highlights.grey)"
        )
        try require(highlights.grey[1] - neutral.grey[1] >= 12, "高光 +100 没有提亮中间调：\(highlights.grey)")

        // The curve does not clip: a highlight two stops over white stays
        // over white when whites are lowered (it keeps its distance from the
        // white point) instead of being cut to white first and then greyed.
        let overexposed = try await render { $0.exposure = 2; $0.whites = -1 }
        try require(
            overexposed.grey[2] == 255,
            "色阶曲线不应把超出白点的高光先截到白再压暗（\(overexposed.grey)）"
        )
        try require(
            overexposed.grey[1] < 230 && overexposed.grey[1] > 150,
            "白色色阶 −100 应压低范围内的高光（\(overexposed.grey)）"
        )

        // Photos edited before 0.22: one brightness offset, as before.
        let legacyWhites = try await render { $0.toneModel = nil; $0.whites = 1 }
        let legacyBlacks = try await render { $0.toneModel = nil; $0.blacks = 1 }
        let legacyHighlights = try await render { $0.toneModel = nil; $0.highlights = 1 }
        try require(legacyWhites.grey == legacyBlacks.grey, "旧色阶模型下白/黑色阶应保持原有的相同渲染")
        try require(
            legacyWhites.grey[0] - neutral.grey[0] >= 20,
            "旧色阶模型应保持原有的整体亮度偏移：\(legacyWhites.grey)"
        )
        try require(!close(legacyWhites.grey, whites.grey), "旧色阶模型不应使用新的色阶曲线")
        try require(close(legacyHighlights.grey, neutral.grey, tolerance: 0), "旧色阶模型下正的高光不应改变渲染")

        // Three equal bands: the histogram peaks sit at the encoded values.
        let red = neutral.frame.histogram.red
        let peaks = red.indices.sorted { red[$0] > red[$1] }.prefix(3).sorted()
        let expectedBins = bands.map { Int($0) / 4 }
        try require(
            zip(peaks, expectedBins).allSatisfy { abs($0 - $1) <= 1 },
            "直方图应按显示编码值统计（峰值 \(Array(peaks))，应在 \(expectedBins) 附近）"
        )
        print("✓ 白/黑色阶与正向高光按色阶曲线渲染，旧照片保持原渲染；直方图按显示编码值统计")
    }

    /// Without sprockets the output is cut to the aperture, whose edges fall
    /// between pixels. A fractional crop leaves a partly transparent edge
    /// column: transparent in a TIFF, a dark line in a JPEG.
    private static func verifyApertureCropUsesWholePixels() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLApertureEdge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let width = 600
        let height = 400
        let picture = NormalizedRect(x: 0.0717, y: 0.081, width: 0.8716, height: 0.832)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let x = Double(column) / Double(width)
                let y = Double(row) / Double(height)
                if x >= picture.x, x < picture.maxX, y >= picture.y, y < picture.maxY {
                    pixels[offset] = UInt8(70 + (column * 3 + row) % 70)
                    pixels[offset + 1] = UInt8(35 + (column + row * 2) % 55)
                    pixels[offset + 2] = UInt8(20 + (column * 2 + row * 3) % 50)
                } else {
                    pixels[offset] = 205
                    pixels[offset + 1] = 112
                    pixels[offset + 2] = 82
                }
            }
        }
        let url = folder.appendingPathComponent("edge.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: url)
        var asset = FilmAsset(url: url)
        asset.isConverted = true
        asset.adjustments.preserveSprockets = false
        let pipeline = ImagePipeline()

        let tiffURL = folder.appendingPathComponent("edge.tif")
        try await pipeline.export(asset: asset, to: tiffURL, recipe: .archivalTIFF)
        let tiff = try rgbaPixels(readImage(tiffURL))
        let tiffImage = try readImage(tiffURL)
        var edgeAlpha = UInt8.max
        for row in 0..<tiffImage.height {
            for column in 0..<tiffImage.width
            where row == 0 || column == 0 || row == tiffImage.height - 1 || column == tiffImage.width - 1 {
                edgeAlpha = min(edgeAlpha, tiff[(row * tiffImage.width + column) * 4 + 3])
            }
        }
        try require(edgeAlpha == .max, "关闭齿孔导出的 TIFF 边缘不应半透明（最低 alpha \(edgeAlpha)）")

        let jpegURL = folder.appendingPathComponent("edge.jpg")
        try await pipeline.export(asset: asset, to: jpegURL, recipe: .standardJPEG)
        let jpegImage = try readImage(jpegURL)
        let jpeg = try rgbaPixels(jpegImage)
        func columnLevel(_ column: Int) -> Double {
            var sum = 0.0
            for row in 0..<jpegImage.height {
                let offset = (row * jpegImage.width + column) * 4
                sum += Double(jpeg[offset]) + Double(jpeg[offset + 1]) + Double(jpeg[offset + 2])
            }
            return sum / Double(3 * jpegImage.height)
        }
        try require(
            columnLevel(0) > columnLevel(1) * 0.9,
            String(format: "关闭齿孔导出的 JPEG 左边缘不应有暗线（%.0f / %.0f）", columnLevel(0), columnLevel(1))
        )
        print("✓ 关闭齿孔时按整像素裁到画幅，导出边缘不透明、无暗线")
    }

    private static func verifyFlatFieldRowOrderContract() throws {
        let width = 64
        let height = 48
        var topToBottom = [Float](repeating: 1, count: width * height * 4)
        var bottomToTop = [Float](repeating: 1, count: width * height * 4)
        for memoryY in 0..<height {
            let topLogicalY = height - 1 - memoryY
            let bottomLogicalY = memoryY
            for x in 0..<width {
                let horizontal = Double(x) / Double(width - 1)
                for (buffer, logicalY) in [(0, topLogicalY), (1, bottomLogicalY)] {
                    let vertical = Double(logicalY) / Double(height - 1)
                    let red = Float(0.20 + 0.16 * vertical + 0.025 * horizontal)
                    let green = Float(0.24 + 0.12 * vertical + 0.020 * horizontal)
                    let blue = Float(0.28 + 0.10 * vertical + 0.015 * horizontal)
                    let offset = (memoryY * width + x) * 4
                    if buffer == 0 {
                        topToBottom[offset] = red
                        topToBottom[offset + 1] = green
                        topToBottom[offset + 2] = blue
                    } else {
                        bottomToTop[offset] = red
                        bottomToTop[offset + 1] = green
                        bottomToTop[offset + 2] = blue
                    }
                }
            }
        }
        let topProfile = try FlatFieldCalibrator.build(
            linearRGBA: topToBottom,
            width: width,
            height: height,
            sourceFilename: "top-to-bottom.tif",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            rowOrder: .topToBottom,
            targetLongEdge: 16
        )
        let bottomProfile = try FlatFieldCalibrator.build(
            linearRGBA: bottomToTop,
            width: width,
            height: height,
            sourceFilename: "bottom-to-top.tif",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            rowOrder: .bottomToTop,
            targetLongEdge: 16
        )
        for point in [
            NormalizedPoint(x: 0.25, y: 0.15),
            NormalizedPoint(x: 0.50, y: 0.50),
            NormalizedPoint(x: 0.75, y: 0.85)
        ] {
            let first = try requireValue(topProfile.log2Gain(at: point), "顶到底平场取样失败")
            let second = try requireValue(bottomProfile.log2Gain(at: point), "底到顶平场取样失败")
            try require(
                abs(first.red - second.red) <= 0.001
                    && abs(first.green - second.green) <= 0.001
                    && abs(first.blue - second.blue) <= 0.001,
                "平场校准未将不同内存行序统一到左下原点"
            )
        }
        let bottomGain = try requireValue(
            topProfile.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.10)),
            "底部平场取样失败"
        )
        let topGain = try requireValue(
            topProfile.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.90)),
            "顶部平场取样失败"
        )
        try require(bottomGain.red > topGain.red, "平场网格 Y 轴方向反转")
        print("✓ 平场校准的 top-to-bottom / bottom-to-top 行序契约通过")
    }

    private static func verifyFlatFieldEXIFOrientationContract() async throws {
        let rawWidth = 96
        let rawHeight = 64
        var pixels = [UInt8](repeating: 255, count: rawWidth * rawHeight * 4)
        for y in 0..<rawHeight {
            for x in 0..<rawWidth {
                let normalizedX = Double(x) / Double(rawWidth - 1)
                let normalizedY = Double(y) / Double(rawHeight - 1)
                let offset = (y * rawWidth + x) * 4
                pixels[offset] = sRGBByte(0.28 + 0.08 * normalizedX + 0.03 * normalizedY)
                pixels[offset + 1] = sRGBByte(0.32 + 0.05 * normalizedX + 0.04 * normalizedY)
                pixels[offset + 2] = sRGBByte(0.36 + 0.03 * normalizedX + 0.06 * normalizedY)
            }
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLFlatFieldEXIF-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("oriented-flat-field.tif")
        try writeRGBA8TIFF(
            pixels,
            width: rawWidth,
            height: rawHeight,
            orientation: 6,
            to: sourceURL
        )

        guard let imageSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(
                imageSource,
                0,
                nil
              ) as? [CFString: Any],
              let storedOrientation = properties[kCGImagePropertyOrientation] as? Int,
              let oriented = CIImage(
                contentsOf: sourceURL,
                options: [.applyOrientationProperty: true]
              ) else {
            throw DiagnosticFailure.failed("无法读取带 EXIF 方向的平场诊断图")
        }
        try require(storedOrientation == 6, "平场诊断 TIFF 未保留 EXIF 方向 6")
        let orientedExtent = oriented.extent.integral
        try require(
            Int(orientedExtent.width) == rawHeight && Int(orientedExtent.height) == rawWidth,
            "ImageIO 未按 EXIF 方向 6 旋转诊断图"
        )

        let pipeline = ImagePipeline()
        let metadata = await pipeline.metadata(for: sourceURL)
        try require(
            metadata.pixelWidth == Int(orientedExtent.width)
                && metadata.pixelHeight == Int(orientedExtent.height)
                && metadata.sourceOrientation == 6,
            "带 EXIF 方向的图像元数据未归一到显示尺寸"
        )
        let profile = try await pipeline.makeFlatFieldProfile(from: sourceURL)
        try require(
            profile.sourcePixelWidth == Int(orientedExtent.width)
                && profile.sourcePixelHeight == Int(orientedExtent.height),
            "平场配置记录了未旋转尺寸，同一 EXIF 素材会在渲染时静默失效"
        )
        let sample = try await pipeline.sampleDensityReference(
            for: FilmAsset(url: sourceURL),
            at: .center,
            flatFieldProfile: profile,
            sampleRadius: 0.012
        )
        try require(
            sample.sourceFlatFieldRevision == profile.renderRevision,
            "从带 EXIF 方向素材生成的平场未能应用回同一素材"
        )
        print("✓ EXIF 方向旋转后的平场尺寸与运行时兼容性通过")
    }

    private static func relativeError(_ lhs: Double, _ rhs: Double) -> Double {
        abs(lhs - rhs) / max(1e-9, max(abs(lhs), abs(rhs)))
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

    private static func verifySyntheticDensityGPUParity() async throws {
        let width = 96
        let height = 32
        let baseLinear = 0.80
        let denseLinear = 0.08
        let middleLinear = sqrt(baseLinear * denseLinear)
        let signals = [baseLinear, middleLinear, denseLinear]
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let signal = signals[min(2, x / (width / 3))]
                let encoded = sRGBByte(signal)
                let offset = (y * width + x) * 4
                pixels[offset] = encoded
                pixels[offset + 1] = encoded
                pixels[offset + 2] = encoded
                pixels[offset + 3] = 255
            }
        }

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLDensityGPU-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("density-bands.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: sourceURL)

        let statistics = DensityStatistics(
            filmBaseLinear: RGBValue(red: baseLinear, green: baseLinear, blue: baseLinear),
            maximumDensityLinear: RGBValue(red: denseLinear, green: denseLinear, blue: denseLinear),
            apertureSampleCount: width * height,
            filmBaseSampleCount: width * height / 3
        )
        let analysis = FilmAnalysis(
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            low: RGBValue(red: 0.2, green: 0.2, blue: 0.2),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: width * height,
            filmBaseSampleCount: width * height / 3,
            densityStatistics: statistics
        )
        var asset = FilmAsset(url: sourceURL)
        asset.isConverted = true
        asset.filmAnalysis = analysis
        asset.adjustments = .neutral
        asset.adjustments.negativeConversionMethod = .densityV1
        asset.adjustments.preserveSprockets = false

        let pipeline = ImagePipeline()
        let gpu = try await pipeline.preview(for: asset, maxDimension: 900)
        let cpu = try NegativeDeveloper.develop(
            RGBA8Image(width: width, height: height, pixels: pixels),
            analysis: analysis,
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                preserveSprockets: false,
                conversionMethod: .densityV1
            )
        )
        for (column, normalizedX) in [(16, 0.17), (48, 0.51), (80, 0.84)] {
            let cpuOffset = ((height / 2) * width + column) * 4
            let cpuRGB = Array(cpu.pixels[cpuOffset..<(cpuOffset + 3)])
            let gpuRGB = try sampleRGB(gpu.image, x: normalizedX, y: 0.5)
            try require(colorDistance(cpuRGB, gpuRGB) <= 6, "CPU/GPU 密度显影像素不一致")
        }
        let base = try sampleRGB(gpu.image, x: 0.17, y: 0.5)[0]
        let middle = try sampleRGB(gpu.image, x: 0.51, y: 0.5)[0]
        let dense = try sampleRGB(gpu.image, x: 0.84, y: 0.5)[0]
        try require(base < middle && middle < dense, "GPU 密度端点顺序异常")

        var legacyAnalysis = analysis
        legacyAnalysis.densityStatistics = nil
        let manualAperture = NormalizedRect(x: 0.08, y: 0.12, width: 0.84, height: 0.76)
        legacyAnalysis.setManualAperture(manualAperture)
        asset.filmAnalysis = legacyAnalysis
        let upgraded = try await pipeline.preview(for: asset, maxDimension: 900)
        try require(
            upgraded.analysis?.manualAperture == manualAperture,
            "旧图库补做密度分析时丢失了手动画幅"
        )
        try require(upgraded.analysis?.densityStatistics != nil, "旧图库未补做 Float32 密度分析")
        asset.filmAnalysis = analysis

        var edgeAnalysis = analysis
        edgeAnalysis.aperture = NormalizedRect(x: 0.18, y: 0.18, width: 0.64, height: 0.64)
        asset.filmAnalysis = edgeAnalysis
        asset.adjustments.preserveSprockets = true
        let neutralEdge = try await pipeline.preview(for: asset, maxDimension: 900)
        asset.adjustments.exposure = 2
        asset.adjustments.temperature = 900
        let editedEdge = try await pipeline.preview(for: asset, maxDimension: 900)
        let neutralCorner = try sampleRGB(neutralEdge.image, x: 0.02, y: 0.02)
        let editedCorner = try sampleRGB(editedEdge.image, x: 0.02, y: 0.02)
        let neutralCenter = try sampleRGB(neutralEdge.image, x: 0.5, y: 0.5)
        let editedCenter = try sampleRGB(editedEdge.image, x: 0.5, y: 0.5)
        try require(colorDistance(neutralCorner, editedCorner) == 0, "最终齿孔合成被全局调整污染")
        try require(colorDistance(neutralCenter, editedCenter) > 8, "主体全局调整未生效")

        asset.adjustments.negativeConversionMethod = .adaptiveLegacy
        asset.adjustments.exposure = 0
        asset.adjustments.temperature = 0
        let legacyNeutralEdge = try await pipeline.preview(for: asset, maxDimension: 900)
        asset.adjustments.exposure = 2
        let legacyEditedEdge = try await pipeline.preview(for: asset, maxDimension: 900)
        let legacyNeutralCorner = try sampleRGB(legacyNeutralEdge.image, x: 0.02, y: 0.02)
        let legacyEditedCorner = try sampleRGB(legacyEditedEdge.image, x: 0.02, y: 0.02)
        try require(
            colorDistance(legacyNeutralCorner, legacyEditedCorner) > 2,
            "0.14 兼容模式未保留旧版早期齿孔处理语义"
        )
        print("✓ CPU/GPU 密度显影合成像素对齐通过")
        print("✓ 齿孔最终合成与主体调整隔离通过")
        print("✓ 0.14 兼容模式的旧版齿孔语义通过")
    }

    /// Sharing-size exports render at full quality, then downsample so the
    /// long edge matches the recipe exactly; smaller sources are not enlarged.
    private static func verifyLongEdgeExport() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLLongEdge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let sourceURL = folder.appendingPathComponent("long-edge-source.png")
        let source = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
            .cropped(to: CGRect(x: 0, y: 0, width: 1_200, height: 800))
        let context = CIContext()
        try context.writePNGRepresentation(
            of: source,
            to: sourceURL,
            format: .RGBA8,
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )
        // An unconverted, neutral render keeps the white source white, so
        // any darkened border pixel can only come from the resampler.
        var asset = FilmAsset(url: sourceURL)
        asset.adjustments = .neutral
        asset.adjustments.preserveSprockets = false
        let pipeline = ImagePipeline()

        func exportedSize(_ recipe: ExportRecipe, name: String) async throws -> (Int, Int) {
            let url = folder.appendingPathComponent(name)
            try await pipeline.export(asset: asset, to: url, recipe: recipe)
            guard let image = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
            else { throw DiagnosticFailure.failed("长边导出无法读取：\(name)") }
            return (
                properties[kCGImagePropertyPixelWidth] as? Int ?? 0,
                properties[kCGImagePropertyPixelHeight] as? Int ?? 0
            )
        }

        let resized = try await exportedSize(ExportRecipe(maxLongEdge: 512), name: "resized.jpg")
        try require(resized.0 == 512 && abs(resized.1 - 341) <= 1, "长边 512 导出尺寸异常：\(resized)")
        guard let resizedSource = CGImageSourceCreateWithURL(
                folder.appendingPathComponent("resized.jpg") as CFURL,
                nil
              ),
              let resizedImage = CGImageSourceCreateImageAtIndex(resizedSource, 0, nil) else {
            throw DiagnosticFailure.failed("长边导出无法解码")
        }
        let edge = try sampleRGB(resizedImage, x: 0.0005, y: 0.0005)
        let center = try sampleRGB(resizedImage, x: 0.5, y: 0.5)
        try require(colorDistance(edge, center) < 3, "长边导出边缘被重采样压暗：\(edge) / \(center)")
        let tiff = try await exportedSize(
            ExportRecipe(format: .tiff, bitDepth: .sixteen, maxLongEdge: 600),
            name: "resized.tif"
        )
        try require(tiff.0 == 600 && tiff.1 == 400, "长边 600 TIFF 导出尺寸异常：\(tiff)")
        let notEnlarged = try await exportedSize(ExportRecipe(maxLongEdge: 4_096), name: "full.jpg")
        try require(notEnlarged.0 == 1_200 && notEnlarged.1 == 800, "小图不应被放大导出：\(notEnlarged)")
        print("✓ 长边尺寸导出（JPEG/16-bit TIFF、不放大）检查通过")

        // Straightening crops to the same aspect, reports the same size in
        // metadata, and leaves no empty or darkened corners.
        asset.adjustments.straightenDegrees = 3
        let scale = StraightenGeometry.cropScale(aspect: 1.5, degrees: 3)
        let expected = (Int((1_200 * scale).rounded(.down)), Int((800 * scale).rounded(.down)))
        let straightened = try await exportedSize(.standardJPEG, name: "straightened.jpg")
        try require(
            abs(straightened.0 - expected.0) <= 1 && abs(straightened.1 - expected.1) <= 1,
            "拉直导出尺寸异常：\(straightened) / \(expected)"
        )
        let reported = await pipeline.metadata(for: asset)
        try require(
            abs(reported.pixelWidth - straightened.0) <= 1 && abs(reported.pixelHeight - straightened.1) <= 1,
            "拉直后元数据尺寸与导出不一致"
        )
        guard let straightenedSource = CGImageSourceCreateWithURL(
                folder.appendingPathComponent("straightened.jpg") as CFURL,
                nil
              ),
              let straightenedImage = CGImageSourceCreateImageAtIndex(straightenedSource, 0, nil) else {
            throw DiagnosticFailure.failed("拉直导出无法解码")
        }
        for corner in [(0.0005, 0.0005), (0.9995, 0.0005), (0.0005, 0.9995), (0.9995, 0.9995)] {
            let pixel = try sampleRGB(straightenedImage, x: corner.0, y: corner.1)
            try require(colorDistance(pixel, [255, 255, 255]) < 6, "拉直导出角落出现空白或压暗：\(pixel)")
        }
        print("✓ 拉直导出尺寸、元数据与无空白角检查通过")

        // XMP is added without touching the encoded pixels, depth or profile,
        // and can be switched off per recipe.
        asset.adjustments.straightenDegrees = nil
        let catalog = ExportMetadata(
            title: "帧01",
            rating: 4,
            colorLabel: 1,
            filmStock: "Kodak Portra 400",
            rollName: "胶卷 03"
        )
        let taggedURL = folder.appendingPathComponent("tagged.tif")
        try await pipeline.export(asset: asset, to: taggedURL, recipe: .archivalTIFF, metadata: catalog)
        guard let taggedSource = CGImageSourceCreateWithURL(taggedURL as CFURL, nil),
              let tagged = CGImageSourceCopyMetadataAtIndex(taggedSource, 0, nil),
              let taggedProperties = CGImageSourceCopyPropertiesAtIndex(taggedSource, 0, nil) as? [CFString: Any]
        else { throw DiagnosticFailure.failed("带元数据的导出无法读取") }
        func xmp(_ path: String) -> String? {
            CGImageMetadataCopyStringValueWithPath(tagged, nil, path as CFString) as String?
        }
        try require(xmp("xmp:Rating") == "4", "XMP 评分未写入")
        try require(xmp("xmp:Label") == "Red", "XMP 色标未写入")
        try require(xmp("dc:description")?.contains("Kodak Portra 400") == true, "XMP 胶片描述未写入")
        try require(taggedProperties[kCGImagePropertyDepth] as? Int == 16, "写入元数据后 TIFF 位深改变")
        try require(
            (taggedProperties[kCGImagePropertyProfileName] as? String)?.localizedCaseInsensitiveContains("P3") == true,
            "写入元数据后 ICC 配置丢失"
        )
        let plainURL = folder.appendingPathComponent("plain.jpg")
        try await pipeline.export(
            asset: asset,
            to: plainURL,
            recipe: ExportRecipe(embedsMetadata: false),
            metadata: catalog
        )
        let plainMetadata = CGImageSourceCreateWithURL(plainURL as CFURL, nil)
            .flatMap { CGImageSourceCopyMetadataAtIndex($0, 0, nil) }
        try require(
            plainMetadata.flatMap { CGImageMetadataCopyStringValueWithPath($0, nil, "xmp:Rating" as CFString) } == nil,
            "关闭元数据后不应写入 XMP"
        )
        print("✓ 导出 XMP 评分/色标/胶片信息与无损写入检查通过")
    }

    /// Rendered keystone + straighten must put image content exactly where
    /// `GeometryCorrection` (and therefore every overlay and tap) expects it.
    private static func verifyGeometryCorrectionAlignment() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLGeometry-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let width = 900, height = 600
        let red = (x: 0.32, y: 0.27)
        let blue = (x: 0.71, y: 0.78)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法建立几何诊断画布") }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext is y up; marker positions are given top-left, y down.
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fillEllipse(in: CGRect(x: red.x * 900 - 7, y: (1 - red.y) * 600 - 7, width: 14, height: 14))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(x: blue.x * 900 - 7, y: (1 - blue.y) * 600 - 7, width: 14, height: 14))
        let sourceURL = folder.appendingPathComponent("markers.png")
        guard let markers = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(sourceURL as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { throw DiagnosticFailure.failed("无法写入几何诊断图") }
        CGImageDestinationAddImage(destination, markers, nil)
        guard CGImageDestinationFinalize(destination) else { throw DiagnosticFailure.failed("无法写入几何诊断图") }

        var asset = FilmAsset(url: sourceURL)
        asset.adjustments = .neutral
        asset.adjustments.keystoneVertical = 0.5
        asset.adjustments.keystoneHorizontal = -0.3
        asset.adjustments.straightenDegrees = 3
        let outputURL = folder.appendingPathComponent("corrected.tif")
        try await ImagePipeline().export(asset: asset, to: outputURL, recipe: ExportRecipe(format: .tiff))
        guard let outputSource = CGImageSourceCreateWithURL(outputURL as CFURL, nil),
              let output = CGImageSourceCreateImageAtIndex(outputSource, 0, nil)
        else { throw DiagnosticFailure.failed("几何校正导出无法读取") }

        var pixels = [UInt8](repeating: 0, count: output.width * output.height * 4)
        guard let readback = CGContext(
            data: &pixels, width: output.width, height: output.height, bitsPerComponent: 8,
            bytesPerRow: output.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法读取几何校正像素") }
        readback.draw(output, in: CGRect(x: 0, y: 0, width: output.width, height: output.height))
        func centroid(_ matches: (UInt8, UInt8, UInt8) -> Bool) -> (x: Double, y: Double)? {
            var sumX = 0.0, sumY = 0.0, count = 0.0
            for row in 0..<output.height {
                for column in 0..<output.width {
                    let index = (row * output.width + column) * 4
                    if matches(pixels[index], pixels[index + 1], pixels[index + 2]) {
                        sumX += Double(column) + 0.5
                        sumY += Double(row) + 0.5
                        count += 1
                    }
                }
            }
            guard count > 20 else { return nil }
            // Bitmap rows from CGContext are stored top row first.
            return (x: sumX / count / Double(output.width), y: sumY / count / Double(output.height))
        }
        let correction = asset.adjustments.geometryCorrection(aspect: 1.5)
        for (marker, matches) in [
            (red, { (r: UInt8, g: UInt8, b: UInt8) in r > 180 && g < 90 && b < 90 }),
            (blue, { (r: UInt8, g: UInt8, b: UInt8) in b > 180 && r < 90 && g < 90 })
        ] {
            guard let found = centroid(matches) else { throw DiagnosticFailure.failed("几何校正后找不到标记点") }
            let expected = correction.displayPoint(forOrientedPoint: marker)
            try require(
                abs(found.x - expected.x) < 0.008 && abs(found.y - expected.y) < 0.008,
                "梯形/拉直渲染与坐标映射不一致：实际 \(found) / 预期 \(expected)"
            )
        }
        let expectedWidth = Int((900 * correction.cropScale).rounded(.down))
        try require(abs(output.width - expectedWidth) <= 1, "梯形校正导出尺寸异常")
        print("✓ 梯形 + 拉直渲染与坐标映射逐点对齐")
    }

    /// A ColorChecker calibration must render on the GPU exactly as the
    /// portable profile computes it: matrix, slopes and Dmax anchoring.
    private static func verifyColorChartCalibrationParity() async throws {
        let base = RGBValue(red: 0.85, green: 0.55, blue: 0.35)
        let gamma = [0.58, 0.64, 0.70]
        let dyes = [[1.0, 0.10, 0.03], [0.08, 1.0, 0.14], [0.02, 0.12, 1.0]]
        func scan(_ scene: RGBValue) -> RGBValue {
            let logs = [scene.red, scene.green, scene.blue].enumerated().map { channel, value in
                gamma[channel] * max(0, log10(max(value, 1e-6) / 0.18) + 1.5)
            }
            let density = dyes.map { $0[0] * logs[0] + $0[1] * logs[1] + $0[2] * logs[2] }
            return RGBValue(
                red: base.red * pow(10, -density[0]),
                green: base.green * pow(10, -density[1]),
                blue: base.blue * pow(10, -density[2])
            )
        }
        let signals = ColorChecker.referenceLinear.map(scan)

        // One vertical stripe per patch, so row order cannot matter.
        let stripe = 20, width = ColorChecker.patchCount * stripe, height = 40
        var floats = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let signal = signals[x / stripe]
                let offset = (y * width + x) * 4
                floats[offset] = Float(signal.red)
                floats[offset + 1] = Float(signal.green)
                floats[offset + 2] = Float(signal.blue)
            }
        }
        guard let linear = CGColorSpace(name: CGColorSpace.linearSRGB) else {
            throw DiagnosticFailure.failed("无法建立线性色彩空间")
        }
        let negative = CIImage(
            bitmapData: floats.withUnsafeBufferPointer { Data(buffer: $0) },
            bytesPerRow: width * MemoryLayout<Float>.size * 4,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: linear
        )
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLColorChart-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("chart-negative.tif")
        try CIContext(options: [.workingColorSpace: linear, .outputColorSpace: linear]).writeTIFFRepresentation(
            of: negative, to: sourceURL, format: .RGBA16, colorSpace: linear, options: [:]
        )

        let statistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: signals[18],
            apertureSampleCount: width * height,
            filmBaseSampleCount: 1_000
        )
        let analysis = FilmAnalysis(
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: width * height,
            filmBaseSampleCount: 1_000,
            densityStatistics: statistics
        )
        let result = try ColorCheckerCalibrator.solve(
            patchSignals: signals, base: base, dense: signals[18], grade: 1
        )
        var asset = FilmAsset(url: sourceURL)
        asset.isConverted = true
        asset.filmAnalysis = analysis
        asset.adjustments = .neutral
        asset.adjustments.negativeConversionMethod = .densityV1
        asset.adjustments.preserveSprockets = false
        asset.adjustments.densityCalibration = DensityCalibration().settingColorChart(
            matrix: result.matrix, channelSlope: result.channelSlope, strength: 1, fit: result.fit
        )
        let gpu = try await ImagePipeline().preview(for: asset, maxDimension: 900)
        let profile = DensityDevelopmentProfile(analysis: analysis, calibration: asset.adjustments.densityCalibration)
        try require(profile.channelSlope != nil, "色卡校准未进入校准显影路径")
        let saturation = NegativeDevelopmentSettings.defaultDensitySaturation
        var changed = 0
        for (index, signal) in signals.enumerated() {
            let x = profile.normalizedDensity(forLinearRGB: signal)
            let paper = [x.red, x.green, x.blue].map { DensityDevelopmentProfile.paperCurve($0, grade: 1) }
            let luma = paper[0] * 0.2126 + paper[1] * 0.7152 + paper[2] * 0.0722
            let expected = paper.map { sRGBByte(min(1, max(0, luma + saturation * ($0 - luma)))) }
            let measured = try sampleRGB(gpu.image, x: (Double(index) + 0.5) / Double(ColorChecker.patchCount), y: 0.5)
            try require(
                colorDistance(expected, measured) <= 6,
                "色卡校准 GPU 渲染与核心计算不一致：色块 \(index + 1) 预期 \(expected) 实际 \(measured)"
            )
            let plain = DensityDevelopmentProfile(analysis: analysis).normalizedDensity(forLinearRGB: signal)
            if abs(plain.red - x.red) + abs(plain.green - x.green) + abs(plain.blue - x.blue) > 0.02 { changed += 1 }
        }
        try require(changed >= 12, "色卡校准没有改变彩色色块")
        print("✓ 色卡校准 GPU 渲染与核心计算逐色块一致")
    }

    private static func verifyPublicColorCheckerGroundTruth(at sourceURL: URL) async throws {
        guard let source = CIImage(
            contentsOf: sourceURL,
            options: [.applyOrientationProperty: true]
        ) else {
            throw DiagnosticFailure.failed("无法读取 CC0 ColorChecker 公开样片")
        }
        let base = RGBValue(red: 0.85, green: 0.55, blue: 0.35)
        let dense = RGBValue(red: base.red / 10, green: base.green / 10, blue: base.blue / 10)
        guard let linearColorSpace = CGColorSpace(name: CGColorSpace.linearSRGB) else {
            throw DiagnosticFailure.failed("无法建立 ColorChecker 合成负片")
        }
        let context = CIContext(options: [
            .workingColorSpace: linearColorSpace,
            .outputColorSpace: linearColorSpace
        ])
        // base / (1 + 9 * positive) per channel in linear light, computed on
        // the CPU so the diagnostic needs no runtime-compiled kernel.
        let extent = source.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        context.render(
            source,
            toBitmap: &pixels,
            rowBytes: width * MemoryLayout<Float>.size * 4,
            bounds: extent,
            format: .RGBAf,
            colorSpace: linearColorSpace
        )
        let channelBase = [Float(base.red), Float(base.green), Float(base.blue)]
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            for channel in 0..<3 {
                let positive = min(1, max(0, pixels[offset + channel]))
                pixels[offset + channel] = channelBase[channel] / (1 + 9 * positive)
            }
            pixels[offset + 3] = 1
        }
        let negative = CIImage(
            bitmapData: pixels.withUnsafeBufferPointer { Data(buffer: $0) },
            bytesPerRow: width * MemoryLayout<Float>.size * 4,
            size: extent.size,
            format: .RGBAf,
            colorSpace: linearColorSpace
        )

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLColorChecker-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let negativeURL = folder.appendingPathComponent("colorchecker-synthetic-negative.tif")
        try context.writeTIFFRepresentation(
            of: negative,
            to: negativeURL,
            format: .RGBA16,
            colorSpace: linearColorSpace,
            options: [:]
        )

        let statistics = DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: dense,
            apertureSampleCount: Int(source.extent.width * source.extent.height),
            filmBaseSampleCount: 1_000
        )
        let analysis = FilmAnalysis(
            aperture: NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            low: RGBValue(red: 0.1, green: 0.1, blue: 0.1),
            high: RGBValue(red: 0.9, green: 0.9, blue: 0.9),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: Int(source.extent.width * source.extent.height),
            filmBaseSampleCount: 1_000,
            densityStatistics: statistics
        )
        var originalAsset = FilmAsset(url: sourceURL)
        originalAsset.adjustments = .neutral
        var negativeAsset = FilmAsset(url: negativeURL)
        negativeAsset.isConverted = true
        negativeAsset.filmAnalysis = analysis
        negativeAsset.adjustments = .neutral
        negativeAsset.adjustments.negativeConversionMethod = .densityV1
        negativeAsset.adjustments.preserveSprockets = false

        let pipeline = ImagePipeline()
        let originalFrame = try await pipeline.preview(for: originalAsset, maxDimension: 900)
        let recoveredFrame = try await pipeline.preview(for: negativeAsset, maxDimension: 900)
        try require(
            originalFrame.image.width == recoveredFrame.image.width
                && originalFrame.image.height == recoveredFrame.image.height,
            "ColorChecker 合成负片恢复尺寸不一致"
        )
        let samplePoints = [
            (0.18, 0.18), (0.34, 0.72), (0.50, 0.50), (0.68, 0.28), (0.82, 0.82)
        ]
        var totalDistance = 0
        for point in samplePoints {
            let expected = try sampleRGB(originalFrame.image, x: point.0, y: point.1)
            let recovered = try sampleRGB(recoveredFrame.image, x: point.0, y: point.1)
            let distance = colorDistance(expected, recovered)
            totalDistance += distance
            try require(distance <= 12, "ColorChecker 已知真值恢复偏差过大")
        }
        try require(totalDistance <= 35, "ColorChecker 已知真值平均恢复偏差过大")
        print("✓ CC0 ColorChecker 合成负片的已知真值恢复通过")
    }

    private static func sRGBByte(_ linear: Double) -> UInt8 {
        let encoded = linear <= 0.003_130_8
            ? linear * 12.92
            : 1.055 * pow(linear, 1 / 2.4) - 0.055
        return UInt8((min(1, max(0, encoded)) * 255).rounded())
    }

    private static func writeRGBA8PNG(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        to url: URL
    ) throws {
        var mutable = pixels
        let image: CGImage? = mutable.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
        guard let image,
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
              ) else {
            throw DiagnosticFailure.failed("无法建立密度 GPU 诊断图像")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw DiagnosticFailure.failed("无法写入密度 GPU 诊断图像")
        }
    }

    private static func writeRGBA8TIFF(
        _ pixels: [UInt8],
        width: Int,
        height: Int,
        orientation: Int,
        to url: URL
    ) throws {
        var mutable = pixels
        let image: CGImage? = mutable.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(
                data: bytes.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            return context.makeImage()
        }
        guard let image,
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.tiff.identifier as CFString,
                1,
                nil
              ) else {
            throw DiagnosticFailure.failed("无法建立带 EXIF 方向的 TIFF 诊断图像")
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: orientation
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw DiagnosticFailure.failed("无法写入带 EXIF 方向的 TIFF 诊断图像")
        }
    }

    private static func sampleRGB(_ image: CGImage, x: Double, y: Double) throws -> [UInt8] {
        Array(try sampleRGBA(image, x: x, y: y).prefix(3))
    }

    private static func sampleRGBA(_ image: CGImage, x: Double, y: Double) throws -> [UInt8] {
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
        return Array(pixels[offset..<(offset + 4)])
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

    // MARK: - Dust removal and crop

    /// RGBA8 pixels of `image`, top row first, in sRGB.
    private static func rgbaPixels(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(
            data: &pixels,
            width: image.width,
            height: image.height,
            bitsPerComponent: 8,
            bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法读取诊断像素") }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels
    }

    private static func readImage(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw DiagnosticFailure.failed("无法读取导出文件 \(url.lastPathComponent)")
        }
        return image
    }

    /// Centroid (top-left, normalized) and count of pixels that match.
    private static func centroid(
        of image: CGImage,
        where matches: (UInt8, UInt8, UInt8) -> Bool
    ) throws -> (x: Double, y: Double, count: Int) {
        let pixels = try rgbaPixels(image)
        var sumX = 0.0
        var sumY = 0.0
        var count = 0
        for row in 0..<image.height {
            for column in 0..<image.width {
                let index = (row * image.width + column) * 4
                if matches(pixels[index], pixels[index + 1], pixels[index + 2]) {
                    sumX += Double(column) + 0.5
                    sumY += Double(row) + 0.5
                    count += 1
                }
            }
        }
        guard count > 0 else { return (0, 0, 0) }
        return (sumX / Double(count) / Double(image.width), sumY / Double(count) / Double(image.height), count)
    }

    /// Compare linear Float32 pixels before any development, including
    /// pixels outside the repairs. Keep the old whole-cluster schedule here.
    private static func verifySparseHealPixels() throws {
        let w = 377, h = 253
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        let pipeline = ImagePipeline()
        var input = HealRaster(width: w, height: h, pixels: [Float](repeating: 1, count: w * h * 4))
        for y in 0..<h {
            for x in 0..<w {
                // Exactly representable in both the working and output formats.
                let i = (y * w + x) * 4
                input.pixels[i] = Float((x * 17 + y * 11) % 253) / 256
                input.pixels[i + 1] = Float((x + y * 23) % 251) / 256
                input.pixels[i + 2] = Float((x * 37 + y) % 241) / 256
            }
        }
        let image = CIImage(
            bitmapData: input.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
            size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space
        ).transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -7, ty: CGFloat(h + 19)))
        let a = NormalizedPoint(x: 0.071, y: 0.09)
        let b = NormalizedPoint(x: 0.93, y: 0.975)
        let first = HealSpot(points: [a], radius: 0.032, source: b, mode: .clone)
        let chain = [
            first,
            HealSpot(points: [b], radius: 0.047, source: a, opacity: 0.8),
            HealSpot(points: [.center], radius: 0.04, source: a, mode: .clone),
            HealSpot(points: [a, .center, b], radius: 0.013, source: NormalizedPoint(x: 0.97, y: 0.004)),
            HealSpot(points: [b], radius: 0.05, source: NormalizedPoint(x: 0.951, y: 0.963)),
            HealSpot(points: [.center], source: b, isEnabled: false)
        ]
        for spots in [[first], chain, Array(chain.reversed())] {
            let enabled = spots.filter(\.isEnabled).map { $0.pixelSpot(imageWidth: w, imageHeight: h) }
            var legacy = input
            for cluster in HealSpotRenderer.clusters(enabled, imageBounds: input.bounds) {
                HealSpotRenderer.apply(cluster.spots, to: &legacy)
            }
            try require(legacy.pixels != input.pixels, "除尘对照组未改变像素")
            let result = try autoreleasepool { try pipeline.healed(image, spots: spots) }
            var actual = [Float](repeating: 0, count: w * h * 4)
            context.render(result, toBitmap: &actual, rowBytes: w * 16, bounds: image.extent, format: .RGBAf, colorSpace: space)
            for y in 0..<h {
                let top = (h - y - 1) * w * 4
                let bottom = y * w * 4
                for x in 0..<(w * 4) where actual[top + x].bitPattern != legacy.pixels[bottom + x].bitPattern {
                    throw DiagnosticFailure.failed("除尘调度改变了像素 (\(x / 4), \(y)) 通道 \(x % 4)，\(legacy.pixels[bottom + x]) → \(actual[top + x])")
                }
            }
        }
        print("✓ 远源、重叠取样、越界笔刷与反向顺序的除尘像素和旧调度逐位一致")
    }

    /// Fractional alpha must survive a repair, including on untouched pixels
    /// in a written page and where two page groups leave a hole.
    private static func verifyHealPageReplacement() throws {
        let w = 265, h = 183
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        let pipeline = ImagePipeline()
        var input = HealRaster(width: w, height: h, pixels: [Float](repeating: 0.5, count: w * h * 4))
        for y in 0..<h {
            for x in 0..<w {
                let i = (y * w + x) * 4
                input.pixels[i] = Float((x * 7 + y * 11) % 121) / 256
                input.pixels[i + 1] = Float(y % 64) / 128
                input.pixels[i + 2] = 0.125
            }
        }
        let image = CIImage(
            bitmapData: input.pixels.withUnsafeBytes { Data($0) }, bytesPerRow: w * 16,
            size: CGSize(width: w, height: h), format: .RGBAf, colorSpace: space
        ).transformed(by: CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 11, ty: CGFloat(h - 9)))
        let spots = [
            HealSpot(points: [.init(x: 0.98, y: 0.98)], source: .center, mode: .clone),
            HealSpot(points: [.init(x: 0.74, y: 0.98)], source: .center, mode: .clone)
        ]
        // A self-clone must also be invisible under a subpixel transform.
        // Nearest sampling the repair itself would lose detail within pages.
        func shifted(_ input: CIImage) -> [UInt8] {
            let shifted = input.transformed(by: CGAffineTransform(translationX: 0.375, y: 0.375))
            var bytes = [UInt8](repeating: 0, count: w * h * 4)
            context.render(shifted, toBitmap: &bytes, rowBytes: w * 4, bounds: image.extent,
                           format: .RGBA8, colorSpace: space)
            return bytes
        }
        let original = shifted(image)
        for repairs in [spots, RenderFixtures.scatteredSpots()] {
            var reference = input
            HealSpotRenderer.apply(repairs.map { $0.pixelSpot(imageWidth: w, imageHeight: h) }, to: &reference)
            try require(reference.pixels != input.pixels, "半透明除尘对照未改变像素")
            let output = try pipeline.healed(image, spots: repairs, resampling: false)
            var pixels = [Float](repeating: 0, count: w * h * 4)
            context.render(output, toBitmap: &pixels, rowBytes: w * 16, bounds: image.extent, format: .RGBAf, colorSpace: space)
            for y in 0..<h {
                let top = (h - y - 1) * w * 4, bottom = y * w * 4
                for x in 0..<(w * 4) where pixels[top + x].bitPattern != reference.pixels[bottom + x].bitPattern {
                    throw DiagnosticFailure.failed("除尘补丁未直接替换像素 (\(x / 4), \(y)) 通道 \(x % 4)")
                }
            }
            let identity = repairs.map { HealSpot(points: [$0.anchor], source: $0.anchor, mode: .clone) }
            let moved = shifted(try pipeline.healed(image, spots: identity))
            let error = zip(original, moved).map { abs(Int($0) - Int($1)) }.max() ?? 0
            try require(error <= 1, "亚像素变换后除尘页边缘或细节异常（最大差 \(error)）")
        }
        print("✓ 逐页替换除尘像素，半透明通道和页间空隙逐位一致，亚像素变换保留页内细节")
    }

    private static func verifyRawHealPrecision() throws {
        let w = 1_800, h = 1_200
        let extent = CGRect(x: 0, y: 0, width: w, height: h)
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let context = CIContext(options: [.workingColorSpace: space, .cacheIntermediates: false])
        let pipeline = ImagePipeline()
        // A direct Float32 sample that cannot survive a half-float round trip.
        let source = CIImage(color: CIColor(red: 0.314159, green: 0.25, blue: 0.5, colorSpace: space)!)
            .cropped(to: CGRect(x: w / 2, y: 0, width: w / 2, height: h))
            .composited(over: CIImage(color: .black).cropped(to: extent))
        func red(_ image: CIImage, x: Int) -> Float {
            var pixel = [Float](repeating: 0, count: 4)
            context.render(image, toBitmap: &pixel, rowBytes: 16, bounds: CGRect(x: x, y: h / 2, width: 1, height: 1),
                           format: .RGBAf, colorSpace: space)
            return pixel[0]
        }
        let direct = red(source, x: w * 3 / 4)
        try require(direct != red(source.insertingIntermediate(), x: w * 3 / 4), "精度样本未区分 Float32 与半精度")
        let spot = HealSpot(points: [.init(x: 0.25, y: 0.5)], source: .init(x: 0.75, y: 0.5), mode: .clone)
        for dense in [false, true] {
            let spots = (dense ? RenderFixtures.scatteredSpots() : []) + [spot]
            var usage = HealBufferUsage()
            let result = try pipeline.healed(
                source, spots: spots, input: .raw(lensCorrection: false, preview: true),
                observeBuffers: { usage = $0 }
            )
            try require(red(result, x: w / 4).bitPattern == direct.bitPattern, "RAW 除尘取样提前舍入到半精度")
            if dense {
                try require(usage.readbacks == 1 && usage.largestRead <= min(5 * usage.working, 3 * 1_024 * 1_024),
                            "密集 RAW 预览未在页数和 48 MiB 上限内合批")
            } else {
                try require(usage.readbacks == 2 && usage.largestRead <= 512 * 512, "稀疏 RAW 预览不应读取中间区域")
            }
        }
        print("✓ RAW 除尘保留 Float32 取样精度，远源分块，密集标准预览限额内一次读回")
    }

    /// Count the actual Float32 allocations, including page padding,
    /// upload staging and all output patches retained by the graph.
    private static func measureHeal(
        _ name: String, image: CIImage, spots: [HealSpot], scale: CGFloat = 1
    ) throws -> Bool {
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        let pipeline = ImagePipeline()
        let width = Int(image.extent.width), height = Int(image.extent.height)
        let area = spots.reduce(0) { total, spot in
            let pixel = spot.pixelSpot(imageWidth: width, imageHeight: height)
            let target = pixel.targetBounds, source = pixel.sourceBounds
            return total + target.width * target.height + source.width * source.height
        }
        var usage = HealBufferUsage()
        let start = Date()
        let healed = try pipeline.healed(image, spots: spots, observeBuffers: { usage = $0 })
        let result = healed.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let w = Int(result.extent.width), h = Int(result.extent.height)
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        context.render(result, toBitmap: &pixels, rowBytes: w * 4, bounds: result.extent, format: .RGBA8, colorSpace: nil)
        let ms = Date().timeIntervalSince(start) * 1000
        print("· 除尘 \(name) \(width)×\(height) \(spots.count) 点，目标和取样 \(area) px，"
              + "工作区/最大读取/输出 \(usage.working)/\(usage.largestRead)/\(usage.output) px，"
              + "\(usage.patches) 块，峰值 \(usage.peak) px，\(String(format: "%.1f", ms)) ms")
        try require(usage.output > 0 && usage.largestRead > 0, "未执行除尘处理器")
        if scale < 1 {
            for spot in spots {
                let x = Int(spot.anchor.x * Double(w)), y = Int(spot.anchor.y * Double(h))
                try require(pixels[((h - 1 - y) * w + x) * 4] > 240, "远距离仿制没有写回白色取样")
            }
        }
        return usage.peak <= 8 * area && usage.largestRead <= 512 * 512
    }

    private static func verifyHealBuffers() throws {
        var passed = true
        for (width, height) in [(6_000, 4_000), (12_000, 8_400)] {
            let extent = CGRect(x: 0, y: 0, width: width, height: height)
            let a = NormalizedPoint(x: 0.02, y: 0.02)
            let b = NormalizedPoint(x: 0.98, y: 0.98)
            let radius = 32.0 / Double(height)
            func clone(_ target: NormalizedPoint, _ source: NormalizedPoint) -> HealSpot {
                HealSpot(points: [target], radius: radius, source: source, mode: .clone)
            }
            let nearA = NormalizedPoint(x: a.x + 120 / Double(width), y: a.y)
            let nearB = NormalizedPoint(x: b.x - 120 / Double(width), y: b.y)
            for (label, spots) in [("远源", [clone(a, b)]), ("对角", [clone(a, nearA), clone(b, nearB)])] {
                let ok = try autoreleasepool {
                    var image = CIImage(color: .black).cropped(to: extent)
                    for spot in spots {
                        let source = CGRect(x: spot.source.x * Double(width) - 48, y: spot.source.y * Double(height) - 48,
                                            width: 96, height: 96)
                        image = CIImage(color: .white).cropped(to: source).composited(over: image)
                    }
                    // Keep the readback small while requesting the entire healed scan.
                    return try measureHeal(label, image: image, spots: spots, scale: 0.125)
                }
                passed = passed && ok
            }
        }
        try require(passed, "除尘缓冲区随目标和取样之间的距离增长")
    }

    private static func verifyHealPreviewReuse() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("scan.tif")
        try RenderFixtures.writeSweepNegative(to: url)
        var asset = FilmAsset(url: url)
        asset.adjustments = .neutral
        asset.adjustments.healSpots = RenderFixtures.scatteredSpots()
        let work = Mutex([HealBufferUsage]())
        let pipeline = ImagePipeline { usage in work.withLock { $0.append(usage) } }

        // Compare against a fresh pipeline so stale patches cannot pass just
        // because the cache key or the number of reads happened to look right.
        func check(_ label: String, size: CGFloat = 480, flat: FlatFieldProfile? = nil, reuse: Bool = false) async throws {
            let count = work.withLock { $0.count }
            let actual = try await pipeline.preview(for: asset, flatFieldProfile: flat, maxDimension: size)
            let fresh = try await ImagePipeline().preview(for: asset, flatFieldProfile: flat, maxDimension: size)
            let a = try rgbaPixels(actual.image), b = try rgbaPixels(fresh.image)
            try require(a == b, "\(label)后缓存除尘与重新渲染的像素不同")
            try require(work.withLock { $0.count } == count + (reuse ? 0 : 1), "\(label)后除尘读回次数不符")
        }
        try await check("首次预览")
        asset.adjustments.exposure = 0.4
        try await check("调整曝光", reuse: true)
        let output = folder.appendingPathComponent("export.tif")
        let reference = folder.appendingPathComponent("fresh.tif")
        _ = try await pipeline.export(asset: asset, to: output, recipe: .archivalTIFF)
        _ = try await ImagePipeline().export(asset: asset, to: reference, recipe: .archivalTIFF)
        let exported = try readImage(output), fresh = try readImage(reference)
        let bytes = try requireValue(exported.dataProvider?.data, "无法读取除尘导出像素")
        try require(work.withLock { $0.count } == 2 && bytes == fresh.dataProvider?.data, "导出应独立重新计算除尘")
        try await check("导出后继续调整曝光", reuse: true)
        let before = work.withLock { $0.count }
        let thumb = try await pipeline.thumbnail(for: asset)
        let again = try await pipeline.thumbnail(for: asset)
        let first = try rgbaPixels(thumb), second = try rgbaPixels(again)
        try require(first == second && work.withLock { $0.count } == before + 1, "缩略图尺寸或复用错误")
        asset.adjustments.healSpots?[0].source = .center
        try await check("移动取样源", size: 240)
        try await check("改变预览尺寸")
        let flat = diagnosticFlatFieldProfile(sourcePixelWidth: 480, sourcePixelHeight: 320)
        try await check("应用平场", flat: flat)
        try await check("重复平场", flat: flat, reuse: true)
        asset.sourceCrop = NormalizedRect(x: 0, y: 0, width: 0.5, height: 1)
        try await check("裁切", flat: flat)
        asset.sourceCrop?.x = 0.5
        try await check("同尺寸移动裁切", flat: flat)
        let replacement = folder.appendingPathComponent("replacement.tif")
        try RenderFixtures.writeLinearTIFF([Float](repeating: 1, count: 480 * 320 * 4),
                                           width: 480, height: 320, to: replacement)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
        try await check("原路径替换扫描文件", flat: flat)

        for name in ["JNL_REAL_RAW_SAMPLE", "JNL_REAL_RAW_SAMPLE_SECOND"] {
            guard let path = ProcessInfo.processInfo.environment[name] else { continue }
            asset = await pipeline.importSources([URL(fileURLWithPath: path)])[0]
            asset.adjustments.healSpots = RenderFixtures.scatteredSpots()
            try await check("RAW 标准预览", size: 1_800)
            let initial = work.withLock { $0.last! }
            try require(initial.readbacks > 0 && initial.retainedBytes <= 16 * 1_024 * 1_024, "RAW 除尘缓存超限")
            asset.adjustments.exposure = 0.3
            try await check("RAW 调整曝光", size: 1_800, reuse: true)
            asset.adjustments.crop = FrameCrop(rect: NormalizedRect(x: 0.13, y: 0.28, width: 0.64, height: 0.5))
            try await check("RAW 调整输出裁剪", size: 1_800, reuse: true)
            print("· RAW 40 点首次读回 \(initial.readbacks) 次，调整曝光和输出裁剪 0 次，缓存 \(initial.retainedBytes) 字节")
        }
        print("✓ 除尘预览复用、尺寸/取样/平场/裁切/原片失效均与重新渲染像素一致")
    }

    /// Spots are healed in groups whose working areas (target plus source)
    /// overlap. Two clone spots whose sources lie far along the top and the
    /// left edge form one group with an L-shaped working area; its bounding
    /// box covers the whole frame. A repair elsewhere inside that box
    /// belongs to another group and must survive.
    private static func verifyHealGroupsKeepEachOthersRepairs() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLHealGroups-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let side = 600
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for row in 0..<side {
            for column in 0..<side {
                let offset = (row * side + column) * 4
                let isDust = hypot(Double(column) + 0.5 - 300, Double(row) + 0.5 - 300) < 7
                let shade: UInt8 = isDust ? 12 : 160
                pixels[offset] = shade
                pixels[offset + 1] = shade
                pixels[offset + 2] = shade
            }
        }
        let url = folder.appendingPathComponent("speck.png")
        try writeRGBA8PNG(pixels, width: side, height: side, to: url)

        let speck = HealSpot(
            points: [NormalizedPoint(x: 0.5, y: 0.5)],
            radius: 11.0 / 600,
            source: NormalizedPoint(x: 0.56, y: 0.5)
        )
        let corner = NormalizedPoint(x: 0.08, y: 0.92)
        let alongTop = HealSpot(points: [corner], radius: 0.01, source: NormalizedPoint(x: 0.92, y: 0.92), mode: .clone)
        let alongLeft = HealSpot(points: [corner], radius: 0.01, source: NormalizedPoint(x: 0.08, y: 0.08), mode: .clone)
        let pipeline = ImagePipeline()
        for (label, spots) in [("先", [speck, alongTop, alongLeft]), ("后", [alongTop, alongLeft, speck])] {
            var asset = FilmAsset(url: url)
            asset.adjustments = .neutral
            asset.adjustments.healSpots = spots
            let frame = try await pipeline.preview(for: asset, maxDimension: 600)
            let center = try sampleRGB(frame.image, x: 0.5, y: 0.5)
            try require(
                center[1] > 140,
                "除尘点排在远距离仿制点之\(label)时，其修复被另一组的外接矩形覆盖回原样（中心 \(center)）"
            )
        }
        print("✓ 除尘分组互不覆盖：一组的外接矩形内，其他组的修复保留")
    }

    /// A heal spot placed in source coordinates removes the dust in every
    /// render path and follows quarter turns, straightening and keystone;
    /// the crop cuts exactly where the preview mapper says.
    private static func verifyDustRemovalAndCrop() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLDust-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let width = 900
        let height = 600
        // Dust and a red marker, top-left normalized positions.
        let dust = (x: 0.32, y: 0.27)
        let marker = (x: 0.62, y: 0.58)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let shade = UInt8(140 + 70 * column / width)
                pixels[offset] = shade
                pixels[offset + 1] = shade
                pixels[offset + 2] = shade
                if hypot(Double(column) + 0.5 - dust.x * 900, Double(row) + 0.5 - dust.y * 600) < 7 {
                    pixels[offset] = 12
                    pixels[offset + 1] = 12
                    pixels[offset + 2] = 12
                }
                if hypot(Double(column) + 0.5 - marker.x * 900, Double(row) + 0.5 - marker.y * 600) < 7 {
                    pixels[offset] = 250
                    pixels[offset + 1] = 0
                    pixels[offset + 2] = 0
                }
            }
        }
        let sourceURL = folder.appendingPathComponent("dusty.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: sourceURL)

        func isDust(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r < 70 && g < 70 && b < 70 }
        func isMarker(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r > 180 && g < 90 && b < 90 }

        var asset = FilmAsset(url: sourceURL)
        asset.adjustments = .neutral
        asset.adjustments.rotationQuarterTurns = 1
        asset.adjustments.straightenDegrees = 2.5
        asset.adjustments.keystoneVertical = 0.25
        let pipeline = ImagePipeline()
        let unhealed = try await pipeline.preview(for: asset, maxDimension: 900)
        let dustBefore = try centroid(of: unhealed.image, where: isDust)
        try require(dustBefore.count > 60, "除尘诊断：未修复时应能看到灰尘")

        // Source picked by the pipeline, in source (bottom-left) coordinates.
        let spotCenter = NormalizedPoint(x: dust.x, y: 1 - dust.y)
        var spot = HealSpot(points: [spotCenter], radius: 11.0 / 600)
        let suggested = try await pipeline.suggestHealSource(for: asset, spot: spot)
        let source = try requireValue(suggested, "除尘诊断：自动选源失败")
        try require(
            hypot((source.x - spotCenter.x) * 900, (source.y - spotCenter.y) * 600) > 22,
            "除尘诊断：自动选源不应与目标重叠"
        )
        spot.source = source
        asset.adjustments.healSpots = [spot]

        let mapper = PreviewCoordinateMapper(
            quarterTurns: 1,
            straightenDegrees: 2.5,
            displayAspect: 600.0 / 900.0,
            keystoneVertical: 0.25
        )
        let expectedDust = mapper.displayPoint(forSourcePoint: spotCenter)
        try require(
            abs(dustBefore.x - expectedDust.x) < 0.01 && abs(dustBefore.y - expectedDust.y) < 0.01,
            "除尘诊断：灰尘位置与坐标映射不一致"
        )
        let preview = try await pipeline.preview(for: asset, maxDimension: 900)
        let thumbnail = try await pipeline.thumbnail(for: asset, maxDimension: 240)
        let exportURL = folder.appendingPathComponent("healed.tif")
        try await pipeline.export(asset: asset, to: exportURL, recipe: ExportRecipe(format: .tiff))
        let exported = try readImage(exportURL)
        for (name, image) in [("预览", preview.image), ("缩略图", thumbnail), ("导出", exported)] {
            let remaining = try centroid(of: image, where: isDust)
            try require(remaining.count == 0, "除尘诊断：\(name)仍有 \(remaining.count) 个灰尘像素")
            let red = try centroid(of: image, where: isMarker)
            try require(red.count > 0, "除尘诊断：\(name)的标记点被误修")
        }
        try require(
            exported.width == preview.image.width && exported.height == preview.image.height,
            "除尘诊断：导出与预览尺寸不一致"
        )
        // Away from the spot the healed render is the unhealed one.
        let healedPixels = try rgbaPixels(preview.image)
        let plainPixels = try rgbaPixels(unhealed.image)
        var farDifference = 0
        for row in stride(from: 0, to: preview.image.height, by: 7) {
            for column in stride(from: 0, to: preview.image.width, by: 7) {
                let x = (Double(column) + 0.5) / Double(preview.image.width)
                let y = (Double(row) + 0.5) / Double(preview.image.height)
                guard hypot((x - expectedDust.x) * Double(preview.image.width), (y - expectedDust.y) * Double(preview.image.height)) > 40 else { continue }
                let index = (row * preview.image.width + column) * 4
                farDifference = max(farDifference, abs(Int(healedPixels[index]) - Int(plainPixels[index])))
            }
        }
        try require(farDifference <= 1, "除尘诊断：修复改变了远离灰尘的像素（\(farDifference)）")

        // Crop 1:1 around the marker after the same geometry.
        let frameAspect = Double(preview.image.width) / Double(preview.image.height)
        let markerDisplay = mapper.displayPoint(forSourcePoint: NormalizedPoint(x: marker.x, y: 1 - marker.y))
        var crop = FrameCrop.maximal(aspect: .square, orientation: .portrait, frameAspect: frameAspect)
        crop = crop.resizing(
            from: crop.rect,
            handle: .bottomRight,
            to: NormalizedPoint(x: crop.rect.x + crop.rect.width * 0.8, y: crop.rect.y + crop.rect.height * 0.8),
            frameAspect: frameAspect
        )
        crop = crop.moved(
            dx: markerDisplay.x - (crop.rect.x + crop.rect.width / 2),
            dy: markerDisplay.y - (crop.rect.y + crop.rect.height / 2) + 0.05
        )
        asset.adjustments.crop = crop
        let cropped = try await pipeline.preview(for: asset, maxDimension: 900)
        let appliedCrop = try requireValue(cropped.crop, "裁剪诊断：预览未报告所用裁剪")
        try require(
            abs(cropped.image.width - cropped.image.height) <= 1,
            "裁剪诊断：1:1 裁剪输出 \(cropped.image.width)×\(cropped.image.height)"
        )
        let croppedMapper = PreviewCoordinateMapper(
            quarterTurns: 1,
            straightenDegrees: 2.5,
            displayAspect: frameAspect,
            keystoneVertical: 0.25,
            crop: appliedCrop
        )
        let expectedMarker = croppedMapper.displayPoint(forSourcePoint: NormalizedPoint(x: marker.x, y: 1 - marker.y))
        let foundMarker = try centroid(of: cropped.image, where: isMarker)
        try require(foundMarker.count > 20, "裁剪诊断：裁剪后找不到标记点")
        try require(
            abs(foundMarker.x - expectedMarker.x) < 0.012 && abs(foundMarker.y - expectedMarker.y) < 0.012,
            "裁剪诊断：裁剪与坐标映射不一致：实际 \(foundMarker) / 预期 \(expectedMarker)"
        )
        let croppedExportURL = folder.appendingPathComponent("cropped.jpg")
        try await pipeline.export(asset: asset, to: croppedExportURL, recipe: ExportRecipe(format: .jpeg))
        let croppedExport = try readImage(croppedExportURL)
        try require(
            abs(croppedExport.width - croppedExport.height) <= 1,
            "裁剪诊断：导出未保持 1:1"
        )
        print("✓ 除尘点随旋转、拉直与梯形对齐，预览/缩略图/导出一致；1:1 裁剪按坐标映射输出")
    }

    /// With sprockets kept the crop masks the picture with the border tone
    /// and keeps the film edge; without them the output is cut.
    private static func verifyCropWithFilmEdge() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLCropEdge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let width = 600
        let height = 400
        let aperture = NormalizedRect(x: 0.1, y: 0.15, width: 0.8, height: 0.7)
        let url = folder.appendingPathComponent("strip.png")
        try writeRGBA8PNG(syntheticNegative(width: width, height: height, aperture: aperture), width: width, height: height, to: url)

        var asset = FilmAsset(url: url, isConverted: true)
        asset.adjustments.negativeConversionMethod = .densityV1
        asset.adjustments.preserveSprockets = true
        let pipeline = ImagePipeline()
        let full = try await pipeline.preview(for: asset, maxDimension: 600)
        let analysis = try requireValue(full.analysis, "裁剪诊断：合成负片未生成分析")
        asset.filmAnalysis = analysis
        let effective = analysis.effectiveAperture
        let frameAspect = (effective.width * Double(width)) / (effective.height * Double(height))
        asset.adjustments.crop = FrameCrop.maximal(aspect: .square, orientation: .landscape, frameAspect: frameAspect)

        let masked = try await pipeline.preview(for: asset, maxDimension: 600)
        try require(masked.crop == nil, "裁剪诊断：保留齿孔时不应裁掉片边")
        try require(
            masked.image.width == full.image.width && masked.image.height == full.image.height,
            "裁剪诊断：保留齿孔时输出尺寸应不变"
        )
        // Left part of the aperture is covered with the border tone; the
        // center still shows the picture.
        let apertureTop = 1 - effective.maxY
        let leftInside = try sampleRGB(
            masked.image,
            x: effective.x + effective.width * 0.06,
            y: apertureTop + effective.height * 0.5
        )
        let border = try sampleRGB(full.image, x: effective.x * 0.4, y: apertureTop + effective.height * 0.5)
        let center = try sampleRGB(masked.image, x: 0.5, y: 0.5)
        let unmaskedCenter = try sampleRGB(full.image, x: 0.5, y: 0.5)
        try require(colorDistance(leftInside, border) <= 9, "裁剪诊断：裁去部分应为边框色 \(leftInside) / \(border)")
        try require(colorDistance(center, unmaskedCenter) <= 6, "裁剪诊断：裁剪窗口内画面不应改变")

        asset.adjustments.preserveSprockets = false
        let cut = try await pipeline.preview(for: asset, maxDimension: 600)
        try require(cut.crop != nil, "裁剪诊断：不保留齿孔时应裁切输出")
        try require(abs(cut.image.width - cut.image.height) <= 1, "裁剪诊断：不保留齿孔时 1:1 输出尺寸错误")
        print("✓ 保留齿孔时裁剪以边框色遮挡并保留片边；关闭齿孔时按比例裁切")
    }

    /// The real 16-bit Ektar scan carries an infrared dust channel: detection
    /// must use it, and healing the detected spots must remove the dust it
    /// marks in the visible image.
    private static func verifyPublicInfraredDustRemoval(at url: URL) async throws {
        var asset = FilmAsset(url: url)
        asset.adjustments = .neutral
        let pipeline = ImagePipeline()
        let started = Date()
        let result = try await pipeline.detectDust(for: asset, sensitivity: 0.5)
        let seconds = Date().timeIntervalSince(started)
        try require(result.channel == .infrared, "Ektar 红外除尘：未识别红外第四通道")
        try require((30...400).contains(result.spots.count), "Ektar 红外除尘：检测到 \(result.spots.count) 处，超出合理范围")
        try require(result.spots.allSatisfy { $0.origin == .infrared }, "Ektar 红外除尘：来源标记错误")
        let again = try await pipeline.detectDust(for: asset, sensitivity: 0.5, existing: result.spots)
        try require(
            again.spots.count * 10 <= result.spots.count,
            "Ektar 红外除尘：再次检测不应重复已修复的灰尘（\(again.spots.count) 处）"
        )
        let gentle = try await pipeline.detectDust(for: asset, sensitivity: 0.1)
        let eager = try await pipeline.detectDust(for: asset, sensitivity: 0.9)
        try require(
            gentle.spots.count <= result.spots.count && result.spots.count <= eager.spots.count,
            "Ektar 红外除尘：灵敏度应单调（\(gentle.spots.count) / \(result.spots.count) / \(eager.spots.count)）"
        )
        try require(
            result.spots.allSatisfy { hypot(($0.source.x - $0.anchor.x) * 960, ($0.source.y - $0.anchor.y) * 625) > $0.radius * 625 },
            "Ektar 红外除尘：取样源与目标重叠"
        )

        // Visible dust at the detected specks before and after healing:
        // the luminance of each speck centre relative to its ring.
        let before = try await pipeline.preview(for: asset, maxDimension: 960)
        var healedAsset = asset
        healedAsset.adjustments.healSpots = result.spots
        let after = try await pipeline.preview(for: healedAsset, maxDimension: 960)
        let scan = try requireValue(CIImage(contentsOf: url), "无法读取 Ektar 除尘样片")
        let opaque = scan.applyingFilter("CIUnpremultiply").composited(over: CIImage(color: .black).cropped(to: scan.extent))
        let bounded = try measureHeal("Ektar 红外", image: opaque, spots: result.spots)
        try require(bounded, "Ektar 除尘处理器缓冲区过大")
        let beforePixels = try rgbaPixels(before.image)
        let afterPixels = try rgbaPixels(after.image)
        func contrast(_ pixels: [UInt8], _ image: CGImage, _ spot: HealSpot) -> Double {
            let cx = spot.anchor.x * Double(image.width)
            let cy = (1 - spot.anchor.y) * Double(image.height)
            let radius = spot.radius * Double(min(image.width, image.height))
            func luma(_ x: Int, _ y: Int) -> Double {
                let column = min(image.width - 1, max(0, x))
                let row = min(image.height - 1, max(0, y))
                let index = (row * image.width + column) * 4
                return Double(pixels[index]) + Double(pixels[index + 1]) + Double(pixels[index + 2])
            }
            var ring = 0.0
            for step in 0..<16 {
                let angle = Double(step) * Double.pi / 8
                ring += luma(Int(cx + cos(angle) * (radius + 3)), Int(cy + sin(angle) * (radius + 3)))
            }
            return luma(Int(cx), Int(cy)) / max(1, ring / 16)
        }
        let specks = result.spots.filter { !$0.isStroke }
        let dipBefore = specks.map { contrast(beforePixels, before.image, $0) }.reduce(0, +) / Double(max(1, specks.count))
        let dipAfter = specks.map { contrast(afterPixels, after.image, $0) }.reduce(0, +) / Double(max(1, specks.count))
        try require(dipBefore < 0.97, "Ektar 红外除尘：检测点在可见光下应偏暗（\(dipBefore)）")
        try require(dipAfter > 0.985, "Ektar 红外除尘：修复后检测点仍偏暗（\(dipAfter)）")
        print(String(
            format: "✓ Ektar 红外除尘：%d 处，可见光灰尘对比 %.3f → %.3f，用时 %.2f s",
            result.spots.count, dipBefore, dipAfter, seconds
        ))
    }

    /// Spots are resolution independent: a preview, a full-size export and
    /// a render of a smaller decode of the same scan (as RAW previews
    /// decode) heal the same content, and a proposed spot never renders.
    private static func verifyHealParityAcrossSizes() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("JNLHealParity-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let width = 2_400
        let height = 1_600
        let dust = (x: 0.41, y: 0.37)
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            for column in 0..<width {
                let offset = (row * width + column) * 4
                let shade = UInt8(120 + 90 * column / width)
                pixels[offset] = shade
                pixels[offset + 1] = UInt8(Int(shade) * 9 / 10)
                pixels[offset + 2] = UInt8(Int(shade) * 8 / 10)
                if hypot(Double(column) + 0.5 - dust.x * Double(width), Double(row) + 0.5 - dust.y * Double(height)) < 14 {
                    pixels[offset] = 10
                    pixels[offset + 1] = 10
                    pixels[offset + 2] = 10
                }
            }
        }
        let sourceURL = folder.appendingPathComponent("large.png")
        try writeRGBA8PNG(pixels, width: width, height: height, to: sourceURL)

        var asset = FilmAsset(url: sourceURL)
        asset.adjustments = .neutral
        let spotCenter = NormalizedPoint(x: dust.x, y: 1 - dust.y)
        asset.adjustments.healSpots = [HealSpot(
            points: [spotCenter],
            radius: 20.0 / Double(height),
            source: NormalizedPoint(x: dust.x, y: 1 - dust.y - 0.05)
        )]
        let pipeline = ImagePipeline()
        let preview = try await pipeline.preview(for: asset, maxDimension: 600)
        try require(preview.image.width == 600, "预览尺寸异常：\(preview.image.width)")
        let exportURL = folder.appendingPathComponent("full.tif")
        try await pipeline.export(asset: asset, to: exportURL, recipe: ExportRecipe(format: .tiff))
        let exported = try readImage(exportURL)
        try require(exported.width == width, "全尺寸导出尺寸异常")
        func isDust(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r < 60 && g < 60 && b < 60 }
        let previewDust = try centroid(of: preview.image, where: isDust).count
        let detail = try await pipeline.detailPreview(for: asset, maxDimension: CGFloat(width))
        let detailDust = try centroid(of: detail, where: isDust).count
        try require(detail.width == width && detailDust == 0, "1:1 细节预览仍有灰尘或分辨率不符")
        let exportDust = try centroid(of: exported, where: isDust).count
        try require(previewDust == 0, "预览仍有灰尘")
        try require(exportDust == 0, "全尺寸导出仍有灰尘")

        // The export scaled down to the preview size matches the preview.
        let previewPixels = try rgbaPixels(preview.image)
        var scaled = [UInt8](repeating: 0, count: preview.image.width * preview.image.height * 4)
        guard let context = CGContext(
            data: &scaled,
            width: preview.image.width,
            height: preview.image.height,
            bitsPerComponent: 8,
            bytesPerRow: preview.image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法缩放导出图") }
        context.interpolationQuality = .high
        context.draw(exported, in: CGRect(x: 0, y: 0, width: preview.image.width, height: preview.image.height))
        var total = 0
        var worstNearSpot = 0
        let spotX = dust.x * Double(preview.image.width)
        let spotY = dust.y * Double(preview.image.height)
        for row in 0..<preview.image.height {
            for column in 0..<preview.image.width {
                let index = (row * preview.image.width + column) * 4
                let difference = (0..<3).map { abs(Int(previewPixels[index + $0]) - Int(scaled[index + $0])) }.max() ?? 0
                total += difference
                if hypot(Double(column) + 0.5 - spotX, Double(row) + 0.5 - spotY) < 8 {
                    worstNearSpot = max(worstNearSpot, difference)
                }
            }
        }
        let mean = Double(total) / Double(preview.image.width * preview.image.height)
        try require(mean < 1.5, "预览与全尺寸导出平均差 \(mean)")
        try require(worstNearSpot <= 12, "除尘处预览与导出相差 \(worstNearSpot)")

        // The same scan decoded at a quarter of the size heals the same
        // content with the same normalized spot.
        let smallWidth = width / 4
        let smallHeight = height / 4
        var smallPixels = [UInt8](repeating: 0, count: smallWidth * smallHeight * 4)
        guard let smallContext = CGContext(
            data: &smallPixels,
            width: smallWidth,
            height: smallHeight,
            bitsPerComponent: 8,
            bytesPerRow: smallWidth * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw DiagnosticFailure.failed("无法缩小测试图") }
        smallContext.interpolationQuality = .high
        smallContext.draw(try readImage(sourceURL), in: CGRect(x: 0, y: 0, width: smallWidth, height: smallHeight))
        let smallURL = folder.appendingPathComponent("small.png")
        try writeRGBA8PNG(smallPixels, width: smallWidth, height: smallHeight, to: smallURL)
        var smallAsset = asset
        smallAsset.url = smallURL
        smallAsset.filename = smallURL.lastPathComponent
        let smallPreview = try await pipeline.preview(for: smallAsset, maxDimension: 600)
        try require(smallPreview.image.width == preview.image.width, "小尺寸解码预览尺寸异常")
        let smallDust = try centroid(of: smallPreview.image, where: isDust).count
        try require(smallDust == 0, "小尺寸解码仍有灰尘")
        let smallRender = try rgbaPixels(smallPreview.image)
        var worstSmall = 0
        for row in 0..<preview.image.height {
            for column in 0..<preview.image.width
            where hypot(Double(column) + 0.5 - spotX, Double(row) + 0.5 - spotY) < 8 {
                let index = (row * preview.image.width + column) * 4
                let difference = (0..<3).map { abs(Int(smallRender[index + $0]) - Int(scaled[index + $0])) }.max() ?? 0
                worstSmall = max(worstSmall, difference)
            }
        }
        try require(worstSmall <= 14, "小尺寸解码的除尘结果与全尺寸导出相差 \(worstSmall)")

        // A proposal is drawn for review but never rendered.
        var proposed = asset
        proposed.adjustments.healSpots = proposed.adjustments.healSpots?.map { spot in
            var proposal = spot
            proposal.isEnabled = false
            return proposal
        }
        var plain = asset
        plain.adjustments.healSpots = nil
        let proposalRender = try rgbaPixels(try await pipeline.preview(for: proposed, maxDimension: 600).image)
        let plainRender = try rgbaPixels(try await pipeline.preview(for: plain, maxDimension: 600).image)
        try require(proposalRender == plainRender, "候选除尘点不应参与渲染")
        print(String(
            format: "✓ 除尘与分辨率无关：预览、全尺寸导出与 1/4 尺寸解码一致（平均差 %.2f，除尘处 ≤ %d / %d）；候选点不渲染",
            mean, worstNearSpot, worstSmall
        ))
    }
}
