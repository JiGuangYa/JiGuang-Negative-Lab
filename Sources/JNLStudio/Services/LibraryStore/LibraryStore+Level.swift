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
    /// The roll of the previewed photo, otherwise the opened one.
    private var levelRoll: FilmRoll? {
        if let selectedAssetID, let place = location(of: selectedAssetID) { return rolls[place.roll] }
        return selectedSection == .roll ? rolls.first { $0.id == selectedRollID } : nil
    }

    private func canLevel(_ assets: [FilmAsset]) -> Bool {
        selectedSection != .trash && !isBatchRunning && assets.contains { $0.trashedAt == nil }
    }

    var canLevelSelection: Bool { canLevel(selectedAssets) && (selectedAssetCount > 1 || previewImage != nil) }
    var canLevelRoll: Bool { levelRoll.map { canLevel($0.assets) } == true }

    func canLevel(roll id: UUID) -> Bool {
        !isBatchRunning && rolls.first { $0.id == id }?.assets.contains { $0.trashedAt == nil } == true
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
        guard !refuseDuringBatch("自动扶正") else { return }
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

    // MARK: Several photos

    func beginLevelRoll() {
        if canLevelRoll, let roll = levelRoll { beginLevel(roll.assets) }
    }

    func beginLevel(ofRoll id: UUID) {
        if canLevel(roll: id), let roll = rolls.first(where: { $0.id == id }) { beginLevel(roll.assets) }
    }

    private func beginLevel(_ assets: [FilmAsset]) {
        // Versions of a photo share its framing.
        var seen = Set<UUID>()
        let photos = assets.filter { $0.trashedAt == nil && seen.insert($0.familyID).inserted }
        let ready = photos.filter { !isSourceMissing($0) }
        guard !ready.isEmpty else {
            alert = StudioMessage("studio.levelOffline", "原片不在线，暂时不能自动扶正")
            return
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        level = LevelSession(
            title: contactSheetLabel(for: ready).title, leftOut: photos.count - ready.count,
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
        let frames = session.included
        guard !frames.isEmpty, registerUndo("自动扶正") else { return }
        endLevel()
        for frame in frames {
            guard let reading = session.reading(frame) else { continue }
            let degrees = (reading.degrees * 10).rounded() / 10
            mutateAsset(frame.id) { asset in
                asset.adjustments.straightenDegrees = degrees == 0 ? nil : degrees
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        isShowingOriginal = false
        saveLibrary()
        statusNotice = StudioMessage("studio.levelled", "已扶正 %@ 张", frames.count)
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
        let mapper = levelMapper(asset, aspect: levelAspects[asset.id] ?? 1.5)
        return reading.lines.map { LevelLine(start: mapper.screenPoint($0.start), end: mapper.screenPoint($0.end)) }
    }

    // MARK: Measuring

    private func levelReadings(of asset: FilmAsset) async -> LevelReadings {
        let nothing = LevelReadings(picture: nil, frame: nil)
        let flat = location(of: asset.id).flatMap { rolls[$0.roll].flatFieldProfile }
        guard let scan = try? await exportPipeline.scanMap(for: asset, flatFieldProfile: flat, longEdge: ScanMap.longEdge),
              !Task.isCancelled else { return nothing }
        var analysis = asset.filmAnalysis
        if analysis == nil {
            analysis = try? await exportPipeline.densityAnalysis(for: asset, flatFieldProfile: flat, maxDimension: 240)
        }
        guard !Task.isCancelled else { return nothing }
        var asset = asset
        asset.filmAnalysis = analysis
        levelAspects[asset.id] = Double(scan.width) / Double(scan.height)
        var upright = asset
        upright.adjustments.straightenDegrees = nil
        upright.adjustments.crop = nil
        let mapper = levelMapper(upright, aspect: Double(scan.width) / Double(scan.height))
        let aperture = analysis?.effectiveAperture.clamped() ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        return await Task.detached(priority: .userInitiated) {
            LevelFinder.readings(of: scan, aperture: aperture, mapper: mapper)
        }.value
    }

    /// How a photo is displayed. `aspect` is the width of its scan by the height.
    private func levelMapper(_ asset: FilmAsset, aspect: Double) -> PreviewCoordinateMapper {
        let a = asset.adjustments
        let full = NormalizedRect(x: 0, y: 0, width: 1, height: 1)
        let viewport = a.preserveSprockets ? full : asset.filmAnalysis?.effectiveAperture.clamped() ?? full
        let turns = a.rotationQuarterTurns ?? 0
        let upright = aspect * viewport.width / viewport.height
        let displayAspect = turns % 2 == 0 ? upright : 1 / upright
        return PreviewCoordinateMapper(
            sourceViewport: viewport, quarterTurns: turns, horizontallyFlipped: a.isHorizontallyFlipped == true,
            straightenDegrees: a.resolvedStraightenDegrees, displayAspect: displayAspect,
            keystoneVertical: a.resolvedKeystoneVertical, keystoneHorizontal: a.resolvedKeystoneHorizontal,
            // With the film edge a crop is a mask, not a cut.
            crop: a.preserveSprockets && asset.isConverted ? nil : a.effectiveCrop(frameAspect: displayAspect)
        )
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
