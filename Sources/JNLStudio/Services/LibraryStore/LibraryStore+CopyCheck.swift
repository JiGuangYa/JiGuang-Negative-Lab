import Foundation
import JNLCore

/// Lives only while the sheet is open. Pin the named photo even if more files
/// arrive over tether. Only the explicit blank action measures illumination.
package struct CopyCheck: Codable, Sendable {
    package let assetID: UUID
    package let filename: String
    package var total: Int = 0
    package var completed: Int = 0
    package var unreadable: Int = 0
    package var compared: Int?
    package var result: String?
    package var locations: [String] = []
    package var differenceEV: String?
}

package extension LibraryStore {
    func openCopyCheck(tethered: Bool = false) {
        guard let id = tethered ? tether?.latestID : selectedAssetID,
              let asset = asset(withID: id), asset.trashedAt == nil else { return }
        closeCopyCheck()
        copyCheck = CopyCheck(assetID: id, filename: asset.filename)
    }

    func closeCopyCheck() {
        cancelCopyCheck()
        copyCheck = nil
    }

    func cancelCopyCheck() {
        copyCheckTask?.cancel()
        copyCheckTask = nil
        if let check = copyCheck {
            copyCheck = CopyCheck(assetID: check.assetID, filename: check.filename, result: "copyCheck.cancelled")
        }
    }

    func measureCopy(blank: Bool) {
        guard copyCheckTask == nil, let check = copyCheck else { return }
        guard let photo = asset(withID: check.assetID), photo.trashedAt == nil,
              let roll = activeRolls.first(where: { $0.assets.contains { $0.id == photo.id } }) else {
            copyCheck = CopyCheck(assetID: check.assetID, filename: check.filename, result: "copyCheck.changed")
            return
        }
        var photos = [photo]
        if !blank {
            // One physical exposure at most once, including splits and virtual
            // versions. A stitch has no single optical centre.
            var seen = Set([photo.familyID]), files = Set([photo.url.standardizedFileURL])
            for other in roll.assets where other.trashedAt == nil && !other.isStitched && !isStitchPart(other) {
                guard other.isSlide == photo.isSlide, other.isBlackAndWhite == photo.isBlackAndWhite,
                      other.rawSourceOrientation == photo.rawSourceOrientation,
                      other.rawEXIFOrientation == photo.rawEXIFOrientation,
                      other.sourceCrop == photo.sourceCrop, StudioGeometry.isRAW(other.url) == StudioGeometry.isRAW(photo.url),
                      seen.insert(other.familyID).inserted, files.insert(other.url.standardizedFileURL).inserted else { continue }
                photos.append(other)
            }
        }
        guard !photo.isStitched, !isStitchPart(photo) else {
            copyCheck = CopyCheck(assetID: photo.id, filename: photo.filename, result: "copyCheck.single")
            return
        }
        copyCheck = CopyCheck(assetID: photo.id, filename: photo.filename, total: photos.count)
        copyCheckTask = Task { [weak self] in
            await self?.readCopyScans(photos, rollID: roll.id, blank: blank)
        }
    }
}

private extension LibraryStore {
    func readCopyScans(_ photos: [FilmAsset], rollID: UUID, blank: Bool) async {
        guard var check = copyCheck, !Task.isCancelled else { return }
        let reference = photos[0]
        // Keep even the initial file checks off the UI thread. A missing
        // volume may take a long time to answer.
        let probe = platform.sourceProbe
        let before = await SourceAnswers.look(at: photos, identifying: true, probe: probe)
        var metadata: ImageMetadata?
        var readings = [CopyFocus]()
        var light: BlankLight?
        var anchorReadable = false, anchorMeasured = false
        for (index, asset) in photos.enumerated() {
            guard !Task.isCancelled else { return }
            defer {
                if !Task.isCancelled { copyCheck?.completed = index + 1 }
            }
            guard before.identities[asset.id] != nil else { check.unreadable += 1; continue }
            let tags = await exportPipeline.metadata(for: asset.url)
            guard !Task.isCancelled else { return }
            if let metadata {
                guard metadata.pixelWidth == tags.pixelWidth, metadata.pixelHeight == tags.pixelHeight,
                      metadata.flatFieldCaptureSignature.isCompatible(with: tags.flatFieldCaptureSignature),
                      metadata.densityScanSession == tags.densityScanSession else { continue }
            } else { metadata = tags }
            do {
                let scan = try await exportPipeline.scanMap(for: asset, flatFieldProfile: nil, longEdge: ScanCheck.longEdge)
                try Task.checkCancellation()
                var analysis = asset.filmAnalysis
                if analysis == nil {
                    analysis = try await exportPipeline.densityAnalysis(for: asset, flatFieldProfile: nil, maxDimension: 240)
                }
                try Task.checkCancellation()
                if index == 0 { anchorReadable = true }
                guard let analysis, analysis.hasDetectedAperture else { continue }
                let frame = ScanFraming(asset.adjustments, analysis: analysis, aspect: Double(scan.width) / Double(scan.height))
                if blank {
                    light = await Self.blankMeasurement(scan, frame)
                } else if let focus = await Self.focusMeasurement(scan, frame) {
                    readings.append(focus)
                    if index == 0 { anchorMeasured = true }
                }
            } catch { check.unreadable += 1 }
        }
        guard !Task.isCancelled else { return }
        // Recheck even the earlier files. A replacement at the same path,
        // relink, rotation or new aperture invalidates the entire comparison.
        let report = await Self.focusReport(readings)
        let after = await SourceAnswers.look(at: photos, identifying: true, probe: probe)
        guard !Task.isCancelled else { return }
        copyCheckTask = nil
        let current = Dictionary((activeRoll(rollID)?.assets ?? []).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        guard before.identities == after.identities,
              photos.allSatisfy({ old in current[old.id].map { old.sameCopySource(as: $0) } == true }) else {
            copyCheck = CopyCheck(assetID: reference.id, filename: reference.filename, result: "copyCheck.changed")
            return
        }
        check.completed = check.total
        func label(_ place: ScanLocation) -> String {
            let a = reference.adjustments
            return "copyCheck." + place.oriented(turns: a.rotationQuarterTurns ?? 0, flipped: a.isHorizontallyFlipped == true).rawValue
        }
        if !anchorReadable {
            check.result = "copyCheck.unreadable"
        } else if blank {
            if let light {
                check.result = light.darkSide == nil ? "copyCheck.even" : "copyCheck.dimmer"
                if let side = light.darkSide { check.locations = [label(side)] }
                check.differenceEV = String(format: "%.2f", light.differenceEV)
            } else {
                check.result = "copyCheck.blankNeeded"
            }
        } else {
            check.compared = report.count
            if anchorMeasured, let corners = report.corners {
                check.result = corners.isEmpty ? "copyCheck.equal" : "copyCheck.weaker"
                check.locations = corners.map(label)
            } else {
                check.result = "copyCheck.detail"
            }
        }
        copyCheck = check
    }

    @concurrent nonisolated static func focusReport(_ readings: [CopyFocus]) async -> (count: Int, corners: [ScanLocation]?) {
        CopyFocus.report(readings)
    }

    @concurrent nonisolated static func focusMeasurement(_ scan: ScanMap, _ frame: ScanFraming) async -> CopyFocus? {
        CopyFocus(scan, framing: frame)
    }

    @concurrent nonisolated static func blankMeasurement(_ scan: ScanMap, _ frame: ScanFraming) async -> BlankLight? {
        BlankLight(scan, framing: frame)
    }
}

private extension FilmAsset {
    /// An auto-export or rating may finish during capture without moving any
    /// of the measured pixels. Only the source and measurement geometry count.
    func sameCopySource(as current: Self) -> Bool {
        let a = adjustments, b = current.adjustments
        return current.trashedAt == nil && url == current.url && familyID == current.familyID
            && rawSourceOrientation == current.rawSourceOrientation && rawEXIFOrientation == current.rawEXIFOrientation
            && dngPreviewRevision == current.dngPreviewRevision && sourceCrop == current.sourceCrop
            && isSlide == current.isSlide && isBlackAndWhite == current.isBlackAndWhite
            && isStitched == current.isStitched && stitchedInto == current.stitchedInto
            && filmAnalysis == current.filmAnalysis && a.scanLevel(aspect: 1) == b.scanLevel(aspect: 1)
            && a.rotationQuarterTurns == b.rotationQuarterTurns && a.isHorizontallyFlipped == b.isHorizontallyFlipped
            && a.crop == b.crop
    }
}
