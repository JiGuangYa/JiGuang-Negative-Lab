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

private let analyzeFile: @convention(c) (
    UnsafePointer<CChar>?,
    UnsafeMutablePointer<CChar>?,
    Int
) -> Int32 = { pathPointer, output, capacity in
    guard let pathPointer else {
        writeUTF8("没有收到文件路径。", to: output, capacity: capacity)
        return 1
    }

    let path = String(cString: pathPointer)
    do {
        let image = try WindowsImageDecoder.decode(path: path)
        let analysis = FilmFrameAnalyzer.analyze(
            rgba8: image.pixels,
            width: image.width,
            height: image.height
        )
        let filename = URL(fileURLWithPath: path).lastPathComponent
        let confidence = Int((analysis.confidence * 100).rounded())
        let apertureWidth = Int((analysis.aperture.width * 100).rounded())
        let apertureHeight = Int((analysis.aperture.height * 100).rounded())
        let summary = """
        文件：\(filename)
        尺寸：\(image.width) × \(image.height)
        解码：Windows Imaging Component · RGBA8

        JNL 自动画幅：\(apertureWidth)% × \(apertureHeight)%
        识别置信度：\(confidence)%
        画幅采样：\(analysis.apertureSampleCount) 点
        片基采样：\(analysis.filmBaseSampleCount) 点

        Dmin：R \(String(format: "%.3f", analysis.low.red))  G \(String(format: "%.3f", analysis.low.green))  B \(String(format: "%.3f", analysis.low.blue))
        Dmax：R \(String(format: "%.3f", analysis.high.red))  G \(String(format: "%.3f", analysis.high.green))  B \(String(format: "%.3f", analysis.high.blue))

        当前阶段已打通 Windows 原生文件输入、WIC 像素解码与 JNLCore 分析。
        后续版本将接入负片显影预览、图库和导出。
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

        let result = jnl_windows_run(analyzeFile)
        guard result == 0 else {
            fatalError("JNL Windows shell exited with code \(result)")
        }
    }
}
