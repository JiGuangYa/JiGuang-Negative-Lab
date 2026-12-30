import CJNLWindowsImage
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge

/// Windows adapter backed by the pinned Little CMS 2.18 used by WIC scan
/// conversion. It accepts only the completed RGBA8 preview raster and never
/// participates in exports or thumbnails.
package struct LittleCMSSoftProofAdapter: StudioSoftProofAdapter {
    package init() {}

    package func render(_ image: StudioImage, profile: Data, intent: SoftProofIntent,
                        gamutWarning: Bool) throws -> StudioImage {
        guard let source = image.storage as? RenderedPixels,
              source.bitDepth == .eight else { throw SoftProofError.transformUnavailable }
        let count = source.width * source.height
        var output = [UInt8](repeating: 0, count: count * 4)
        var mask = gamutWarning ? [UInt8](repeating: 0, count: count) : nil
        let inputProfile = ICCProfile.data(for: source.colorSpace)
        let result: Int32 = source.data.withUnsafeBytes { input in
            profile.withUnsafeBytes { icc in
                inputProfile.withUnsafeBytes { sourceICC in
                    output.withUnsafeMutableBytes { rendered in
                    if mask != nil {
                        return mask!.withUnsafeMutableBytes { warning in
                            jnl_lcms_softproof_rgba8(
                                input.bindMemory(to: UInt8.self).baseAddress,
                                rendered.bindMemory(to: UInt8.self).baseAddress,
                                warning.bindMemory(to: UInt8.self).baseAddress,
                                count, icc.bindMemory(to: UInt8.self).baseAddress, profile.count,
                                sourceICC.bindMemory(to: UInt8.self).baseAddress, inputProfile.count,
                                Int32(intent.rawValue))
                        }
                    }
                    return jnl_lcms_softproof_rgba8(
                        input.bindMemory(to: UInt8.self).baseAddress,
                        rendered.bindMemory(to: UInt8.self).baseAddress, nil, count,
                        icc.bindMemory(to: UInt8.self).baseAddress, profile.count,
                        sourceICC.bindMemory(to: UInt8.self).baseAddress, inputProfile.count,
                        Int32(intent.rawValue))
                    }
                }
            }
        }
        guard result == 0 else { throw SoftProofError.transformUnavailable }
        if let mask {
            for i in 0..<count where mask[i] != 0 {
                output[i * 4] = 255
                output[i * 4 + 1] = min(output[i * 4 + 1], 64)
                output[i * 4 + 2] = min(output[i * 4 + 2], 64)
            }
        }
        let rendered = RenderedPixels(width: source.width, height: source.height,
                                      colorSpace: source.colorSpace, bitDepth: source.bitDepth,
                                      data: Data(output))
        return StudioImage(width: rendered.width, height: rendered.height, storage: rendered)
    }
}
