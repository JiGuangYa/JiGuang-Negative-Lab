import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct RetakeStoreTests {
    @Test func onlyOriginalsAndCancellation() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png", "E.png"])
        defer { library.close() }
        let store = library.store
        let roll = store.rolls[0]
        let first = roll.assets[0].id
        store.rolls[0].assets[1].copyOf = first
        store.rolls[0].assets[2].sourceAssetID = first
        store.rolls[0].assets[3].isSlide = true
        store.rolls[0].assets[4].trashedAt = .now
        #expect(!store.canFindRetakes(roll.id))
        store.rolls[0].assets[4].trashedAt = nil
        let task = try #require(store.findRetakes(roll.id))
        #expect(store.retakes?.progress?.total == 2)
        store.closeRetakes()
        await task.value
        #expect(store.retakes == nil)
        store.rolls[0].removedAt = .now
        #expect(!store.canFindRetakes(roll.id))
    }

    @Test func surveyThenTransferAndTrashIsOneUndo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { photos in
            photos[0].adjustments.exposure = 0.7
            photos[0].adjustments.applyOrientation(.init(turns: 2, flipped: true))
        }
        defer { library.close() }
        let store = library.store
        let roll = store.rolls[0], photos = roll.assets
        let a = photos[0].id, b = photos[1].id, c = photos[2].id
        let group = RetakeGroup(id: a, shots: [.init(id: b, focus: 25), .init(id: a, focus: 19)])
        store.retakeSources = [a: photos[0].url, b: photos[1].url]
        store.retakes = RetakeSession(rollID: roll.id, name: roll.name, groups: [group], canEdit: true)
        store.surveyRetakes(a)
        #expect(store.retakes == nil && store.lightbox?.isSurvey == true)
        store.closeLightbox()
        #expect(store.retakes?.groups.first?.id == a)
        store.keepRetake(group: a, keep: c)
        store.keepRetake(group: a, keep: b, adjustmentsFrom: c)
        #expect(store.rolls[0].assets.allSatisfy { $0.trashedAt == nil })
        store.keepRetake(group: a, keep: b, adjustmentsFrom: a)
        #expect(store.asset(withID: a)?.trashedAt != nil)
        #expect(store.asset(withID: b)?.adjustments.exposure == 0.7)
        #expect(store.asset(withID: b)?.adjustments.rotationQuarterTurns == photos[1].adjustments.rotationQuarterTurns)
        #expect(store.asset(withID: c)?.trashedAt == nil)
        #expect(FileManager.default.fileExists(atPath: photos[0].url.path))
        store.closeRetakes()
        library.undo()
        #expect(store.asset(withID: a)?.trashedAt == nil)
        #expect(store.asset(withID: b)?.adjustments == photos[1].adjustments)
    }

    /// A locked capture keeps its look and stays in the roll.
    @Test func lockedCapturesStay() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { photos in
            photos[0].adjustments.exposure = 0.7
            photos[1].isLocked = true
        }
        defer { library.close() }
        let store = library.store
        let photos = store.rolls[0].assets, a = photos[0].id, b = photos[1].id, c = photos[2].id
        let group = RetakeGroup(id: a, shots: [a, b, c].map { .init(id: $0, focus: 20) })
        store.retakeSources = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, $0.url) })
        store.retakes = RetakeSession(rollID: store.rolls[0].id, name: "Roll", groups: [group], canEdit: true)
        store.keepRetake(group: a, keep: b, adjustmentsFrom: a)
        #expect(store.statusNotice.parts.first?.key == "studio.photoLocked")
        #expect(store.rolls[0].assets.allSatisfy { $0.trashedAt == nil } && store.asset(withID: b)?.adjustments == photos[1].adjustments)
        store.keepRetake(group: a, keep: c, adjustmentsFrom: a)
        #expect(store.asset(withID: a)?.trashedAt != nil && store.asset(withID: b)?.trashedAt == nil)
        #expect(store.asset(withID: c)?.adjustments.exposure == 0.7)
        #expect(store.skippedLocked == [b])
    }
}
