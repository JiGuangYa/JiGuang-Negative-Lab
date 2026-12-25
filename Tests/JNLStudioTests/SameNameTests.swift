import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// Replacing a file is the one export step that can destroy something, so
/// most of these check what stays untouched.
@Suite(.serialized)
@MainActor
struct SameNameTests {
    private let files = FileManager.default

    private func folder() throws -> URL {
        let url = files.temporaryDirectory.appendingPathComponent("jnl-same-name-" + UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: url, withIntermediateDirectories: true)
        return url.resolvingSymlinksInPath()
    }

    private func write(_ text: String, _ url: URL) throws { try Data(text.utf8).write(to: url) }
    private func read(_ url: URL) -> String? { (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) } }

    private func request(_ folder: URL, _ name: String, photo: UUID = UUID()) -> ExportRequest {
        ExportRequest(photo: photo, folder: folder, baseName: name, pathExtension: "jpg", estimatedBytes: 1_000)
    }

    /// Everything in a folder, also what is staged there.
    private func names(_ folder: URL) -> [String] {
        ((try? files.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != ".DS_Store" }.sorted()
    }

    private func job(_ url: URL) -> ExportJob {
        ExportJob(asset: FilmAsset(url: url.appendingPathExtension("tif")), destinationURL: url, recipe: .standardJPEG)
    }

    // MARK: Choosing a name

    @Test func theThreeChoices() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        try write("old", root.appendingPathComponent("A.jpg"))
        var rename = ExportTargets()
        #expect(rename.place(request(root, "A")).url.lastPathComponent == "A-2.jpg")
        #expect(rename.place(request(root, "A")).outcome == .renamed(protected: false))
        #expect(rename.place(request(root, "B")).outcome == .new)

        for policy in [SameNamePolicy.skip, .replace] {
            var targets = ExportTargets(policy: policy)
            let first = targets.place(request(root, "A"))
            #expect(first.url.lastPathComponent == "A.jpg")
            #expect(first.outcome == (policy == .skip ? .skipped : .replaced(bytes: 3)))
            // Another photo of the same run never lands on the same file,
            // whatever the case of its name.
            let second = targets.place(request(root, "a"))
            #expect(second.url.lastPathComponent == "a-2.jpg" && second.outcome == .renamed(protected: false))
        }
    }

    @Test func aNumberedFileIsOnlyTakenByItsOwnPhoto() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        for name in ["A.jpg", "A-2.jpg"] { try write("old", root.appendingPathComponent(name)) }
        let photo = UUID()
        var own = ExportTargets(policy: .replace, exports: [(root.appendingPathComponent("A-2.jpg"), photo)])
        #expect(own.place(request(root, "A")).url.lastPathComponent == "A.jpg")
        #expect(own.place(request(root, "A", photo: photo)).url.lastPathComponent == "A-2.jpg")
        var foreign = ExportTargets(policy: .replace)
        _ = foreign.place(request(root, "A"))
        #expect(foreign.place(request(root, "A", photo: photo)).url.lastPathComponent == "A-3.jpg")
    }

    @Test func originalsAreNeverReplaced() throws {
        let root = try folder(), scans = root.appendingPathComponent("Scans"), out = root.appendingPathComponent("Out")
        defer { try? files.removeItem(at: root) }
        for url in [scans, out] { try files.createDirectory(at: url, withIntermediateDirectories: true) }
        let original = scans.appendingPathComponent("Café.jpg")
        try write("scan", original)
        func answer(_ url: URL, _ originals: [URL]? = nil) -> Bool {
            var targets = ExportTargets(policy: .replace, originals: originals ?? [original]), identities = [URL: OriginalIdentity?]()
            return targets.mayReplace(url, identities: &identities)
        }
        #expect(!answer(original))
        // The same path in other letters.
        #expect(!answer(scans.appendingPathComponent("CAFÉ.JPG")))
        #expect(!answer(scans.appendingPathComponent("Cafe\u{301}.jpg")))
        // Through a hard link, a linked folder and a symbolic link.
        let hard = out.appendingPathComponent("hard.jpg")
        try files.linkItem(at: original, to: hard)
        #expect(!answer(hard))
        var quick = ExportTargets(policy: .replace, originals: [original])
        let quickAnswer = quick.mayReplace(hard)
        #expect(!quickAnswer)
        let target = out.appendingPathComponent("target.jpg")
        try write("scan", target)
        #expect(answer(target))
        #if !os(Windows) // Links need a privilege there.
        let linked = root.appendingPathComponent("Linked")
        try files.createSymbolicLink(at: linked, withDestinationURL: scans)
        #expect(!answer(linked.appendingPathComponent("Café.jpg")))
        let soft = out.appendingPathComponent("soft.jpg")
        try files.createSymbolicLink(at: soft, withDestinationURL: original)
        #expect(!answer(soft))
        // An original that is itself a link to the file.
        let alias = scans.appendingPathComponent("alias.jpg")
        try files.createSymbolicLink(at: alias, withDestinationURL: target)
        #expect(!answer(target, [original, alias]))
        #endif
        // Folders are left alone, a scan next to originals as well.
        #expect(!answer(out) && !answer(out.appendingPathComponent("missing.jpg")))
        let neighbour = scans.appendingPathComponent("not imported.jpg")
        try write("scan", neighbour)
        #expect(!answer(neighbour))
        var known = ExportTargets(policy: .replace, originals: [original], exports: [(neighbour, UUID())])
        let knownAnswer = known.mayReplace(neighbour)
        #expect(knownAnswer)
        // What another job writes is not ours to replace.
        var claimed = ExportTargets(policy: .replace, claimed: [target])
        let claimedAnswer = claimed.mayReplace(target)
        #expect(!claimedAnswer)
    }

    @Test func preflightCountsFilesAndSpace() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        try write("1234", root.appendingPathComponent("A.jpg"))
        try files.createDirectory(at: root.appendingPathComponent("B.jpg"), withIntermediateDirectories: true)
        let requests = ["A", "B", "C", "C"].map { request(root, $0) }
        var replace = ExportTargets(policy: .replace)
        let first = replace.preflight(requests, freeBytes: 3_000)
        #expect(first == ExportPreflight(files: 4, renamed: 2, skipped: 0, replaced: 1, protected: 1, estimatedBytes: 3_996, freeBytes: 3_000))
        #expect(first.isShortOfSpace && first.space != nil)
        var skip = ExportTargets(policy: .skip)
        let second = skip.preflight(requests, freeBytes: 3_000)
        #expect(second.skipped == 2 && second.files == 2 && second.renamed == 1 && !second.isShortOfSpace && !second.writesNothing)
        var unknown = ExportTargets()
        var open = request(root, "D")
        open.estimatedBytes = nil
        #expect(unknown.preflight([open], freeBytes: 1).estimatedBytes == nil)
        #expect(ExportTargets.freeBytes(at: root.appendingPathComponent("not/yet/there")) ?? 0 > 0)
        var recipe = ExportRecipe.archivalTIFF
        #expect(recipe.estimatedBytes(width: 100, height: 50) == 30_000)
        recipe.maxLongEdge = 10
        #expect(recipe.estimatedBytes(width: 100, height: 50) == 300)
        #expect(ExportRecipe.standardJPEG.estimatedBytes(width: 6_000, height: 4_000) > 10_000_000)
    }

    // MARK: Swapping

    @Test func aFileIsExchangedInOneStep() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        let target = root.appendingPathComponent("A.jpg")
        for isSupported in [true, false] {
            try write("old", target)
            let job = job(target)
            var output = try ExportFile(for: job)
            defer { output.discardIfNeeded() }
            try write("new", output.temporaryURL)
            #expect(read(target) == "old")
            let old = try OriginalIdentity(target)
            #if canImport(Darwin)
            // Some volumes cannot exchange two files.
            let replaced = try ExportFile.$swapError.withValue(isSupported ? nil : ENOTSUP) { try output.commit(to: target, replacing: old) }
            #else
            let replaced = try output.commit(to: target, replacing: old)
            #endif
            #expect(replaced)
            #expect(read(target) == "new" && names(root) == ["A.jpg"])
            // After a crash the queue knows this file is finished.
            #expect(ExportFile.wasCommitted(job) && ExportFile.isExport(target))
        }
    }

    @Test func anythingButTheApprovedFileStays() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        let target = root.appendingPathComponent("A.jpg")
        try write("old", target)
        let old = try OriginalIdentity(target)
        // Changed before the swap.
        try files.moveItem(at: target, to: root.appendingPathComponent("moved.jpg"))
        try write("stranger", target)
        var output = try ExportFile(for: job(target))
        try write("new", output.temporaryURL)
        #expect(try !output.commit(to: target, replacing: old))
        #expect(read(target) == "stranger" && read(output.temporaryURL) == "new")

        #if canImport(Darwin)
        // Changed in the very last moment: it is put back.
        let second = try OriginalIdentity(target)
        let swapped = try ExportFile.$beforeSwap.withValue({ url in
            try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent("second.jpg"))
            try Data("late".utf8).write(to: url)
        }) { try output.commit(to: target, replacing: second) }
        #expect(!swapped && read(target) == "late" && read(output.temporaryURL) == "new")

        // Gone in the last moment: nothing to replace.
        let third = try OriginalIdentity(target)
        let gone = try ExportFile.$beforeSwap.withValue({ try FileManager.default.removeItem(at: $0) }) {
            try output.commit(to: target, replacing: third)
        }
        #expect(!gone && read(target) == nil && read(output.temporaryURL) == "new")
        output.discardIfNeeded()
        #expect(names(root) == ["moved.jpg", "second.jpg"])
        #else
        output.discardIfNeeded()
        #expect(names(root) == ["A.jpg", "moved.jpg"])
        #endif
    }

    @Test func aFailedSwapKeepsTheOldFile() throws {
        let root = try folder()
        defer { try? files.removeItem(at: root) }
        let target = root.appendingPathComponent("A.jpg")
        try write("old", target)
        let old = try OriginalIdentity(target)
        #if canImport(Darwin)
        for code in [EPERM, EBUSY, EIO] {
            var output = try ExportFile(for: job(target))
            try write("new", output.temporaryURL)
            #expect(throws: (any Error).self) {
                try ExportFile.$swapError.withValue(code) { try output.commit(to: target, replacing: old) }
            }
            output.discardIfNeeded()
            #expect(read(target) == "old" && names(root) == ["A.jpg"])
        }
        #endif
        // An empty result and a cancelled job do not touch it either.
        var empty = try ExportFile(for: job(target))
        #expect(throws: ExportReplaceError.empty) { try empty.commit(to: target, replacing: old) }
        try write("new", empty.temporaryURL)
        #expect(throws: CancellationError.self) { try empty.commit(to: target, replacing: old, canPublish: { false }) }
        empty.discardIfNeeded()
        #expect(read(target) == "old" && names(root) == ["A.jpg"])
    }

    // MARK: The queue

    @Test func replacingThroughTheQueue() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("out")
        try await library.export(store.allAssets)
        let before = try OriginalIdentity(out.appendingPathComponent("A-JNL.jpg"))
        // As always, a second export keeps the first.
        try await library.export([library.photo(0)])
        #expect(names(out) == ["A-JNL-2.jpg", "A-JNL.jpg", "B-JNL.jpg"])

        store.exportSameName = .replace
        try write("mine", out.appendingPathComponent("B-JNL.jpg"))
        try await library.export([library.photo(1)])
        #expect(names(out).count == 3 && read(out.appendingPathComponent("B-JNL.jpg")) != "mine")
        #expect(try OriginalIdentity(out.appendingPathComponent("A-JNL.jpg")) == before)
        #expect(library.state(1) == .current && store.exportJobs.last?.status == .completed)

        store.exportSameName = .skip
        store.exportDraftAssets = store.allAssets
        store.enqueueExportDraft()
        #expect(store.exportQueueTask == nil && store.exportJobs.count == 4)
        #expect(store.statusNotice.parts.first?.key == "studio.allSkipped" && !store.isShowingExportSetup)
        // The choice is remembered, and stays out of recipes and old queues.
        #expect(library.platform.defaults.string(forKey: LibraryStore.sameNameDefaultsKey) == "skip")
        let text = String(decoding: try JSONEncoder().encode(
            ExportJob(asset: library.photo(0), destinationURL: out, recipe: .standardJPEG)
        ), as: UTF8.self)
        #expect(!text.contains("onSameName") && !text.contains("skipped"))
    }

    @Test func aFileThatAppearsLaterIsHandledAsChosen() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("out"), target = out.appendingPathComponent("A-JNL.jpg")
        for (policy, expected) in [(SameNamePolicy.skip, "late"), (.replace, nil), (.rename, "late")] {
            store.exportSameName = policy
            try? files.removeItem(at: out)
            try await TestEngine.$beforeExport.withValue({ try? Data("late".utf8).write(to: target) }) {
                try await library.export([library.asset])
            }
            #expect(store.exportJobs.last?.status == .completed)
            #expect((read(target) == "late") == (expected != nil))
            #expect(store.exportJobs.last?.skipped == (policy == .skip ? true : nil))
            #expect(names(out).count == (policy == .rename ? 2 : 1))
            // A skipped file does not count as an export of this photo.
            #expect(library.state(0) == (policy == .skip ? .never : .current))
        }
    }

    @Test func originalsSurviveAnExportIntoTheirOwnFolder() async throws {
        let library = try await DarkroomLibrary(["A.png", "A.jpg"])
        defer { library.close() }
        let store = library.store, scan = library.photo(1).url, content = read(scan)
        store.exportSameName = .replace
        store.exportRecipe.filenameSuffix = ""
        store.exportDraftAssets = store.allAssets
        store.exportDestinationFolder = library.root
        store.isShowingExportSetup = true
        store.checkExport()
        for _ in 0..<400 where store.exportPreflight == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.exportPreflight?.replaced == 0 && store.exportPreflight?.protected == 2 && store.exportPreflight?.renamed == 2)
        store.enqueueExportDraft()
        #expect(store.exportPreflight == nil)
        try await library.finishExports()
        #expect(read(scan) == content)
        #expect(Set(store.exportJobs.map(\.filename)) == ["A-2.jpg", "A-3.jpg"])
        #expect(store.exportJobs.allSatisfy { $0.status == .completed })
    }

    @Test func aFileThatBecomesAnOriginalWhileItsPhotoRendersStays() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("out"), target = out.appendingPathComponent("A-JNL.jpg")
        try files.createDirectory(at: out, withIntermediateDirectories: true)
        try write("scan", target)
        store.exportSameName = .replace
        try await TestEngine.$beforeExport.withValue({
            if store.allAssets.count == 1 { store.rolls[0].assets.append(FilmAsset(url: target)) }
        }) { try await library.export([library.asset]) }
        #expect(read(target) == "scan" && store.exportJobs.last?.filename == "A-JNL-2.jpg")
    }

    #if !os(Windows) // Permissions are the way to lock a file here.
    @Test func aLockedFileFailsAndCanBeRetried() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("out"), target = out.appendingPathComponent("A-JNL.jpg")
        try files.createDirectory(at: out, withIntermediateDirectories: true)
        try write("old", target)
        try files.setAttributes([.posixPermissions: 0o444], ofItemAtPath: target.path)
        store.exportSameName = .replace
        try await library.export([library.asset])
        let job = try #require(store.exportJobs.last)
        #expect(job.status == .failed && job.failureMessage == ExportReplaceError.readOnly.localizedDescription)
        #expect(read(target) == "old" && names(out) == ["A-JNL.jpg"])
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: target.path)
        store.retryExportJob(job.id)
        try await library.finishExports()
        #expect(store.exportJobs.last?.status == .completed && store.exportJobs.last?.filename == "A-JNL.jpg")
        #expect(read(target) != "old" && names(out) == ["A-JNL.jpg"])
    }
    #endif

    @Test func aRetryDoesNotReplaceTheFileOfALaterJob() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("out"), target = out.appendingPathComponent("A-JNL.jpg")
        store.exportSameName = .replace
        store.isExportQueuePausedForSave = true
        try await library.export([library.asset])
        let first = try #require(store.exportJobs.first)
        store.cancelExportJob(first.id)
        store.isExportQueuePausedForSave = false
        try await library.export([library.asset])
        let newer = try OriginalIdentity(target)
        store.retryExportJob(first.id)
        try await library.finishExports()
        #expect(try OriginalIdentity(target) == newer)
        #expect(names(out) == ["A-JNL-2.jpg", "A-JNL.jpg"])
    }

    @Test func plansFollowTheSameChoice() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.selectExportPlan(try #require(store.exportPlans.plans.last?.id), true)
        try await library.export([library.asset])
        #expect(store.exportJobs.count == 2)
        store.exportSameName = .replace
        try await library.export([library.asset])
        #expect(store.exportJobs.count == 4 && Set(store.exportJobs.map(\.destinationURL)).count == 2)
        #expect(store.exportJobs.allSatisfy { $0.status == .completed })
    }
}
