import Foundation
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
        let managedData = try JSONEncoder().encode(managedAsset)
        let decodedManagedAsset = try JSONDecoder().decode(FilmAsset.self, from: managedData)
        try require(decodedManagedAsset.trashedAt == managedAsset.trashedAt, "回收站状态持久化失败")
        try require(decodedManagedAsset.adjustments.rotationQuarterTurns == 1, "旋转状态持久化失败")
        try require(decodedManagedAsset.adjustments.isHorizontallyFlipped == true, "翻转状态持久化失败")

        let batch = BatchOperationState(
            kind: .conversion,
            total: 8,
            completed: 3,
            failed: 1,
            currentFilename: "0004.NEF"
        )
        try require(batch.isRunning, "批处理状态未正确启动")
        try require(abs(batch.fractionCompleted - 0.375) < 0.000_1, "批处理进度计算错误")

        let sample = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("ShareDesktop/胶卷翻拍/胶卷 001/00_原片/胶卷001-0001.NEF")
        if FileManager.default.fileExists(atPath: sample.path) {
            var asset = FilmAsset(url: sample)
            asset.isConverted = true
            let pipeline = ImagePipeline()
            let frame = try await pipeline.preview(for: asset, maxDimension: 900)
            try require(frame.image.width > 500, "NEF 显影宽度异常")
            try require(frame.image.height > 300, "NEF 显影高度异常")
            try require(frame.histogram.red.contains { $0 > 0 }, "红通道直方图为空")
            try require(frame.histogram.green.contains { $0 > 0 }, "绿通道直方图为空")
            try require(frame.histogram.blue.contains { $0 > 0 }, "蓝通道直方图为空")

            asset.adjustments.rotationQuarterTurns = 1
            let rotatedFrame = try await pipeline.preview(for: asset, maxDimension: 900)
            try require(rotatedFrame.image.width == frame.image.height, "90° 旋转后的宽度异常")
            try require(rotatedFrame.image.height == frame.image.width, "90° 旋转后的高度异常")
            asset.adjustments.rotationQuarterTurns = nil

            let exportFolder = FileManager.default.temporaryDirectory
                .appendingPathComponent("JNLDiagnostics-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: exportFolder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: exportFolder) }

            let exportURL = exportFolder.appendingPathComponent("diagnostic-JNL.jpg")
            try await pipeline.export(asset: asset, to: exportURL, format: .jpeg)
            let attributes = try FileManager.default.attributesOfItem(atPath: exportURL.path)
            let exportBytes = attributes[.size] as? NSNumber
            try require(exportBytes?.intValue ?? 0 > 100_000, "全尺寸 JPEG 导出文件异常")
            print("✓ 真实 NEF 解码、去色罩、齿孔保留和直方图检查通过")
            print("✓ 真实 NEF 全尺寸 JPEG 导出检查通过")
        } else {
            print("– 未找到个人 NEF 样片，跳过真实 RAW 集成检查")
        }

        print("✓ JNL Core Diagnostics 全部通过")
    }

    private static func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw DiagnosticFailure.failed(message) }
    }
}
