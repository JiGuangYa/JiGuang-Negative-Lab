import Foundation
import JNLCore

/// What the panel knows about one frame.
package enum LevelStatus: String, Codable, Sendable {
    case waiting, tilted, level, unknown
}

/// Frames that are looked over together before they are turned. Never saved.
package struct LevelSession: Equatable, Sendable {
    package struct Frame: Identifiable, Equatable, Sendable {
        package let id: UUID
        /// The turn the photo already has.
        package let current: Double
        fileprivate var readings: LevelReadings?
        /// nil follows the suggestion.
        fileprivate var choice: Bool?
    }

    /// The roll, or the rolls of the selection.
    package let title: String
    /// Photos whose originals are offline.
    package let leftOut: Int
    /// Locked photos, which stay as they are.
    fileprivate let locked: [UUID]
    package fileprivate(set) var reference = LevelReference.automatic
    package fileprivate(set) var frames: [Frame]

    package var pending: Int { frames.count { $0.readings == nil } }

    package func reading(_ frame: Frame) -> LevelReading? { frame.readings?[reference] }

    package func status(_ frame: Frame) -> LevelStatus {
        guard frame.readings != nil else { return .waiting }
        guard let reading = reading(frame) else { return .unknown }
        return abs(reading.degrees - frame.current) < LevelFinder.minimumDegrees ? .level : .tilted
    }

    /// A photo that was straightened by hand is left alone unless it is asked
    /// for.
    package func isIncluded(_ frame: Frame) -> Bool {
        status(frame) == .tilted && (frame.choice ?? (frame.current == 0))
    }

    package var included: [Frame] { frames.filter(isIncluded) }
    package func count(_ status: LevelStatus) -> Int { frames.count { self.status($0) == status } }
}

package extension LibraryStore {
    private func canLevel(_ assets: [FilmAsset]) -> Bool {
        selectedSection != .trash && assets.contains { $0.trashedAt == nil && !isHeld($0.id, framing: true) }
    }

    var canLevelSelection: Bool { canLevel(selectedAssets) && (selectedAssetCount > 1 || previewImage != nil) }
    var canLevelRoll: Bool { rollInView.map { canLevel($0.assets) } == true }

    func canLevel(roll id: UUID) -> Bool {
        rolls.first { $0.id == id }?.assets.contains { $0.trashedAt == nil && !isHeld($0.id, framing: true) } == true
    }

    // MARK: One photo

    /// Turns the photo in view at once; several selected photos are looked
    /// over first.
    @discardableResult
    func levelSelection() -> Task<Void, Never>? {
        guard canLevelSelection, let asset = selectedAsset else { return nil }
        guard selectedAssetCount == 1 else {
            beginLevel(selectedAssets)
            return nil
        }
        guard !isSourceMissing(asset) else {
            statusNotice = StudioMessage("studio.levelOffline", "原片不在线，暂时不能自动扶正")
            return nil
        }
        if spatialEditingMode == .straightenLine { spatialEditingMode = .none }
        statusNotice = StudioMessage("studio.levelLooking", "正在寻找画面中的水平线和竖直线…")
        levelTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            let readings = await levelReadings(of: asset)
            guard !Task.isCancelled, selectedAssetID == asset.id, let now = selectedAsset,
                  now.adjustments.hasSameLevelFraming(as: asset.adjustments) else { return }
            finishLevel(now, readings[.automatic])
        }
        levelTask = task
        return task
    }

    private func finishLevel(_ asset: FilmAsset, _ reading: LevelReading?) {
        guard let reading else {
            statusNotice = StudioMessage("studio.levelUnknown", "没有找到可靠的水平或竖直线，可以画线拉直")
            return
        }
        let current = asset.adjustments.resolvedStraightenDegrees
        guard abs(reading.degrees - current) >= LevelFinder.minimumDegrees else {
            statusNotice = StudioMessage("studio.levelAlready", "照片已经是正的")
            return
        }
        guard !refuseHeld(framing: true) else { return }
        setStraighten(reading.degrees)
        let angle = Self.text(level: (selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0) - current)
        statusNotice = reading.reference == .picture
            ? StudioMessage("studio.levelByPicture", "已按画面中的线条扶正 %@", angle)
            : StudioMessage("studio.levelByFrame", "已按画格边缘扶正 %@", angle)
    }

    static func text(level degrees: Double) -> String {
        let tenths = Int((abs(degrees) * 10).rounded())
        return (tenths == 0 ? "" : degrees < 0 ? "−" : "+") + "\(tenths / 10).\(tenths % 10)°"
    }

    // MARK: Along the film frame

    var canFitFrame: Bool { canDevelopSelection && !isSelectionHeld(framing: true) && selectedAssets.contains(where: \.isConverted) }

    /// Finds the exposed frame on every selected photo, sets it upright and
    /// cuts along it, in one step for undo.
    @discardableResult
    func fitFrame() -> Task<Void, Never>? {
        guard canFitFrame else { return nil }
        // Versions of a photo share its framing.
        var seen = Set<UUID>()
        let photos = selectedAssets.filter {
            $0.isConverted && $0.trashedAt == nil && !isSourceMissing($0) && !isHeld($0.id, framing: true) && seen.insert($0.familyID).inserted
        }
        let locked = selectedAssets.filter { isHeld($0.id, framing: true) }.map(\.id)
        guard !photos.isEmpty else {
            statusNotice = StudioMessage("studio.levelOffline", "原片不在线，暂时不能自动扶正")
            return nil
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        statusNotice = StudioMessage("studio.fitLooking", "正在寻找画格边缘…")
        levelTask?.cancel()
        let task = Task { [weak self] in
            var found = [(photo: FilmAsset, frame: FrameFinder.Result)](), missed = [BatchFailures.Photo]()
            for photo in photos {
                guard let self else { return }
                do {
                    let frame = try await filmFrame(of: photo)
                    guard !Task.isCancelled else { return }
                    if let frame { found.append((photo, frame)) }
                    else { missed.append(.init(photo, StudioMessage("studio.frameUnclear", "没有找到清楚的画格边缘"))) }
                } catch {
                    guard !Task.isCancelled else { return }
                    missed.append(.init(photo, .failure(error)))
                }
            }
            await self?.fit(found, missed: missed, of: photos.count, locked: locked)
        }
        levelTask = task
        return task
    }

    private func filmFrame(of asset: FilmAsset) async throws -> FrameFinder.Result? {
        let flat = location(of: asset.id).flatMap { rolls[$0.roll].flatFieldProfile }
        let scan = try await exportPipeline.scanMap(for: asset, flatFieldProfile: flat, longEdge: ScanMap.longEdge)
        let aspect = Double(scan.width) / Double(scan.height)
        levelAspects[asset.id] = aspect
        var adjustments = asset.adjustments
        adjustments.geometryOrder = .scanFirst
        let keystone = adjustments.scanLevel(aspect: aspect)
        return await Task.detached(priority: .userInitiated) { FrameFinder.find(in: scan, keystone: keystone) }.value
    }

    private func fit(
        _ found: [(photo: FilmAsset, frame: FrameFinder.Result)], missed: [BatchFailures.Photo], of count: Int, locked: [UUID]
    ) async {
        // The photo may have been turned or mirrored while it was looked at.
        let ready = found.filter { asset(withID: $0.photo.id)?.adjustments.hasSameLevelFraming(as: $0.photo.adjustments) == true }
        // One photo needs no list: the notice says it all.
        let changed = found.filter { item in !ready.contains { $0.photo.id == item.photo.id } }.map {
            BatchFailures.Photo($0.photo, StudioMessage("studio.frameChanged", "查找期间照片已被调整，保持原样"))
        }
        if count > 1, !isBatchRunning {
            batchFailures = BatchFailures(.framing, missed + changed)
            isShowingBatchFailures = false
        }
        guard !ready.isEmpty else {
            statusNotice = count == 1
                ? StudioMessage("studio.fitUnknown", "没有找到清楚的画格边缘，可以先扶正，再手动微调画幅")
                : StudioMessage("studio.fitNone", "%@ 张照片都没有找到清楚的画格边缘", count)
            return
        }
        guard registerUndo("框到画格", changing: ready.map(\.photo.id), framing: true) else { return }
        frameSearchTask?.cancel()
        isShowingOriginal = false
        var turned = 0.0
        for (photo, frame) in ready {
            let aspect = scanAspect(of: photo), isFlipped = photo.adjustments.isHorizontallyFlipped == true
            let degrees = ((isFlipped ? -1 : 1) * frame.level.degrees * 100).rounded() / 100
            turned = degrees - photo.adjustments.resolvedStraightenDegrees
            mutateAsset(photo.id) { $0.fit(to: frame, degrees: degrees, aspect: aspect) }
        }
        filmAnalysis = selectedAsset?.filmAnalysis
        syncActiveDevelopmentPreset()
        saveLibrary()
        let leftOut = count - ready.count
        let message = count == 1
            ? abs(turned) < 0.05 ? StudioMessage("studio.fitted", "已框到画格")
                : StudioMessage("studio.fittedTurned", "已框到画格，扶正 %@", Self.text(level: turned))
            : leftOut == 0 ? StudioMessage("studio.fittedAll", "已把 %@ 张框到画格", ready.count)
                : StudioMessage("studio.fittedSome", "已把 %@ 张框到画格，%@ 张没有找到清楚的边缘", ready.count, leftOut)
        answer(message + leftLocked(locked))
    }

    // MARK: Several photos

    func beginLevelRoll() {
        if canLevelRoll, let roll = rollInView { beginLevel(roll.assets) }
    }

    func beginLevel(ofRoll id: UUID) {
        if canLevel(roll: id), let roll = rolls.first(where: { $0.id == id }) { beginLevel(roll.assets) }
    }

    private func beginLevel(_ assets: [FilmAsset]) {
        // Versions of a photo share its framing.
        var seen = Set<UUID>()
        let photos = assets.filter { $0.trashedAt == nil && !isHeld($0.id, framing: true) && seen.insert($0.familyID).inserted }
        let ready = photos.filter { !isSourceMissing($0) }
        guard !ready.isEmpty else {
            alert = StudioMessage("studio.levelOffline", "原片不在线，暂时不能自动扶正")
            return
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        level = LevelSession(
            title: contactSheetLabel(for: ready).title, leftOut: photos.count - ready.count,
            locked: assets.filter { $0.trashedAt == nil && isHeld($0.id, framing: true) }.map(\.id),
            frames: ready.map { .init(id: $0.id, current: $0.adjustments.resolvedStraightenDegrees) }
        )
        levelTask?.cancel()
        levelTask = Task { [weak self] in
            for photo in ready {
                guard let self, !Task.isCancelled else { return }
                let readings = await levelReadings(of: photo)
                guard !Task.isCancelled, let index = level?.frames.firstIndex(where: { $0.id == photo.id }) else { return }
                level?.frames[index].readings = readings
            }
        }
    }

    func endLevel() {
        levelTask?.cancel()
        levelTask = nil
        level = nil
    }

    func setLevelReference(_ reference: LevelReference) {
        if level?.reference != reference { level?.reference = reference }
    }

    func includeLevelFrame(_ id: UUID, _ isIncluded: Bool) {
        guard let session = level, let index = session.frames.firstIndex(where: { $0.id == id }),
              session.status(session.frames[index]) == .tilted else { return }
        level?.frames[index].choice = isIncluded
    }

    func includeAllLevelFrames(_ isIncluded: Bool) {
        guard var session = level else { return }
        for index in session.frames.indices { session.frames[index].choice = isIncluded }
        level = session
    }

    /// Turns the chosen frames, in one step for undo.
    func applyLevel() {
        guard let session = level else { return }
        let frames = session.included.filter { !isHeld($0.id, framing: true) }
        guard !frames.isEmpty, registerUndo("自动扶正", changing: frames.map(\.id), framing: true) else { return }
        endLevel()
        for frame in frames {
            guard let reading = session.reading(frame) else { continue }
            let degrees = (reading.degrees * 10).rounded() / 10
            let aspect = levelAspects[frame.id] ?? 1.5
            mutateAsset(frame.id) { asset in
                asset.turnScan(aspect: aspect) { $0.straightenDegrees = degrees == 0 ? nil : degrees }
                asset.measureAgain()
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        isShowingOriginal = false
        saveLibrary()
        statusNotice = StudioMessage("studio.levelled", "已扶正 %@ 张", frames.count) + leftLocked(session.locked)
        schedulePreviewRender()
        Task { [weak self] in await self?.loadThumbnails(beforePreview: false) }
    }

    // MARK: Words

    /// The turn of a frame, or why there is none.
    func levelLabel(_ frame: LevelSession.Frame) -> String {
        guard let session = level else { return "" }
        return switch session.status(frame) {
        case .waiting: ""
        case .tilted: Self.text(level: (session.reading(frame)?.degrees ?? 0) - frame.current)
        case .level: L10n.catalogueTitle("level.status.level", fallback: "已经是正的")
        case .unknown: L10n.catalogueTitle("level.status.unknown", fallback: "没有参考线")
        }
    }

    func levelDetails(_ frame: LevelSession.Frame) -> String {
        guard let session = level, let reading = session.reading(frame) else { return levelLabel(frame) }
        var parts = [levelLabel(frame), reading.reference.title]
        if frame.current != 0 {
            parts.append(L10n.catalogueTitle("level.manual", fallback: "此前已拉直 %@")
                .replacingOccurrences(of: "%@", with: Self.text(level: frame.current)))
        }
        return parts.joined(separator: " · ")
    }

    var levelSummary: String {
        guard let session = level else { return "" }
        func words(_ key: String, _ fallback: String, _ count: Int) -> String {
            L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: String(count))
        }
        guard session.pending == 0 else {
            return words("level.looking", "还有 %@ 张待查看", session.pending)
        }
        let tilted = session.count(.tilted), even = session.count(.level), unknown = session.count(.unknown)
        return [
            tilted > 0 ? words("level.tilted", "%@ 张倾斜", tilted) : nil,
            even > 0 ? words("level.even", "%@ 张已经是正的", even) : nil,
            unknown > 0 ? words("level.unknown", "%@ 张没有可靠的参考线", unknown) : nil,
            session.leftOut > 0 ? words("level.leftOut", "%@ 张原片不在线", session.leftOut) : nil,
        ].compactMap(\.self).joined(separator: " · ")
    }

    /// The edges a frame was judged by, on its thumbnail (top-left origin).
    func levelLines(_ frame: LevelSession.Frame) -> [LevelLine] {
        guard let reading = level?.reading(frame), let asset = asset(withID: frame.id) else { return [] }
        let mapper = asset.displayMapper(aspect: levelAspects[asset.id] ?? 1.5)
        return reading.lines.map { LevelLine(start: mapper.screenPoint($0.start), end: mapper.screenPoint($0.end)) }
    }

    // MARK: Measuring

    private func levelReadings(of asset: FilmAsset) async -> LevelReadings {
        let nothing = LevelReadings(picture: nil, frame: nil)
        let flat = location(of: asset.id).flatMap { rolls[$0.roll].flatFieldProfile }
        guard let scan = try? await exportPipeline.scanMap(for: asset, flatFieldProfile: flat, longEdge: ScanMap.longEdge),
              !Task.isCancelled else { return nothing }
        var analysis = asset.filmAnalysis
        if analysis == nil, asset.isSlide != true {
            analysis = try? await exportPipeline.densityAnalysis(for: asset, flatFieldProfile: flat, maxDimension: 240)
        }
        guard !Task.isCancelled else { return nothing }
        var asset = asset
        asset.filmAnalysis = analysis
        let aspect = Double(scan.width) / Double(scan.height)
        levelAspects[asset.id] = aspect
        // A photo that is turned already has a frame that lies askew on the
        // scan. Its bounding box would take in the film around it, whose edges
        // are not lines of the picture.
        let aperture = ScanFraming(asset.adjustments, analysis: analysis, aspect: aspect).levelArea
        var upright = asset
        upright.adjustments.straightenDegrees = nil
        upright.adjustments.crop = nil
        let mapper = upright.displayMapper(aspect: aspect)
        return await Task.detached(priority: .userInitiated) {
            LevelFinder.readings(of: scan, aperture: aperture, mapper: mapper)
        }.value
    }
}

private extension FilmAdjustments {
    /// Whether a turn that was measured for `other` still fits.
    func hasSameLevelFraming(as other: FilmAdjustments) -> Bool {
        rotationQuarterTurns == other.rotationQuarterTurns && isHorizontallyFlipped == other.isHorizontallyFlipped
            && keystoneVertical == other.keystoneVertical && keystoneHorizontal == other.keystoneHorizontal
    }
}

package extension LevelReference {
    var title: String {
        let fallback = switch self {
        case .automatic: "自动"
        case .picture: "画面中的线条"
        case .frame: "画格边缘"
        }
        return L10n.catalogueTitle("level.reference." + rawValue, fallback: fallback)
    }
}
