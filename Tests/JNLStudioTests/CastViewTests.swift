import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct CastViewStoreTests {
    @Test func theKeyIsFreeEverywhere() {
        let users = (ShortcutSpec.menu + ShortcutSpec.workspace).filter { $0.key == "g" }
        #expect(users.map(\.command) == [.castView])
    }

    @Test func aTapKeepsItAndAHoldShowsItOnce() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, start = library.asset, steps = store.editPosition
        // Keep the key and the pre-press state recorded by the store.
        func held(for duration: Duration) throws {
            let hold = try #require(store.castHold)
            store.castHold = CastHold(key: hold.key, since: .now - duration, before: hold.before)
        }
        #expect(store.routeShortcut("g") && store.isCastViewOn && store.isOn(.castView) == true)
        try held(for: .zero)
        #expect(store.routeShortcutRelease("g") && store.isCastViewOn)
        #expect(store.routeShortcut("g") && !store.isCastViewOn)
        try held(for: .zero)
        store.routeShortcutRelease("g")

        store.routeShortcut("g")
        store.routeShortcut("g", repeating: true)
        #expect(store.isCastViewOn)
        try held(for: .milliseconds(400))
        #expect(store.routeShortcutRelease("g") && !store.isCastViewOn)
        // The window loses the key while it is down.
        store.routeShortcut("g")
        store.dropCastHold()
        #expect(!store.isCastViewOn && !store.routeShortcutRelease("g"))
        #expect(library.asset == start && store.editPosition == steps)

        // It stays while editing and browsing.
        store.perform(.castView)
        store.setTint(8)
        store.perform(.printerKeys)
        store.routeShortcut("e")
        await store.selectAsset(store.filteredAssets[1].id)
        #expect(store.isCastViewOn)
        try await library.settle()
    }

    @Test func itEndsBeforeAnyoneTakesItForTheRealPicture() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        for command in [StudioCommand.compareWipe, .compare, .lightbox, .exportSelection] {
            store.perform(.castView)
            #expect(store.isCastViewOn)
            store.perform(command)
            #expect(!store.showsCastView, "\(command.id)")
            store.endComparison()
            store.isShowingOriginal = false
            store.closeLightbox()
            store.cancelExportSetup()
        }
        // The strip shows it too, and its key keeps working there.
        store.perform(.testStrip)
        #expect(store.routeShortcut("g") && store.isCastViewOn && store.testStrip != nil)
        store.routeShortcutRelease("g")
        #expect(store.routeShortcut("escape") && store.isCastViewOn)
        try await library.settle()
    }

    @Test func blackAndWhiteAndNegativesSayWhy() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { $0[1].isConverted = false }
        defer { library.close() }
        let store = library.store
        store.perform(.castView)
        store.setMonochrome(true)
        #expect(!store.isCastViewOn && !store.canPerform(.castView) && store.routeShortcut("g"))
        #expect(store.statusNotice.parts.first?.key == "studio.castMonochrome")
        store.toggleSection(.monochrome)
        #expect(store.canPerform(.castView), "paused, the photo is in colour")
        await store.selectAsset(store.filteredAssets[1].id)
        #expect(store.routeShortcut("g") && store.statusNotice.parts.first?.key == "studio.convertFirst")
        try await library.settle()
    }

    @Test func theReadingIsAShortLine() {
        let grey = [UInt8](repeating: 128, count: 16).enumerated().map { $0.offset % 4 == 3 ? 255 : $0.element }
        let reading = grey.withUnsafeBytes { CastView.render(rgba: $0, width: 4, height: 1, rowBytes: 16) }.reading
        #expect(reading.text == "暗 — · 中 0 · 亮 —")
        #expect(CastReading(shadows: nil, midtones: nil, highlights: nil).text == "没有足够的灰色")
    }
}
