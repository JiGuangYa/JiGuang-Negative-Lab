import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct LibraryJournalTests {
    /// A library that journals every save, however small it is.
    @MainActor private final class Fixture {
        let root: URL
        let library: URL
        let journal: URL
        var writer: LibraryWriter?
        var generation: UInt64 = 0
        var rolls = (1...4).map { n in
            FilmRoll(name: "Roll \(n)", assets: (1...12).map { FilmAsset(url: URL(fileURLWithPath: "/x/\(n)-\($0).nef"), isConverted: true) })
        }

        init(delay: DispatchTimeInterval = .seconds(600)) throws {
            root = try temporaryFolder()
            library = root.appendingPathComponent("library.json")
            journal = root.appendingPathComponent("library.journal")
            writer = LibraryWriter(url: library, journalThreshold: 0, snapshotDelay: delay)
            #expect(isSaved(writer?.writeAndWait(snapshot())))
        }

        func snapshot() -> LibraryWriter.Snapshot {
            generation += 1
            return .init(generation: generation, rolls: rolls, allowsBackup: true)
        }

        func isSaved(_ result: Result<Void, Error>?) -> Bool {
            if case .success = result { true } else { false }
        }

        func save() async {
            let current = snapshot(), writer = writer
            await withCheckedContinuation { done in
                writer?.submit(current) { result in
                    #expect(self.isSaved(result))
                    done.resume()
                }
            }
        }

        func open(journal lines: Data? = nil) throws -> (rolls: [FilmRoll], count: Int) {
            if let lines { try lines.write(to: journal) }
            let data = try Data(contentsOf: library)
            return try LibraryJournal.replay(JSONDecoder().decode([FilmRoll].self, from: data), of: data, from: journal)
        }

        var hasJournal: Bool { FileManager.default.fileExists(atPath: journal.path) }
        func close() { try? FileManager.default.removeItem(at: root) }
    }

    @Test func editsGoToTheJournalAndSurviveACrashAnywhere() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let complete = try Data(contentsOf: fixture.library)
        var states = [fixture.rolls], ends = [0]
        fixture.rolls[1].assets[3].adjustments.exposure = 1.25
        await fixture.save()
        states.append(fixture.rolls)
        ends.append(try Data(contentsOf: fixture.journal).count)
        fixture.rolls.remove(at: 0)
        fixture.rolls.append(FilmRoll(name: "Neu", assets: [FilmAsset(url: URL(fileURLWithPath: "/x/ü.nef"), isConverted: false)]))
        await fixture.save()
        states.append(fixture.rolls)
        ends.append(try Data(contentsOf: fixture.journal).count)
        fixture.rolls.swapAt(0, 2)
        await fixture.save()
        states.append(fixture.rolls)
        let lines = try Data(contentsOf: fixture.journal)
        ends.append(lines.count)
        // The library itself is still the last complete file.
        #expect(try Data(contentsOf: fixture.library) == complete)
        #expect(lines.count < complete.count)
        // Cut the file near every end of a line and in between.
        let cuts = Set(ends.flatMap { [$0 - 1, $0, $0 + 1, $0 + 16, $0 + 40] } + stride(from: 0, to: lines.count, by: 997))
        for cut in cuts where (0...lines.count).contains(cut) {
            let result = try fixture.open(journal: lines.prefix(cut))
            let expected = ends.lastIndex { $0 <= cut }!
            #expect(result.count == expected && result.rolls == states[expected], "cut at \(cut)")
        }
        // A damaged byte ends the replay where it is.
        var damaged = lines
        damaged[ends[1] + 60] ^= 1
        #expect(try fixture.open(journal: damaged).rolls == states[1])
    }

    @Test func aReplacedLibraryIgnoresOldLines() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let first = fixture.rolls
        fixture.rolls[0].name = "Edited"
        await fixture.save()
        let lines = try Data(contentsOf: fixture.journal)
        #expect(fixture.isSaved(fixture.writer?.settle()))
        #expect(!fixture.hasJournal)
        #expect(try fixture.open().rolls == fixture.rolls)
        // Stopped between the new library and the removal of its journal.
        #expect(try fixture.open(journal: lines).count == 0)
        // Saved by a version that knows nothing about journals.
        try JSONEncoder().encode(first).write(to: fixture.library)
        let older = try fixture.open(journal: lines)
        #expect(older.count == 0 && older.rolls == first)
    }

    @Test func takingEverythingBackLeavesNoLines() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        let complete = try Data(contentsOf: fixture.library), first = fixture.rolls
        fixture.rolls[2].assets[0].adjustments.contrast = 0.4
        await fixture.save()
        #expect(fixture.hasJournal)
        fixture.rolls = first
        #expect(fixture.isSaved(fixture.writer?.writeAndWait(fixture.snapshot())))
        #expect(try Data(contentsOf: fixture.library) == complete)
        #expect(!fixture.hasJournal)
        #expect(try fixture.open().rolls == first)
    }

    @Test func aTouchedJournalIsNeverContinued() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.rolls[0].name = "One"
        await fixture.save()
        try Data("something else".utf8).write(to: fixture.journal)
        fixture.rolls[0].name = "Two"
        await fixture.save()
        #expect(!fixture.hasJournal)
        #expect(try fixture.open().rolls == fixture.rolls)
        try FileManager.default.createDirectory(at: fixture.journal, withIntermediateDirectories: false)
        fixture.rolls[0].name = "Three"
        await fixture.save()
        #expect(try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: fixture.library)) == fixture.rolls)
    }

    @Test func theJournalIsFoldedOnceEditingPauses() async throws {
        let fixture = try Fixture(delay: .milliseconds(200))
        defer { fixture.close() }
        fixture.rolls[0].name = "Folded"
        await fixture.save()
        for _ in 0..<500 where fixture.hasJournal { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!fixture.hasJournal)
        #expect(try fixture.open().rolls == fixture.rolls)
    }

    @Test func aClosedWriterLeavesTheJournalAndTheLock() async throws {
        // Long before the journal would be folded.
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.rolls[0].name = "Left behind"
        await fixture.save()
        fixture.writer = nil
        // The last write may still be letting go of the lock.
        var next = LibraryWriter(url: fixture.library)
        for _ in 0..<500 where !next.canWrite() {
            try await Task.sleep(for: .milliseconds(20))
            next = LibraryWriter(url: fixture.library)
        }
        #expect(next.canWrite())
        let result = try fixture.open()
        #expect(result.count == 1 && result.rolls == fixture.rolls)
    }

    @Test func theStoreContinuesAfterACrash() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"]) { assets in
            // Large enough that a save does not rewrite the whole library.
            assets += (0..<1_500).map { FilmAsset(url: URL(fileURLWithPath: "/offline/z\($0).nef"), isConverted: true) }
        }
        defer { library.close() }
        let store = library.store
        let url = store.storage.library, journal = LibraryJournal.location(for: url)
        // One big roll never fits. Keep it apart from the roll being edited.
        store.rolls.append(FilmRoll(name: "Archive", assets: Array(store.rolls[0].assets.dropFirst(2))))
        store.rolls[0].assets.removeLast(1_500)
        store.saveLibrary()
        #expect(store.flushPendingSave())
        let complete = try Data(contentsOf: url)
        #expect(complete.count > 1 << 20)
        store.updateAdjustment(\.exposure, 0.75, actionName: "test")
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: journal.path) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try Data(contentsOf: url) == complete)

        // The same files, as a crash leaves them.
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for file in [url, journal] {
            try FileManager.default.copyItem(at: file, to: root.appendingPathComponent(file.lastPathComponent))
        }
        let reopened = try await DarkroomLibrary(root: root)
        defer { reopened.close() }
        #expect(reopened.store.rolls[0].assets[0].adjustments.exposure == 0.75)
        #expect(!reopened.store.isLibraryWriteProtected)
        #expect(reopened.store.flushPendingSave())
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("library.journal").path))

        // Quitting normally leaves one complete file for any version.
        #expect(store.flushPendingSave())
        #expect(!FileManager.default.fileExists(atPath: journal.path))
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: url))
        #expect(saved[0].assets[0].adjustments.exposure == 0.75)
    }

    @Test func unreadableEditsProtectTheLibrary() async throws {
        let fixture = try Fixture()
        defer { fixture.close() }
        fixture.writer = nil
        let library = try Data(contentsOf: fixture.library)
        let body = Data("\(LibraryJournal.checksum(library)) 0 {\"order\":[],\"rolls\":[{\"future\":1}]}".utf8)
        try (Data((LibraryJournal.checksum(body) + " ").utf8) + body + Data([10])).write(to: fixture.journal)
        let environment = ["JNL_LIBRARY_PATH": fixture.library.path, "JNL_DEFAULTS_SUITE": "JNLDarkroomTests." + UUID().uuidString]
        let store = LibraryStore(platform: TestPlatform(environment: environment), makeEngine: { TestEngine() })
        for _ in 0..<200 where !store.isLibraryWriteProtected { try await Task.sleep(for: .milliseconds(20)) }
        #expect(store.isLibraryWriteProtected && store.libraryRecoveryInfo != nil)
        _ = store.flushPendingSave()
        #expect(try Data(contentsOf: fixture.library) == library)
        #expect(fixture.hasJournal)
        UserDefaults().removePersistentDomain(forName: environment["JNL_DEFAULTS_SUITE"]!)
    }
}
