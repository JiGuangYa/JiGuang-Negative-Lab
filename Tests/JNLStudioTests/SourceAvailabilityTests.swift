import Dispatch
import Foundation
import JNLCore
import Observation
import Synchronization
import Testing
@testable import JNLStudio

/// Counts every question, says which files are gone and can keep one waiting.
private final class Disk: Sendable {
    struct State {
        var gone: Set<String> = []
        var asked: [String] = []
        var asksOnMain = 0
        var isHung = false
    }
    let state = Mutex(State())
    // The main actor has the main queue everywhere, but on Windows and Linux
    // not always the main thread.
    private nonisolated(unsafe) static let isMain = {
        let key = DispatchSpecificKey<Bool>()
        DispatchQueue.main.setSpecific(key: key, value: true)
        return key
    }()

    var probe: SourceProbe {
        SourceProbe(exists: { self.answer($0) }, identity: { self.answer($0.url) ? PreviewSourceIdentity($0) : nil })
    }

    private func answer(_ url: URL) -> Bool {
        let isMain = DispatchQueue.getSpecific(key: Self.isMain) == true
        state.withLock {
            $0.asked.append(url.lastPathComponent)
            if isMain { $0.asksOnMain += 1 }
        }
        while !isMain, state.withLock({ $0.isHung }) { Thread.sleep(forTimeInterval: 0.002) }
        return state.withLock { state in !url.pathComponents.contains { state.gone.contains($0) } }
    }

    func set(_ change: @Sendable (inout State) -> Void) { state.withLock { change(&$0) } }
    func reset() { set { $0.asked = []; $0.asksOnMain = 0 } }
    var asked: [String] { state.withLock(\.asked) }
    var asksOnMain: Int { state.withLock(\.asksOnMain) }
}

@Suite(.serialized)
@MainActor
struct SourceAvailabilityTests {
    private func changes(_ read: () -> Void, _ work: () async throws -> Void) async rethrows -> Bool {
        let changed = Mutex(false)
        return try await withoutActuallyEscaping(read) { read in
            withObservationTracking(read) { changed.withLock { $0 = true } }
            try await work()
            return changed.withLock(\.self)
        }
    }

    private func check(_ store: LibraryStore) async { store.checkSources(); await finish(store) }
    private func finish(_ store: LibraryStore) async { while let task = store.sourceCheck.task { await task.value } }

    @Test func aLibraryAsksOncePerFolderAndFile() {
        let assets = (0..<12_000).map { FilmAsset(url: URL(fileURLWithPath: "/scans/roll\($0 / 40)/\($0).tif")) }
        let disk = Disk()
        #expect(SourceAnswers(assets, identifying: false, probe: disk.probe).available.count == 12_000)
        #expect(disk.asked.count == 300 + 12_000)
        // A share that has gone costs its folders, not its files.
        disk.reset()
        disk.set { $0.gone = ["scans"] }
        let answers = SourceAnswers(assets, identifying: true, probe: disk.probe)
        #expect(disk.asked.count == 300 && answers.identities.isEmpty && answers.available.values.allSatisfy { !$0 })
        // Copies share the file.
        disk.reset()
        disk.set { $0.gone = [] }
        _ = SourceAnswers([assets[0], assets[0], assets[0]], identifying: false, probe: disk.probe)
        #expect(disk.asked.count == 2)
    }

    @Test func aHungDiskNeitherHoldsUpTheWindowNorPilesUp() async throws {
        let disk = Disk()
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe)
        defer { disk.set { $0.isHung = false }; library.close() }
        let store = library.store
        await finish(store)
        disk.reset()
        disk.set { $0.isHung = true; $0.gone = ["B.png"] }
        for _ in 0..<5 { library.platform.refresh?() }
        while disk.asked.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        // The last answers stay, and nobody asks on the main actor.
        #expect(store.rolls[0].assets.allSatisfy { !store.isSourceMissing($0) } && store.missingOriginalCount == 0)
        await store.selectAsset(store.rolls[0].assets[1].id)
        #expect(disk.asked.count == 1 && disk.asksOnMain == 0)
        disk.set { $0.isHung = false }
        await finish(store)
        // One check, and one more for all that was asked for meanwhile.
        #expect(disk.asked.count == 6 && disk.asksOnMain == 0)
        #expect(store.isSourceMissing(store.rolls[0].assets[1]) && store.missingOriginalCount == 1)
    }

    @Test func aSlowDiskAtLaunchShowsPhotosWithoutABadge() async throws {
        let disk = Disk()
        disk.set { $0.isHung = true; $0.gone = ["B.png"] }
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe)
        defer { disk.set { $0.isHung = false }; library.close() }
        let store = library.store, other = store.rolls[0].assets[1]
        #expect(!store.isSourceMissing(other) && disk.asksOnMain == 0)
        // A command that reads the files looks for itself.
        #expect(store.exportScope(of: store.rolls[0].assets).skipped.offline == [other.id])
        #expect(store.isSourceMissing(other))
        disk.set { $0.isHung = false }
        await finish(store)
        #expect(store.isSourceMissing(other) && !store.isSourceMissing(store.rolls[0].assets[0]))
    }

    @Test func onlyADifferenceIsPublished() async throws {
        let disk = Disk()
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe)
        defer { library.close() }
        let store = library.store, photo = store.rolls[0].assets[1]
        // Its analysis of the first photo changes the library as well.
        await store.startup?.value
        store.thumbnailsOnDemand = true
        await check(store)
        let first = store.thumbnailFingerprint(for: photo), kept = store.thumbnailFingerprint(for: library.asset)
        #expect(first.sourceIdentity != nil)
        let reads = { _ = store.isSourceMissing(photo); _ = store.filteredAssets; _ = store.missingOriginalCount }
        let revision = store.sourceAvailabilityRevision
        #expect(await !changes(reads) { await check(store) })
        #expect(store.sourceAvailabilityRevision == revision)
        // Unplugged and back.
        disk.set { $0.gone = [library.root.lastPathComponent] }
        #expect(await changes(reads) { await check(store) })
        #expect(store.missingOriginalCount == 2 && store.isSourceMissing(photo))
        disk.set { $0.gone = [] }
        #expect(await changes(reads) { await check(store) })
        #expect(store.missingOriginalCount == 0 && store.thumbnailFingerprint(for: photo) == first)
        // Another program saved over one file.
        try Data("another picture".utf8).write(to: photo.url)
        #expect(await changes(reads) { await check(store) })
        #expect(store.thumbnailFingerprint(for: photo) != first && store.thumbnailFingerprint(for: library.asset) == kept)
    }

    @Test func whatACommandMovedIsNewerThanTheRunningCheck() async throws {
        let disk = Disk()
        disk.set { $0.gone = ["B.png"] }
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe)
        defer { disk.set { $0.isHung = false }; library.close() }
        let store = library.store, photo = store.rolls[0].assets[1]
        await finish(store)
        #expect(store.isSourceMissing(photo))
        disk.reset()
        disk.set { $0.isHung = true }
        store.checkSources()
        while disk.asked.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        disk.set { $0.gone = [] }
        store.refreshSourceAvailability(of: [photo])
        #expect(!store.isSourceMissing(photo))
        disk.set { $0.gone = ["B.png"]; $0.isHung = false }
        await finish(store)
        #expect(!store.isSourceMissing(photo))
    }

    @Test func filesMovedDuringTheFirstCheckAreLookedAtAgain() async throws {
        let disk = Disk()
        disk.set { $0.isHung = true }
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe)
        defer { disk.set { $0.isHung = false }; library.close() }
        let store = library.store, photo = store.rolls[0].assets[1]
        disk.set { $0.gone = ["B.png"] }
        #expect(await changes({ _ = store.isSourceMissing(photo) }) { store.refreshSourceAvailability() })
        #expect(store.isSourceMissing(photo))
        disk.set { $0.gone = []; $0.isHung = false }
        await finish(store)
        #expect(store.isSourceMissing(photo))
    }

    @Test func aScreenReaderHearsTheNameAndEverythingTheCellShows() async throws {
        let disk = Disk()
        disk.set { $0.gone = ["B.png"] }
        let library = try await DarkroomLibrary(["A.png", "B.png"], probe: disk.probe) {
            $0[1].isConverted = false
            $0[1].rating = 4
            $0[1].colorLabel = 1
            $0[1].isFavorite = true
            $0[1].copyIndex = 2
        }
        defer { library.close() }
        await finish(library.store)
        let store = library.store
        let phrase = { (key: String, fallback: String) in L10n.catalogueTitle("windows." + key, fallback: fallback) }
        let position = phrase("lightbox.position", "第 %@ 张，共 %@ 张").components(separatedBy: "%@")
        let spoken = store.assetDescription(store.rolls[0].assets[1], index: 1).components(separatedBy: ", ")
        #expect(spoken.first == "B.png" && spoken.last?.contains("2") == true && !position.isEmpty)
        #expect(spoken.contains(phrase("contact.offline", "原片已离线")) && spoken.contains(phrase("contact.negative", "负片")))
        #expect(spoken.contains(phrase("contact.favorite", "收藏")))
        #expect(spoken.contains(phrase("contact.spoken.rating", "%@ 星").replacingOccurrences(of: "%@", with: "4")))
        #expect(spoken.contains(phrase("contact.spoken.copy", "虚拟副本 %@").replacingOccurrences(of: "%@", with: "2")))
        #expect(spoken.count == 8 && !spoken.joined().contains("%@"))
        #expect(store.assetDescription(store.rolls[0].assets[0], index: 0).components(separatedBy: ", ").count == 2)
    }
}

@Test("Preview identity separates RAW decoder revisions")
func previewIdentityIncludesRawDecoderRevision() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-raw-revision-\(UUID().uuidString).nef")
    try Data([0]).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var legacy = FilmAsset(url: url, isConverted: true, filmAnalysis: .fallback)
    var currentAnalysis = FilmAnalysis.fallback
    currentAnalysis.rawDecodeRevision = .extendedHighlights
    var current = legacy
    current.filmAnalysis = currentAnalysis
    let oldIdentity = try #require(PreviewSourceIdentity(legacy))
    let newIdentity = try #require(PreviewSourceIdentity(current))
    #expect(oldIdentity != newIdentity)
}
