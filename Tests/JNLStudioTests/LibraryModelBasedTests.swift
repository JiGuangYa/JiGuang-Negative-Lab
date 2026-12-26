import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// A small, deterministic state projection. Renderer-owned analysis contains
/// timestamps and pending measurements, so it is intentionally outside this
/// model. Every user-owned field that these operations touch remains here.
private struct ModelSnapshot: Codable, Equatable {
    var name: String
    var adjustments: FilmAdjustments
    var isConverted: Bool
    var isSlide: Bool?
    var isBlackAndWhite: Bool?
    var manualAperture: NormalizedRect?
    var manualApertureLevel: ScanLevel?

    init(name: String, adjustments: FilmAdjustments, isConverted: Bool, isSlide: Bool?,
         isBlackAndWhite: Bool?, manualAperture: NormalizedRect?, manualApertureLevel: ScanLevel?) {
        self.name = name
        self.adjustments = adjustments
        self.isConverted = isConverted
        self.isSlide = isSlide
        self.isBlackAndWhite = isBlackAndWhite
        self.manualAperture = manualAperture
        self.manualApertureLevel = manualApertureLevel
    }

    init(_ snapshot: DevelopmentSnapshot) {
        name = snapshot.name
        adjustments = snapshot.adjustments
        isConverted = snapshot.isConverted
        isSlide = snapshot.isSlide
        isBlackAndWhite = snapshot.isBlackAndWhite
        manualAperture = snapshot.manualAperture
        manualApertureLevel = snapshot.manualApertureLevel
    }
}

private struct ModelAsset: Codable, Equatable {
    var id: UUID
    var url: URL
    var filename: String
    var isFavorite: Bool
    var rating: Int
    var colorLabel: Int
    var isConverted: Bool
    var isEdited: Bool
    var isTrashed: Bool
    var sourceCrop: NormalizedRect?
    var sourceAssetID: UUID?
    var sourceFrameIndex: Int?
    var adjustments: FilmAdjustments
    var snapshots: [ModelSnapshot]
    var copyOf: UUID?
    var copyIndex: Int?
    var record: FrameRecord?
    var isSlide: Bool?
    var isBlackAndWhite: Bool?
    var isLocked: Bool

    init(_ asset: FilmAsset) {
        id = asset.id
        url = asset.url
        filename = asset.filename
        isFavorite = asset.isFavorite
        rating = asset.rating
        colorLabel = asset.colorLabel
        isConverted = asset.isConverted
        isEdited = asset.isEdited
        isTrashed = asset.trashedAt != nil
        sourceCrop = asset.sourceCrop
        sourceAssetID = asset.sourceAssetID
        sourceFrameIndex = asset.sourceFrameIndex
        adjustments = asset.adjustments
        snapshots = (asset.snapshots ?? []).map(ModelSnapshot.init)
        copyOf = asset.copyOf
        copyIndex = asset.copyIndex
        record = asset.record
        isSlide = asset.isSlide
        isBlackAndWhite = asset.isBlackAndWhite
        isLocked = asset.isLocked == true
    }

    var familyID: UUID { copyOf ?? id }
}

private struct ModelRoll: Codable, Equatable {
    var id: UUID
    var name: String
    var filmStock: String
    var filmCamera: String?
    var filmLens: String?
    var ratedISO: Int?
    var rollNotes: String?
    var isRemoved: Bool
    var assets: [ModelAsset]

    init(_ roll: FilmRoll) {
        id = roll.id
        name = roll.name
        filmStock = roll.filmStock
        filmCamera = roll.filmCamera
        filmLens = roll.filmLens
        ratedISO = roll.ratedISO
        rollNotes = roll.rollNotes
        isRemoved = roll.removedAt != nil
        assets = roll.assets.map(ModelAsset.init)
    }
}

private struct ModelLibraryState: Codable, Equatable {
    var rolls: [ModelRoll]

    init(_ rolls: [FilmRoll]) { self.rolls = rolls.map(ModelRoll.init) }

    func asset(_ id: UUID) -> ModelAsset? {
        rolls.lazy.flatMap(\.assets).first { $0.id == id }
    }

    func assetIndex(_ id: UUID) -> (roll: Int, asset: Int)? {
        for (rollIndex, roll) in rolls.enumerated() {
            if let assetIndex = roll.assets.firstIndex(where: { $0.id == id }) {
                return (rollIndex, assetIndex)
            }
        }
        return nil
    }

    mutating func updateAsset(_ id: UUID, _ body: (inout ModelAsset) -> Void) {
        guard let place = assetIndex(id) else { return }
        body(&rolls[place.roll].assets[place.asset])
    }

    mutating func updateAssets(_ ids: some Sequence<UUID>, _ body: (inout ModelAsset) -> Void) {
        for id in ids { updateAsset(id, body) }
    }

    mutating func updateRoll(_ id: UUID, _ body: (inout ModelRoll) -> Void) {
        guard let index = rolls.firstIndex(where: { $0.id == id }) else { return }
        body(&rolls[index])
    }

    var allIDs: Set<UUID> { Set(rolls.flatMap { $0.assets.map(\.id) }) }

    func familyIDs(of id: UUID) -> Set<UUID> {
        guard let family = asset(id)?.familyID else { return [] }
        return Set(rolls.flatMap { $0.assets }.filter { $0.familyID == family }.map(\.id))
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(_ seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func int(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(next() % UInt64(upperBound))
    }
}

private enum ModelAction: CustomStringConvertible {
    case noop
    case select(index: Int, toggle: Bool)
    case convert
    case exposure(Int)
    case contrast(Int)
    case copy
    case paste
    case reuse
    case preset
    case virtualCopy
    case lock
    case rating(Int)
    case label(Int)
    case favorite
    case snapshot
    case note
    case frameRecord
    case rollArchive
    case crop
    case dust
    case `import`
    case resetCrop
    case renameRoll
    case removeRoll
    case restoreRoll
    case emptyTrash
    case trash
    case restore
    case undo
    case redo
    case saveReload

    var description: String {
        switch self {
        case .noop: "noop"
        case let .select(index, toggle): "select(\(index), toggle:\(toggle))"
        case .convert: "convert"
        case let .exposure(value): "exposure(\(value))"
        case let .contrast(value): "contrast(\(value))"
        case .copy: "copy"
        case .paste: "paste"
        case .reuse: "reuse"
        case .preset: "preset"
        case .virtualCopy: "virtualCopy"
        case .lock: "lock"
        case let .rating(value): "rating(\(value))"
        case let .label(value): "label(\(value))"
        case .favorite: "favorite"
        case .snapshot: "snapshot"
        case .note: "note"
        case .frameRecord: "frameRecord"
        case .rollArchive: "rollArchive"
        case .crop: "crop"
        case .dust: "dust"
        case .import: "import"
        case .resetCrop: "resetCrop"
        case .renameRoll: "renameRoll"
        case .removeRoll: "removeRoll"
        case .restoreRoll: "restoreRoll"
        case .emptyTrash: "emptyTrash"
        case .trash: "trash"
        case .restore: "restore"
        case .undo: "undo"
        case .redo: "redo"
        case .saveReload: "saveReload"
        }
    }
}

private struct ModelFailure: Error, CustomStringConvertible {
    let seed: UInt64
    let step: Int
    let actions: [ModelAction]
    let detail: String

    var description: String {
        let prefix = actions.map(\.description).joined(separator: ", ")
        return "seed=\(seed) step=\(step) shrunk-prefix=[\(prefix)] \(detail)"
    }
}

private struct ModelClipboard {
    let adjustments: FilmAdjustments
    let sourceWasConverted: Bool
}

@MainActor
private final class ModelSequenceRunner {
    let library: DarkroomLibrary
    let seed: UInt64
    var model: ModelLibraryState
    var clipboard: ModelClipboard?
    var undoBytes: [Data] = []
    var redoBytes: [Data] = []
    var actions: [ModelAction] = []

    init(seed: UInt64) async throws {
        self.seed = seed
        library = try await DarkroomLibrary((1...6).map { "M\($0).png" }) { assets in
            for index in assets.indices { assets[index].isConverted = index < 2 }
        }
        model = ModelLibraryState(library.store.rolls)
    }

    func close() { library.close() }

    private var store: LibraryStore { library.store }

    private var environment: [String: String] {
        let root = library.root
        return [
            "JNL_LIBRARY_PATH": root.appendingPathComponent("library.json").path,
            "JNL_PRESETS_PATH": root.appendingPathComponent("presets.json").path,
            "JNL_FILM_STRIP_TEMPLATES_PATH": root.appendingPathComponent("templates.json").path,
            "JNL_COLOR_LOOKS_PATH": root.appendingPathComponent("looks.json").path,
            "JNL_SMART_ALBUMS_PATH": root.appendingPathComponent("albums.json").path,
            "JNL_EXPORT_QUEUE_PATH": root.appendingPathComponent("queue.json").path,
            "JNL_EXPORT_DESTINATION_PATH": root.appendingPathComponent("exports").path,
            "JNL_DEFAULTS_SUITE": "JNLModelReload.\(UUID().uuidString)",
        ]
    }

    private func settle() async throws {
        // Multi-selection conversion runs as a batch task. Await that task
        // before taking the next model snapshot, otherwise a later mark can
        // race the remaining conversions and look like an out-of-selection
        // mutation. Awaiting the task avoids polling sleeps in the fast gate.
        if let batchTask = store.batchTask { await batchTask.value }
        await store.awaitPreview()
        // awaitPreview waits the render task itself. Avoid the test helper's
        // polling sleeps here so 100 × 40 remains a fast deterministic gate.
        for _ in 0..<8 where store.isRendering { await Task.yield() }
    }

    private func modelBytes(_ state: ModelLibraryState) throws -> Data {
        // This is the persisted user model. FilmAnalysis is a renderer cache
        // and may be regenerated by the preview task immediately after undo.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(state)
    }

    private func byteMismatch(_ expected: Data, _ actual: Data) -> String {
        var index = 0
        for (lhs, rhs) in zip(expected, actual) {
            if lhs != rhs { break }
            index += 1
        }
        if index == min(expected.count, actual.count) { index = min(expected.count, actual.count) }
        let expectedByte = index < expected.count ? String(expected[index]) : "<end>"
        let actualByte = index < actual.count ? String(actual[index]) : "<end>"
        return "offset=\(index) expected=\(expectedByte) actual=\(actualByte) lengths=\(expected.count)/\(actual.count)"
    }

    private func check(_ condition: @autoclosure () -> Bool, _ detail: String, step: Int) throws {
        guard condition() else { throw ModelFailure(seed: seed, step: step, actions: actions, detail: detail) }
    }

    private func changedIDs(from before: ModelLibraryState, to after: ModelLibraryState) -> Set<UUID> {
        var result = Set<UUID>()
        let beforeValues = Dictionary(uniqueKeysWithValues: before.rolls.flatMap(\.assets).map { ($0.id, $0) })
        let afterValues = Dictionary(uniqueKeysWithValues: after.rolls.flatMap(\.assets).map { ($0.id, $0) })
        for id in beforeValues.keys where beforeValues[id] != afterValues[id] { result.insert(id) }
        result.formUnion(afterValues.keys.filter { beforeValues[$0] == nil })
        return result
    }

    private func assetDifference(_ lhs: ModelAsset, _ rhs: ModelAsset) -> String {
        var fields: [String] = []
        if lhs.url != rhs.url { fields.append("url") }
        if lhs.filename != rhs.filename { fields.append("filename") }
        if lhs.isFavorite != rhs.isFavorite { fields.append("favorite") }
        if lhs.rating != rhs.rating { fields.append("rating") }
        if lhs.colorLabel != rhs.colorLabel { fields.append("label") }
        if lhs.isConverted != rhs.isConverted { fields.append("converted") }
        if lhs.isEdited != rhs.isEdited { fields.append("edited") }
        if lhs.isTrashed != rhs.isTrashed { fields.append("trashed") }
        if lhs.sourceCrop != rhs.sourceCrop { fields.append("sourceCrop") }
        if lhs.sourceAssetID != rhs.sourceAssetID { fields.append("sourceAssetID") }
        if lhs.sourceFrameIndex != rhs.sourceFrameIndex { fields.append("sourceFrameIndex") }
        if lhs.adjustments != rhs.adjustments { fields.append("adjustments") }
        if lhs.snapshots != rhs.snapshots { fields.append("snapshots") }
        if lhs.copyOf != rhs.copyOf { fields.append("copyOf") }
        if lhs.copyIndex != rhs.copyIndex { fields.append("copyIndex") }
        if lhs.record != rhs.record { fields.append("record") }
        if lhs.isSlide != rhs.isSlide { fields.append("isSlide") }
        if lhs.isBlackAndWhite != rhs.isBlackAndWhite { fields.append("isBlackAndWhite") }
        if lhs.isLocked != rhs.isLocked { fields.append("locked") }
        return fields.joined(separator: ",")
    }

    private func modelDifference(_ expected: ModelLibraryState, _ actual: ModelLibraryState) -> String {
        for id in expected.allIDs.union(actual.allIDs) {
            if expected.asset(id) != actual.asset(id) {
                guard let lhs = expected.asset(id), let rhs = actual.asset(id) else {
                    return "asset=\(id) expected=\(String(describing: expected.asset(id))) actual=\(String(describing: actual.asset(id)))"
                }
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
                let leftAdjustment = (try? encoder.encode(lhs.adjustments)).map { String(decoding: $0, as: UTF8.self) } ?? "<encode failed>"
                let rightAdjustment = (try? encoder.encode(rhs.adjustments)).map { String(decoding: $0, as: UTF8.self) } ?? "<encode failed>"
                return "asset=\(id) fields=\(assetDifference(lhs, rhs)) expectedLocked=\(lhs.isLocked) actualLocked=\(rhs.isLocked) expectedTrashed=\(lhs.isTrashed) actualTrashed=\(rhs.isTrashed) expectedAdjustments=\(leftAdjustment) actualAdjustments=\(rightAdjustment)"
            }
        }
        if expected.rolls.count != actual.rolls.count { return "roll count (expected.rolls.count)/(actual.rolls.count)" }
        for (lhs, rhs) in zip(expected.rolls, actual.rolls) where lhs != rhs {
            var fields: [String] = []
            if lhs.id != rhs.id { fields.append("id") }
            if lhs.name != rhs.name { fields.append("name") }
            if lhs.filmStock != rhs.filmStock { fields.append("filmStock") }
            if lhs.filmCamera != rhs.filmCamera { fields.append("filmCamera") }
            if lhs.filmLens != rhs.filmLens { fields.append("filmLens") }
            if lhs.ratedISO != rhs.ratedISO { fields.append("ratedISO") }
            if lhs.rollNotes != rhs.rollNotes { fields.append("rollNotes") }
            if lhs.isRemoved != rhs.isRemoved { fields.append("removed") }
            if lhs.assets != rhs.assets { fields.append("assets") }
            return "roll=\(lhs.id) fields=\(fields.joined(separator: ","))"
        }
        return "unknown"
    }

    private func recordMutation(beforeModel: ModelLibraryState, beforePosition: Int,
                                targetIDs: Set<UUID>, step: Int) throws {
        let afterModel = ModelLibraryState(store.rolls)
        let changed = changedIDs(from: beforeModel, to: afterModel)
        // Every ordinary edit is allowed to change only the selected photos,
        // except for a virtual-copy insertion.
        let newIDs = afterModel.allIDs.subtracting(beforeModel.allIDs)
        let outside = changed.subtracting(targetIDs).subtracting(newIDs)
        let actionText = actions.last.map { String(describing: $0) } ?? "?"
        let differences = outside.compactMap { id -> String? in
            guard let before = beforeModel.asset(id), let after = afterModel.asset(id) else { return nil }
            return "\(id): fields=\(assetDifference(before, after))"
        }.joined(separator: "; ")
        try check(outside.isEmpty, "photos outside selection changed: \(outside), targets: \(targetIDs), action: \(actionText), differences: \(differences)", step: step)
        let depthChanged = store.editPosition != beforePosition
        if depthChanged {
            undoBytes.append(try modelBytes(beforeModel))
            redoBytes.removeAll()
        }
    }

    private func setModelExposure(_ value: Double, ids: Set<UUID>, keyPath: WritableKeyPath<FilmAdjustments, Double>) {
        model.updateAssets(ids) { asset in
            guard !asset.isLocked, !asset.isTrashed else { return }
            asset.adjustments[keyPath: keyPath] = value
            asset.isEdited = true
        }
    }

    private func applyClipboard(to ids: Set<UUID>) {
        guard let clipboard else { return }
        for id in ids {
            model.updateAsset(id) { asset in
                guard !asset.isLocked, !asset.isTrashed else { return }
                asset.adjustments = asset.adjustments.pasting(clipboard.adjustments, groups: .standard)
                if clipboard.sourceWasConverted { asset.isConverted = true }
                asset.isEdited = true
            }
        }
    }

    private func updateModelSnapshot(_ id: UUID, name: String) {
        guard let asset = model.asset(id) else { return }
        let snapshot = ModelSnapshot(
            name: name,
            adjustments: asset.adjustments,
            isConverted: asset.isConverted,
            isSlide: asset.isSlide,
            isBlackAndWhite: asset.isBlackAndWhite,
            manualAperture: nil,
            manualApertureLevel: nil
        )
        model.updateAsset(id) { $0.snapshots.append(snapshot) }
    }

    func reloadIntoSecondStore() async throws {
        _ = store.flushPendingSave()
        let reopenedPlatform = TestPlatform(environment: environment)
        let reopened = LibraryStore(platform: reopenedPlatform, makeEngine: { [engine = library.engine] in engine })
        await reopened.startup?.value
        try check(ModelLibraryState(reopened.rolls) == ModelLibraryState(store.rolls),
                  "second store lost user-owned state", step: actions.count)
    }

    func apply(_ action: ModelAction, step: Int) async throws {
        actions.append(action)
        // Collection refreshes can enqueue a preview one turn after the
        // command itself. Let that derived work settle before taking the byte
        // snapshot that an undo oracle will compare.
        let settleTurns = switch action {
        case .undo, .redo, .trash, .restore, .favorite, .label, .rating: 2
        default: 0
        }
        for _ in 0..<settleTurns {
            await Task.yield()
            await store.awaitPreview()
        }
        let beforeModel = model
        let beforePosition = store.editPosition
        let beforeIDs = store.effectiveSelectionIDs
        let primary = store.selectedAssetID.map { Set([$0]) } ?? []
        var operationTargets = beforeIDs.union(primary)

        // Coalescing belongs to a continuous drag. Each generated operation is
        // a separate user action, so make that boundary explicit.
        store.lastUndoCoalescingKey = nil
        store.lastUndoRegistration = .distantPast

        switch action {
        case .noop:
            break
        case let .select(index, toggle):
            let visible = store.filteredAssets
            if !visible.isEmpty {
                let photo = visible[index % visible.count]
                await store.selectAsset(photo.id, mode: toggle ? .toggle : .single)
            }
        case .convert:
            store.convertSelected()
            try await settle()
            let ids = operationTargets
            model.updateAssets(ids) { asset in
                guard !asset.isLocked, !asset.isTrashed, asset.isSlide != true else { return }
                asset.adjustments.negativeConversionMethod = .densityV1
                asset.isConverted = true
                asset.isEdited = true
            }
        case let .exposure(value):
            store.setExposure(Double(value) / 10)
            try await settle()
            setModelExposure(Double(value) / 10, ids: primary, keyPath: \.exposure)
        case let .contrast(value):
            store.setContrast(Double(value) / 10)
            try await settle()
            setModelExposure(Double(value) / 10, ids: primary, keyPath: \.contrast)
        case .copy:
            store.copyAdjustments()
            if store.selectedSection != .trash, let asset = store.selectedAsset {
                clipboard = ModelClipboard(adjustments: asset.adjustments, sourceWasConverted: asset.isConverted)
            }
        case .paste:
            store.pasteAdjustments()
            try await settle()
            if store.selectedSection != .trash { applyClipboard(to: beforeIDs) }
        case .reuse:
            let source = store.lastDevelopedPhoto
            let canReuse = store.canReuseDevelopment
            store.reuseLastDevelopment()
            try await settle()
            guard canReuse, let source else { break }
            var values = source.adjustments
            values.pausedSections = nil
            let targets = beforeIDs.subtracting([source.id])
            model.updateAssets(targets) { asset in
                guard !asset.isLocked, !asset.isTrashed else { return }
                asset.adjustments = asset.adjustments.pasting(values, groups: .standard)
                if source.isConverted { asset.isConverted = true }
                asset.isEdited = true
            }
        case .preset:
            guard store.selectedSection != .trash, let preset = store.builtInDevelopmentPresets.first else { break }
            store.applyDevelopmentPreset(preset.id)
            try await settle()
            model.updateAssets(beforeIDs) { asset in
                guard !asset.isLocked, !asset.isTrashed else { return }
                asset.adjustments = asset.adjustments.applyingPreset(preset.adjustments)
                asset.isConverted = true
                asset.isEdited = true
            }
        case .virtualCopy:
            store.createVirtualCopies()
            try await settle()
            let actual = ModelLibraryState(store.rolls)
            let newIDs = actual.allIDs.subtracting(model.allIDs)
            for id in newIDs {
                guard let created = actual.asset(id), let source = model.asset(created.familyID) else { continue }
                var copy = source
                copy.id = id
                copy.url = created.url
                copy.filename = created.filename
                copy.copyOf = created.copyOf
                copy.copyIndex = created.copyIndex
                if let place = actual.assetIndex(id), let modelPlace = model.assetIndex(created.familyID) {
                    model.rolls[place.roll].assets.insert(copy, at: min(place.asset, model.rolls[modelPlace.roll].assets.count))
                }
            }
        case .lock:
            store.toggleLock()
            let lockable = beforeIDs.filter { model.asset($0)?.isConverted == true && model.asset($0)?.isTrashed == false }
            let alreadyLocked = !lockable.isEmpty && lockable.allSatisfy { model.asset($0)?.isLocked == true }
            model.updateAssets(lockable) { $0.isLocked = !alreadyLocked }
        case let .rating(value):
            store.setRating(value)
            model.updateAssets(beforeIDs) { $0.rating = min(5, max(0, value)) }
        case let .label(value):
            let labels = beforeIDs.compactMap { model.asset($0)?.colorLabel }
            let target = labels.count == beforeIDs.count && Set(labels) == [value] && value != 0 ? 0 : value
            store.setColorLabel(FilmColorLabel(rawValue: value) ?? .none)
            if store.selectedSection != .trash { model.updateAssets(beforeIDs) { $0.colorLabel = target } }
        case .favorite:
            let allFavorite = !beforeIDs.isEmpty && beforeIDs.allSatisfy { model.asset($0)?.isFavorite == true }
            store.toggleFavoriteForSelection()
            if store.selectedSection != .trash { model.updateAssets(beforeIDs) { $0.isFavorite = !allFavorite } }
        case .snapshot:
            guard let id = primary.first, let asset = model.asset(id), !asset.isTrashed else { break }
            let name = "seed-\(step)"
            if store.saveSnapshot(named: name) != nil { updateModelSnapshot(id, name: name) }
        case .note:
            guard let id = primary.first else { break }
            let text = "note-\(step)"
            if store.setRecord(.note, text, for: [id]) {
                let family = model.familyIDs(of: id)
                model.updateAssets(family) {
                    var record = $0.record ?? FrameRecord()
                    record.note = text
                    $0.record = record
                }
            }
        case .frameRecord:
            guard !beforeIDs.isEmpty else { break }
            if store.setRecord(.aperture, "2.8", for: beforeIDs) {
                let families = beforeIDs.flatMap { model.familyIDs(of: $0) }
                model.updateAssets(families) {
                    var record = $0.record ?? FrameRecord()
                    record.aperture = 2.8
                    $0.record = record
                }
            }
        case .rollArchive:
            guard store.selectedSection != .trash, let rollID = store.selectedRollID else { break }
            let camera = "camera-\(step)"
            store.updateRollArchive(for: rollID, filmCamera: camera, filmLens: "lens", ratedISO: 400, rollNotes: "note")
            model.updateRoll(rollID) {
                let archive = FilmRollArchive(filmCamera: camera, filmLens: "lens", ratedISO: 400, rollNotes: "note")
                $0.filmCamera = archive.filmCamera
                $0.filmLens = archive.filmLens
                $0.ratedISO = archive.ratedISO
                $0.rollNotes = archive.rollNotes
            }
        case .crop:
            guard store.selectedSection != .trash else { break }
            let id = primary.first
            store.setCropAspect(.ratio3x2)
            try await settle()
            if let id, let actual = store.asset(withID: id), actual.adjustments.crop != model.asset(id)?.adjustments.crop {
                let crop = actual.adjustments.crop
                model.updateAssets(model.familyIDs(of: id)) {
                    $0.adjustments.crop = crop
                    $0.isEdited = actual.isEdited
                }
            }
        case .dust:
            guard store.selectedSection != .trash else { break }
            let id = primary.first
            store.beginHealSpotEditing()
            if store.spatialEditingMode == .healSpots {
                store.addHealSpot(points: [.init(x: 0.25, y: 0.25), .init(x: 0.26, y: 0.26)])
                let tasks = Array(store.healSourceTasks.values)
                for task in tasks { await task.value }
                store.finishSpatialEditing()
                try await settle()
                if let id, let actual = store.asset(withID: id) {
                    model.updateAssets(model.familyIDs(of: id)) {
                        $0.adjustments.healSpots = actual.adjustments.healSpots
                        $0.isEdited = actual.isEdited
                    }
                }
            }
        case .import:
            guard store.selectedSection != .trash else { break }
            let url = library.root.appendingPathComponent("I-\(step).png")
            try Data("fixture import \(step)".utf8).write(to: url)
            let beforeIDs = model.allIDs
            await store.importURLs([url], into: store.selectedRollID)
            let actual = ModelLibraryState(store.rolls)
            for id in actual.allIDs.subtracting(beforeIDs) {
                guard let asset = actual.asset(id), let place = actual.assetIndex(id) else { continue }
                model.rolls[place.roll].assets.insert(asset, at: min(place.asset, model.rolls[place.roll].assets.count))
            }
        case .resetCrop:
            guard let id = primary.first else { break }
            store.resetCrop()
            if store.selectedSection != .trash { model.updateAssets(model.familyIDs(of: id)) { $0.adjustments.crop = nil } }
        case .renameRoll:
            guard store.selectedSection != .trash, let rollID = store.selectedRollID else { break }
            let name = "renamed-\(step)"
            library.platform.answers = [name]
            store.renameRollWithPrompt(rollID)
            model.updateRoll(rollID) { $0.name = name }
        case .removeRoll:
            guard store.selectedSection != .trash, let rollID = store.selectedRollID,
                  let roll = model.rolls.first(where: { $0.id == rollID }) else { break }
            library.platform.answers = [""]
            operationTargets = Set(roll.assets.map(\.id))
            store.removeRollWithConfirmation(rollID)
            model.updateRoll(rollID) {
                $0.isRemoved = true
                for index in $0.assets.indices { $0.assets[index].isTrashed = true }
            }
        case .restoreRoll:
            if store.selectedSection != .trash {
                await store.selectSection(.trash)
                if let id = model.rolls.first(where: { $0.isRemoved })?.assets.first?.id {
                    await store.selectAsset(id)
                }
            }
            guard let rollID = store.selectedRollID,
                  let roll = model.rolls.first(where: { $0.id == rollID }), roll.isRemoved else { break }
            operationTargets = Set(roll.assets.map(\.id))
            store.restoreRollsOfSelection()
            model.updateRoll(rollID) {
                $0.isRemoved = false
                for index in $0.assets.indices { $0.assets[index].isTrashed = false }
            }
            try await settle()
        case .emptyTrash:
            let trashed = Set(model.rolls.flatMap(\.assets).filter(\.isTrashed).map(\.id))
            guard !trashed.isEmpty else { break }
            operationTargets = trashed
            library.platform.answers = [""]
            store.emptyTrashWithConfirmation()
            model.rolls = model.rolls.compactMap { roll in
                var roll = roll
                roll.assets.removeAll { $0.isTrashed }
                return roll.isRemoved ? nil : roll
            }
            try await settle()
        case .trash:
            store.moveSelectionToTrash()
            model.updateAssets(beforeIDs) { $0.isTrashed = true }
        case .restore:
            if store.selectedSection != .trash {
                await store.selectSection(.trash)
                if let id = model.rolls.flatMap(\.assets).first(where: { $0.isTrashed })?.id {
                    await store.selectAsset(id)
                }
            }
            let ids = store.effectiveSelectionIDs
            operationTargets = ids
            store.restoreSelectionFromTrash()
            model.updateAssets(ids) { $0.isTrashed = false }
            for index in model.rolls.indices where model.rolls[index].assets.contains(where: { ids.contains($0.id) }) {
                model.rolls[index].isRemoved = false
            }
            try await settle()
        case .undo:
            let canUndo = store.undoManager?.canUndo == true
            let expected = undoBytes.popLast()
            let before = try modelBytes(ModelLibraryState(store.rolls))
            store.undoManager?.undo()
            // Undo launches a replacement preview. Cancel it before checking
            // the stored snapshot so derived analysis cannot race this oracle.
            store.invalidatePreviewRendering()
            let after = try modelBytes(ModelLibraryState(store.rolls))
            if canUndo, let expected {
                let detail = after == expected ? "" : " (\(byteMismatch(expected, after)))"
                let history = store.editHistory.map(\.name).joined(separator: "|")
                try check(after == expected, "undo did not restore sorted bytes\(detail); stack=\(undoBytes.count) position=\(store.editPosition) history=\(history)", step: step)
                redoBytes.append(before)
                model = ModelLibraryState(store.rolls)
            }
            try await settle()
            try check(undoBytes.count == store.editPosition,
                      "undo tracker depth mismatch stack=\(undoBytes.count) position=\(store.editPosition)", step: step)
        case .redo:
            let canRedo = store.undoManager?.canRedo == true
            let expected = redoBytes.popLast()
            let before = try modelBytes(ModelLibraryState(store.rolls))
            store.undoManager?.redo()
            store.invalidatePreviewRendering()
            let after = try modelBytes(ModelLibraryState(store.rolls))
            if canRedo, let expected {
                let detail = after == expected ? "" : " (\(byteMismatch(expected, after)))"
                try check(after == expected, "redo did not restore sorted bytes\(detail)", step: step)
                undoBytes.append(before)
                model = ModelLibraryState(store.rolls)
            }
            try await settle()
            try check(undoBytes.count == store.editPosition,
                      "redo tracker depth mismatch stack=\(undoBytes.count) position=\(store.editPosition)", step: step)
        case .saveReload:
            _ = store.flushPendingSave()
            let onDisk = try Data(contentsOf: library.root.appendingPathComponent("library.json"))
            let decoder = JSONDecoder()
            let decoded = try decoder.decode([FilmRoll].self, from: onDisk)
            try check(ModelLibraryState(decoded) == ModelLibraryState(store.rolls), "save lost user-owned state", step: step)
        }

        if case .undo = action {
            return
        }
        if case .redo = action {
            return
        }
        if case .noop = action {
            return
        }
        if case .select = action {
            return
        }
        if case .copy = action {
            return
        }
        let afterModel = ModelLibraryState(store.rolls)
        if case .virtualCopy = action {
            model = afterModel
        }
        let targetIDs: Set<UUID>
        switch action {
        case .rollArchive: targetIDs = []
        case .virtualCopy: targetIDs = []
        case .saveReload: targetIDs = []
        case .copy: targetIDs = []
        case .select: targetIDs = []
        case .note, .frameRecord, .crop, .dust, .resetCrop:
            targetIDs = operationTargets.union(operationTargets.flatMap { model.familyIDs(of: $0) })
        case .noop:
            targetIDs = []
        default: targetIDs = operationTargets
        }
        try recordMutation(beforeModel: beforeModel, beforePosition: beforePosition,
                           targetIDs: targetIDs, step: step)
        let actualModel = ModelLibraryState(store.rolls)
        let selection = store.selectedAssetID.map(String.init(describing:)) ?? "nil"
        let targetSummary = operationTargets.map { String(describing: $0) }.sorted().joined(separator: ",")
        try check(model == actualModel, "model mismatch after \(action): \(modelDifference(model, actualModel)); selected=\(selection) targets=\(targetSummary)", step: step)
        try check(undoBytes.count == store.editPosition,
                  "tracker depth mismatch stack=\(undoBytes.count) position=\(store.editPosition)", step: step)
        if case .saveReload = action {
            // The previous check is the reload oracle. Keep the sequence model
            // in sync with the freshly decoded values for the next operation.
            model = ModelLibraryState(store.rolls)
        }
    }

    func run(_ actions: [ModelAction]) async throws {
        for (step, action) in actions.enumerated() { try await apply(action, step: step) }
        let actualModel = ModelLibraryState(store.rolls)
        try check(model == actualModel, "final model mismatch: \(modelDifference(model, actualModel))", step: actions.count)
    }
}

private func actions(seed: UInt64, count: Int) -> [ModelAction] {
    var random = SplitMix64(seed)
    var result: [ModelAction] = []
    result.reserveCapacity(count)
    for _ in 0..<count {
        switch random.int(100) {
        case 0: result.append(.select(index: random.int(8), toggle: random.int(4) == 0))
        case 1: result.append(.convert)
        case 2: result.append(.exposure(random.int(41) - 20))
        case 3: result.append(.contrast(random.int(41) - 20))
        case 4: result.append(.copy)
        case 5: result.append(.paste)
        case 6: result.append(.virtualCopy)
        case 7: result.append(.lock)
        case 8: result.append(.rating(random.int(6)))
        case 9: result.append(.label(random.int(5)))
        case 10: result.append(.favorite)
        case 11: result.append(.snapshot)
        case 12: result.append(.note)
        case 13: result.append(.frameRecord)
        case 14: result.append(.rollArchive)
        case 15: result.append(.crop)
        case 16: result.append(.dust)
        case 17: result.append(.import)
        case 18: result.append(.resetCrop)
        case 19: result.append(.trash)
        case 20: result.append(.restore)
        case 21: result.append(.undo)
        case 22: result.append(.redo)
        case 23: result.append(.saveReload)
        case 24: result.append(.reuse)
        case 25: result.append(.preset)
        case 26: result.append(.renameRoll)
        case 27: result.append(.removeRoll)
        case 28: result.append(.restoreRoll)
        case 29: result.append(.emptyTrash)
        case 30: result.append(.rating(random.int(6)))
        case 31: result.append(.label(random.int(5)))
        case 32: result.append(.favorite)
        case 33: result.append(.exposure(random.int(41) - 20))
        case 34: result.append(.contrast(random.int(41) - 20))
        case 35: result.append(.copy)
        case 36: result.append(.paste)
        case 37: result.append(.select(index: random.int(8), toggle: true))
        case 38: result.append(.undo)
        case 39: result.append(.redo)
        default: result.append(.noop)
        }
    }
    return result
}

@Suite(.serialized)
@MainActor
struct LibraryModelBasedTests {
    @Test func seededLibrarySequencesPreserveTheModel() async throws {
        let rounds = Int(ProcessInfo.processInfo.environment["JNL_MODEL_ROUNDS"] ?? "100") ?? 100
        let steps = Int(ProcessInfo.processInfo.environment["JNL_MODEL_STEPS"] ?? "40") ?? 40
        let start = Int(ProcessInfo.processInfo.environment["JNL_MODEL_START"] ?? "0") ?? 0
        let seeds = (start..<(start + rounds)).map { index in UInt64(0x4A4E4C00) &+ UInt64(index) &* 0x9E3779B97F4A7C15 }
        let seedSummary: String
        if seeds.count <= 128 {
            seedSummary = seeds.map(String.init).joined(separator: ",")
        } else {
            let first = seeds.prefix(3).map(String.init).joined(separator: ",")
            let last = seeds.suffix(3).map(String.init).joined(separator: ",")
            seedSummary = "first=\(first),...,last=\(last),formula=0x4A4E4C00+i*0x9E3779B97F4A7C15(mod2^64)"
        }
        print("library-model start=\(start) rounds=\(rounds) steps=\(steps) seeds=\(seedSummary)")
        for seed in seeds {
            let sequence = actions(seed: seed, count: steps)
            do {
                let runner = try await ModelSequenceRunner(seed: seed)
                defer { runner.close() }
                try await runner.run(sequence)
            } catch let failure as ModelFailure {
                Issue.record("\(failure)")
                return
            } catch {
                Issue.record("seed=\(seed) unexpected=\(error) sequence=\(sequence.map(\.description).joined(separator: ", "))")
                return
            }
        }
    }

    @Test func savedLibraryReloadsIntoASecondStore() async throws {
        let runner = try await ModelSequenceRunner(seed: 0x52454C4F4144)
        defer { runner.close() }
        try await runner.apply(.exposure(12), step: 0)
        try await runner.apply(.rating(4), step: 1)
        try await runner.reloadIntoSecondStore()
    }

    @Test func trashRejectsPictureEditsAndFrameRecords() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let id = try #require(store.selectedAssetID)
        let before = try #require(store.asset(withID: id))
        store.moveSelectionToTrash()
        await store.selectSection(.trash)
        await store.selectAsset(id)
        store.setExposure(2)
        #expect(store.setRecord(.note, "trash", for: [id]) == false)
        let after = try #require(store.asset(withID: id))
        #expect(after.adjustments == before.adjustments && after.record == before.record)
    }

    @Test func datedArchiveRoundTripRestoresTheModel() async throws {
        let runner = try await ModelSequenceRunner(seed: 0x41524348495645)
        let disk = try temporaryFolder()
        let local = try temporaryFolder()
        defer {
            runner.close()
            try? FileManager.default.removeItem(at: disk)
            try? FileManager.default.removeItem(at: local)
        }
        try await runner.apply(.exposure(8), step: 0)
        _ = runner.library.store.flushPendingSave()
        let owner = UUID()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let snapshot = ArchiveSnapshot(rolls: runner.library.store.rolls)
        let archive = try LibraryArchive(snapshot: snapshot, owner: owner, date: date)
        let saved = try archive.save(in: disk)
        let read = try LibraryArchive(reading: saved)
        let storage = LibraryStorageLocations(environment: [
            "JNL_LIBRARY_PATH": local.appendingPathComponent("library.json").path,
        ])
        try JSONEncoder().encode([FilmRoll(name: "before")]).write(to: storage.library)
        try read.stage(at: storage, allowed: { true })
        try LibraryArchive.install(at: storage, allowed: { true })
        let restored = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: storage.library))
        #expect(ModelLibraryState(restored) == ModelLibraryState(runner.library.store.rolls))
        #expect(read.marker.date == date && read.marker.owner == owner)
    }
}
