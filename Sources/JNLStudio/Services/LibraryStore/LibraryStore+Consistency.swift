import Foundation
import JNLCore

/// The panel that compares the frames of a roll. Never saved.
package struct ConsistencySession: Equatable, Sendable {
    package let rollID: UUID
    package fileprivate(set) var report: RollConsistencyReport
    /// Frames that are still to be measured.
    package fileprivate(set) var pending: Int
    /// Developed frames without a white of their own that could take the roll's.
    package fileprivate(set) var withoutWhite = 0
    package fileprivate(set) var range = SharedRangeSummary(isOn: false, shared: 0, alone: 0)
    /// The roll that lends its white.
    package fileprivate(set) var whiteSource: String?
    /// Frames in similar light, while that view is shown.
    package fileprivate(set) var lights: LightGroups?
}

/// A measurement made for the panel only. Looking at a roll never changes how
/// its photos are developed, so it does not become part of the library.
struct ConsistencyMeasurement {
    struct Source: Equatable {
        let url: URL
        let orientation: RAWSourceOrientation?
        let crop: NormalizedRect?
        let aperture: NormalizedRect?
        /// The turn it was measured on.
        let level: ScanLevel?
        let flatFieldRevision: UUID?
    }

    let source: Source
    let statistics: DensityStatistics?
}

struct ExposureHintSignature: Equatable {
    let id: UUID
    let familyID: UUID
    let trashed: Bool
    let statistics: DensityStatistics?
    let isBlackAndWhite: Bool
    let isSlide: Bool
    let isStitched: Bool
    let isVirtualCopy: Bool
    let isVirtualFrame: Bool
    let stitchedFrom: [UUID]?
    let stitchedInto: UUID?

    init(_ asset: FilmAsset) {
        id = asset.id
        familyID = asset.familyID
        trashed = asset.trashedAt != nil
        statistics = asset.filmAnalysis?.densityStatistics
        isBlackAndWhite = asset.isBlackAndWhite == true
        isSlide = asset.isSlide == true
        isStitched = asset.isStitched
        isVirtualCopy = asset.isVirtualCopy
        isVirtualFrame = asset.isVirtualFrame
        stitchedFrom = asset.stitchedFrom
        stitchedInto = asset.stitchedInto
    }
}

extension FilmRoll {
    var exposureHintSignature: [ExposureHintSignature] { assets.map(ExposureHintSignature.init) }
}

package extension LibraryStore {
    private var consistencyRoll: FilmRoll? {
        rollInView ?? consistency.flatMap { session in activeRoll(session.rollID) }
    }

    var canShowConsistency: Bool {
        showsConsistency || consistencyRoll?.assets.contains { $0.trashedAt == nil && $0.isSlide != true } == true
    }

    /// The frame of the previewed photo, also for its virtual copies.
    var consistencyFrame: UUID? {
        guard let session = consistency, let family = selectedAsset?.familyID else { return nil }
        return session.report.frames.first { asset(withID: $0.id)?.familyID == family }?.id
    }

    /// The result in a sentence, followed by what may have caused it.
    var consistencyNotes: [StudioMessage] {
        guard let report = consistency?.report else { return [] }
        guard report.measuredCount > 0 || report.exposureHint != nil else {
            return [StudioMessage("consistency.tooFew", "至少要有 3 张用同一台相机翻拍的画格才能比较")]
        }
        let outliers = report.outliers
        var notes = switch outliers.count {
        case 0: [StudioMessage("consistency.even", "整卷一致，没有异常画格")]
        case 1: [StudioMessage("consistency.foundOne", "1 张画格与整卷不一致")]
        default: [StudioMessage("consistency.found", "%@ 张画格与整卷不一致", outliers.count)]
        }
        if let drift = report.drift {
            notes.append(StudioMessage("consistency.drift", "片基从卷首到卷尾变化 %@，翻拍光源可能在慢慢变",
                                       RollConsistencyFrame.text(baseDensity: drift)))
        } else if outliers.contains(where: { $0.issues.contains(.dimBase) || $0.issues.contains(.brightBase) }) {
            notes.append(StudioMessage("consistency.flicker", "片基忽明忽暗：胶片不会变，变的是翻拍的光源或曝光"))
        }
        if let hint = report.exposureHint {
            notes.append(StudioMessage("consistency.exposureHint", "翻拍曝光有变化：%@", exposureHintDetail(hint)))
        }
        let colourless = activeRoll(consistency?.rollID).map(consistencyAssets)?.count { $0.isBlackAndWhite == true } ?? 0
        if colourless > 0 { notes.append(StudioMessage("consistency.blackAndWhite", "%@ 张黑白负片不比较偏色", colourless)) }
        return notes
    }

    private func computeExposureHint(for roll: FilmRoll, signature: [ExposureHintSignature]) {
        let fingerprint = exposureHintRevisions[roll.id, default: 0]
        let scans = consistencyAssets(of: roll).enumerated().compactMap { index, asset -> RollScan? in
            RollScan(id: asset.id, number: index + 1, statistics: asset.filmAnalysis?.densityStatistics,
                     isBlackAndWhite: asset.isBlackAndWhite == true)
        }
        let hint = RollConsistencyReport(scans).exposureHint
        let message = hint.map { StudioMessage("consistency.exposureHint", "翻拍曝光有变化：%@", exposureHintDetail($0)) }
        exposureHintCache[roll.id] = (fingerprint, signature, hint, message)
        exposureHintDirtyRolls.remove(roll.id)
    }

    private func refreshExposureHint(for roll: FilmRoll) {
        let signature = roll.exposureHintSignature
        if let cached = exposureHintCache[roll.id], cached.signature == signature,
           !exposureHintDirtyRolls.contains(roll.id) { return }
        computeExposureHint(for: roll, signature: signature)
    }

    func refreshExposureHints(for rolls: [FilmRoll]) {
        let now = Date.now
        guard now.timeIntervalSince(exposureHintLastCheck) >= 0.5 else { return }
        exposureHintLastCheck = now
        let dirty = exposureHintDirtyRolls
        for roll in rolls where dirty.contains(roll.id) || exposureHintCache[roll.id] == nil {
            let signature = roll.exposureHintSignature
            guard exposureHintCache[roll.id]?.signature != signature || dirty.contains(roll.id) else { continue }
            computeExposureHint(for: roll, signature: signature)
        }
        exposureHintDirtyRolls.subtract(dirty)
    }

    func invalidateExposureHint(for rollID: UUID) {
        exposureHintEpoch &+= 1
        exposureHintRevisions[rollID, default: 0] &+= 1
        exposureHintDirtyRolls.insert(rollID)
        exposureHintCache.removeValue(forKey: rollID)
    }

    func invalidateExposureHints(for rollIDs: some Sequence<UUID>) {
        for rollID in rollIDs { invalidateExposureHint(for: rollID) }
    }

    func pruneExposureHintCache(keeping ids: Set<UUID>) {
        exposureHintCache = exposureHintCache.filter { ids.contains($0.key) }
        exposureHintRevisions = exposureHintRevisions.filter { ids.contains($0.key) }
        exposureHintDirtyRolls = exposureHintDirtyRolls.filter { ids.contains($0) }
    }

    func exposureHintSnapshotRevision() -> (epoch: Int, collection: Int) {
        (exposureHintEpoch, exposureHintCollectionRevision)
    }

    /// Exposure hint for a roll even before its consistency panel is opened.
    func exposureHintMessage(of roll: FilmRoll) -> StudioMessage? {
        refreshExposureHint(for: roll)
        return exposureHintCache[roll.id]?.message
    }

    private func exposureHintDetail(_ hint: RollExposureHint) -> String {
        func phrase(_ key: String, _ fallback: String, _ value: String) -> String {
            L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value)
        }
        func range(_ low: Double?, _ high: Double?, _ format: (Double) -> String) -> String {
            guard let low, let high else { return "" }
            let a = format(low), b = format(high)
            return a == b ? a : a + "–" + b
        }
        let shutter = range(hint.shutterMinimum, hint.shutterMaximum, Self.shutterText)
        let shutterVaries = hint.shutterMinimum.flatMap { low in hint.shutterMaximum.map { abs(log2($0 / low)) > 1 / 3 } } == true
        let isoVaries = hint.isoMinimum.flatMap { low in hint.isoMaximum.map { abs(log2($0 / low)) > 1 / 3 } } == true
        switch hint.setting {
        case .filmBase:
            var text = phrase("consistency.baseDifference", "约 %@ 档", String(format: "%.1f", hint.rangeEV))
            if !shutter.isEmpty { text += phrase("consistency.shutterRange", "（快门 %@）", shutter) }
            text += (shutterVaries || isoVaries)
                ? L10n.catalogueTitle("consistency.manualExposureAdvice", fallback: "，请整卷使用手动曝光")
                : L10n.catalogueTitle("consistency.lampApertureAdvice", fallback: "，检查灯箱预热，并用胶带固定光圈环")
            return text
        case .shutter:
            return phrase("consistency.shutter", "快门 %@", shutter) + L10n.catalogueTitle("consistency.manualExposureAdvice", fallback: "，请整卷使用手动曝光")
        case .aperture:
            return phrase("consistency.aperture", "光圈 %@", range(hint.apertureMinimum, hint.apertureMaximum) { "f/" + String(format: "%.1f", $0) })
        case .iso:
            return phrase("consistency.iso", "ISO %@", range(hint.isoMinimum, hint.isoMaximum) { String(Int($0.rounded())) }) + L10n.catalogueTitle("consistency.manualExposureAdvice", fallback: "，请整卷使用手动曝光")
        }
    }

    func toggleConsistency() {
        if showsConsistency { endConsistency() } else { showConsistency() }
    }

    /// Whether the panel shows the frames sorted by their light.
    var showsLightGroups: Bool { showsConsistency && sortsByLight }

    func toggleLightGroups() {
        sortsByLight = !showsLightGroups
        if showsConsistency { refreshConsistency() } else { showConsistency() }
    }

    func showConsistency() {
        guard consistencyRoll != nil else { return }
        showsConsistency = true
        refreshConsistency()
    }

    func showConsistency(ofRoll id: UUID) {
        guard activeRoll(id) != nil else { return }
        showsConsistency = true
        if consistencyRoll?.id == id { refreshConsistency() } else { Task { await selectRoll(id, resuming: false) } }
    }

    func endConsistency() {
        consistencyTask?.cancel()
        consistencyTask = nil
        consistencyMeasurements.removeAll()
        sortsByLight = false
        showsConsistency = false
        consistency = nil
    }

    /// Photos and their measurements change one by one while a roll is being
    /// imported or developed. One comparison afterwards is enough.
    internal func setNeedsConsistency() {
        guard showsConsistency, !consistencyIsStale else { return }
        consistencyIsStale = true
        Task { [weak self] in
            guard let self, consistencyIsStale else { return }
            refreshConsistency()
        }
    }

    internal func refreshConsistency() {
        consistencyIsStale = false
        guard showsConsistency else { return }
        guard let roll = consistencyRoll else {
            consistencyTask?.cancel()
            consistencyTask = nil
            consistency = nil
            return
        }
        if consistency?.rollID != roll.id {
            consistencyTask?.cancel()
            consistencyTask = nil
            consistencyMeasurements.removeAll()
        }
        compareConsistency(of: roll)
        measureConsistency(of: roll)
    }

    /// Every negative once, versions of a photo being one.
    private func consistencyAssets(of roll: FilmRoll) -> [FilmAsset] {
        var seen = Set<UUID>()
        return roll.assets.filter {
            $0.trashedAt == nil && $0.isSlide != true && !$0.isStitched && !isStitchPart($0)
                && seen.insert($0.familyID).inserted
        }
    }

    private func consistencySource(_ asset: FilmAsset, _ roll: FilmRoll) -> ConsistencyMeasurement.Source {
        .init(url: asset.url, orientation: asset.rawSourceOrientation, crop: asset.sourceCrop,
              aperture: asset.filmAnalysis?.manualAperture, level: asset.adjustments.scanLevel(aspect: 1.5), flatFieldRevision: roll.flatFieldProfile?.effectiveRenderRevision)
    }

    /// What the library already knows, if it was measured under the current
    /// flat field and holds everything the comparison needs.
    private func storedConsistency(_ asset: FilmAsset, _ roll: FilmRoll) -> DensityStatistics? {
        guard let analysis = asset.filmAnalysis, let statistics = analysis.densityStatistics,
              statistics.filmBaseSource != nil, statistics.apertureHighlightLinear != nil,
              analysis.sourceFlatFieldRevision == roll.flatFieldProfile?.effectiveRenderRevision else { return nil }
        return statistics
    }

    private func missingConsistency(of roll: FilmRoll) -> [FilmAsset] {
        consistencyAssets(of: roll).filter { asset in
            storedConsistency(asset, roll) == nil && !isSourceMissing(asset)
                && consistencyMeasurements[asset.id]?.source != consistencySource(asset, roll)
        }
    }

    private func compareConsistency(of roll: FilmRoll, pending: Int? = nil) {
        let scans = consistencyAssets(of: roll).enumerated().map { index, asset in
            RollScan(id: asset.id, number: index + 1,
                     statistics: storedConsistency(asset, roll) ?? consistencyMeasurements[asset.id]?.statistics,
                     isBlackAndWhite: asset.isBlackAndWhite == true)
        }
        let report = RollConsistencyReport(scans)
        let session = ConsistencySession(rollID: roll.id, report: report,
                                         pending: pending ?? missingConsistency(of: roll).count,
                                         withoutWhite: rollAnchors(of: roll).values.count(where: \.isWhite),
                                         range: sharedRangeSummary(of: roll),
                                         whiteSource: roll.borrowedWhite?.name,
                                         lights: sortsByLight ? LightGroups(report.frames) : nil)
        if session != consistency { consistency = session }
    }

    private func measureConsistency(of roll: FilmRoll) {
        guard consistencyTask == nil || consistencyTask?.isCancelled == true, consistency?.pending != 0 else { return }
        consistencyTask = Task { [weak self] in
            var shown = ContinuousClock.now
            while let self, !Task.isCancelled, let roll = rolls.first(where: { $0.id == roll.id }) {
                let missing = missingConsistency(of: roll)
                guard let asset = missing.first else { break }
                let source = consistencySource(asset, roll)
                let analysis = try? await exportPipeline.densityAnalysis(
                    for: asset, flatFieldProfile: roll.flatFieldProfile, maxDimension: 240
                )
                guard !Task.isCancelled, consistency?.rollID == roll.id else { return }
                consistencyMeasurements[asset.id] = .init(source: source, statistics: analysis?.densityStatistics)
                if ContinuousClock.now - shown > .milliseconds(250) || missing.count == 1,
                   let current = rolls.first(where: { $0.id == roll.id }) {
                    shown = .now
                    compareConsistency(of: current, pending: missing.count - 1)
                }
            }
            guard !Task.isCancelled else { return }
            self?.consistencyTask = nil
        }
    }

    private static func shutterText(_ seconds: Double) -> String {
        guard seconds > 0, seconds < 1 else { return String(format: "%.1fs", seconds) }
        let denominator = (1 / seconds).rounded()
        return "1/" + String(Int(denominator))
    }

    // MARK: Selecting frames

    func selectConsistencyFrame(_ id: UUID) { selectConsistencyFrames([id]) }

    /// All frames that are out of line, or those with one kind of difference.
    func selectConsistencyOutliers(_ issue: RollConsistencyIssue? = nil) {
        guard let report = consistency?.report else { return }
        selectConsistencyFrames((issue.map(report.frames(with:)) ?? report.outliers).map(\.id))
    }

    // MARK: Frames in similar light

    /// What was found, in a sentence.
    var lightNote: StudioMessage? {
        guard let lights = consistency?.lights else { return nil }
        if lights.measured < LightGroups.minimumFrames {
            return StudioMessage("consistency.groups.tooFew", "至少要有 %@ 张量得出颜色的画格才能分组", LightGroups.minimumFrames)
        }
        return switch lights.groups.count {
        case 0: StudioMessage("consistency.groups.none", "每张的光线都不相同")
        case 1: StudioMessage("consistency.groups.one", "只有一组光线相近的画格")
        default: StudioMessage("consistency.groups.found", "%@ 组光线相近的画格", lights.groups.count)
        }
    }

    /// The group that is selected, photo by photo.
    var selectedLightGroup: Int? {
        consistency?.lights?.groups.firstIndex { Set($0.ids) == selectedAssetIDs }
    }

    func selectLightGroup(_ index: Int) {
        guard let groups = consistency?.lights?.groups, groups.indices.contains(index) else { return }
        // The one in front is the reference, which has to be developed.
        let ids = groups[index].ids, developed = ids.filter { asset(withID: $0)?.isDeveloped == true }
        selectConsistencyFrames(developed + ids.filter { !developed.contains($0) })
    }

    /// The photo in view sets the colour for the others of its group.
    var lightMatchRefusal: StudioMessage? {
        selectedLightGroup == nil ? StudioMessage("studio.lightGroupFirst", "先选中一组，正在预览的那张作为参考") : matchRefusal(targets: matchTargets)
    }

    func matchLightGroup() {
        if let refusal = lightMatchRefusal {
            statusNotice = refusal
            return
        }
        beginMatch()
        // Similar light says nothing about the exposure.
        setMatch(brightness: false)
    }

    private func selectConsistencyFrames(_ ids: [UUID]) {
        guard let session = consistency else { return }
        let photos = ids.compactMap(asset(withID:)).filter { $0.trashedAt == nil }
        guard let first = photos.first else { return }
        let primary = photos.first { $0.id == selectedAssetID } ?? first
        // Frames behind an album, a search or a filter are brought into view.
        var visible = Set(filteredAssets.map(\.id))
        var opened = false
        if !Set(photos.map(\.id)).isSubset(of: visible) {
            opened = true
            selectedRollID = session.rollID
            selectedSection = .roll
            visible = Set(filteredAssets.map(\.id))
            if !Set(photos.map(\.id)).isSubset(of: visible) {
                searchText = ""
                libraryFilter = libraryFilter.revealing(photos)
            }
        }
        selectAssetWithoutWaiting(primary.id)
        selectedAssetIDs = Set(photos.map(\.id))
        if photos.count > 1 { statusNotice = StudioMessage("studio.select", "已选择 %@ 张", photos.count) }
        if opened {
            thumbnails.removeAll(keepingCapacity: true)
            Task { [weak self] in await self?.loadThumbnails(beforePreview: false) }
        }
    }
}

package extension RollConsistencyIssue {
    var title: String {
        let fallback = switch self {
        case .dimBase: L10n.text("片基偏暗")
        case .brightBase: L10n.text("片基偏亮")
        case .underexposed: L10n.text("曝光不足")
        case .overexposed: L10n.text("曝光过度")
        case .warm: L10n.text("偏暖")
        case .cool: L10n.text("偏冷")
        case .green: L10n.text("偏绿")
        case .magenta: L10n.text("偏品红")
        }
        return L10n.catalogueTitle("windows.consistencyIssue." + rawValue, fallback: fallback)
    }
}

package extension RollConsistencyFrame {
    static func text(baseDensity value: Double) -> String { signed(value, digits: 2) + " D" }
    static func text(exposure value: Double) -> String { signed(value, digits: 1) + " EV" }
    static func text(warmth value: Double) -> String { signed(value, digits: 0) + " mired" }
    static func text(tint value: Double) -> String { signed(value, digits: 0) + " CC" }

    private static func signed(_ value: Double, digits: Int) -> String {
        let text = String(format: "%.\(digits)f", abs(value))
        let isZero = !text.contains { "123456789".contains($0) }
        return (isZero ? "" : value < 0 ? "−" : "+") + text
    }
}

package extension LightGroup {
    static func letter(_ index: Int) -> String {
        index < 26 ? String(UnicodeScalar(UInt8(65 + index))) : String(index + 1)
    }

    var frames: String {
        L10n.catalogueTitle("windows.consistency.groups.frames", fallback: "第 %@ 格").replacingOccurrences(
            of: "%@", with: spans.joined(separator: L10n.catalogueTitle("windows.consistency.groups.separator", fallback: "、")))
    }

    var count: String {
        L10n.catalogueTitle("windows.consistency.groups.count", fallback: "%@ 张").replacingOccurrences(of: "%@", with: String(ids.count))
    }
}
