import Foundation
import JNLCore
import Testing
@testable import JNLStudio

struct HistoryBackupTests {
    @Test func generationBudgetAndWeekBuckets() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let items = (0..<85).map { offset in
            BackupGeneration(url: URL(fileURLWithPath: "/\(offset)"), date: now.addingTimeInterval(-Double(offset) * 86400), bytes: 100)
        }
        let expired = BackupGeneration.expired(items, now: now)
        #expect(items.prefix(7).allSatisfy { !expired.contains($0.url) })
        #expect(items.suffix(22).allSatisfy { expired.contains($0.url) })
        #expect((14...16).contains(items.count - expired.count))
        #expect(BackupGeneration.expired(items, now: now, budget: 10).count == items.count - 3)
    }

    @Test func fullDiskOrTornWriteDoesNotRotate() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("library.json"), history = HistoryBackup(library: file)
        let saved = HistoryBackup.Contents(rolls: [FilmRoll(name: "A")], looks: [:])
        try history.save(saved, now: .now.addingTimeInterval(-90 * 86400))
        let copy = try #require(history.entries().first?.url)
        #expect(throws: (any Error).self) {
            try history.save(saved, beforeVerify: { _ in throw CocoaError(.fileWriteOutOfSpace) })
        }
        #expect(throws: (any Error).self) {
            try history.save(saved, beforeVerify: { try Data([1]).write(to: $0) })
        }
        #expect(history.entries().map(\.url) == [copy])
        #expect(try HistoryBackup.read(copy).rolls == saved.rolls)
        try VerifiedStorage.write(Data([8]), to: file)
        #expect(throws: (any Error).self) {
            try VerifiedStorage.write(Data([1]), to: file, allowed: { false })
        }
        #expect(try Data(contentsOf: file) == Data([8]))
    }
}

@MainActor struct SafetyHistoryTests {
    @Test func restoreOnlyOneRollAndUndo() async throws {
        let library = try await DarkroomLibrary(["a.png", "b.png"])
        defer { library.close() }
        let store = library.store
        _ = store.flushPendingSave()
        let old = store.rolls[0]
        var changed = old
        let deleted = changed.assets.removeLast()
        changed.assets[0].rating = 4
        changed.assets[0].url = library.root.appendingPathComponent("moved.png")
        let added = FilmAsset(url: library.root.appendingPathComponent("new.png"))
        changed.assets.append(added)
        changed.rollNotes = "Today"
        let second = FilmRoll(name: "Untouched")
        store.rolls = [changed, second]
        store.openRollHistory(old.id)
        await store.historyTask?.value
        let date = try #require(store.rollHistory?.dates.first)
        store.inspectHistory(date)
        await store.historyTask?.value
        #expect(store.rollHistory?.changed == 2)
        store.restoreRollHistory()
        #expect(store.rolls[0].assets[0].rating == old.assets[0].rating)
        #expect(store.rolls[0].assets[0].url == changed.assets[0].url)
        // A render may measure a photo at any time.
        func edits(_ rolls: [FilmRoll]) -> [FilmRoll] {
            var rolls = rolls
            for roll in rolls.indices { for index in rolls[roll].assets.indices { rolls[roll].assets[index].filmAnalysis = nil } }
            return rolls
        }
        #expect(store.rolls[0].assets[1].id == added.id && store.rolls[0].assets[1].adjustments == added.adjustments)
        #expect(store.rolls[0].assets.last?.id == deleted.id && store.rolls[0].assets.last?.trashedAt != nil)
        #expect(store.rolls[1] == second && store.rolls[0].rollNotes == old.rollNotes)
        library.undo()
        #expect(edits(store.rolls) == edits([changed, second]))
    }

    @Test func missingLookAndMovedPhoto() throws {
        let id = UUID()
        var asset = FilmAsset(url: URL(fileURLWithPath: "/scan.png"))
        asset.adjustments.colorLookID = id
        let moved = FilmAsset(url: URL(fileURLWithPath: "/other.png"))
        let old = FilmRoll(name: "A", assets: [asset, moved])
        var current = old
        current.assets.removeLast()
        current.assets[0].adjustments.colorLookID = nil
        let preview = try #require(RollHistoryPreview(roll: current, backup: .init(rolls: [old], looks: [id.uuidString: "Amber"]),
            allIDs: [asset.id, moved.id], looks: []))
        #expect(preview.missing == ["Amber"] && preview.after.assets == [asset])
    }

    @Test func restoringHistoryKeepsPhotoMetadataAndFrameIdentity() throws {
        let capturedBefore = Date(timeIntervalSince1970: 100)
        let capturedNow = Date(timeIntervalSince1970: 200)
        var old = FilmAsset(url: URL(fileURLWithPath: "/scan.png"), capturedAt: capturedBefore)
        var current = old
        current.isFavorite = true
        current.colorLabel = FilmColorLabel.red.rawValue
        current.capturedAt = capturedNow
        var record = FrameRecord()
        record.number = "12"
        record.place = "Kyoto"
        current.record = record
        current.sourceCrop = NormalizedRect(x: 0.1, y: 0.2, width: 0.6, height: 0.7)
        current.sourceFrameIndex = 3
        current.sourceSHA256 = String(repeating: "a", count: 64)
        current.adjustments.exposure = 0.5
        old.adjustments.exposure = -0.5
        let rollID = UUID()
        let roll = FilmRoll(id: rollID, name: "Roll", assets: [current])
        let backup = HistoryBackup.Contents(rolls: [FilmRoll(id: rollID, name: "Roll", assets: [old])], looks: [:])

        let preview = try #require(RollHistoryPreview(roll: roll, backup: backup,
            allIDs: [current.id], looks: []))
        let restored = try #require(preview.after.assets.first)
        #expect(restored.importedAt == current.importedAt)
        #expect(restored.isFavorite == old.isFavorite)
        #expect(restored.colorLabel == old.colorLabel)
        #expect(restored.capturedAt == current.capturedAt)
        #expect(restored.record == current.record)
        #expect(restored.sourceCrop == current.sourceCrop)
        #expect(restored.sourceFrameIndex == current.sourceFrameIndex)
        #expect(restored.sourceSHA256 == current.sourceSHA256)
        #expect(restored.adjustments.exposure == old.adjustments.exposure)

        // Recording a baseline alone must not make an older backup look changed.
        var baselined = old
        baselined.sourceSHA256 = String(repeating: "b", count: 64)
        let unchanged = try #require(RollHistoryPreview(
            roll: FilmRoll(id: rollID, name: "Roll", assets: [baselined]),
            backup: backup, allIDs: [baselined.id], looks: []))
        #expect(unchanged.count == 0 && unchanged.after.assets.first?.sourceSHA256 == baselined.sourceSHA256)

        // Lost notes come back.
        let emptied = FilmRoll(id: rollID, name: "Roll", assets: [old])
        let noted = HistoryBackup.Contents(rolls: [roll], looks: [:])
        let found = try #require(RollHistoryPreview(roll: emptied, backup: noted, allIDs: [old.id], looks: []))
        #expect(found.after.assets.first?.record == record)
    }

    @Test func skipCorruptedLatestCopyOnRecovery() async throws {
        let root = try temporaryFolder()
        let file = root.appendingPathComponent("library.json"), history = HistoryBackup(library: file)
        try Data([7]).write(to: file)
        try history.save(.init(rolls: [FilmRoll(name: "Good")], looks: [:]), now: .now.addingTimeInterval(-86400))
        try history.save(.init(rolls: [FilmRoll(name: "Torn")], looks: [:]))
        try Data([1]).write(to: #require(history.entries().first?.url))
        let platform = TestPlatform(environment: ["JNL_LIBRARY_PATH": file.path, "JNL_DEFAULTS_SUITE": UUID().uuidString])
        defer {
            platform.defaults.removePersistentDomain(forName: platform.suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = LibraryStore(platform: platform, makeEngine: { TestEngine() })
        await store.startup?.value
        #expect(store.canRecoverLibrary)
        store.restoreLibraryFromBackup()
        #expect(store.rolls.first?.name == "Good")
    }
}

extension SafetyHistoryTests {
    /// A locked photo keeps its edits when its roll goes back to a day, and
    /// so do its versions in what they share with it.
    @Test func restoreLeavesLockedPhotosAlone() async throws {
        let library = try await DarkroomLibrary(["a.png", "b.png", "c.png"])
        defer { library.close() }
        let store = library.store
        _ = store.flushPendingSave()
        let old = store.rolls[0]
        var changed = old
        for index in 0..<3 {
            changed.assets[index].isConverted = true
            changed.assets[index].rating = 4
            changed.assets[index].adjustments.exposure = 0.5
        }
        changed.assets[0].isLocked = true
        // A version of the locked photo, cropped like it.
        changed.assets[1].copyOf = changed.assets[0].id
        changed.assets[1].adjustments.crop = FrameCrop(aspect: .free, orientation: .landscape, rect: .init(x: 0.1, y: 0.1, width: 0.5, height: 0.5))
        store.rolls = [changed]
        store.openRollHistory(old.id)
        await store.historyTask?.value
        store.inspectHistory(try #require(store.rollHistory?.dates.first))
        await store.historyTask?.value
        #expect(store.rollHistory?.changed == 1 && store.rollHistory?.locked == 2)
        // A render may finish while the sheet is open.
        store.rolls[0].assets[2].filmAnalysis = .fallback
        store.restoreRollHistory()
        func edits(_ roll: FilmRoll) -> [FilmAdjustments] { roll.assets.map(\.adjustments) }
        #expect(edits(store.rolls[0]).prefix(2) == edits(changed).prefix(2))
        #expect(store.rolls[0].assets.map(\.rating) == [4, 4, old.assets[2].rating])
        #expect(store.rolls[0].assets[2].adjustments == old.assets[2].adjustments)
        #expect(store.statusNotice.parts.map(\.key) == ["studio.historyRestored", "studio.leftLocked"])
        library.undo()
        #expect(edits(store.rolls[0]) == edits(changed))
    }

    /// Finding the file of a locked photo again must not change its look,
    /// even when the file has another date.
    @Test func relinkKeepsALockedPhotosMeasurements() {
        var photo = FilmAsset(url: URL(fileURLWithPath: "/a.png"))
        photo.filmAnalysis = .fallback
        photo.isConverted = true
        var locked = photo
        locked.isLocked = true
        let target = URL(fileURLWithPath: "/b.png")
        photo.relink(to: target, info: nil, changed: true)
        locked.relink(to: target, info: nil, changed: true)
        #expect(photo.filmAnalysis == nil)
        #expect(locked.filmAnalysis == .fallback && locked.url == target)
    }
}
