import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct PhotoOnlyTests {
    @Test func theKeyHidesThePanelsAndBringsThemBack() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(!store.routeShortcut("h", editingText: true) && !store.routeShortcut("h", sheet: true) && !store.isPhotoOnly)
        #expect(store.routeShortcut("h") && store.isPhotoOnly && store.isOn(.photoOnly) == true)
        #expect(store.statusNotice.parts.first?.key == "studio.photoOnly" && store.statusNotice.parts.first?.arguments == ["H"])
        // A held key does not flicker.
        #expect(store.routeShortcut("h", repeating: true) && store.isPhotoOnly)
        store.statusNotice = .empty
        #expect(store.routeShortcut("h") && !store.isPhotoOnly)
        // Said once.
        store.routeShortcut("h")
        #expect(store.isPhotoOnly && store.statusNotice == .empty)
        #expect(store.canPerform(.photoOnly) && !store.canPerform(.photoOnly, hasLayout: false))
    }

    @Test func escapeEndsWhatIsOpenFirst() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        #expect(!store.routeShortcut("escape"))
        store.routeShortcut("h")
        store.routeShortcut("t")
        #expect(store.testStrip != nil && store.isPhotoOnly)
        store.routeShortcut("escape")
        #expect(store.testStrip == nil && store.isPhotoOnly)
        store.routeShortcut("k")
        #expect(store.showsPrinterKeys && store.isPhotoOnly)
        store.routeShortcut("escape")
        #expect(!store.showsPrinterKeys && store.isPhotoOnly)
        #expect(store.routeShortcut("escape") && !store.isPhotoOnly)
    }

    @Test func theLightboxSwallowsTheKey() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.perform(.lightbox)
        #expect(store.lightbox != nil && store.routeShortcut("h") && store.lightbox != nil && !store.isPhotoOnly)
    }
}
