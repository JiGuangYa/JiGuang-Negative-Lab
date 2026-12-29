import Foundation
import JNLCore
import Testing
@testable import JNLStudio

private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

private func file(_ name: String, size: Int = 100, after seconds: Double = 0) -> WatchedFile {
    WatchedFile(url: URL(fileURLWithPath: "/shots/" + name), size: size, modified: start.addingTimeInterval(seconds))
}

private func names(_ urls: [URL]) -> [String] { urls.map(\.lastPathComponent) }

@Suite struct FolderWatchTests {
    @Test func aFileIsTakenOnceItStopsGrowing() {
        var watch = FolderWatch(known: [file("old.nef").url])
        #expect(watch.ready([file("old.nef"), file("a.nef", size: 0)], at: start).isEmpty)
        #expect(watch.ready([file("old.nef"), file("a.nef", size: 0)], at: start + 1).isEmpty)
        #expect(watch.ready([file("old.nef"), file("a.nef", size: 40)], at: start + 2).isEmpty)
        #expect(watch.ready([file("old.nef"), file("a.nef", size: 90, after: 3)], at: start + 3).isEmpty)
        #expect(watch.pending == 1)
        let taken = watch.ready([file("old.nef"), file("a.nef", size: 90, after: 3)], at: start + 4)
        #expect(names(taken) == ["a.nef"])
        watch.finish(taken[0])
        #expect(watch.pending == 0)
        #expect(watch.ready([file("old.nef"), file("a.nef", size: 90, after: 3)], at: start + 5).isEmpty)
    }

    @Test func photosComeInTheOrderTheyWereShot() {
        var watch = FolderWatch()
        let files = [file("f10.nef", after: 1), file("f2.nef", after: 1), file("f9.nef", after: 0)]
        _ = watch.ready(files, at: start)
        #expect(names(watch.ready(files, at: start + 1)) == ["f9.nef", "f2.nef", "f10.nef"])
    }

    @Test func ofARAWAndItsJPEGOnlyTheRAWIsTaken() {
        var watch = FolderWatch()
        let jpeg = file("a.JPG"), raw = file("A.NEF", size: 900)
        #expect(watch.ready([jpeg], at: start).isEmpty)
        // The RAW is much larger and still being written.
        #expect(watch.ready([jpeg, file("A.NEF", size: 200)], at: start + 1).isEmpty)
        _ = watch.ready([jpeg, raw], at: start + 2)
        let taken = watch.ready([jpeg, raw], at: start + 3)
        #expect(names(taken) == ["A.NEF"])
        watch.finish(taken[0])
        // From now on a JPEG has more time to be followed by its RAW.
        let next = [jpeg, raw, file("b.jpg")]
        _ = watch.ready(next, at: start + 10)
        #expect(watch.ready(next, at: start + 20).isEmpty)
        #expect(names(watch.ready(next, at: start + 26)) == ["b.jpg"])
    }

    @Test func aJPEGOnItsOwnWaitsOnlyBriefly() {
        var watch = FolderWatch()
        #expect(watch.ready([file("a.jpg")], at: start).isEmpty)
        #expect(watch.ready([file("a.jpg")], at: start + 1).isEmpty)
        #expect(names(watch.ready([file("a.jpg")], at: start + 3)) == ["a.jpg"])
    }

    @Test func aLockedFileIsTriedAgainBeforeItIsGivenUp() {
        var watch = FolderWatch()
        let shot = file("a.nef")
        _ = watch.ready([shot], at: start)
        var tries = 0
        for second in 1...30 {
            guard let url = watch.ready([shot], at: start + Double(second)).first else { break }
            tries += 1
            if watch.refuse(url) { break }
        }
        #expect(tries == 10)
        #expect(watch.ready([shot], at: start + 40).isEmpty && watch.pending == 0)
    }

    @Test func subfoldersOfTheDayAreLookedIntoButNotTheExports() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["a.nef", "2026_12_23/b.CR3", "2026_12_23/100/c.jpg", "1/2/3/deep.nef", "exports/d.jpg", "notes.txt", "._a.nef"] {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x".utf8).write(to: url)
        }
        let exports = root.appendingPathComponent("exports", isDirectory: true)
        let found = try #require(FolderWatch.files(in: root, leavingOut: exports))
        #expect(names(found.map(\.url)).sorted() == ["a.nef", "b.CR3", "c.jpg"])
        #expect(found.allSatisfy { $0.size == 1 })
        #expect(FolderWatch.files(in: root, leavingOut: root)?.isEmpty == true)
        #expect(FolderWatch.files(in: root.appendingPathComponent("unplugged")) == nil)
    }
}

@Suite(.serialized) @MainActor
struct TetheringTests {
    private func waitUntil(_ condition: () -> Bool) async throws {
        // By the clock: a busy machine makes every turn of the loop slow.
        let limit = ContinuousClock.now + .seconds(240)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    /// A library with one developed photo, and the folder of the camera.
    private func library() async throws -> (DarkroomLibrary, URL) {
        let library = try await DarkroomLibrary()
        library.store.tetherInterval = .milliseconds(10)
        let folder = library.root.appendingPathComponent("Portra 400", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (library, folder)
    }

    private func shoot(_ name: String, into folder: URL) throws {
        try Data("shot \(name)".utf8).write(to: folder.appendingPathComponent(name))
    }

    /// The camera opens its first file, then fills it once the watch has
    /// actually seen it. An empty file cannot be imported.
    private func beginShot(_ name: String, in folder: URL, store: LibraryStore) async throws {
        try Data().write(to: folder.appendingPathComponent(name))
        try await waitUntil { store.tether?.pending == 1 }
    }

    /// Selecting follows only when nothing was edited just now.
    private func rest(_ store: LibraryStore) { store.lastUndoRegistration = .distantPast }

    private func statistics(_ base: Double, shutter: Double = 1 / 80, iso: Double = 100) -> DensityStatistics {
        let session = DensityScanSession(camera: "Tether camera", exposureTimeSeconds: shutter,
                                         apertureFNumber: 8, isoSpeed: iso)
        return DensityStatistics(
            filmBaseLinear: RGBValue(red: base, green: base, blue: base),
            maximumDensityLinear: RGBValue(red: base * 0.08, green: base * 0.08, blue: base * 0.08),
            apertureSampleCount: 100, filmBaseSampleCount: 100, filmBaseSource: .filmBorder,
            apertureHighlightLinear: RGBValue(red: base * 0.2, green: base * 0.2, blue: base * 0.2),
            scanSession: session)
    }

    private func receive(_ count: Int, in folder: URL, store: LibraryStore) async throws {
        store.beginTether(into: try #require(store.rolls.first?.id))
        await store.setTetherFolder(folder)?.value
        store.startTether()
        try await beginShot("F0.nef", in: folder, store: store)
        for index in 0...count { try shoot("F\(index).nef", into: folder) }
        try await waitUntil { store.tether?.received == count + 1 }
    }

    @Test("Tethered exposure warnings use only this session", arguments: [3, 5, 20])
    func newestBaseChangeWarnsAfterEarlierFrames(_ earlier: Int) async throws {
        let (library, folder) = try await library()
        defer { library.store.stopTether(); library.close() }
        let store = library.store
        try await receive(earlier, in: folder, store: store)
        let ids = try #require(store.tether?.receivedIDs), newest = try #require(store.tether?.latestID)
        for id in ids {
            store.mutateAsset(id) { $0.filmAnalysis = .fallback; $0.filmAnalysis?.densityStatistics = statistics(id == newest ? 0.5 : 1) }
        }
        // A very different photo before the session cannot affect this warning.
        let old = try #require(store.rolls.first?.assets.first { !ids.contains($0.id) })
        store.mutateAsset(old.id) { $0.filmAnalysis = .fallback; $0.filmAnalysis?.densityStatistics = statistics(0.05) }
        #expect(store.tetheredWarnings == [.exposureChanged])

        store.mutateAsset(newest) { $0.filmAnalysis?.densityStatistics = statistics(1) }
        #expect(store.tetheredWarnings.isEmpty)
    }

    @Test("Exposure hint wording follows shutter, ISO and stable capture metadata")
    func exposureHintWording() async throws {
        let (library, _) = try await library()
        defer { library.close() }
        let store = library.store
        let assets = (0..<6).map { FilmAsset(url: library.root.appendingPathComponent("W\($0).png"), isConverted: true, filmAnalysis: .fallback) }
        store.rolls[0].assets = assets
        let modes = ["shutter", "iso", "stable"]
        for mode in modes {
            for index in assets.indices {
                let shutter: Double = mode == "shutter" && index >= 3 ? 1 / 160 : 1 / 80
                let iso: Double = mode == "iso" && index >= 3 ? 200 : 100
                store.mutateAsset(assets[index].id) {
                    $0.filmAnalysis?.densityStatistics = statistics(index < 3 ? 1 : 0.5, shutter: shutter, iso: iso)
                }
            }
            let text = try #require(store.exposureHintMessage(of: store.rolls[0])).text
            if mode == "stable" {
                #expect(text.contains("灯箱预热"))
            } else {
                #expect(text.contains("手动曝光"))
            }
        }
    }

    @Test func staysAwakeUntilTheLastJobEnds() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        library.platform.urls = [folder]
        store.perform(.tether)
        store.chooseTetherFolder()
        try await waitUntil { store.tetherDraft?.canStart == true }
        #expect(store.canRenameFiles)
        store.startTether()
        #expect(!store.canRenameFiles)
        #expect(library.platform.activity == [true])
        store.perform(.webAlbum)
        let job = try #require(store.writeWebAlbum(to: folder))
        store.stopTether()
        #expect(library.platform.activity == [true])
        store.cancelWebAlbum()
        await job.value
        #expect(library.platform.activity == [true, false])

        let failure = try #require(store.writeWebAlbum(to: library.root.appendingPathComponent("A.png/album.html")))
        await failure.value
        #expect(store.alert != nil)
        #expect(library.platform.activity == [true, false, true, false])
    }

    @Test func everyShotJoinsANewRollDevelopedLikeTheOneBefore() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        try shoot("before.nef", into: folder)
        library.platform.urls = [folder]
        store.perform(.tether)
        #expect(store.tetherDraft?.usesRoll == false && store.tetherDraft?.canStart == false)
        store.chooseTetherFolder()
        try await waitUntil { store.tetherDraft?.existing == 1 }
        #expect(store.tetherDraft?.name == "Portra 400" && store.tetherDraft?.canStart == true)
        store.startTether()
        #expect(store.tetherDraft == nil && store.tether?.status == .waiting && store.blocksUpdateRestart)
        // An empty session leaves nothing behind.
        #expect(store.rolls.count == 1)
        try await beginShot("F01.nef", in: folder, store: store)
        try shoot("F01.nef", into: folder)
        try await waitUntil { store.tether?.received == 1 && store.selectedAsset?.filename == "F01.nef" }
        #expect(store.rolls.count == 2 && store.selectedRoll?.name == "Portra 400")
        #expect(store.selectedRoll?.assets.map(\.filename) == ["F01.nef"])
        #expect(store.selectedAsset?.isConverted == true)
        #expect(store.selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1)
        try await library.settle()

        store.updateAdjustment(\.contrast, 0.3, actionName: "对比度")
        store.rotateSelection(clockwise: true)
        store.rotateSelection(clockwise: true)
        store.flipSelectionHorizontally()
        store.setCropAspect(.square)
        store.perform(.finishEditing)
        rest(store)
        try shoot("F02.nef", into: folder)
        try await waitUntil { store.selectedAsset?.filename == "F02.nef" }
        let second = try #require(store.selectedAsset)
        #expect(second.adjustments.contrast == 0.3 && second.adjustments.crop == nil)
        // The strip lies upside down and back to front for every frame.
        #expect(FrameOrientation(second.adjustments) == FrameOrientation(turns: 2, flipped: true))
        #expect(store.tether?.received == 2 && store.tether?.unseen == 0)

        // A portrait picture is turned by itself.
        store.rotateSelection(clockwise: true)
        rest(store)
        try shoot("F03.nef", into: folder)
        try await waitUntil { store.selectedAsset?.filename == "F03.nef" }
        #expect(FrameOrientation(store.selectedAsset!.adjustments) == FrameOrientation(turns: 2, flipped: true))

        let watch = try #require(store.tetherTask)
        store.perform(.tether)
        #expect(store.tether == nil && !store.blocksUpdateRestart)
        #expect(store.statusNotice.parts.first?.key == "studio.tetherDone")
        try shoot("F04.nef", into: folder)
        try #require(watch.isCancelled)
        await watch.value
        #expect(store.selectedRoll?.assets.count == 3)
        #expect(try library.saved().map(\.filename) == ["A.png", "F01.nef", "F02.nef", "F03.nef"])
    }

    @Test func shotsJoinARollOfSlidesAsSlides() async throws {
        let (library, folder) = try await library()
        defer { library.store.stopTether(); library.close() }
        let store = library.store, roll = store.rolls[0].id
        store.perform(.treatAsSlide, source: .roll(roll))
        store.setExposure(0.4)
        library.platform.urls = [folder]
        store.perform(.tether, source: .roll(roll))
        store.chooseTetherFolder()
        try await waitUntil { store.tetherDraft?.canStart == true }
        #expect(store.tetherDraft?.usesRoll == true)
        store.startTether()
        try await beginShot("S01.nef", in: folder, store: store)
        try shoot("S01.nef", into: folder)
        try await waitUntil { store.selectedAsset?.filename == "S01.nef" }
        #expect(store.selectedAsset?.isSlide == true && store.selectedAsset?.isConverted == false)
        #expect(store.selectedAsset?.adjustments.exposure == 0.4)
    }

    @Test func aPhotoTakenWhileTheFolderIsStillBeingReadCounts() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        try shoot("before.nef", into: folder)
        // A camera whose clock is ahead does not make an old photo new.
        let ahead = folder.appendingPathComponent("ahead.nef")
        try shoot("ahead.nef", into: folder)
        try FileManager.default.setAttributes([.modificationDate: Date.now + 3600], ofItemAtPath: ahead.path)
        store.beginTether()
        await store.setTetherFolder(folder)?.value
        #expect(store.tetherDraft?.existing == 2)
        store.startTether()
        // Nothing has looked into the folder yet. A FAT drive rounds the time
        // of the file down by up to two seconds, to before the session.
        try shoot("F01.nef", into: folder)
        let shot = folder.appendingPathComponent("F01.nef")
        try FileManager.default.setAttributes([.modificationDate: Date.now - 1.9], ofItemAtPath: shot.path)
        try await waitUntil { store.tether?.received == 1 }
        // Two unchanged listings would admit any file that was still eligible.
        let id = try #require(store.tether?.id)
        for _ in 0..<2 {
            let files = try #require(FolderWatch.files(in: folder))
            await store.pollTether(files, at: .now, for: id)
        }
        #expect(store.tether?.received == 1 && store.selectedRoll?.assets.map(\.filename) == ["F01.nef"])
        store.stopTether()
        try await library.settle()
    }

    @Test func aPhotoNeverTakesTheCropAwayAndUndoKeepsIt() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store, roll = try #require(store.selectedRollID)
        store.perform(.tether, source: .roll(roll))
        #expect(store.tetherDraft?.usesRoll == true)
        await store.setTetherFolder(folder)?.value
        store.startTether()
        #expect(!store.canPerform(.tether, source: .roll(roll)))
        try await beginShot("F01.nef", in: folder, store: store)

        let exposure = library.asset.adjustments.exposure
        store.setExposure(0.5)
        store.perform(.crop)
        rest(store)
        try shoot("F01.nef", into: folder)
        try await waitUntil { store.tether?.unseen == 1 }
        #expect(store.selectedAsset?.filename == "A.png" && store.spatialEditingMode == .crop)
        #expect(store.rolls.count == 1 && store.selectedRoll?.assets.count == 2)
        store.perform(.finishEditing)

        // ⌘Z takes back the exposure, not the photo that came in since.
        library.undo()
        #expect(store.allAssets[0].adjustments.exposure == exposure)
        #expect(store.allAssets.map(\.filename) == ["A.png", "F01.nef"])
        store.perform(.redo)
        #expect(store.allAssets[0].adjustments.exposure == 0.5 && store.allAssets.count == 2)

        store.showNewestTethered()
        try await waitUntil { store.selectedAsset?.filename == "F01.nef" }
        #expect(store.tether?.unseen == 0)
        store.stopTether()
    }

    @Test func aNewRollSurvivesTheUndoOfAnEarlierEdit() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        let exposure = library.asset.adjustments.exposure
        store.setExposure(0.5)
        store.tetherSettings.converts = false
        store.beginTether()
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.name = "  第 12 卷 "
        store.startTether()
        try await beginShot("F01.nef", in: folder, store: store)
        try shoot("F01.nef", into: folder)
        // An edit from before the session does not hold its first photo back.
        try await waitUntil { store.tether?.received == 1 && store.selectedAsset?.filename == "F01.nef" }
        #expect(store.asset(id: store.tether!.latestID!)?.isConverted == false)
        store.stopTether()
        library.undo()
        #expect(store.rolls.map(\.name) == ["测试", "第 12 卷"])
        #expect(store.allAssets.map(\.filename) == ["A.png", "F01.nef"] && store.allAssets[0].adjustments.exposure == exposure)
        // Kept for the next session.
        #expect(LibraryStore.storedTetherSettings(library.platform.defaults).converts == false)
        store.beginTether()
        #expect(store.tetherDraft?.folder?.standardizedFileURL.path == folder.standardizedFileURL.path)
    }

    @Test func aFolderThatGoesAwayIsWaitedFor() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        try shoot("old.nef", into: folder)
        store.beginTether()
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.includesExisting = true
        store.startTether()
        try await waitUntil { store.tether?.received == 1 }
        let away = library.root.appendingPathComponent("unplugged")
        try FileManager.default.moveItem(at: folder, to: away)
        try await waitUntil { store.tether?.status == .offline }
        try FileManager.default.moveItem(at: away, to: folder)
        try shoot("new.nef", into: folder)
        try await waitUntil { store.tether?.received == 2 }
        #expect(store.tether?.status == .waiting)

        // Removing the roll ends the session instead of filling another one.
        let roll = try #require(store.tether?.rollID)
        library.platform.answers = [""]
        store.perform(.removeRoll, source: .roll(roll))
        #expect(store.activeRolls.count == 1)
        try shoot("last.nef", into: folder)
        try await waitUntil { store.tether == nil }
        #expect(store.alert?.parts.first?.key == "studio.tetherRollGone" && store.activeRolls.count == 1)
    }

    @Test func theExportFolderIsNotWatched() async throws {
        let (library, folder) = try await library()
        defer { library.close() }
        let store = library.store
        store.exportDestinationFolder = folder
        store.beginTether()
        #expect(store.setTetherFolder(folder) == nil)
        #expect(store.tetherDraft?.problem == .exportFolder && store.tetherDraft?.canStart == false)
        await store.setTetherFolder(library.root.appendingPathComponent("nowhere"))?.value
        #expect(store.tetherDraft?.problem == .missing)
        store.startTether()
        #expect(store.tether == nil && store.tetherDraft != nil)
        store.endTetherSetup()
        #expect(store.tetherDraft == nil)
    }
}
