import Foundation
import JNLCore

/// The transition used between ordered photos in a video export.
package enum SlideshowVideoTransition: String, Codable, CaseIterable, Sendable {
    case cut
    case crossfade

    package var title: String {
        switch self {
        case .cut: L10n.catalogueTitle("windows.video.transitionCut", fallback: "直接切换")
        case .crossfade: L10n.catalogueTitle("windows.video.transitionCrossfade", fallback: "交叉淡化")
        }
    }
}

/// Shared, deterministic settings for a silent roll or album movie.
package struct SlideshowVideoSettings: Codable, Equatable, Sendable {
    package static let durations: [Double] = [1, 2, 3, 5, 8, 10]
    package static let frameRates: [Int] = [24, 25, 30, 50, 60]
    package static let outputSize = (width: 1920, height: 1080)

    package var secondsPerFrame: Double = 3
    package var transition: SlideshowVideoTransition = .crossfade
    package var title: String = ""
    package var frameRate: Int = 30
    package var width: Int = 1920
    package var height: Int = 1080

    package init() {}

    package var normalized: Self {
        var result = self
        if !Self.durations.contains(secondsPerFrame) { result.secondsPerFrame = 3 }
        if !Self.frameRates.contains(frameRate) { result.frameRate = 30 }
        result.width = max(16, min(3840, width)).roundedEven
        result.height = max(16, min(2160, height)).roundedEven
        if result.title.count > 240 { result.title = String(result.title.prefix(240)) }
        return result
    }

    package var frameCountPerPhoto: Int {
        max(1, Int((normalized.secondsPerFrame * Double(normalized.frameRate)).rounded()))
    }

    package var transitionFrameCount: Int {
        normalized.transition == .crossfade ? max(1, normalized.frameRate / 2) : 0
    }

    package var outputExtension: String { "mp4" }
}

private extension Int {
    var roundedEven: Int { self % 2 == 0 ? self : self - 1 }
}

/// One bounded-memory sRGB frame accepted by a native platform encoder.
package struct SlideshowVideoFrame: Sendable {
    package let raster: PrintRaster
    package let presentationTime: Int64
    package let duration: Int64

    package init(raster: PrintRaster, presentationTime: Int64, duration: Int64) {
        self.raster = raster
        self.presentationTime = presentationTime
        self.duration = duration
    }
}

/// Native H.264/HEVC is deliberately isolated from the shared model.
package protocol StudioVideoEncoder: Sendable {
    func encode(
        _ frames: AsyncThrowingStream<SlideshowVideoFrame, Error>,
        settings: SlideshowVideoSettings,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws
}

package enum SlideshowVideoPhase: String, Codable, Sendable {
    case setup, running, completed, failed, cancelled
}

package struct SlideshowVideoState: Codable, Equatable, Sendable {
    package var phase: SlideshowVideoPhase
    package var progress: Double
    package var output: String?
    package var error: String?
    package var count: Int
    package var settings: SlideshowVideoSettings

    package init(phase: SlideshowVideoPhase = .setup, progress: Double = 0, output: String? = nil,
                 error: String? = nil, count: Int = 0, settings: SlideshowVideoSettings = .init()) {
        self.phase = phase
        self.progress = progress
        self.output = output
        self.error = error
        self.count = count
        self.settings = settings.normalized
    }
}

package enum SlideshowVideoError: LocalizedError, Sendable, Equatable {
    case noEncoder
    case noPhotos
    case sourceMissing(String)
    case destinationUnavailable
    case staleInput
    case invalidOutput
    case failed(String)

    package var errorDescription: String? {
        switch self {
        case .noEncoder: L10n.catalogueTitle("windows.video.unavailable", fallback: "此系统没有可用的视频编码器。")
        case .noPhotos: L10n.catalogueTitle("windows.video.noPhotos", fallback: "没有可用于视频的照片。")
        case .sourceMissing(let name): L10n.catalogueTitle("windows.video.missing", fallback: "原片不可用：%@").replacingOccurrences(of: "%@", with: name)
        case .destinationUnavailable: L10n.catalogueTitle("windows.video.destination", fallback: "无法写入视频保存位置。")
        case .staleInput: L10n.catalogueTitle("windows.video.stale", fallback: "照片在导出前发生变化，请重试。")
        case .invalidOutput: L10n.catalogueTitle("windows.video.invalid", fallback: "视频文件不完整，原有文件未被替换。")
        case .failed(let message): message
        }
    }
}

package extension StudioPlatformServices {
    var videoEncoder: (any StudioVideoEncoder)? { nil }
}
