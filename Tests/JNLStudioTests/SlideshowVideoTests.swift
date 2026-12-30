import Foundation
import JNLCore
import Testing
@testable import JNLStudio

private final class StubVideoEncoder: @unchecked Sendable, StudioVideoEncoder {
    let behavior: @Sendable (AsyncThrowingStream<SlideshowVideoFrame, Error>, URL) async throws -> Void
    init(_ behavior: @escaping @Sendable (AsyncThrowingStream<SlideshowVideoFrame, Error>, URL) async throws -> Void) {
        self.behavior = behavior
    }
    func encode(
        _ frames: AsyncThrowingStream<SlideshowVideoFrame, Error>,
        settings: SlideshowVideoSettings,
        to destination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        try await behavior(frames, destination)
    }
}

struct SlideshowVideoTests {
    @Test func settingsProduceDeterministicTimeline() {
        var settings = SlideshowVideoSettings()
        settings.secondsPerFrame = 2
        settings.frameRate = 30
        settings.transition = .crossfade
        #expect(settings.normalized.frameCountPerPhoto == 60)
        #expect(settings.normalized.transitionFrameCount == 15)
        #expect(settings.normalized.outputExtension == "mp4")
    }

    @Test func settingsClampUnsafeDimensionsAndTitle() {
        var settings = SlideshowVideoSettings()
        settings.width = 1
        settings.height = 3
        settings.title = String(repeating: "界", count: 300)
        let normalized = settings.normalized
        #expect(normalized.width == 16)
        #expect(normalized.height == 16)
        #expect(normalized.title.count == 240)
    }

    @MainActor
    @Test func cancelledOrFailedVideoExportLeavesNoPartialOrFinalFileAndSanitizesTitle() async throws {
        let library = try await DarkroomLibrary(["frame.png"])
        defer { library.close() }
        let store = library.store
        let platform = library.platform
        let asset = library.asset
        let outDir = library.root.appendingPathComponent("video-out")
        func waitFor(_ condition: @MainActor () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition() {
                guard ContinuousClock.now < deadline else { Issue.record("Timed out waiting for video export"); return }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        // 1. Failing encoder writes partial bytes then throws: neither final nor temp file remains.
        struct EncoderBoom: Error {}
        platform.videoEncoder = StubVideoEncoder { _, dest in
            try Data(repeating: 0xAA, count: 128).write(to: dest)
            throw EncoderBoom()
        }
        var settings = SlideshowVideoSettings()
        settings.width = 32; settings.height = 32; settings.frameRate = 24; settings.secondsPerFrame = 1; settings.title = "FailTest"
        store.startSlideshowVideo(settings: settings, folder: outDir, ids: [asset.id])
        try await waitFor { store.videoExport?.phase == .failed }
        let afterFail = try FileManager.default.contentsOfDirectory(atPath: outDir.path)
        #expect(afterFail.isEmpty, "failed export must leave no final or temp file: \(afterFail)")

        // 2. Cancelled export where encoder ignores cancellation and returns a valid file must NOT publish it.
        let gate = AsyncStream<Void>.makeStream()
        platform.videoEncoder = StubVideoEncoder { _, dest in
            try Data(repeating: 0xBB, count: 256).write(to: dest)
            for await _ in gate.stream { break }
        }
        settings.title = "CancelTest"
        store.startSlideshowVideo(settings: settings, folder: outDir, ids: [asset.id])
        func files() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: outDir.path)) ?? [] }
        // Cancel only once the encoder has written its partial file.
        try await waitFor { !files().isEmpty }
        store.cancelSlideshowVideo()
        gate.continuation.yield(())
        gate.continuation.finish()
        // A published film would stay in the folder and run into the time limit.
        try await waitFor { files().isEmpty }
        let afterCancel = files()
        #expect(afterCancel.isEmpty, "cancelled export must leave no final or temp file: \(afterCancel)")

        // 3. Reserved / dot-only titles ("..", "CON") must produce safe filenames.
        platform.videoEncoder = StubVideoEncoder { frames, dest in
            for try await _ in frames {}
            try Data(repeating: 0xCC, count: 256).write(to: dest)
        }
        for unsafeTitle in ["..", "CON"] {
            settings.title = unsafeTitle
            store.startSlideshowVideo(settings: settings, folder: outDir, ids: [asset.id])
            try await waitFor { store.videoExport?.phase == .completed }
            let output = try #require(store.videoExport?.output)
            let name = URL(fileURLWithPath: output).lastPathComponent
            #expect(name != "...mp4" && name != "..mp4" && name != "CON.mp4",
                    "unsafe title \(unsafeTitle) produced invalid filename \(name)")
        }
    }
}
