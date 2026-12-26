import Foundation
import JNLCore

/// The open panel “white from another roll”. Never saved.
package struct WhiteSourceSession: Equatable, Sendable {
    /// A roll whose frames agree on their white.
    package struct Choice: Identifiable, Equatable, Sendable {
        package var id: UUID { white.rollID }
        package let white: BorrowedWhite
        package let filmStock: String
        package let hasSameStock: Bool
        package let hasSameCamera: Bool
    }

    package let rollID: UUID
    package let title: String
    /// What the roll takes its white from now.
    package let current: String?
    package fileprivate(set) var choices: [Choice] = []
    package fileprivate(set) var isSearching = true
    package fileprivate(set) var selected: UUID?
    /// Up to three photos to look at first.
    package fileprivate(set) var samples: [UUID] = []
    /// Photos that change with the choice.
    package fileprivate(set) var changes = 0
    fileprivate var after: FilmRoll?
}

package extension LibraryStore {
    /// Developed colour negatives whose film was measured.
    private func colourFrames(of roll: FilmRoll) -> [[(asset: FilmAsset, analysis: FilmAnalysis)]] {
        measuredFrames(of: roll).filter { $0.first?.asset.isBlackAndWhite != true }
    }

    func whiteSourceRefusal(ofRoll id: UUID?) -> StudioMessage? {
        guard let roll = id.map({ activeRoll($0) }) ?? rollInView, id != nil || selectedSection != .trash else {
            return StudioMessage("studio.selectFirst", "先选择一张照片")
        }
        if isBatchRunning { return StudioMessage("studio.waitForBatch", "批量去色罩完成后再试") }
        return roll.borrowedWhite != nil || roll.assets.contains { $0.trashedAt == nil && $0.isConverted && $0.filmKind == .negative }
            ? nil : StudioMessage("studio.whiteSourceNone", "本卷还没有已去色罩的彩色负片")
    }

    func beginWhiteSource(ofRoll id: UUID? = nil) {
        guard whiteSourceRefusal(ofRoll: id) == nil, let roll = id.map({ activeRoll($0) }) ?? rollInView else { return }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        endWhiteSource()
        whiteSource = WhiteSourceSession(rollID: roll.id, title: roll.name, current: roll.borrowedWhite?.name)
        whiteSourceTask = Task { [weak self] in await self?.findWhiteSources(for: roll) }
    }

    private func findWhiteSources(for target: FilmRoll) async {
        let groups = colourFrames(of: target)
        let camera = groups.max { $0.count < $1.count }?.first?.analysis.densityStatistics?.scanSession?.camera
        var choices: [WhiteSourceSession.Choice] = []
        for roll in activeRolls where roll.id != target.id {
            await Task.yield()
            guard !Task.isCancelled, whiteSource?.rollID == target.id else { return }
            // Rolls scanned by several cameras offer the one that fits best.
            let whites = colourFrames(of: roll).compactMap { frames -> (camera: String?, white: RollWhiteReference)? in
                var seen = Set<UUID>()
                let profiles = frames.filter { seen.insert($0.asset.familyID).inserted }.map { asset, analysis in
                    densityProfile(of: asset, DensityCalibration(filmBase: asset.adjustments.densityCalibration?.withoutRollWhite.filmBase), analysis)
                }
                return RollWhiteReference(profiles).map { (frames.first?.analysis.densityStatistics?.scanSession?.camera, $0) }
            }
            guard let best = whites.first(where: { $0.camera == camera }) ?? whites.max(by: { $0.white.contributingFrames < $1.white.contributingFrames }) else { continue }
            choices.append(.init(white: BorrowedWhite(best.white, rollID: roll.id, name: roll.name), filmStock: roll.filmStock,
                                 hasSameStock: roll.filmStock == target.filmStock, hasSameCamera: best.camera == camera))
        }
        func rank(_ choice: WhiteSourceSession.Choice) -> Int { (choice.hasSameCamera ? 0 : 2) + (choice.hasSameStock ? 0 : 1) }
        whiteSource?.choices = choices.enumerated().sorted {
            (rank($0.element), -$0.element.white.frames, $0.offset) < (rank($1.element), -$1.element.white.frames, $1.offset)
        }.map(\.element)
        whiteSource?.isSearching = false
        let first = whiteSource?.choices.first
        if let current = target.borrowedWhite?.rollID, choices.contains(where: { $0.id == current }) {
            chooseWhiteSource(current)
        } else if let first, rank(first) == 0 {
            chooseWhiteSource(first.id)
        }
    }

    /// The roll with this white, or its own again, and what developing chose
    /// for its photos on the old one chosen once more. Held photos stay.
    private func roll(_ roll: FilmRoll, taking white: BorrowedWhite?) -> FilmRoll {
        var after = roll
        after.borrowedWhite = white
        let changes = rollAnchors(of: after, resets: true).filter { !isHeld($0.key) }
        let automatic = Set(after.assets.filter { changes[$0.id] != nil && Self.balancesItself($0) }.map(\.id))
        for index in after.assets.indices { if let anchors = changes[after.assets[index].id] { Self.take(anchors, &after.assets[index]) } }
        return balancedAgain(after, automatic)
    }

    func chooseWhiteSource(_ id: UUID) {
        guard let session = whiteSource, let choice = session.choices.first(where: { $0.id == id }),
              let roll = activeRoll(session.rollID) else { return }
        let after = self.roll(roll, taking: choice.white)
        let changed = zip(roll.assets, after.assets).filter { $0.adjustments != $1.adjustments }.map(\.0.id)
        whiteSource?.selected = id
        whiteSource?.after = after
        whiteSource?.changes = changed.count
        // The same photos for every choice, so that they can be compared.
        if session.samples.isEmpty, !changed.isEmpty {
            whiteSource?.samples = changed.count <= 3 ? changed : [changed[0], changed[changed.count / 2], changed[changed.count - 1]]
        }
    }

    func applyWhiteSource() {
        guard let session = whiteSource, let choice = session.choices.first(where: { $0.id == session.selected }) else { return }
        setWhite(choice.white)
    }

    /// Every frame has the white of its own roll again.
    func removeWhiteSource() {
        guard let session = whiteSource, activeRoll(session.rollID)?.borrowedWhite != nil else { return }
        setWhite(nil)
    }

    private func setWhite(_ white: BorrowedWhite?) {
        guard let session = whiteSource, let index = rolls.firstIndex(where: { $0.id == session.rollID }) else { return }
        // Calculated now: photos may have changed behind the panel.
        let after = roll(rolls[index], taking: white)
        let changed = zip(rolls[index].assets, after.assets).filter { $0.adjustments != $1.adjustments }.map(\.0.id)
        let held = rolls[index].assets.filter { $0.trashedAt == nil && $0.isConverted && $0.filmKind == .negative && isHeld($0.id) }.map(\.id)
        guard registerUndo(white == nil ? "恢复本卷的白点" : "白点取自另一卷", changing: changed) else { return }
        endWhiteSource()
        rolls[index].borrowedWhite = white
        let adjustments = Dictionary(uniqueKeysWithValues: after.assets.map { ($0.id, $0.adjustments) })
        for id in changed {
            guard let next = adjustments[id] else { continue }
            mutateAsset(id) { asset in
                asset.adjustments = next
                asset.isEdited = true
            }
        }
        isShowingOriginal = false
        saveLibrary()
        if let selectedAssetID, changed.contains(selectedAssetID) { schedulePreviewRender() }
        refreshCachedThumbnails()
        setNeedsConsistency()
        answer((white.map { StudioMessage("studio.whiteSourceTaken", "%@ 张的白点取自「%@」", changed.count, $0.name) }
            ?? StudioMessage("studio.whiteSourceRemoved", "已恢复本卷自己的白点")) + leftLocked(held))
    }

    func endWhiteSource() {
        guard whiteSource != nil || whiteSourceTask != nil else { return }
        whiteSourceTask?.cancel()
        whiteSourceTask = nil
        whiteSource = nil
        let engine = detailPipeline
        Task { await engine.releaseVariants() }
    }

    /// A sample as it is, or with the chosen white.
    func whiteSourcePicture(_ picture: MatchPicture, of id: UUID) async throws -> StudioImage {
        guard let session = whiteSource, var asset = picture == .before ? asset(withID: id) : session.after?.assets.first(where: { $0.id == id })
        else { throw CancellationError() }
        asset.adjustments.preserveSprockets = false
        asset.snapshots = nil
        let image = try await detailPipeline.variant(
            for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            sourceDimension: Self.matchDimension, maxDimension: Self.matchDimension
        )
        try Task.checkCancellation()
        guard whiteSource?.rollID == session.rollID, picture == .before || whiteSource?.selected == session.selected else { throw CancellationError() }
        return image
    }

    /// What the panel says below its list.
    var whiteSourceSummary: String {
        guard let session = whiteSource else { return "" }
        func words(_ key: String, _ fallback: String, _ value: Int? = nil) -> String {
            L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map(String.init) ?? "")
        }
        if session.isSearching { return words("whiteSource.searching", "正在查找白点可靠的胶卷…") }
        if session.choices.isEmpty { return words("whiteSource.empty", "没有别的胶卷可用：至少要有 3 张白点一致的彩色负片") }
        guard let selected = session.selected else { return words("whiteSource.choose", "选择一卷胶卷") }
        if session.changes == 0 {
            return activeRoll(session.rollID)?.borrowedWhite?.rollID == selected ? words("whiteSource.same", "本卷的白点已经取自这一卷")
                : words("whiteSource.later", "现有照片都不会改变，以后去色罩的会用这个白点")
        }
        return words("whiteSource.changes", "会改变 %@ 张，手动取样的不变", session.changes)
    }
}
