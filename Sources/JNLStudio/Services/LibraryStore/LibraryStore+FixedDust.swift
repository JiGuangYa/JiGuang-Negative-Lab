import Foundation
import JNLCore

package enum FixedDustPhase: String, Codable, Sendable {
    /// `few`: the photos do not show enough different scenes to tell.
    /// `repaired`: everything that was found has been repaired before.
    case looking, few, clean, repaired, found
}

/// The scans of a roll, compared for dust on the sensor, the lens or the
/// light source. Never saved.
package struct FixedDustSession: Equatable, Sendable {
    package struct Find: Identifiable, Equatable, Sendable {
        package let id: Int
        /// On the scan, from its top left corner.
        package let path: [NormalizedPoint]
        /// Of the shorter side.
        package let radius: Double
        /// Photos that would be repaired there.
        package let photos: Int
        package fileprivate(set) var isIncluded = true

        package var center: NormalizedPoint {
            NormalizedPoint(x: path.reduce(0) { $0 + $1.x } / Double(path.count), y: path.reduce(0) { $0 + $1.y } / Double(path.count))
        }
    }

    package let title: String
    package let total: Int
    package fileprivate(set) var phase = FixedDustPhase.looking
    package fileprivate(set) var seen = 0
    /// Photos that could not be compared with the others.
    package fileprivate(set) var leftOut: Int
    package fileprivate(set) var aspect = 1.5
    package fileprivate(set) var finds: [Find] = []
    /// Locked photos help to find the places and stay as they are.
    fileprivate let locked: [UUID]
    fileprivate var repairs: [UUID: [Int: HealSpot]] = [:]

    fileprivate var chosen: Set<Int> { Set(finds.filter(\.isIncluded).map(\.id)) }

    /// Photos that change with the chosen places.
    package var changes: Int {
        let chosen = chosen
        return repairs.values.count { !chosen.isDisjoint(with: $0.keys) }
    }
}

package extension LibraryStore {
    /// The selected photos if they are enough to compare, else the roll.
    internal func fixedDustPhotos(ofRoll id: UUID? = nil) -> [FilmAsset] {
        if let id { return activeRoll(id)?.assets.filter { $0.trashedAt == nil } ?? [] }
        guard selectedSection != .trash else { return [] }
        let selected = selectedAssets.filter { $0.trashedAt == nil }
        return selected.count >= FixedDust.minimumScenes ? selected : rollInView?.assets.filter { $0.trashedAt == nil } ?? []
    }

    internal func fixedDustRefusal(_ photos: [FilmAsset]) -> StudioMessage? {
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        guard Set(photos.map(\.familyID)).count >= FixedDust.minimumScenes else { return fixedDustNeedsMore }
        return changeable(photos.map(\.id), framing: true).isEmpty ? hold(on: photos[0].id, framing: true) ?? waitingRefusal : nil
    }

    private var fixedDustNeedsMore: StudioMessage {
        StudioMessage("studio.fixedDustFew", "至少要有 4 张不同画面的扫描，才能认出固定位置的灰尘")
    }

    func beginFixedDust(ofRoll id: UUID? = nil) {
        let photos = fixedDustPhotos(ofRoll: id)
        guard fixedDustRefusal(photos) == nil else { return }
        // Versions of a photo share its scan and its repairs. The frames of a strip lie
        // at different places of theirs.
        var seen = Set<UUID>()
        let scans = photos.filter { seen.insert($0.familyID).inserted }
        let ready = scans.filter { !isSourceMissing($0) && $0.sourceCrop == nil }
        guard ready.count >= FixedDust.minimumScenes else {
            alert = StudioMessage("studio.fixedDustOffline", "至少要有 4 张原片在线、没有分割过的扫描，才能认出固定位置的灰尘")
            return
        }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        fixedDust = FixedDustSession(title: contactSheetLabel(for: ready).title, total: ready.count, leftOut: scans.count - ready.count,
                                     locked: ready.map(\.id).filter { isHeld($0, framing: true) })
        fixedDustTask?.cancel()
        fixedDustTask = Task { [weak self] in await self?.lookForFixedDust(ready) }
    }

    private func fixedDustTrace(of photo: FilmAsset) async -> (trace: FixedDustTrace, area: NormalizedRect?)? {
        // The untouched scan: where its dust lies has nothing to do with
        // turns, straightening or the flat field.
        guard let scan = try? await exportPipeline.scanMap(for: photo, flatFieldProfile: nil, longEdge: FixedDustTrace.longEdge),
              !Task.isCancelled else { return nil }
        let area = photo.isConverted ? photo.framing(aspect: Double(scan.width) / Double(scan.height)).scanArea(inside: true) : nil
        return (await Task.detached(priority: .userInitiated) { FixedDustTrace(scan, area: area) }.value, area)
    }

    private func lookForFixedDust(_ photos: [FilmAsset]) async {
        // A sample from the whole roll finds the places, then the other
        // photos are only looked at there.
        let limit = FixedDust.sampleLimit
        let sampled = photos.count <= limit ? Set(photos.indices) : Set((0..<limit).map { $0 * (photos.count - 1) / (limit - 1) })
        var samples: [(photo: FilmAsset, trace: FixedDustTrace, area: NormalizedRect?)] = []
        for index in photos.indices where sampled.contains(index) {
            let found = await fixedDustTrace(of: photos[index])
            guard !Task.isCancelled, fixedDust != nil else { return }
            if let found { samples.append((photos[index], found.trace, found.area)) } else { fixedDust?.leftOut += 1 }
            fixedDust?.seen += 1
        }
        // Scans of another size were made in another way.
        let sizes = Dictionary(grouping: samples) { [$0.trace.width, $0.trace.height] }
        let common = sizes.max { ($0.value.count, $0.key[0]) < ($1.value.count, $1.key[0]) }?.value ?? []
        fixedDust?.leftOut += samples.count - common.count
        samples = common
        let traces = common.map(\.trace)
        let dust = await Task.detached(priority: .userInitiated) { FixedDust(traces) }.value
        guard !Task.isCancelled, fixedDust != nil else { return }
        guard let dust, !dust.defects.isEmpty else {
            fixedDust?.phase = dust == nil ? .few : .clean
            return
        }

        var repairs: [UUID: [Int: HealSpot]] = [:]
        let aspect = Double(dust.width) / Double(dust.height)
        func place(_ photo: FilmAsset, _ trace: FixedDustTrace, _ area: NormalizedRect?) async {
            let spots = await Task.detached(priority: .userInitiated) { dust.repairs(in: trace, area: area) }.value
            guard let photo = asset(withID: photo.id), !isHeld(photo.id, framing: true) else { return }
            let existing = photo.adjustments.resolvedHealSpots
            let fresh = spots.filter { find in !existing.contains { Self.healSpot($0, covers: find.value, sourceAspect: aspect) } }
            let room = max(0, HealSpot.maximumCount - existing.count)
            if !fresh.isEmpty, room > 0 {
                repairs[photo.id] = Dictionary(uniqueKeysWithValues: fresh.sorted { $0.key < $1.key }.prefix(room).map { ($0.key, $0.value) })
            }
        }
        for sample in samples {
            await place(sample.photo, sample.trace, sample.area)
            guard !Task.isCancelled else { return }
        }
        samples = []
        for index in photos.indices where !sampled.contains(index) {
            let found = await fixedDustTrace(of: photos[index])
            guard !Task.isCancelled, fixedDust != nil else { return }
            if let found, found.trace.width == dust.width, found.trace.height == dust.height {
                await place(photos[index], found.trace, found.area)
            } else {
                fixedDust?.leftOut += 1
            }
            fixedDust?.seen += 1
        }
        guard !Task.isCancelled, var session = fixedDust else { return }
        let spots = DustDetector.healSpots(for: dust.defects, imageWidth: dust.width, imageHeight: dust.height, origin: .automatic)
        session.aspect = aspect
        session.repairs = repairs
        session.finds = spots.indices.compactMap { index in
            let photos = repairs.values.count { $0[index] != nil }
            guard photos > 0 else { return nil }
            return .init(id: index, path: spots[index].points.map { NormalizedPoint(x: $0.x, y: 1 - $0.y) },
                         radius: spots[index].radius, photos: photos)
        }
        session.phase = session.finds.isEmpty ? .repaired : .found
        fixedDust = session
    }

    func endFixedDust() {
        fixedDustTask?.cancel()
        fixedDustTask = nil
        fixedDust = nil
    }

    func includeFixedDust(_ id: Int, _ isIncluded: Bool) {
        guard let index = fixedDust?.finds.firstIndex(where: { $0.id == id }) else { return }
        fixedDust?.finds[index].isIncluded = isIncluded
    }

    func includeAllFixedDust(_ isIncluded: Bool) {
        guard var session = fixedDust else { return }
        for index in session.finds.indices { session.finds[index].isIncluded = isIncluded }
        fixedDust = session
    }

    /// Repairs the chosen places on every photo that shows them, in one step
    /// for undo.
    func applyFixedDust() {
        guard let session = fixedDust, session.phase == .found, session.changes > 0 else { return }
        let chosen = session.chosen
        let repairs = session.repairs.compactMapValues { spots -> [HealSpot]? in
            let kept = spots.filter { chosen.contains($0.key) }.sorted { $0.key < $1.key }.map(\.value)
            return kept.isEmpty ? nil : kept
        }.filter { asset(withID: $0.key).map { $0.trashedAt == nil } == true && !isHeld($0.key, framing: true) }
        guard !repairs.isEmpty, registerUndo("修复固定位置的灰尘", changing: Array(repairs.keys), framing: true) else { return }
        endFixedDust()
        for (id, spots) in repairs {
            mutateAsset(id) { asset in
                let existing = asset.adjustments.resolvedHealSpots
                asset.adjustments.healSpots = existing + spots.prefix(max(0, HealSpot.maximumCount - existing.count))
                asset.isEdited = true
            }
        }
        isShowingOriginal = false
        saveLibrary()
        answer(StudioMessage("studio.fixedDustRepaired", "已在 %@ 张照片上修复 %@ 处固定的灰尘", repairs.count, chosen.count) + leftLocked(session.locked))
    }

    // MARK: Words

    /// What was found, or why nothing was.
    var fixedDustSummary: String {
        guard let session = fixedDust else { return "" }
        func text(_ key: String, _ fallback: String, _ values: Int...) -> String {
            values.reduce(L10n.catalogueTitle(key, fallback: fallback)) { text, value in
                guard let range = text.range(of: "%@") else { return text }
                return text.replacingCharacters(in: range, with: "\(value)")
            }
        }
        let words = switch session.phase {
        case .looking: text("fixedDust.looking", "正在比较第 %@ 张，共 %@ 张", min(session.seen + 1, session.total), session.total)
        case .few: text("fixedDust.few", "不同的画面太少，分不清灰尘和画面内容，至少要有 4 张")
        case .clean: text("fixedDust.clean", "没有发现固定位置的灰尘")
        case .repaired: text("fixedDust.repaired", "固定位置的灰尘都已修复过")
        case .found: text("fixedDust.found", "在 %@ 张照片的相同位置找到 %@ 处灰尘", session.repairs.count, session.finds.count)
        }
        guard session.phase != .looking, session.leftOut > 0 else { return words }
        return words + " · " + text("fixedDust.leftOut", "%@ 张没有比较", session.leftOut)
    }
}
