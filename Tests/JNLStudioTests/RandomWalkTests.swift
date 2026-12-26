import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// Random commands and sliders in a random order. Nothing here knows what a
/// command does: whatever it is, undo takes it back exactly, redo brings it
/// again, a saved library reads back the same, and locked, trashed and
/// unselected photos stay as they are. New commands and controls are covered
/// as soon as they are in the lists.
/// `scripts/random-walk.sh` runs many more of them than the normal tests.
@Suite(.serialized)
@MainActor
struct RandomWalkTests {
    /// What belongs to the user, photo by photo and roll by roll, without
    /// what the app measures again by itself.
    private struct State: Equatable {
        var photos: [String: NSDictionary] = [:]
        var rolls: [NSDictionary] = []
        var albums = NSArray()

        @MainActor init(_ store: LibraryStore) throws { try self.init(rolls: store.rolls, albums: store.photoAlbums) }

        init(rolls source: [FilmRoll], albums: [PhotoAlbum]) throws {
            func object(_ value: some Encodable) throws -> Any {
                try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
            }
            self.albums = try object(albums) as? NSArray ?? []
            for case var roll as [String: Any] in try object(source) as? [Any] ?? [] {
                let assets = roll["assets"] as? [[String: Any]] ?? []
                roll["assets"] = assets.compactMap { $0["id"] as? String }
                rolls.append(roll as NSDictionary)
                for var asset in assets {
                    for key in ["filmAnalysis", "originalFileInfo", "rawSourceOrientation", "rawEXIFOrientation"] { asset[key] = nil }
                    if let id = asset["id"] as? String { photos[id] = asset as NSDictionary }
                }
            }
        }

        /// The first differences in words, for a failure one can read.
        func difference(to other: State) -> String {
            var lines: [String] = []
            for id in Set(photos.keys).union(other.photos.keys).sorted() where photos[id] != other.photos[id] {
                guard let a = photos[id], let b = other.photos[id] else {
                    lines.append("photo \(id.prefix(4)) \(photos[id] == nil ? "appeared" : "is gone")")
                    continue
                }
                lines.append("photo \(id.prefix(4)): \(Self.fields(a, b))")
            }
            if rolls.count != other.rolls.count { lines.append("\(rolls.count) rolls became \(other.rolls.count)") }
            for (a, b) in zip(rolls, other.rolls) where a != b { lines.append("roll: \(Self.fields(a, b))") }
            if albums != other.albums { lines.append("albums: \(albums) and \(other.albums)") }
            return lines.prefix(4).joined(separator: "; ")
        }

        static func fields(_ a: NSDictionary, _ b: NSDictionary) -> String {
            let keys = Set(a.allKeys.compactMap { $0 as? String }).union(b.allKeys.compactMap { $0 as? String })
            return keys.sorted().compactMap { key -> String? in
                let x = a[key] as? NSObject, y = b[key] as? NSObject
                guard x != y else { return nil }
                if let x = x as? NSDictionary, let y = y as? NSDictionary { return "\(key){\(fields(x, y))}" }
                return "\(key) \(short(x)) → \(short(y))"
            }.joined(separator: ", ")
        }

        private static func short(_ value: NSObject?) -> String {
            value.map { String(String(describing: $0).filter { !$0.isNewline }.prefix(60)) } ?? "nothing"
        }
    }

    private struct Random {
        var state: UInt64
        mutating func next(_ bound: Int) -> Int {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return Int((z ^ (z >> 31)) % UInt64(max(1, bound)))
        }
    }

    /// One step, written so that it means the same in a shortened walk.
    private enum Step: CustomStringConvertible {
        case select(Int, also: Int?)
        case command(StudioCommand)
        case control(AdjustmentControlSpec, Double)
        case words(Int)
        case undo, redo, reopen

        var description: String {
            switch self {
            case let .select(index, also): "select \(index)\(also.map { "+\($0)" } ?? "")"
            case let .command(command): "\(command)"
            case let .control(spec, value): "\(spec.id)=\(value)"
            case let .words(number): "words \(number)"
            case .undo: "undo"
            case .redo: "redo"
            case .reopen: "reopen"
            }
        }
    }

    private struct Failure: Error { let step: Int, text: String }

    /// These leave the library for good or belong to another program.
    private static let isLeftOut: Set<StudioCommand> = [.undo, .redo, .restoreArchive, .recoverLibrary]

    private static func walk(_ seed: Int, steps: Int, commands: [[StudioCommand]], controls: [AdjustmentControlSpec]) -> [Step] {
        var random = Random(state: UInt64(seed) &* 0x4A4E4C)
        return (0..<steps).map { _ in
            switch random.next(20) {
            case 0..<4: .select(random.next(6), also: random.next(2) == 0 ? random.next(6) : nil)
            case 4..<13: .command(one(of: commands[random.next(commands.count)], random.next(1000)))
            case 13..<16: turned(controls[random.next(controls.count)], random.next(9))
            case 16: .words(random.next(3))
            case 17, 18: .undo
            default: random.next(3) == 0 ? .reopen : .redo
            }
        }
    }

    private static func one(of variants: [StudioCommand], _ number: Int) -> StudioCommand { variants[number % variants.count] }

    private static func turned(_ spec: AdjustmentControlSpec, _ eighths: Int) -> Step {
        let range = spec.sliderRange
        return .control(spec, range.lowerBound + (range.upperBound - range.lowerBound) * Double(eighths) / 8)
    }

    /// Some commands go on in a task of their own, a new album for example.
    private func settle(_ store: LibraryStore) async throws {
        for _ in 0..<30 { await Task.yield() }
        for _ in 0..<2000 where store.isBatchRunning || !store.pendingHealSpots.isEmpty || store.isImporting {
            try await Task.sleep(for: .milliseconds(2))
        }
        await store.levelTask?.value
        await store.frameSearchTask?.value
        await store.awaitPreview()
    }

    /// Closes what a command has opened, the way Escape does.
    private func leave(_ store: LibraryStore) {
        store.finishSpatialEditing(silent: true)
        if store.match != nil { store.endMatch() }
        store.endLevel()
        store.endWhiteSource()
        store.endFixedDust()
        store.discardFade()
        store.endDensitometer()
        if store.lightbox != nil { store.closeLightbox() }
        store.clearLibraryFilter()
    }

    private func run(_ steps: [Step]) async throws {
        let library = try await DarkroomLibrary((1...5).map { "R\($0).png" }) { assets in
            for index in assets.indices {
                assets[index].isConverted = index != 3
                assets[index].filmAnalysis = .fallback
            }
            assets[4].isLocked = true
        }
        defer { library.close() }
        let store = library.store
        try await settle(store)
        var past: [State] = [], future: [State] = []
        var state = try State(store)

        for (number, step) in steps.enumerated() {
            func check(_ holds: Bool, _ text: @autoclosure () -> String) throws {
                if !holds { throw Failure(step: number, text: text()) }
            }
            store.lastUndoCoalescingKey = nil
            library.platform.answers = ["x\(number)", "y"]
            let position = store.editPosition, before = state
            let selection = store.effectiveSelectionIDs.union(store.selectedAssetID.map { [$0] } ?? [])
            switch step {
            case let .select(index, also):
                if store.filteredAssets.isEmpty, let roll = store.activeRolls.first { await store.selectRoll(roll.id) }
                let photos = store.filteredAssets
                guard !photos.isEmpty else { continue }
                await store.selectAsset(photos[index % photos.count].id)
                if let also { await store.selectAsset(photos[also % photos.count].id, mode: .range) }
            case let .command(command): store.perform(command)
            case let .control(spec, value): spec.set(value, in: store)
            case let .words(kind):
                store.setWords(title: kind == 0 ? "t\(number)" : nil, caption: kind == 1 ? "c\(number)" : nil,
                               keywords: kind == 2 ? ["k\(number)"] : nil, for: selection)
            case .undo:
                try await settle(store)
                guard store.undoManager?.canUndo == true, store.testStrip == nil else { continue }
                store.undoManager?.undo()
            case .redo:
                guard store.undoManager?.canRedo == true, store.testStrip == nil else { continue }
                store.undoManager?.redo()
            case .reopen:
                _ = store.flushPendingSave()
                let folder = library.root
                let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: folder.appendingPathComponent("library.json")))
                let read = try State(rolls: saved, albums: store.photoAlbums)
                try check(read == state, "the saved library differs: \(state.difference(to: read))")
                continue
            }
            try await settle(store)
            leave(store)
            try await settle(store)
            state = try State(store)

            switch step {
            case .undo:
                let expected = past.popLast() ?? before
                try check(state == expected, "undo left \(expected.difference(to: state))")
                future.append(before)
            case .redo:
                let expected = future.popLast() ?? before
                try check(state == expected, "redo made \(expected.difference(to: state))")
                past.append(before)
            default:
                let made = store.editPosition - position
                if store.editPosition == 0, position > 0 || state != before {
                    // Emptying the trash cannot be taken back; it starts a new history.
                    past = []; future = []
                } else if made > 0 {
                    // A command of several steps has states in between that only undo shows.
                    try check(made == 1, "\(step) left \(made) steps")
                    past.append(before); future = []
                } else {
                    try check(state == before, "\(step) cannot be taken back: \(before.difference(to: state))")
                }
                for (id, photo) in before.photos {
                    guard let now = state.photos[id] else { continue }
                    if photo["trashedAt"] != nil, now["trashedAt"] != nil {
                        try check(photo == now, "\(step) changed a photo in the trash: \(State.fields(photo, now))")
                    }
                    if photo["isLocked"] != nil, now["isLocked"] != nil {
                        for key in ["adjustments", "isConverted", "isSlide", "isBlackAndWhite"] {
                            try check(photo[key] as? NSObject == now[key] as? NSObject, "\(step) changed a locked photo: \(State.fields(photo, now))")
                        }
                    }
                }
            }
        }
        // All the way back and forth.
        while let expected = past.popLast() {
            store.undoManager?.undo()
            try await settle(store)
            let now = try State(store)
            if now != expected { throw Failure(step: steps.count, text: "undoing everything left \(expected.difference(to: now))") }
            future.append(now)
        }
        for _ in future.indices { store.undoManager?.redo() }
        try await settle(store)
        _ = store.flushPendingSave()
        let end = try State(store), names = ["library", "photo-albums"].map { library.root.appendingPathComponent($0 + ".json") }
        let platform = TestPlatform(environment: [
            "JNL_LIBRARY_PATH": names[0].path, "JNL_PHOTO_ALBUMS_PATH": names[1].path,
            "JNL_PRESETS_PATH": library.root.appendingPathComponent("presets.json").path,
            "JNL_FILM_STRIP_TEMPLATES_PATH": library.root.appendingPathComponent("templates.json").path,
            "JNL_COLOR_LOOKS_PATH": library.root.appendingPathComponent("looks.json").path,
            "JNL_SMART_ALBUMS_PATH": library.root.appendingPathComponent("albums.json").path,
            "JNL_EXPORT_QUEUE_PATH": library.root.appendingPathComponent("queue.json").path,
            "JNL_EXPORT_DESTINATION_PATH": library.root.appendingPathComponent("exports").path,
            "JNL_DEFAULTS_SUITE": "JNLRandomWalk." + UUID().uuidString,
        ])
        let reopened = LibraryStore(platform: platform, makeEngine: { [engine = library.engine] in engine })
        await reopened.startup?.value
        let read = try State(reopened)
        platform.defaults.removePersistentDomain(forName: platform.suite)
        if read != end { throw Failure(step: steps.count, text: "opened again: \(end.difference(to: read))") }
    }

    /// Leaves out steps as long as the walk still fails.
    private func shortened(_ steps: [Step], _ failure: Failure) async -> (steps: [Step], failure: Failure) {
        var best = (steps: Array(steps.prefix(failure.step + 1)), failure: failure)
        var size = best.steps.count / 2, tries = 0
        while size > 0, tries < 150 {
            var start = 0
            while start < best.steps.count, tries < 150 {
                var candidate = best.steps
                candidate.removeSubrange(start..<min(candidate.count, start + size))
                tries += 1
                do { try await run(candidate) } catch let failure as Failure {
                    best = (Array(candidate.prefix(failure.step + 1)), failure)
                    continue
                } catch {}
                start += size
            }
            size /= 2
        }
        return best
    }

    @Test func anyWalkCanBeTakenBackSavedAndRead() async throws {
        let environment = ProcessInfo.processInfo.environment
        let first = environment["JNL_WALK_START"].flatMap(Int.init) ?? 1
        let count = environment["JNL_WALK_COUNT"].flatMap(Int.init) ?? 8
        let steps = environment["JNL_WALK_STEPS"].flatMap(Int.init) ?? 60
        let library = try await DarkroomLibrary()
        // Twenty kinds of film are one command, or nothing else would come up.
        let commands = Dictionary(grouping: library.store.commands.filter { !Self.isLeftOut.contains($0) }) {
            String("\($0)".prefix { $0 != "(" })
        }.sorted { $0.key < $1.key }.map(\.value)
        let controls = library.store.adjustmentControls.filter { $0.range != nil }
        library.close()
        var found = 0
        for seed in first..<(first + count) {
            let walk = Self.walk(seed, steps: steps, commands: commands, controls: controls)
            do { try await run(walk) } catch let failure as Failure {
                let short = await shortened(walk, failure)
                Issue.record("walk \(seed): \(short.failure.text)\n  after \(short.steps.map(\.description).joined(separator: ", "))")
                found += 1
                if found == 5 { return }
            }
        }
    }
}
