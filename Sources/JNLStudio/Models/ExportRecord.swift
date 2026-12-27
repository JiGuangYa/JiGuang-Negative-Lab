import Foundation
import JNLCore

/// What the last exported file of a photo looks like. Kept with the photo, so
/// it outlives the export queue.
package struct ExportRecord: Codable, Hashable, Sendable {
    package var date: Date
    package var url: URL
    /// Digest of everything the photographer set that shows in the picture.
    package var edits: String
    /// What had been measured. JNL measures again on its own, so this is
    /// compared with a tolerance, and only when both sides are known.
    package var measured: ExportMeasurement? = nil
    /// Size of the original. A replaced scan gives another picture.
    package var source: String? = nil
    /// Absent for all prior and RGB exports.
    package var grayscale: Bool? = nil
    /// The selected roll-edge snapshot at export time. Missing keeps old
    /// records compatible and means no roll mount was used.
    package var filmEdgeSourceFingerprint: String? = nil

    package init(date: Date, url: URL, edits: String, measured: ExportMeasurement? = nil, source: String? = nil,
                 filmEdgeSourceFingerprint: String? = nil) {
        self.date = date
        self.url = url
        self.edits = edits
        self.measured = measured
        self.source = source
        self.filmEdgeSourceFingerprint = filmEdgeSourceFingerprint
    }

    /// Whether a file made from `other` would show the same picture.
    package func shows(_ other: ExportRecord) -> Bool {
        guard edits == other.edits, grayscale == other.grayscale,
              filmEdgeSourceFingerprint == other.filmEdgeSourceFingerprint else { return false }
        if let source, let now = other.source, source != now { return false }
        if let measured, let now = other.measured, measured.differs(from: now) { return false }
        return true
    }
}

package struct ExportMeasurement: Codable, Hashable, Sendable {
    package var aperture: NormalizedRect
    package var base: RGBValue
    package var maximum: RGBValue

    /// About 0.013 D. Two measurements of one scan stay below it.
    static let tolerance = 0.03
    static let apertureTolerance = 0.006

    func differs(from other: Self) -> Bool {
        func far(_ a: RGBValue, _ b: RGBValue) -> Bool {
            [(a.red, b.red), (a.green, b.green), (a.blue, b.blue)].contains {
                abs($0 - $1) > Self.tolerance * max(abs($0), abs($1), 1e-6)
            }
        }
        let a = aperture, b = other.aperture
        return far(base, other.base) || far(maximum, other.maximum)
            || [a.x - b.x, a.y - b.y, a.maxX - b.maxX, a.maxY - b.maxY].contains { abs($0) > Self.apertureTolerance }
    }
}

package enum ExportState: String, CaseIterable, Codable, Identifiable, Sendable {
    case never, current, changed

    package var id: String { rawValue }

    package var title: String {
        let fallback = switch self {
        case .never: L10n.text("未导出")
        case .current: L10n.text("导出后未改")
        case .changed: L10n.text("导出后改过")
        }
        return L10n.catalogueTitle("export.state." + rawValue, fallback: fallback)
    }
}

package extension ExportRecord {
    /// The photo as these values render it. Ratings, labels, notes and names
    /// are left out: they do not show in the picture.
    init(
        of asset: FilmAsset, hasColorLook: Bool, flatField: UUID?, rollBase: RGBValue?,
        date: Date = .distantPast, url: URL? = nil, filmEdgeSourceFingerprint: String? = nil
    ) {
        var adjustments = asset.adjustments.rendered.thumbnailAdjustments
        adjustments.pausedSections = nil
        // Different ways to write down that nothing was done.
        if adjustments.healSpots?.isEmpty == true { adjustments.healSpots = nil }
        if adjustments.rotationQuarterTurns == 0 { adjustments.rotationQuarterTurns = nil }
        if adjustments.isHorizontallyFlipped == false { adjustments.isHorizontallyFlipped = nil }
        if adjustments.straightenDegrees == 0 { adjustments.straightenDegrees = nil }
        if adjustments.keystoneVertical == 0 { adjustments.keystoneVertical = nil }
        if adjustments.keystoneHorizontal == 0 { adjustments.keystoneHorizontal = nil }
        let edits = ExportedEdits(
            isDeveloped: asset.isDeveloped, isSlide: asset.isSlide, adjustments: adjustments, sourceCrop: asset.sourceCrop,
            orientation: asset.rawSourceOrientation, aperture: asset.filmAnalysis?.manualAperture,
            level: asset.filmAnalysis?.manualApertureLevel, hasColorLook: hasColorLook, flatField: flatField
        )
        let info = asset.originalFileInfo
        self.init(
            date: date, url: url ?? asset.url, edits: edits.digest,
            measured: ExportMeasurement(asset, rollBase: rollBase),
            source: info.flatMap { info in
                info.byteCount.map { bytes in
                    // An editor saves a plain TIFF again with the same size.
                    let saved = asset.isRetouched ? info.modifiedAt.map { "@\(Int($0.timeIntervalSince1970))" } ?? "" : ""
                    return "\(info.width)x\(info.height):\(bytes)" + saved
                }
            }, filmEdgeSourceFingerprint: filmEdgeSourceFingerprint
        )
    }

    init(_ job: ExportJob, date: Date) {
        self.init(
            of: job.asset, hasColorLook: job.colorLook != nil, flatField: job.flatFieldProfile?.effectiveRenderRevision,
            rollBase: job.rollDensityReference?.filmBaseLinear, date: date, url: job.destinationURL
        )
        grayscale = job.recipe.grayscale
    }
}

private extension ExportMeasurement {
    init?(_ asset: FilmAsset, rollBase: RGBValue?) {
        guard asset.isConverted, asset.isSlide != true, let analysis = asset.filmAnalysis, analysis.version == FilmAnalysis.currentVersion else { return nil }
        if asset.adjustments.resolvedNegativeConversionMethod == .densityV1 {
            guard let statistics = analysis.densityStatistics else { return nil }
            self.init(aperture: analysis.effectiveAperture, base: rollBase ?? statistics.filmBaseLinear,
                      maximum: statistics.maximumDensityLinear)
        } else {
            self.init(aperture: analysis.effectiveAperture, base: analysis.high, maximum: analysis.low)
        }
    }
}

private struct ExportedEdits: Encodable {
    var isDeveloped: Bool
    var isSlide: Bool?
    var adjustments: FilmAdjustments
    var sourceCrop: NormalizedRect?
    var orientation: RAWSourceOrientation?
    var aperture: NormalizedRect?
    var level: ScanLevel?
    var hasColorLook: Bool
    var flatField: UUID?

    /// The same on both platforms and in every session, unlike `Hasher`. New
    /// optional settings are absent while unused, so an update of JNL does
    /// not turn every exported photo into a changed one.
    var digest: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return "" }
        // A slider that comes back to zero from below.
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: ":-0,", with: ":0,").replacingOccurrences(of: ":-0}", with: ":0}")
        // FNV-1a, twice.
        var a: UInt64 = 0xcbf2_9ce4_8422_2325, b: UInt64 = 0x9e37_79b9_7f4a_7c15
        for byte in text.utf8 {
            a = (a ^ UInt64(byte)) &* 0x100_0000_01b3
            b = (b ^ UInt64(byte)) &* 0x100_0000_01b3
            b ^= b >> 29
        }
        func hex(_ value: UInt64) -> String {
            let digits = String(value, radix: 16)
            return String(repeating: "0", count: 16 - digits.count) + digits
        }
        return hex(a) + hex(b)
    }
}
