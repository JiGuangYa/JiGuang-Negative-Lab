import Testing
import JNLCore
@testable import JNLStudio

@MainActor
struct MaskAreaTests {
    @Test func choosingAnAreaOnlyChangesTheHandles() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.addRadialLocalAdjustment()
        store.addMaskPart(kind: .linear, subtract: true)
        #expect(store.selectedPart?.kind == .linear && store.selectedPart?.subtract == true)
        let before = library.asset
        store.selectMaskPart(0)
        #expect(store.selectedPart?.kind == .radial)
        store.selectMaskPart(1)
        #expect(library.asset == before)
        library.undo()
        #expect(store.selectedLocalAdjustment?.parts.count == 1)
    }

    @Test func firstAreaAlwaysAddsAndRemovalTracksSelection() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        store.addRadialLocalAdjustment()
        store.addMaskPart(kind: .color, subtract: true)
        store.addMaskPart(kind: .luminance, subtract: false)
        store.toggleMaskPart(at: 0)
        store.toggleMaskPart(at: 2)
        #expect(store.selectedLocalAdjustment?.parts.map(\.subtract) == [false, true, true])
        library.undo()
        #expect(store.selectedLocalAdjustment?.parts.map(\.subtract) == [false, true, false])
        store.selectMaskPart(2)
        store.removeMaskPart(at: 0)
        #expect(store.selectedPart?.kind == .luminance && store.maskPartIndex == 1)
        #expect(store.selectedLocalAdjustment?.parts.first?.subtract == false)
        store.removeMaskPart(at: 1)
        store.removeMaskPart(at: 0)
        #expect(store.selectedPart?.kind == .color && store.selectedLocalAdjustment?.parts.count == 1)
    }
}
