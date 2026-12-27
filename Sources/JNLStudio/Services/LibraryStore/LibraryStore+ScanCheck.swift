import Foundation
import JNLCore

/// A measurement kept while the app runs. The library does not hold it: a
/// better one in the next version starts from the files again.
struct MeasuredScan {
    struct Source: Equatable {
        let url: URL
        let orientation: RAWSourceOrientation?
        let crop: NormalizedRect?
        let aperture: NormalizedRect?
        let level: ScanLevel?
        let isPositive: Bool
    }

    let source: Source
    /// nil if the scan could not be read.
    let check: ScanCheck?
}

package extension ScanWarning {
    /// A word or two for a crowded bar.
    var brief: String {
        switch self {
        case .clipped: L10n.catalogueTitle("windows.scan.brief.clipped", fallback: "翻拍过曝")
        case .underexposed: L10n.catalogueTitle("windows.scan.brief.underexposed", fallback: "翻拍欠曝")
        case .soft: L10n.catalogueTitle("windows.scan.brief.soft", fallback: "可能失焦")
        case .exposureChanged: L10n.catalogueTitle("windows.scan.brief.exposureChanged", fallback: "曝光有变化")
        case .rollExposureHint: L10n.catalogueTitle("windows.scan.brief.rollExposureHint", fallback: "整卷曝光有变化")
        }
    }

    var title: String {
        switch self {
        case .clipped: L10n.catalogueTitle("windows.scan.clipped", fallback: "翻拍过曝，部分片基已经溢出")
        case .underexposed: L10n.catalogueTitle("windows.scan.underexposed", fallback: "翻拍欠曝，片基太暗")
        case .soft: L10n.catalogueTitle("windows.scan.soft", fallback: "明显不如整卷清晰，翻拍可能失焦")
        case .exposureChanged: L10n.catalogueTitle("windows.scan.exposureChanged", fallback: "这一张的翻拍曝光和前面不同，底片还在翻拍台上，可以现在重拍")
        case .rollExposureHint: L10n.catalogueTitle("windows.scan.rollExposureHint", fallback: "整卷翻拍曝光有变化。请查看整卷一致性，之后整卷使用手动曝光")
        }
    }
}

// MARK: - Hints about the scans, measured while nothing else is going on

package extension LibraryStore {
    /// What a scan suffers from, all versions of a photo alike.
    func scanWarnings(of asset: FilmAsset) -> [ScanWarning] { scanWarnings[asset.familyID] ?? [] }

    /// One line for a tooltip. nil without warnings.
    func scanWarningText(of asset: FilmAsset) -> String? {
        let warnings = scanWarnings(of: asset)
        return warnings.isEmpty ? nil : warnings.map(\.title).joined(separator: "\n")
    }

    /// The photo that came in last from the camera, while the film still lies
    /// on the stand.
    var tetheredWarnings: [ScanWarning] {
        guard let latest = tether?.latestID.flatMap(asset(withID:)),
              let roll = activeRoll(tether?.rollID), latest.trashedAt == nil else { return [] }
        var warnings = scanWarnings(of: latest).filter { $0 != .rollExposureHint }
        var seen = Set<UUID>()
        let sessionIDs = tether?.receivedIDs ?? []
        let scans = roll.assets.filter { asset in
            guard sessionIDs.contains(asset.id), asset.trashedAt == nil, asset.isSlide != true,
                  !asset.isVirtualCopy, !asset.isVirtualFrame, !asset.isStitched, !isStitchPart(asset),
                  seen.insert(asset.familyID).inserted else { return false }
            return true
        }.map { asset in
            RollScan(id: asset.id, number: 0, statistics: asset.filmAnalysis?.densityStatistics,
                     isBlackAndWhite: asset.isBlackAndWhite == true, exposureSessionID: tether?.id)
        }
        if let hint = RollConsistencyReport(scans).exposureHint, hint.changedFrameIDs.contains(latest.id) {
            warnings.append(.exposureChanged)
        }
        return warnings
    }

    /// Looks through the roll in view, one photo at a time. The app starts
    /// this once; it waits for whatever the user is doing.
    func startScanChecks() {
        guard scanCheckTask == nil else { return }
        scanCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                let worked = await self?.checkNextScan()
                guard let worked else { return }
                try? await Task.sleep(for: .milliseconds(worked ? 50 : 1_500))
            }
        }
    }

    /// False if there was nothing to do, or no time for it.
    @discardableResult
    internal func checkNextScan() async -> Bool {
        guard !isBusyForScanChecks, let (asset, roll) = nextScanToCheck else { return false }
        let source = scanSource(asset)
        let check = await measureScan(asset)
        guard !Task.isCancelled else { return false }
        scanChecks[asset.familyID] = MeasuredScan(source: source, check: check)
        updateScanWarnings(ofRoll: roll)
        return true
    }

    private var isBusyForScanChecks: Bool {
        isRendering || isBatchRunning || isImporting || exportQueueTask != nil || retakeTask != nil || consistencyTask != nil
            || Date.now.timeIntervalSince(lastUndoRegistration) < 1
    }

    private func scanSource(_ asset: FilmAsset) -> MeasuredScan.Source {
        .init(url: asset.url, orientation: asset.rawSourceOrientation, crop: asset.sourceCrop,
              aperture: asset.filmAnalysis?.manualAperture, level: asset.adjustments.scanLevel(aspect: 1.5), isPositive: asset.isSlide == true)
    }

    /// The newest photo from the camera first, then the one in view.
    private var nextScanToCheck: (FilmAsset, UUID)? {
        func next(_ roll: FilmRoll, first id: UUID?) -> FilmAsset? {
            let photos = roll.assets.lazy.filter { [self] asset in
                asset.trashedAt == nil && asset.copyOf == nil && !isSourceMissing(asset)
                    && scanChecks[asset.familyID]?.source != scanSource(asset)
            }
            return photos.first { $0.id == id } ?? photos.first
        }
        for (roll, id) in [(activeRoll(tether?.rollID), tether?.latestID), (rollInView, selectedAssetID)] {
            if let roll, let photo = next(roll, first: id) { return (photo, roll.id) }
        }
        return nil
    }

    private func measureScan(_ asset: FilmAsset) async -> ScanCheck? {
        // The flat field changes how bright a pixel is, not whether it clipped.
        guard let scan = try? await exportPipeline.scanMap(for: asset, flatFieldProfile: nil, longEdge: ScanCheck.longEdge) else { return nil }
        var analysis = asset.filmAnalysis
        if analysis?.densityStatistics == nil || analysis?.sourceFlatFieldRevision != nil {
            var plain = asset
            // Measured afresh: what is stored was measured with the field.
            plain.filmAnalysis = analysis?.manualAperture == nil ? nil : analysis
            plain.filmAnalysis?.densityStatistics = nil
            analysis = try? await exportPipeline.densityAnalysis(for: plain, flatFieldProfile: nil, maxDimension: 240)
        }
        guard let analysis else { return nil }
        let frame = ScanFraming(asset.adjustments, analysis: analysis, aspect: Double(scan.width) / Double(scan.height)).levelArea
        let statistics = analysis.densityStatistics, isPositive = asset.isSlide == true
        let base = statistics?.filmBaseSource == .filmBorder ? statistics?.filmBaseLinear : nil
        return await Task.detached(priority: .utility) {
            ScanCheck(scan, frame: frame, base: base, isPositive: isPositive)
        }.value
    }

    /// How sharp a photo has to be depends on the others of its roll.
    private func updateScanWarnings(ofRoll id: UUID) {
        guard let roll = activeRoll(id) else { return }
        var checks: [UUID: ScanCheck] = [:]
        for asset in roll.assets where asset.trashedAt == nil { checks[asset.familyID] = scanChecks[asset.familyID]?.check }
        let found = ScanCheck.warnings(checks)
        var warnings = scanWarnings
        for asset in roll.assets { warnings[asset.familyID] = found[asset.familyID] }
        let scans = roll.assets.enumerated().compactMap { index, asset -> RollScan? in
            guard asset.trashedAt == nil, asset.isSlide != true, !asset.isStitched, !isStitchPart(asset) else { return nil }
            return RollScan(id: asset.id, number: index + 1, statistics: asset.filmAnalysis?.densityStatistics,
                            isBlackAndWhite: asset.isBlackAndWhite == true)
        }
        if RollConsistencyReport(scans).exposureHint != nil, let first = scans.first {
            warnings[first.id, default: []].append(.rollExposureHint)
        }
        if warnings != scanWarnings { scanWarnings = warnings }
    }
}
