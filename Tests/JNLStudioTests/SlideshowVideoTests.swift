import Foundation
import Testing
@testable import JNLStudio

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
}
