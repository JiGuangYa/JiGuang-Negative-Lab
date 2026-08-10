import CJNLWindowsShell
import Foundation
import JNLCore
import JNLWindowsImage

private func writeUTF8(
    _ text: String,
    to output: UnsafeMutablePointer<CChar>?,
    capacity: Int
) {
    guard let output, capacity > 0 else { return }
    let bytes = Array(text.utf8.prefix(capacity - 1))
    for (index, byte) in bytes.enumerated() {
        output[index] = CChar(bitPattern: byte)
    }
    output[bytes.count] = 0
}

private let processFile: @convention(c) (
    UnsafePointer<CChar>?,
    UnsafeMutablePointer<CChar>?,
    Int,
    UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
    UnsafeMutablePointer<UInt32>?,
    UnsafeMutablePointer<UInt32>?,
    UnsafeMutablePointer<Int>?
) -> Int32 = {
    pathPointer,
    output,
    capacity,
    previewPixels,
    previewWidth,
    previewHeight,
    previewLength in
    previewPixels?.pointee = nil
    previewWidth?.pointee = 0
    previewHeight?.pointee = 0
    previewLength?.pointee = 0

    guard let pathPointer else {
        writeUTF8("没有收到文件路径。", to: output, capacity: capacity)
        return 1
    }

    let path = String(cString: pathPointer)
    do {
        let image = try WindowsImageDecoder.decode(path: path)
        let analysisImage = try image.resizedToFit(maxDimension: 384)
        let analysis = FilmFrameAnalyzer.analyze(analysisImage, transferFunction: .sRGB)
        let previewInput = try image.resizedToFit(maxDimension: 1_600)
        let settings = NegativeDevelopmentSettings()
        let developed = try NegativeDeveloper.develop(
            previewInput,
            analysis: analysis,
            settings: settings
        )
        guard let previewPixels, let previewWidth, let previewHeight, let previewLength else {
            writeUTF8("无法向窗口传递预览像素。", to: output, capacity: capacity)
            return 1
        }
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: developed.pixels.count)
        developed.pixels.withUnsafeBufferPointer { source in
            guard let baseAddress = source.baseAddress else { return }
            buffer.initialize(from: baseAddress, count: source.count)
        }
        previewPixels.pointee = buffer
        previewWidth.pointee = UInt32(developed.width)
        previewHeight.pointee = UInt32(developed.height)
        previewLength.pointee = developed.pixels.count

        let filename = URL(fileURLWithPath: path).lastPathComponent
        let confidence = Int((analysis.confidence * 100).rounded())
        let apertureWidth = Int((analysis.aperture.width * 100).rounded())
        let apertureHeight = Int((analysis.aperture.height * 100).rounded())
        let summary = """
        文件：\(filename)
        尺寸：\(image.width) × \(image.height)
        解码：Windows Imaging Component · RGBA8
        预览：\(developed.width) × \(developed.height) · sRGB

        JNL 自动画幅：\(apertureWidth)% × \(apertureHeight)%
        识别置信度：\(confidence)%
        画幅采样：\(analysis.apertureSampleCount) 点
        片基采样：\(analysis.filmBaseSampleCount) 点

        Dmin：R \(String(format: "%.3f", analysis.low.red))  G \(String(format: "%.3f", analysis.low.green))  B \(String(format: "%.3f", analysis.low.blue))
        Dmax：R \(String(format: "%.3f", analysis.high.red))  G \(String(format: "%.3f", analysis.high.green))  B \(String(format: "%.3f", analysis.high.blue))

        显影：JNLCore 共享 CPU 去色罩引擎
        齿孔：保留并使用暖白纸基

        当前已打通 Windows 原生文件输入、WIC 解码、自动片基分析和负片转正预览。
        图库、批量操作和高质量导出仍在迭代中。
        """
        writeUTF8(summary, to: output, capacity: capacity)
        return 0
    } catch {
        writeUTF8(
            "无法分析：\(URL(fileURLWithPath: path).lastPathComponent)\n\n\(String(describing: error))",
            to: output,
            capacity: capacity
        )
        return 1
    }
}

private let releasePreview: @convention(c) (UnsafeMutablePointer<UInt8>?) -> Void = { pixels in
    pixels?.deallocate()
}

@main
private enum JNLWindowsApplication {
    static func main() {
        if Array(CommandLine.arguments.dropFirst()) == ["--self-test"] {
            let result = jnl_windows_shell_smoke_test()
            guard result == 0 else {
                fatalError("Native Windows shell smoke test failed with code \(result)")
            }
            print("JNL Windows native shell smoke test passed")
            return
        }

        let result = jnl_windows_run(processFile, releasePreview)
        guard result == 0 else {
            fatalError("JNL Windows shell exited with code \(result)")
        }
    }
}
