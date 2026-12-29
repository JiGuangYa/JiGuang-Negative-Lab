import Foundation
import JNLCore

/// What happens to a photo that arrives from the camera. Remembered.
package struct TetherSettings: Codable, Equatable, Sendable {
    /// Turn the negative into a picture right away.
    package var converts = true
    /// Start from the settings of the photo before it.
    package var carriesSettings = true
    /// Show each photo as it arrives.
    package var followsNewest = true
    /// Look at the film, not at the screen: a sound says the photo is in.
    package var playsSound = true
    /// Absent in earlier settings and when switched off.
    package var autoExport: Bool?
    package var exportPlanID: UUID?
    /// A quick encoding preset if there are no saved plans left.
    package var exportFormat: ExportFileFormat?

    package init() {}

    package var exportChoice: String {
        get { exportPlanID?.uuidString ?? exportFormat?.rawValue ?? "" }
        set {
            exportPlanID = UUID(uuidString: newValue)
            exportFormat = ExportFileFormat(rawValue: newValue)
        }
    }
}

package enum TetherProblem: String, Codable, Sendable {
    case missing, exportFolder
}

package enum TetherStatus: String, Codable, Sendable {
    case waiting, receiving, offline
}

package enum TetherFailure: String, Codable, Sendable {
    case unreadable, flatField
}

/// Where the camera's software saves to and where the photos go.
package struct TetherDraft: Equatable, Sendable {
    package struct Target: Equatable, Sendable {
        package let id: UUID
        package let name: String
    }

    package fileprivate(set) var folder: URL?
    package internal(set) var problem: TetherProblem?
    /// Photos already in the folder that the library does not have.
    package fileprivate(set) var existing = 0
    package var includesExisting = false
    /// The roll that is open.
    package let roll: Target?
    package var usesRoll: Bool
    fileprivate var customName: String?
    /// What the folder held when it was chosen.
    fileprivate var files: [URL] = []

    /// A new roll is called like its folder until it gets another name.
    package var name: String {
        get { customName ?? folder?.lastPathComponent ?? "" }
        set { customName = newValue }
    }

    package var canStart: Bool {
        folder != nil && problem == nil && (usesRoll || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

/// Photos coming in from a folder. Never resumed by itself.
package struct TetherSession: Equatable, Sendable {
    package struct Failure: Equatable, Sendable {
        package let filename: String
        package let reason: TetherFailure
    }

    package let id = UUID()
    let began = Date.now
    package let folder: URL
    package let rollName: String
    var rig: ScanRig?
    /// nil until the first photo makes a new roll.
    package fileprivate(set) var rollID: UUID?
    package fileprivate(set) var received = 0
    package fileprivate(set) var latestID: UUID?
    /// Originals received during this tether session, excluding older roll photos.
    package fileprivate(set) var receivedIDs = Set<UUID>()
    /// Photos that arrived while another one had to stay in view.
    package fileprivate(set) var unseen = 0
    package fileprivate(set) var pending = 0
    package fileprivate(set) var isOffline = false
    package fileprivate(set) var failures: [Failure] = []
    package internal(set) var exports = TetherExports()

    package var status: TetherStatus { isOffline ? .offline : pending > 0 ? .receiving : .waiting }
}

package extension LibraryStore {
    static let tetherDefaultsKey = "JNLTether"
    static let tetherFolderDefaultsKey = "JNLTetherFolder"

    internal static func storedTetherSettings(_ defaults: UserDefaults) -> TetherSettings {
        defaults.data(forKey: tetherDefaultsKey).flatMap { try? JSONDecoder().decode(TetherSettings.self, from: $0) } ?? .init()
    }

    // MARK: Setting up

    /// Opens the panel, with the photos going to `rollID` when it is given.
    func beginTether(into rollID: UUID? = nil) {
        guard tether == nil else { return }
        let roll = activeRoll(rollID ?? selectedRollID).map { TetherDraft.Target(id: $0.id, name: $0.name) }
        tetherDraft = TetherDraft(roll: roll, usesRoll: rollID != nil && roll != nil)
        checkTetherPlan()
        refreshTetherDestination()
        if let path = platform.defaults.string(forKey: Self.tetherFolderDefaultsKey) {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            if FileManager.default.fileExists(atPath: folder.path) { setTetherFolder(folder) }
        }
    }

    func chooseTetherFolder() {
        guard let folder = platform.choose(.watchedFolder(tetherDraft?.folder)).first else { return }
        setTetherFolder(folder)
    }

    @discardableResult
    func setTetherFolder(_ folder: URL) -> Task<Void, Never>? {
        guard tetherDraft != nil else { return nil }
        tetherDraft?.folder = folder
        tetherDraft?.existing = 0
        tetherDraft?.includesExisting = false
        tetherDraft?.files = []
        guard !conflictsWithExports(folder) else {
            // Every export would come back as a new negative.
            tetherDraft?.problem = .exportFolder
            return nil
        }
        tetherDraft?.problem = nil
        refreshTetherDestination()
        let exports = exportDestinationFolder
        return Task { [weak self] in
            let files = await Self.look(in: folder, leavingOut: exports)
            guard let self, tetherDraft?.folder == folder else { return }
            guard let files else {
                tetherDraft?.problem = .missing
                return
            }
            tetherDraft?.files = files.map(\.url)
            let imported = Set(knownTetherFiles.map(\.standardizedFileURL.path))
            // RAW + JPEG pairs count once.
            tetherDraft?.existing = Set(files.filter { !imported.contains($0.path) }.map(\.stem)).count
        }
    }

    func endTetherSetup() { tetherDraft = nil }

    // MARK: Receiving

    @discardableResult
    func startTether() -> Task<Void, Never>? {
        guard tether == nil, let draft = tetherDraft, draft.canStart, let folder = draft.folder else { return nil }
        guard !conflictsWithExports(folder) else { tetherDraft?.problem = .exportFolder; return nil }
        platform.defaults.set(folder.path, forKey: Self.tetherFolderDefaultsKey)
        tetherDraft = nil
        let target = draft.usesRoll ? draft.roll : nil
        var session = TetherSession(
            folder: folder, rollName: target?.name ?? draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        session.rollID = target?.id
        if target == nil { session.rig = scanRigs.current.map(preparedRig) }
        tether = session
        refreshTetherDestination()
        tetherWatch = FolderWatch(known: knownTetherFiles)
        recordEvent(.tethered)
        let id = session.id, takesAll = draft.includesExisting, seen = draft.files
        let task = Task { [weak self] in
            if let target, self?.isShowing(roll: target.id) == false { await self?.selectRoll(target.id) }
            await self?.watchTetherFolder(id, takingAll: takesAll, seen: seen)
        }
        tetherTask = task
        return task
    }

    func stopTether() {
        guard let session = tether else { return }
        exportWaitingArrivals()
        tetherTask?.cancel()
        tetherTask = nil
        tether = nil
        statusNotice = session.received == 0
            ? StudioMessage("studio.tetherStopped", "联机翻拍已结束")
            : StudioMessage("studio.tetherDone", "联机翻拍已结束，共收到 %@ 张", session.received)
    }

    /// Goes to the photo that came in last.
    func showNewestTethered() {
        guard let session = tether, let rollID = session.rollID, let newest = session.latestID,
              asset(withID: newest) != nil else { return }
        tether?.unseen = 0
        Task { [weak self] in await self?.show(newest, in: rollID) }
    }

    /// The roll may have been renamed since.
    var tetherRollName: String {
        rolls.first { $0.id == tether?.rollID }?.name ?? tether?.rollName ?? ""
    }

    private func isShowing(roll id: UUID) -> Bool { selectedSection == .roll && selectedRollID == id }

    private func show(_ photo: UUID, in rollID: UUID) async {
        if isShowing(roll: rollID), filteredAssets.contains(where: { $0.id == photo }) {
            await selectAsset(photo)
        } else {
            await selectRoll(rollID, showing: photo)
        }
    }

    /// A photo that arrives never takes an open tool, a panel or a drag away.
    private func canShowArrival(in session: TetherSession) -> Bool {
        // What was edited before the session began is done with.
        let isAdjusting = lastUndoRegistration > session.began && Date.now.timeIntervalSince(lastUndoRegistration) < 2.5
        return tetherSettings.followsNewest && spatialEditingMode == .none && !isEditingFilmAperture && !isEditingCurve
            && activeDragID == nil && !isAdjusting
            && selectedAssetIDs.count <= 1 && lightbox == nil && !hasOpenPanel
    }

    /// Panels that work on the selection.
    internal var hasOpenPanel: Bool {
        lightCheck != nil || retakes != nil || scanRigPanel != nil || isShowingExportSetup || isShowingSelectivePaste || filmStripSplitDraft != nil || contactSheet != nil || photoPrint != nil || webAlbum != nil
            || level != nil || match != nil || recipe != nil || printMap != nil || frameLog != nil || albumDraft != nil || yearbook != nil || moveDraft != nil || stockDraft != nil || newPhotosDraft != nil || threeLightReview != nil || exposureBracketReview != nil
    }

    /// A former export folder can become a watch after the user moves
    /// the destination. Count neither originals nor finished files as new.
    private var knownTetherFiles: [URL] { allAssets.map(\.url) + knownExports.map(\.url) }

    private nonisolated static func look(in folder: URL, leavingOut exports: URL?) async -> [WatchedFile]? {
        // An invalid destination stops exports, never the watch itself.
        let excluded = exports?.standardizedFileURL.path == folder.standardizedFileURL.path ? nil : exports
        return await Task.detached(priority: .utility) { FolderWatch.files(in: folder, leavingOut: excluded) }.value
    }

    private func watchTetherFolder(_ id: UUID, takingAll: Bool, seen: [URL]) async {
        guard let folder = tether?.folder, let began = tether?.began else { return }
        if !takingAll {
            // A slow drive takes a while to list. What was written since the
            // session began is its first photo, not an old one. The clock of a
            // file is coarse: two seconds on FAT, some milliseconds on Windows.
            let existing = await Self.look(in: folder, leavingOut: exportDestinationFolder) ?? []
            guard !Task.isCancelled, tether?.id == id else { return }
            for url in seen + existing.filter({ $0.modified < began - 2 }).map(\.url) { tetherWatch.finish(url) }
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: tetherInterval)
            let files = await Self.look(in: folder, leavingOut: exportDestinationFolder)
            await pollTether(files, at: .now, for: id)
        }
    }

    /// One directory listing and its clock reading. A disconnect keeps the
    /// watcher and the export ledger of this session intact.
    internal func pollTether(_ files: [WatchedFile]?, at now: Date, for id: UUID) async {
        guard !Task.isCancelled, tether?.id == id else { return }
        if tetherSettings.autoExport == true || tetherDestinationProblem != nil { await pollTetherDestination(id) }
        guard !Task.isCancelled, let session = tether, session.id == id else { return }
        guard let files else {
            if !session.isOffline { tether?.isOffline = true }
            return
        }
        if session.isOffline {
            tether?.isOffline = false
            checkSources()
        }
        let ready = tetherWatch.ready(files, at: now)
        countPending()
        if !ready.isEmpty { await receive(ready, for: id) }
    }

    private func countPending() {
        if tether?.pending != tetherWatch.pending { tether?.pending = tetherWatch.pending }
    }

    private func receive(_ urls: [URL], for id: UUID) async {
        exportWaitingArrivals()
        // A renamed export can still carry the queue's ownership marker.
        // Check only stable incoming files, not every photo on every poll.
        let exported = await Task.detached(priority: .utility) {
            Set(urls.filter { !StudioGeometry.isRAW($0) && ExportFile.isExport($0) })
        }.value
        guard !Task.isCancelled, tether?.id == id else { return }
        for url in exported { tetherWatch.finish(url) }
        let sources = await pipeline.importSources(urls.filter { !exported.contains($0) })
        guard !Task.isCancelled, tether?.id == id else { return }
        var arrivals: [FilmAsset] = []
        for source in sources {
            if source.originalFileInfo != nil {
                arrivals.append(source)
            } else if tetherWatch.refuse(source.url) {
                tether?.failures.append(.init(filename: source.filename, reason: .unreadable))
            }
        }
        guard !Task.isCancelled, tether?.id == id else { return }
        let initialRig = tether?.rollID == nil ? tether?.rig : nil
        var initialProfile: FlatFieldProfile?
        if let initialRig, !arrivals.isEmpty {
            initialProfile = await checkedProfile(initialRig, photos: arrivals) { _, _ in }
        }
        let profile = activeRoll(tether?.rollID)?.flatFieldProfile
        if let profile, profile.isEnabled, !arrivals.isEmpty {
            do {
                try await pipeline.validateFlatFieldProfile(
                    profile, for: Set(arrivals.map(FlatFieldSource.init)), materializationDimension: 96
                )
            } catch {
                for source in arrivals {
                    tetherWatch.finish(source.url)
                    tether?.failures.append(.init(filename: source.filename, reason: .flatField))
                }
                arrivals = []
            }
        }
        guard !Task.isCancelled, let session = tether, session.id == id else { return }
        guard !arrivals.isEmpty else {
            countPending()
            return
        }

        var roll: FilmRoll
        if let rollID = session.rollID {
            guard let target = activeRoll(rollID) else {
                stopTether()
                alert = StudioMessage("studio.tetherRollGone", "接收照片的胶卷已被移除，联机翻拍已结束。照片仍在监视的文件夹里。")
                return
            }
            roll = target
        } else {
            roll = FilmRoll(name: session.rollName, sourceFolder: session.folder, rawOrientationPolicy: initialRig?.policy ?? lastRAWPolicy)
            roll.flatFieldProfile = initialProfile
        }
        let count = roll.assets.count, before = roll.assets
        renderPagesAhead()
        roll.appendImportedSources(arrivals)
        let carry = tetherSettings.carriesSettings ? before : []
        for index in count..<roll.assets.count {
            let kind = roll.assets[index].filmKind
            let hasModel = carry.contains { $0.isDeveloped && $0.trashedAt == nil && $0.filmKind == kind }
            if tetherSettings.converts {
                roll.assets[index].develop(like: carry, policy: roll.resolvedRAWOrientationPolicy)
                if roll.assets[index].isConverted { photosAwaitingRollWhite.insert(roll.assets[index].id) }
            }
            // A carried look wins over the starting preset. A stand's
            // orientation still applies even when auto-conversion is off.
            session.rig?.apply(to: &roll.assets[index], usePreset: tetherSettings.converts && !hasModel)
        }
        // Not an undo step of its own: ⌘Z belongs to what the user did last,
        // and undo keeps photos that arrived since. See `keepingArrivals`.
        if let index = rolls.firstIndex(where: { $0.id == roll.id }) { rolls[index] = roll } else { rolls.append(roll) }
        let ids = roll.assets[count...].map(\.id)
        for source in arrivals { tetherWatch.finish(source.url) }
        for id in ids { tetherArrivals[id] = .now }
        saveLibrary()

        let newest = ids.last!, isFirst = session.received == 0
        tether?.rollID = roll.id
        tether?.received += ids.count
        tether?.receivedIDs.formUnion(ids)
        tether?.latestID = newest
        registerTetherExports(roll.assets[count...], after: session.received)
        countPending()
        let follows = canShowArrival(in: session) && (isFirst || isShowing(roll: roll.id))
            && (!isShowing(roll: roll.id) || filteredAssets.contains { $0.id == newest })
        tether?.unseen = follows ? 0 : session.unseen + ids.count
        if follows { await show(newest, in: roll.id) }
        statusNotice = ids.count == 1
            ? StudioMessage("studio.tetherReceived", "已收到“%@”", arrivals[0].filename)
            : StudioMessage("studio.tetherReceivedCount", "已收到 %@ 张", ids.count)
        if let initialRig {
            statusNotice = statusNotice + rigNotice(initialRig, skipped: initialRig.profile != nil && initialProfile == nil)
        }
        // The analysis of every frame counts for the film base of the roll.
        for photo in ids where !Task.isCancelled && tether?.id == id {
            if photo != selectedAssetID, let asset = asset(withID: photo) { await loadThumbnail(for: asset) }
            // Slides have no negative analysis. Also handles an analysis
            // already supplied by another renderer.
            exportMeasuredArrival(photo, isFinal: photo != selectedAssetID)
        }
    }

    /// `restored` with the photos that came in after it was recorded.
    internal func keepingArrivals(_ restored: [FilmRoll], since date: Date) -> [FilmRoll] {
        guard tetherArrivals.values.contains(where: { $0 > date }) else { return restored }
        let present = Set(restored.flatMap(\.assets).map(\.id))
        var result = restored
        for roll in rolls {
            let arrivals = roll.assets.filter { asset in
                !present.contains(asset.id) && tetherArrivals[asset.id].map { $0 > date } == true
            }
            guard !arrivals.isEmpty else { continue }
            if let index = result.firstIndex(where: { $0.id == roll.id }) {
                result[index].assets += arrivals
                // They are in the library, so their roll is as well.
                if arrivals.contains(where: { $0.trashedAt == nil }) { result[index].removedAt = nil }
            } else {
                var kept = roll
                kept.assets = arrivals
                result.append(kept)
            }
        }
        return result
    }
}

private extension FilmAsset {
    /// Develops a photo like the last one of `roll`.
    mutating func develop(like roll: [FilmAsset], policy: RAWOrientationPolicy) {
        let models = roll.reversed().filter { $0.isDeveloped && $0.filmKind == filmKind && $0.trashedAt == nil }
        if let model = models.first {
            takeLook(adjustments.pasting(model.adjustments, groups: .standard))
            // A strip that lies upside down or back to front does so for the
            // next frame as well. A quarter turn belongs to one picture.
            let turns = models.lazy.map { photo in
                photo.defaultOrientation(for: policy).inverse.followed(by: FrameOrientation(photo.adjustments))
            }
            adjustments.applyOrientation(
                turns.first { $0.quarterTurns % 2 == 0 } ?? FrameOrientation(flipped: turns.first?.isFlipped == true)
            )
        } else {
            adjustments.negativeConversionMethod = .densityV1
        }
        markDeveloped()
        isEdited = isConverted || !models.isEmpty
    }
}
