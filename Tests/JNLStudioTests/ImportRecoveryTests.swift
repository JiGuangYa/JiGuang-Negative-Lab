import Foundation
import Testing
@testable import JNLStudio

/// Stop at the exact on-disk boundaries a killed app leaves behind. Release the
/// actual writer and reopen through bootstrap, never by injecting a draft.
@MainActor
struct ImportRecoveryTests {
    private func open(_ root: URL, history: StudioUndoHistory? = nil) async -> LibraryStore {
        let platform = TestPlatform(environment: [
            "JNL_LIBRARY_PATH": root.appendingPathComponent("library.json").path,
            "JNL_EXPORT_DESTINATION_PATH": root.appendingPathComponent("Exports", isDirectory: true).path,
            "JNL_DEFAULTS_SUITE": "JNL.ImportRecovery." + root.lastPathComponent,
        ])
        let store = LibraryStore(platform: platform, makeEngine: TestEngine.init)
        store.undoManager = history
        await store.startup?.value
        return store
    }

    /// Import progress and backup work may still own the first store. Probe
    /// the real lock immediately before opening, even if its owner went away.
    private func reopen(_ root: URL) async throws -> LibraryStore {
        let library = root.appendingPathComponent("library.json")
        func available() throws -> Bool {
            let lock = LibraryWriteLock(library: library)
            if lock.checkAccess() { return true }
            try #require(lock.status.notice?.parts.first?.key == "studio.conflict")
            return false
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while try !available() {
            try #require(ContinuousClock.now < deadline, "The previous window still has the lock")
            await Task.yield()
        }
        let store = await open(root)
        try #require(!store.isLibraryWriteProtected)
        return store
    }

    private func scans(_ root: URL, names: [String] = ["One/1.png", "Two/2.png"]) throws -> [URL] {
        try names.enumerated().map { i, name in
            let url = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, UInt8(i)]).write(to: url)
            return url
        }
    }

    private func remove(_ root: URL) {
        let suite = "JNL.ImportRecovery." + root.lastPathComponent
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func interrupt(
        _ root: URL, files: [URL], at phase: ImportCheckpoint, into roll: UUID? = nil,
        answers: [String?] = [""], folders: [[URL]] = []
    ) async throws {
        let closed = await stopWriter(root, files: files, phase: phase, roll: roll, answers: answers, folders: folders)
        let deadline = ContinuousClock.now + .seconds(20)
        while !closed(), ContinuousClock.now < deadline { await Task.yield() }
        try #require(closed(), "The first writer is still open")
    }

    private func stopWriter(
        _ root: URL, files: [URL], phase: ImportCheckpoint, roll: UUID?, answers: [String?], folders: [[URL]]
    ) async -> @MainActor () -> Bool {
        let store = await open(root)
        let platform = store.platform as! TestPlatform
        platform.answers = answers
        platform.choices = folders
        var hit = false
        store.stopImportAt = { point in
            if phase == point { hit = true }
            return hit
        }
        await store.importURLs(files, into: roll)
        #expect(hit && !store.isImporting && !store.isLibraryWriteProtected)
        #expect(FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        #expect(store.flushPendingSave())
        return { [weak writer = store.libraryWriter] in writer == nil }
    }

    @Test(arguments: [true, false])
    func explicitChoiceKeepsGroupsAndVerifiedHeaders(split: Bool) async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        try await interrupt(root, files: files, at: .read(1), answers: [split ? "" : StudioPrompt.alternativeAnswer])
        let history = StudioUndoHistory()
        let store = await open(root, history: history)
        let request = try #require(store.interruptedImport)
        #expect(request.count == 2 && store.rolls.isEmpty && !history.canUndo)
        #expect(!store.canPerform(.importPhotos) && !store.isImporting)
        await store.importURLs([files[0]])
        #expect(store.rolls.isEmpty && store.interruptedImport == request)
        store.alert = nil
        await store.resolveImport(UUID(), discard: true)
        #expect(store.interruptedImport == request)
        var readSecond = false
        await TestEngine.$beforeMetadata.withValue({ url in
            if url == files[1] { readSecond = true }
            if url == files[0], store.rolls.isEmpty { Issue.record("Reread a verified header") }
        }) { await store.resolveImport(request.id, discard: false) }
        #expect(readSecond && store.rolls.map(\.name) == (split ? ["One", "Two"] : ["One"]))
        #expect(store.rolls.flatMap(\.assets).map(\.url) == files)
        #expect((store.platform as! TestPlatform).prompts.isEmpty)
        #expect(store.interruptedImport == nil && !FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        history.undo()
        #expect(store.rolls.isEmpty && !history.canUndo)
        history.redo()
        #expect(store.rolls.flatMap(\.assets).count == 2)
        #expect(store.flushPendingSave())
    }

    @Test(arguments: [ImportCheckpoint.beforePublication, .afterPublication])
    func publicationBelongsToOneAttempt(_ point: ImportCheckpoint) async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        let roll = FilmRoll(name: "Scans", assets: [FilmAsset(url: files[0], rating: 4)])
        try JSONEncoder().encode([roll]).write(to: root.appendingPathComponent("library.json"))
        try await interrupt(root, files: [files[1]], at: point, into: roll.id)
        let history = StudioUndoHistory()
        let store = await open(root, history: history)
        #expect(store.rolls.map(\.id) == [roll.id])
        try #require(!store.isLibraryWriteProtected && store.alert == nil, "Reopened with error: \(store.alert?.text ?? store.libraryLockMessage ?? "-")")
        if point == .beforePublication {
            #expect(store.rolls[0].assets.count == 1)
            let request = try #require(store.interruptedImport)
            store.setRating(5)
            await store.resolveImport(request.id, discard: false)
            await store.resolveImport(request.id, discard: false)
            #expect(store.rolls.first?.assets.first?.rating == 5)
        } else {
            #expect(store.interruptedImport == nil && !history.canUndo)
        }
        #expect(store.interruptedImport == nil && store.rolls.flatMap(\.assets).map(\.url) == files)
        #expect(!FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        if point == .beforePublication {
            history.undo()
            #expect(store.rolls.flatMap(\.assets).map(\.rating) == [5])
        }
    }

    @Test func missingThenReconnectedOrChanged() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        try await interrupt(root, files: files, at: .read(1))
        let store = await open(root)
        let request = try #require(store.interruptedImport)
        let folder = files[0].deletingLastPathComponent()
        let detached = root.appendingPathComponent("Detached")
        try FileManager.default.moveItem(at: folder, to: detached)
        await store.resolveImport(request.id, discard: false)
        #expect(store.rolls.isEmpty && store.alert != nil && store.interruptedImport != nil)
        try FileManager.default.moveItem(at: detached, to: folder)
        store.alert = nil
        let date = try FileManager.default.attributesOfItem(atPath: files[0].path)[.modificationDate] as? Date
        try Data([1, 2, 9]).write(to: files[0])
        try FileManager.default.setAttributes([.modificationDate: try #require(date)], ofItemAtPath: files[0].path)
        await store.resolveImport(request.id, discard: false)
        #expect(store.rolls.isEmpty && store.alert != nil && store.interruptedImport != nil)
        await store.resolveImport(request.id, discard: true)
        #expect(store.interruptedImport == nil && store.rolls.isEmpty)
        #expect(try Data(contentsOf: files[0]) == Data([1, 2, 9]))
        #expect(!FileManager.default.fileExists(atPath: store.storage.importRequest.path))
    }
}

extension ImportRecoveryTests {
    @Test func reconnectedCardVerifiesBothCopiesAndReusesTheCompletedPair() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root, names: ["Card/DCIM/Roll/1.JPG", "Card/DCIM/Roll/1.NEF"])
        let extra = root.appendingPathComponent("Second", isDirectory: true)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        try await interrupt(root, files: [files[1]], at: .copied(1),
                            answers: ["", StudioPrompt.alternativeAnswer], folders: [[root], [extra]])
        let copies = [root, extra].map { $0.appendingPathComponent("Roll/1.JPG") }
        let versions = try copies.map { try OriginalIdentity($0) }
        let card = root.appendingPathComponent("Card")
        let detached = root.appendingPathComponent("Disconnected")
        try FileManager.default.moveItem(at: card, to: detached)
        let store = await open(root)
        let resume = try #require(store.interruptedImport)
        await store.resolveImport(resume.id, discard: false)
        #expect(store.interruptedImport == resume && store.rolls.isEmpty)
        try FileManager.default.moveItem(at: detached, to: card)
        store.alert = nil
        let platform = store.platform as! TestPlatform
        platform.answers = ["", ""]
        await store.resolveImport(resume.id, discard: false)
        #expect(store.interruptedImport == nil && store.alert == nil)
        #expect(store.rolls.flatMap(\.assets).map(\.filename) == ["1.JPG", "1.NEF"])
        #expect(platform.prompts == [.cardImport, .cardImport])
        #expect(try copies.map { try OriginalIdentity($0) } == versions)
        for folder in [root, extra] {
            for file in files {
                #expect(try Data(contentsOf: folder.appendingPathComponent("Roll/" + file.lastPathComponent)) == Data(contentsOf: file))
            }
        }
        #expect(store.statusNotice.parts.last?.key == "card.verified")
    }

    @Test func aSecondWriterCannotResumeOrRemoveTheOwnersRequest() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        try await interrupt(root, files: files, at: .read(1))
        let owner = await open(root)
        let offer = try #require(owner.interruptedImport)
        let other = await open(root)
        let url = owner.storage.importRequest
        let bytes = try Data(contentsOf: url)
        #expect(other.isLibraryWriteProtected && other.interruptedImport == nil)
        await other.resolveImport(offer.id, discard: true)
        #expect(try Data(contentsOf: url) == bytes)
        // A late replacement, even by another copy of the same request, does
        // not grant a stale button permission to remove the replacement.
        try bytes.write(to: url, options: .atomic)
        await owner.resolveImport(offer.id, discard: true)
        #expect(try Data(contentsOf: url) == bytes)
        #expect(owner.alert?.parts.first?.key == "import.record" && owner.rolls.isEmpty)
    }

    @Test(arguments: ["truncated", "foreign", "changedRoll", "directory", "damagedLibrary"])
    func staleOrUnownedRequestNeverChangesTheCatalog(_ reason: String) async throws {
        let root = try temporaryFolder(), other = try temporaryFolder()
        defer { remove(root); remove(other) }
        let files = try scans(root)
        let record = root.appendingPathComponent("library.json.import")
        let catalog = root.appendingPathComponent("library.json")
        let prior = FilmRoll(name: "Before")
        try JSONEncoder().encode([prior]).write(to: catalog)
        try await interrupt(root, files: files, at: .prepared, into: prior.id)
        var active = root
        switch reason {
        case "truncated": try Data(try Data(contentsOf: record).dropLast()).write(to: record)
        case "foreign":
            active = other
            try FileManager.default.copyItem(at: record, to: other.appendingPathComponent(record.lastPathComponent))
            try FileManager.default.copyItem(at: catalog, to: other.appendingPathComponent("library.json"))
        case "changedRoll": try JSONEncoder().encode([FilmRoll(name: "Before")]).write(to: catalog)
        case "damagedLibrary": try Data([0]).write(to: catalog)
        default:
            try FileManager.default.removeItem(at: record)
            try FileManager.default.createDirectory(at: record, withIntermediateDirectories: false)
            try Data([7]).write(to: record.appendingPathComponent("keep"))
        }
        let before = try Data(contentsOf: active.appendingPathComponent("library.json"))
        let store = await open(active)
        if reason == "changedRoll" {
            let offer = try #require(store.interruptedImport)
            #expect(!offer.canResume)
            await store.resolveImport(offer.id, discard: false)
            #expect(store.interruptedImport == offer && store.rolls[0].assets.isEmpty)
        } else {
            #expect(store.interruptedImport == nil)
            #expect(store.isLibraryWriteProtected || store.alert?.parts.last?.key == "import.record")
        }
        #expect(try Data(contentsOf: store.storage.library) == before)
        #expect(FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        if reason == "directory" { #expect(try Data(contentsOf: record.appendingPathComponent("keep")) == Data([7])) }
        #expect(try Data(contentsOf: files[0]) == Data([1, 2, 0]))
    }

    @Test func cancelDuringResumeAndReopenLeavesNoDraft() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        try await interrupt(root, files: files, at: .prepared)
        do {
            let store = await open(root)
            let resume = try #require(store.interruptedImport)
            (store.platform as! TestPlatform).answers = [""]
            await TestEngine.$beforeMetadata.withValue({ _ in store.cancelImport() }) {
                await store.resolveImport(resume.id, discard: false)
            }
            #expect(store.statusNotice.parts.first?.key == "studio.importCancelled")
            #expect(store.rolls.isEmpty && store.interruptedImport == nil)
            #expect(!FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        }
        let fresh = try await reopen(root)
        #expect(!fresh.isLibraryWriteProtected && fresh.interruptedImport == nil && fresh.rolls.isEmpty)
    }

    @Test func existingRequestSurvivesAFailedPublicationAndRetryMergesEdits() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        let catalog = root.appendingPathComponent("library.json"), saved = root.appendingPathComponent("saved")
        let prior = FilmRoll(name: "Before", assets: [FilmAsset(url: files[0])])
        try JSONEncoder().encode([prior]).write(to: catalog)
        let store = await open(root)
        let history = StudioUndoHistory()
        store.undoManager = history
        store.setRating(4)
        await TestEngine.$beforeMetadata.withValue({ url in
            guard url == files[1] else { return }
            do {
                try FileManager.default.moveItem(at: catalog, to: saved)
                try FileManager.default.createDirectory(at: catalog, withIntermediateDirectories: false)
            } catch { Issue.record(error) }
        }) { await store.importURLs([files[1]]) }
        #expect(store.rolls.count == 1 && store.rolls[0].assets[0].rating == 4)
        #expect(store.alert?.parts.first?.key == "studio.saveLibrary")
        #expect(store.editHistory.count == 1)
        let request = try #require(store.interruptedImport)
        try FileManager.default.removeItem(at: catalog)
        try FileManager.default.moveItem(at: saved, to: catalog)
        store.alert = nil
        await store.resolveImport(request.id, discard: false)
        #expect(store.alert == nil && store.interruptedImport == nil && store.rolls.count == 2)
        history.undo()
        #expect(store.rolls.count == 1 && store.rolls[0].assets[0].rating == 4)
        #expect(store.flushPendingSave())
    }
}

#if os(macOS)
extension ImportRecoveryTests {
    @Test func cancelledOnReadOnlyDirectoryCannotReappearWhenPermissionReturns() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root, names: ["Scans/1.png"])
        do {
            let store = await open(root)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
            await TestEngine.$beforeMetadata.withValue({ _ in
                do { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path) }
                catch { Issue.record(error) }
                store.cancelImport()
            }) { await store.importURLs(files) }
            #expect(store.interruptedImport == nil && store.rolls.isEmpty && store.alert == nil)
            if FileManager.default.fileExists(atPath: store.storage.importRequest.path) {
                #expect(try Data(contentsOf: store.storage.importRequest).first == 0)
            }
        }
        let reopened = try await reopen(root)
        #expect(!reopened.isLibraryWriteProtected && reopened.interruptedImport == nil && reopened.alert == nil)
        #expect(!FileManager.default.fileExists(atPath: reopened.storage.importRequest.path))
        await reopened.importURLs(files)
        #expect(reopened.rolls.flatMap(\.assets).map(\.url) == files)
    }

    @Test func unreadableInputAndUnwritableRecoveryStoragePreserveTheOriginal() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root, names: ["Scans/1.png"])
        let store = await open(root)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: files[0].path)
        await store.importURLs(files)
        #expect(store.rolls.isEmpty && store.alert?.parts.first?.key == "studio.importUnavailable")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: files[0].path)
        store.alert = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        await store.importURLs(files)
        #expect(store.rolls.isEmpty && store.alert?.parts.first?.key == "import.record")
        #expect(!FileManager.default.fileExists(atPath: store.storage.importRequest.path))
        #expect(try Data(contentsOf: files[0]) == Data([1, 2, 0]))
    }
}
#endif

extension ImportRecoveryTests {
    @Test func failedCheckpointCannotOverwriteEarlierVerifiedWork() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root)
        try await interrupt(root, files: files, at: .read(1))
        let store = await open(root), path = store.storage.importRequest
        let before = try Data(contentsOf: path)
        let file = try #require(try ImportFile.load(store.storage.library, writer: store.libraryWriter))
        #expect(throws: CocoaError.self) {
            try file.save(path, writer: store.libraryWriter) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try Data(contentsOf: path) == before)
        #expect(throws: CocoaError.self) {
            try file.save(path, writer: store.libraryWriter) { try Data([0]).write(to: $0) }
        }
        #expect(try Data(contentsOf: path) == before)
        let xml = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="5"/>"#
        try Data(xml.utf8).write(to: files[0].appendingPathExtension("xmp"))
        await store.resolveImport(file.request.id, discard: false)
        #expect(store.rolls.first?.assets.first?.rating == 5)
        #expect(store.rolls.flatMap(\.assets).map(\.url) == files)
    }

    @Test func restoredTrashAloneIsAlsoAPublication() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root, names: ["Trash/1.png"])
        let prior = FilmRoll(name: "Removed", assets: [FilmAsset(url: files[0], rating: 3, trashedAt: Date())])
        try JSONEncoder().encode([prior]).write(to: root.appendingPathComponent("library.json"))
        try await interrupt(root, files: files, at: .afterPublication, answers: [StudioPrompt.alternativeAnswer])
        let store = await open(root)
        #expect(store.rolls.flatMap(\.assets).map(\.id) == prior.assets.map(\.id))
        #expect(store.trashCount == 0 && store.interruptedImport == nil)
        #expect(!FileManager.default.fileExists(atPath: store.storage.importRequest.path))
    }

    @Test func explicitOfflineSelectionsCanResumeButMissingOnlineSourcesCannotBecomeOfflineLinks() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let offline = root.appendingPathComponent("Offline.tif")
        try await interrupt(root, files: [offline], at: .prepared)
        let store = await open(root)
        let request = try #require(store.interruptedImport)
        await store.resolveImport(request.id, discard: false)
        #expect(store.rolls.flatMap(\.assets).map(\.url) == [offline])
        let asset = try #require(store.selectedAsset)
        #expect(store.isSourceMissing(asset))
    }
}

extension ImportRecoveryTests {
    @Test func lostOwnershipAtPublicationNeverReplacesAnotherFile() async throws {
        let root = try temporaryFolder()
        defer { remove(root) }
        let files = try scans(root, names: ["Scans/1.png"])
        let store = await open(root)
        let marker = store.storage.importRequest
        let unrelated = Data([8, 4, 2])
        store.stopImportAt = { point in
            if point == .beforePublication {
                do { try unrelated.write(to: marker, options: .atomic) }
                catch { Issue.record(error) }
            }
            return false
        }
        await store.importURLs(files)
        #expect(store.rolls.isEmpty && store.interruptedImport == nil && store.alert != nil)
        #expect(!FileManager.default.fileExists(atPath: store.storage.library.path))
        #expect(try Data(contentsOf: marker) == unrelated)
        #expect(try Data(contentsOf: files[0]) == Data([1, 2, 0]))
    }
}
