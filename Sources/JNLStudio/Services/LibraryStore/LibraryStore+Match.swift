import Foundation
import JNLCore

package enum MatchStatus: String, Codable, Sendable {
    /// `same` needs no change; `light` had too few greys to compare the colour.
    case waiting, matched, light, same, failed
}

/// Photos on their way to look like the one in front. Never saved.
package struct MatchSession: Equatable, Sendable {
    package struct Frame: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let start: LookMatch.Values
        /// Not solved, or solved as far as it goes.
        fileprivate var solved: LookMatch.Values?
        fileprivate var matchesColour = false
        fileprivate var isFailed = false

        package var isWaiting: Bool { solved == nil && !isFailed }
    }

    package let reference: UUID
    /// Selected photos that are not developed or offline.
    package let leftOut: Int
    /// The reference is black and white or has nothing grey in it.
    package fileprivate(set) var referenceHasColour = true
    package fileprivate(set) var brightness = true
    package fileprivate(set) var colour = true
    package fileprivate(set) var strength = 1.0
    package fileprivate(set) var frames: [Frame]

    package var pending: Int { frames.count(where: \.isWaiting) }

    /// All of the way, for the sides that are switched on.
    package func full(_ frame: Frame) -> LookMatch.Values? {
        frame.solved?.from(frame.start, brightness: brightness, colour: colour, strength: 1)
    }

    /// What the photo gets.
    package func values(_ frame: Frame) -> LookMatch.Values? {
        frame.solved?.from(frame.start, brightness: brightness, colour: colour, strength: strength)
    }

    package func status(_ frame: Frame) -> MatchStatus {
        if frame.isFailed { return .failed }
        guard let full = full(frame) else { return .waiting }
        if colour, !frame.matchesColour { return .light }
        return full == frame.start ? .same : .matched
    }

    package var changes: [(frame: Frame, values: LookMatch.Values)] {
        frames.compactMap { frame in
            guard let values = values(frame), values != frame.start else { return nil }
            return (frame, values)
        }
    }
}

/// The two pictures of a photo in the panel.
package enum MatchPicture: String, Codable, Sendable {
    case before, after
}

package extension LibraryStore {
    /// Large enough for a card on a sharp display, small enough for a roll.
    nonisolated static let matchDimension: CGFloat = 400

    private func isMatchable(_ asset: FilmAsset) -> Bool {
        asset.isDeveloped && asset.trashedAt == nil && !isSourceMissing(asset) && !isHeld(asset.id)
    }

    internal func matchRefusal(targets: [FilmAsset]) -> StudioMessage? {
        guard let reference = selectedAsset else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if isPhotoWaiting { return waitingRefusal }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        if targets.isEmpty { return StudioMessage("studio.matchSelect", "先选中要统一的照片，正在预览的那张作为参考") }
        if isSourceMissing(reference) { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if !reference.isDeveloped { return StudioMessage("studio.matchReference", "正在预览的照片作为参考，先为它去色罩") }
        return targets.contains(where: isMatchable) ? nil : StudioMessage("studio.matchNone", "所选照片都还没有去色罩，或原片不在线")
    }

    internal var matchTargets: [FilmAsset] { selectedAssets.filter { $0.id != selectedAssetID } }

    func beginMatch() { beginMatch(matchTargets) }

    /// What the roll comparison found, like the photo in view.
    private var consistencyMatchTargets: [FilmAsset] {
        let family = selectedAsset?.familyID
        return (consistency?.report.outliers ?? []).compactMap { asset(withID: $0.id) }.filter { $0.familyID != family }
    }

    /// An outlier is no example for the others.
    var consistencyMatchRefusal: StudioMessage? {
        if let frame = consistencyFrame, consistency?.report.outliers.contains(where: { $0.id == frame }) == true {
            return StudioMessage("studio.matchOutlier", "先点选一张正常的画格作为参考")
        }
        return matchRefusal(targets: consistencyMatchTargets)
    }

    func matchConsistencyOutliers() {
        if let refusal = consistencyMatchRefusal {
            statusNotice = refusal
            return
        }
        beginMatch(consistencyMatchTargets)
    }

    private func beginMatch(_ targets: [FilmAsset]) {
        guard matchRefusal(targets: targets) == nil, let reference = selectedAsset else { return }
        let ready = targets.filter(isMatchable)
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        matchTask?.cancel()
        matchPictures = [:]
        match = MatchSession(reference: reference.id, leftOut: targets.count - ready.count,
                             frames: ready.map { .init(id: $0.id, start: LookMatch.Values($0.adjustments)) })
        matchTask = Task { [weak self] in await self?.solveMatch() }
    }

    func endMatch() {
        guard match != nil || matchTask != nil else { return }
        matchTask?.cancel()
        matchTask = nil
        match = nil
        matchPictures = [:]
        let engine = detailPipeline
        Task { await engine.releaseVariants() }
    }

    func setMatch(brightness: Bool? = nil, colour: Bool? = nil, strength: Double? = nil) {
        guard var session = match else { return }
        if let brightness { session.brightness = brightness }
        if let colour { session.colour = colour }
        if let strength, strength.isFinite { session.strength = (min(1, max(0, strength)) * 100).rounded() / 100 }
        if session != match { match = session }
    }

    /// Writes ordinary settings, in one step for undo.
    func applyMatch() {
        guard let session = match, session.pending == 0 else { return }
        // Nothing was drawn from a photo that changed behind the panel.
        let changes = session.changes.filter { change in
            asset(withID: change.frame.id).map { $0.trashedAt == nil && LookMatch.Values($0.adjustments) == change.frame.start } == true
        }
        guard !changes.isEmpty, registerUndo(.init(.match), changing: changes.map(\.frame.id)) else { return }
        endMatch()
        for (frame, values) in changes {
            mutateAsset(frame.id) { asset in
                values.apply(to: &asset.adjustments)
                asset.isEdited = true
            }
        }
        syncActiveDevelopmentPreset()
        isShowingOriginal = false
        saveLibrary()
        answer(StudioMessage("studio.matched", "已按参考照片统一 %@ 张", changes.count) + leftAlone(of: effectiveSelectionIDs.subtracting(photoInView)))
    }

    // MARK: Pictures

    /// The photo as it is, or all of the way to the reference. The panel lays
    /// one over the other, so that strength needs no new render.
    func matchPicture(_ picture: MatchPicture, of id: UUID) async throws -> StudioImage {
        guard let session = match, let asset = asset(withID: id) else { throw CancellationError() }
        var values = LookMatch.Values(asset.adjustments)
        if picture == .after {
            guard let frame = session.frames.first(where: { $0.id == id }), let full = session.full(frame) else { throw CancellationError() }
            values = full
        }
        return try await matchPicture(of: asset, values)
    }

    private func matchPicture(of asset: FilmAsset, _ values: LookMatch.Values) async throws -> StudioImage {
        if let known = matchPictures[asset.id]?[values] { return known }
        var asset = asset
        values.apply(to: &asset.adjustments)
        // The film around the picture has a look of its own.
        asset.adjustments.setFilmEdgeChoice(.none)
        asset.snapshots = nil
        let image = try await detailPipeline.variant(
            for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            sourceDimension: Self.matchDimension, maxDimension: Self.matchDimension
        )
        try Task.checkCancellation()
        guard match != nil else { throw CancellationError() }
        matchPictures[asset.id, default: [:]][values] = image
        return image
    }

    private func look(_ image: StudioImage, near grey: LookMatch.Look.Grey = .init(a: 0, b: 0)) async throws -> LookMatch.Look? {
        let raster = try detailPipeline.raster(image)
        return await Task.detached(priority: .userInitiated) { LookMatch.Look(raster, near: grey) }.value
    }

    private func solveMatch() async {
        guard let session = match, let reference = asset(withID: session.reference) else { return }
        let target = try? await look(matchPicture(of: reference, LookMatch.Values(reference.adjustments)))
        guard !Task.isCancelled, match != nil else { return }
        let hasColour = target?.grey != nil && reference.adjustments.activeMonochrome == nil
        match?.referenceHasColour = hasColour
        for frame in session.frames {
            let result = await solve(frame, to: target, colour: hasColour)
            guard !Task.isCancelled, let index = match?.frames.firstIndex(where: { $0.id == frame.id }) else { return }
            match?.frames[index].solved = result?.best
            match?.frames[index].matchesColour = result?.matchesColour == true
            match?.frames[index].isFailed = result == nil
        }
    }

    private func solve(_ frame: MatchSession.Frame, to target: LookMatch.Look?, colour: Bool) async -> LookMatch? {
        let result = await approach(frame, to: target, colour: colour)
        guard let result, !result.isColourReliable, !Task.isCancelled else { return result }
        return await approach(frame, to: target, colour: false)
    }

    private func approach(_ frame: MatchSession.Frame, to target: LookMatch.Look?, colour: Bool) async -> LookMatch? {
        guard let target, let asset = asset(withID: frame.id) else { return nil }
        let paused = asset.adjustments.pausedSections ?? []
        do {
            var values = frame.start, tried = Set([values])
            guard var look = try await look(matchPicture(of: asset, values), near: target.grey ?? .init(a: 0, b: 0)) else { return nil }
            var match = LookMatch(
                from: values, measured: look, to: target, brightness: !paused.contains(.tone),
                colour: colour && !paused.contains(.whiteBalance) && asset.adjustments.activeMonochrome == nil
            )
            while let next = match.next(after: values, look) {
                values = next.from(frame.start, brightness: true, colour: true, strength: 1)
                guard tried.insert(values).inserted, let now = try await self.look(
                    matchPicture(of: asset, values), near: target.grey ?? .init(a: 0, b: 0)) else { break }
                look = now
            }
            // Only the two pictures on show are kept.
            matchPictures[asset.id] = matchPictures[asset.id]?.filter { $0.key == frame.start || $0.key == match.best }
            return match
        } catch {
            return nil
        }
    }

    // MARK: Words

    private func matchText(_ phrases: [StudioMessage]) -> StudioMessage {
        phrases.reduce(into: .empty) { result, phrase in
            if !result.parts.isEmpty { result += .literal(" · ") }
            result += phrase
        }
    }

    /// What a photo gets, or why it stays as it is.
    func matchLabel(_ frame: MatchSession.Frame) -> String { matchLabelMessage(frame).text }

    func matchLabelMessage(_ frame: MatchSession.Frame) -> StudioMessage {
        guard let session = match else { return .empty }
        let status = session.status(frame)
        switch status {
        case .waiting: return .empty
        case .failed: return StudioMessage("match.status.failed", "无法读取")
        case .matched, .light, .same:
            guard let values = session.values(frame), values != frame.start else {
                return StudioMessage("match.status.same", "不用调整")
            }
            var parts: [StudioMessage] = []
            for (key, from, to) in [(AdjustmentControlSpec.ID.exposure, frame.start.exposure, values.exposure),
                                    (.temperature, frame.start.temperature, values.temperature), (.tint, frame.start.tint, values.tint)] where from != to {
                let spec = control(key)
                let title = StudioMessage(native: spec.title, key: spec.titleKey)
                parts.append(title + .literal(" " + spec.format.display(spec.shown(to))))
            }
            return matchText(parts)
        }
    }

    var matchSummary: String { matchSummaryMessage.text }

    var matchSummaryMessage: StudioMessage {
        guard let session = match else { return .empty }
        guard session.pending == 0 else { return StudioMessage("match.looking", "还有 %@ 张待比较", session.pending) }
        var parts: [StudioMessage] = []
        if session.colour, !session.referenceHasColour {
            parts.append(StudioMessage("match.referenceGrey", "参考照片中没有足够的灰色，只统一亮度"))
        } else {
            let light = session.frames.count { session.status($0) == .light }
            if light > 0 { parts.append(StudioMessage("match.light", "%@ 张中性色太少，只统一亮度", light)) }
        }
        let failed = session.frames.count { session.status($0) == .failed }
        if failed > 0 { parts.append(StudioMessage("match.failed", "%@ 张无法读取", failed)) }
        if session.leftOut > 0 { parts.append(StudioMessage("match.leftOut", "%@ 张未去色罩或原片不在线", session.leftOut)) }
        return parts.isEmpty ? StudioMessage("match.hint", "每张最多调整 1 档曝光，不会改动其他设置") : matchText(parts)
    }
}
