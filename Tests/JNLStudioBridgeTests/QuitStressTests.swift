import Dispatch
import Foundation
import JNLCore
import JNLRender
import Synchronization
import Testing
@testable import JNLStudio
@testable import JNLStudioBridge

/// A busy suite may spend time in several different stages. Only a stall
/// within one stage trips the watchdog, even if the main actor itself is
/// stuck in synchronize(), writeAndWait() or settle().
private final class QuitWatchdog: Sendable {
    private let stage = Mutex(0)

    init() { mark("opening the library") }

    func mark(_ value: String) {
        let ticket = stage.withLock { $0 += 1; return $0 }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30) { [weak self] in
            guard self?.stage.withLock({ $0 }) == ticket else { return }
            FileHandle.standardError.write(Data("Quit watchdog: \(value)\n".utf8))
            Issue.record("Quit watchdog: \(value)")
        }
    }

    @MainActor func until(_ value: String, _ condition: () -> Bool) async throws {
        mark(value)
        let deadline = ContinuousClock.now + .seconds(15)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "Quit watchdog: \(value)")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor func close(_ session: Session) async throws {
        mark("studio.close and terminationPrompt")
        let response = try await session.send("close")
        try #require(response?["result"] as? Bool == true)
        mark("disconnect")
        session.bridge.disconnect()
        mark("synchronize defaults")
        session.platform.defaults.synchronize()
        mark("final flush")
        try #require(session.bridge.store.flushPendingSave())
    }
}

/// Keep an actual ScanCache read or an export to the queue's reserved file
/// in progress until both close and the final flush have returned.
private final class QuitGate: Sendable {
    private let arrived = Mutex(false)
    private let resume = DispatchSemaphore(value: 0)
    var entered: Bool { arrived.withLock { $0 } }

    func hold() throws {
        arrived.withLock { $0 = true }
        try #require(resume.wait(timeout: .now() + 40) == .success, "Quit gate never released")
    }

    func open() { resume.signal() }
}

private struct QuitCodec: ScanHeaderReader, ScanExporter {
    var preview: QuitGate?
    var arrival: QuitGate?
    var encoder: QuitGate?

    func metadata(for url: URL) throws -> ImageMetadata {
        if url.lastPathComponent == "incoming.png" { try arrival?.hold() }
        return .init(pixelWidth: 96, pixelHeight: 64)
    }

    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        // The original request has its own edge, distinct from the workspace
        // preview and its companion thumbnail.
        if maxDimension == 337, let preview {
            try preview.hold()
            #expect(Task.isCancelled)
        }
        let image = try LinearImage(width: 96, height: 64, pixels: Array(repeating: SIMD4(0.4, 0.2, 0.1, 1), count: 6144))
        return DecodedScan(image, metadata: .init(pixelWidth: 96, pixelHeight: 64))
    }

    func export(_ request: RenderRequest, to file: URL, recipe: ExportRecipe,
                metadata: ExportMetadata?, sourceURL: URL) throws -> Bool {
        if let encoder {
            try Data([7, 8]).write(to: file)
            try encoder.hold()
            throw CancellationError()
        }
        try Data([7, 8, 9]).write(to: file)
        return true
    }
}

@MainActor
private func connect(_ session: Session, _ codec: QuitCodec) {
    session.bridge = StudioBridge(platform: session.platform, version: "1.2.3.42",
        makeEngine: { PortableEngine(decoder: codec, encoder: codec) },
        post: { [weak session] data in
            do {
                let message = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                session?.messages.append(message)
            } catch { Issue.record(error) }
        },
        pixels: { [weak session] request, _ in session?.frames.append(request.revision) })
}

/// Windows disables updates in isolated runs. Exercise the shared controller
/// with a partial download and no network, installer, or valid archive.
@MainActor
private final class QuitDownload: StudioUpdateHost {
    let partial: URL
    let transfer = AsyncStream<Void>.makeStream()
    let needsPassword = false
    let canUpdate = true
    var downloading = false

    init(root: URL) { partial = root.appendingPathComponent("partial") }

    struct Verifier: UpdateSignatureVerifying {
        func verify(signature: String, data: Data) -> Bool { Issue.record("incomplete archive"); return false }
    }

    func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        (try JSONEncoder().encode(UpdateManifest(version: "2.0", build: 43, minimumSystemVersion: "1.0",
                                                 archive: "test.zip", length: 3, signature: "")), 200)
    }

    func download(_ url: URL, length: Int64, timeout: TimeInterval,
                  progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        try Data([1]).write(to: partial)
        progress(1)
        downloading = true
        for await _ in transfer.stream {}
        downloading = false
        throw CancellationError()
    }

    nonisolated func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate {
        Issue.record("stage"); throw CancellationError()
    }
    func clearSwap() {}
    func readiness(of update: StagedUpdate) -> UpdateReadiness { Issue.record("ready"); return .damaged }
    func install(_ update: StagedUpdate, elevated: Bool) throws { Issue.record("install") }
    func relaunch() throws { Issue.record("relaunch") }
    func showFailure(_ error: Error) { Issue.record(error) }
    func showUpToDate(version: String) { Issue.record("current") }
    func showMoveToApplications() { Issue.record("move") }
    func showReadyWhileBusy(_ update: StagedUpdate) { Issue.record("busy") }
    func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool { Issue.record("restart"); return false }
}

@Suite(.serialized, .timeLimit(.minutes(1))) @MainActor
struct QuitStressTests {
    @Test func quitDrainsWriterGenerationsWithoutWaitingForMainActorCompletions() async throws {
        let watch = QuitWatchdog()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("library.json")
        let writer = LibraryWriter(url: file, journalThreshold: 0, snapshotDelay: .seconds(3600))
        var rolls = (1...8).map { FilmRoll(name: "Roll \($0)") }
        var replies = 0
        // No suspension until after settle: the actor which receives save
        // completions is also the actor synchronously flushing the writer.
        for generation in 1...16 {
            rolls[0].name = "Edit \(generation)"
            writer.submit(.init(generation: UInt64(generation), rolls: rolls, allowsBackup: false)) { result in
                if case let .failure(error) = result { Issue.record(error) }
                replies += 1
            }
        }
        watch.mark("wait for queued snapshots and fold journal")
        try writer.settle().get()
        #expect(replies == 0)
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: file))
        #expect(saved == rolls)
        #expect(!FileManager.default.fileExists(atPath: LibraryJournal.location(for: file).path))
        try await watch.until("writer completions on main actor") { replies == 16 }
    }

    @Test func partialUpdateDoesNotBlockQuitOrInstall() async throws {
        let watch = QuitWatchdog(), session = try Session()
        let host = QuitDownload(root: session.root)
        defer { host.transfer.continuation.finish(); session.cleanup() }
        let controller = UpdateController(host: host, verifier: QuitDownload.Verifier(),
            feedURL: URL(string: "https://updates.invalid/update.json")!,
            updatesDirectory: session.root.appendingPathComponent("updates"), currentVersion: "1.2.3", currentBuild: 42)
        session.updater = controller
        let photo = try await session.load()
        let check = Task { try await session.send("command", ["type": "checkUpdates"]) == nil }
        try await watch.until("offline download in progress") { host.downloading && controller.shownProgress?.received == 1 }
        session.bridge.store.toggleFavorite(photo)
        try await watch.close(session)
        #expect(host.downloading && controller.readyUpdate == nil)
        #expect(try Data(contentsOf: host.partial) == Data([1]))
        let rolls = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: session.platform.storage.library))
        #expect(rolls.first?.assets.first?.isFavorite == true)
        let count = session.messages.count
        watch.mark("unwind disconnected update check")
        host.transfer.continuation.finish()
        #expect(try await check.value)
        #expect(!host.downloading && !controller.isChecking && controller.readyUpdate == nil)
        #expect(session.messages.count == count)
    }

    @Test func runningExportReopensWithAnExclusiveWriterAndOneCompleteOutput() async throws {
        let watch = QuitWatchdog(), gate = QuitGate()
        var active: Session? = try Session()
        let root = try #require(active?.root)
        let defaults = try #require(active?.platform.defaults)
        defer {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
        let folder = root.appendingPathComponent("exports", isDirectory: true)
        weak var oldWriter: LibraryWriter?
        let job: ExportJob, partial: URL
        do {
            let session = try #require(active)
            defer { gate.open(); session.bridge.disconnect() }
            connect(session, QuitCodec(encoder: gate))
            let id = try await session.load()
            let store = session.bridge.store
            oldWriter = store.libraryWriter
            store.exportAuthor = "Quit test"
            store.enqueueExports([try #require(store.selectedAsset)], recipe: .standardJPEG, folder: folder)
            try await watch.until("inside the export encoder") { gate.entered }
            let task = try #require(store.exportQueueTask)
            store.toggleFavorite(id)
            try await watch.close(session)
            let queue = store.storage.exportQueue
            let bytes = try Data(contentsOf: queue)
            job = try #require(JSONDecoder().decode(ExportQueueDocument.self, from: bytes).jobs.first)
            try #require(job.status == .running && job.asset.id == id)
            #expect(!FileManager.default.fileExists(atPath: job.destinationURL.path))
            partial = try #require(FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
            let staged = try Data(contentsOf: partial)
            #expect(staged == Data([7, 8]))
            #expect(!LibraryWriter(url: store.storage.library).canWrite())

            // Preserve exactly the queue and partial file at process exit.
            // A Swift test must unwind the encoder and its staging claim first.
            watch.mark("unwind interrupted export")
            gate.open()
            await task.value
            try bytes.write(to: queue)
            try staged.write(to: partial)
        }
        active = nil
        try await watch.until("release first library lock") { oldWriter == nil }
        let platform = WebPlatform(environment: [:], root: root, defaults: defaults,
            choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        let reopened = LibraryStore(platform: platform) { PortableEngine(decoder: QuitCodec(), encoder: QuitCodec()) }
        watch.mark("reopen and resume export")
        await reopened.startup?.value
        await reopened.exportQueueTask?.value
        #expect(reopened.libraryWriter.canWrite() && reopened.exportAuthor == "Quit test")
        #expect(reopened.asset(id: job.asset.id)?.isFavorite == true)
        try #require(reopened.flushPendingSave())
        let saved = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: reopened.storage.exportQueue))
        #expect(saved.jobs.map(\.id) == [job.id] && saved.jobs.first?.status == .completed)
        // A fresh per-attempt file could still be in use by a different
        // process. Recovery keeps it separate and ages it out after a day.
        #expect(try Data(contentsOf: partial) == Data([7, 8]))
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(names) == [job.filename, partial.lastPathComponent])
        let modified = try #require(partial.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        ExportFile.removeStaleFiles(for: saved.jobs, now: modified.addingTimeInterval(25 * 3600))
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [job.filename])
        #expect(try Data(contentsOf: job.destinationURL) == Data([7, 8, 9]))
    }

    @Test func quitDuringTetherMetadataKeepsReceivedPhotosAndTheIncomingSource() async throws {
        let watch = QuitWatchdog(), gate = QuitGate(), session = try Session()
        defer { gate.open(); session.bridge.store.stopTether(); session.cleanup() }
        connect(session, QuitCodec(arrival: gate))
        try await session.send("state")
        let store = session.bridge.store
        let folder = session.root.appendingPathComponent("capture", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        store.tetherSettings.followsNewest = false
        store.tetherInterval = .seconds(3600) // drive the real watcher with explicit listings below
        store.beginTether()
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.includesExisting = true
        let watcher = try #require(store.startTether())
        let id = try #require(store.tether?.id)
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let files = try ["received.png", "incoming.png"].map { name in
            let url = folder.appendingPathComponent(name)
            try Data([5]).write(to: url)
            return WatchedFile(url: url, size: 1, modified: now)
        }
        await store.pollTether([files[0]], at: now, for: id)
        await store.pollTether([files[0]], at: now + 1, for: id)
        try #require(store.tether?.received == 1)
        await store.pollTether(files, at: now + 2, for: id)
        let receiving = Task { await store.pollTether(files, at: now + 3, for: id) }
        try await watch.until("reading incoming tether metadata") { gate.entered }
        try #require(store.tether?.status == .receiving)
        try await watch.close(session)
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: store.storage.library))
        #expect(saved.flatMap(\.assets).map(\.filename) == ["received.png"])
        #expect(try Data(contentsOf: files[1].url) == Data([5]))
        // A reconnect reuses the store. A completion from a stopped watch
        // cannot add the incoming file to the closed session.
        store.stopTether()
        gate.open()
        await receiving.value
        await watcher.value
        #expect(store.tether == nil && store.allAssets.count == 1)
    }

    @Test func disconnectCancelsAPixelCallDuringDecodeAndKeepsTheLastEdit() async throws {
        let watch = QuitWatchdog(), gate = QuitGate(), session = try Session()
        defer { gate.open(); session.cleanup() }
        let codec = QuitCodec(preview: gate)
        connect(session, codec)
        let photo = try await session.load(), request = UUID()
        let store = session.bridge.store
        try await session.send("preview", ["purpose": "original", "assetID": photo.uuidString,
                                          "revision": 1, "original": true, "maxDimension": 337], id: request)
        try await watch.until("inside the decoder") { gate.entered }

        store.setRating(5)
        store.exportRecipe = .archivalTIFF
        try #require(store.pendingSaveTask != nil && store.exportRecipeSaveTask != nil)
        try await watch.close(session)
        #expect(store.pendingSaveTask == nil && store.exportRecipeSaveTask == nil)
        let rolls = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: store.storage.library))
        let queue = try JSONDecoder().decode(ExportQueueDocument.self, from: Data(contentsOf: store.storage.exportQueue))
        #expect(rolls.first?.assets.first?.rating == 5)
        #expect(queue.lastRecipe == ExportRecipe.archivalTIFF.normalizedDraft)

        // Let the old frame unwind after reconnecting with the same purpose
        // and revision. Only the new connection may receive pixels or a reply.
        try await session.send("state")
        let next = UUID()
        try await session.send("preview", ["purpose": "original", "assetID": photo.uuidString,
                                          "revision": 1, "original": true, "maxDimension": 339], id: next)
        gate.open()
        try await watch.until("new frame after disconnect") {
            session.messages.contains { $0["id"] as? String == next.uuidString && $0["ok"] as? Bool == true }
        }
        #expect(session.frames == [1])
        #expect(!session.messages.contains { $0["id"] as? String == request.uuidString })
    }

    @Test func failedFlushCanBeVetoedOrInterruptedAndRetried() async throws {
        let watch = QuitWatchdog(), session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store
        try #require(store.flushPendingSave())
        let file = store.storage.library, original = file.appendingPathExtension("original")
        try FileManager.default.moveItem(at: file, to: original)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.setRating(3)
        for interrupted in [false, true] {
            let id = UUID()
            let start = session.messages.count
            let closing = Task { try await session.send("close", id: id)?["result"] as? Bool }
            func prompt() -> [String: Any]? {
                session.messages.dropFirst(start).first { $0["event"] as? String == "studio.prompt" }?["payload"] as? [String: Any]
            }
            try await watch.until("unsaved changes prompt") { prompt() != nil }
            let payload = try #require(prompt())
            let question = try JSONDecoder().decode(Prompt.self, from: JSONSerialization.data(withJSONObject: payload))
            #expect(question.title.first?.key == "studio.quitFailed")
            let token = question.id.uuidString
            #expect(store.hasUnwrittenLibraryChanges)
            watch.mark("resolve quit prompt")
            if interrupted {
                session.bridge.disconnect()
                #expect(try await closing.value == nil)
                #expect(!session.messages.contains { $0["id"] as? String == id.uuidString })
                try await session.send("state")
            } else {
                try await session.send("respond", ["id": token])
                #expect(try await closing.value == false)
            }
            #expect(try await session.send("respond", ["id": token, "text": ""])?["ok"] as? Bool == false)
            #expect(store.selectedAsset?.rating == 3 && store.hasUnwrittenLibraryChanges)
        }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.moveItem(at: original, to: file)
        store.toggleFavorite(try #require(store.selectedAssetID))
        try await watch.close(session)
        let photo = try #require(JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: file)).first?.assets.first)
        #expect(photo.rating == 3 && photo.isFavorite)
    }
}
