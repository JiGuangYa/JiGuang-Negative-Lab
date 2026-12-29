import Foundation

/// Selects the physical model used to turn a captured negative into a positive.
///
/// `adaptiveLegacy` preserves JNL 0.14 and earlier renders. `densityV1` works in
/// relative optical density using the clear film base as Dmin and either a
/// sampled fully-exposed leader or a robust per-frame estimate as Dmax.
public enum NegativeConversionMethod: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case densityV1
    case adaptiveLegacy

    public var id: String { rawValue }
}

/// A reference sampled from the untouched linear scan before inversion.
/// The optional point is informative and only belongs to `sourceAssetID`; the
/// RGB value itself can be synchronized safely across a roll captured with a
/// fixed camera exposure and light source.
public struct DensityReference: Codable, Hashable, Sendable {
    public var linearRGB: RGBValue
    public var point: NormalizedPoint?
    public var sourceAssetID: UUID?
    /// The exact input correction present when the linear sample was read.
    /// nil means no flat field and remains compatible with v0.15 libraries.
    public var sourceFlatFieldRevision: UUID?
    public var sampledAt: Date
    /// Taken over from the other frames, see `RollWhiteReference` and
    /// `SharedDensityRange`, instead of
    /// being sampled by hand. Absent otherwise.
    public var isRollWhite: Bool?

    public init(
        linearRGB: RGBValue,
        point: NormalizedPoint? = nil,
        sourceAssetID: UUID? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        sampledAt: Date = .now
    ) {
        self.linearRGB = linearRGB.sanitizedLinearReference
        self.point = point?.clamped()
        self.sourceAssetID = sourceAssetID
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
        self.sampledAt = sampledAt
    }

    public func withoutSpatialMarker() -> DensityReference {
        var copy = self
        copy.point = nil
        return copy
    }
}

/// Row-major 3×3 transform applied to relative dye densities. Identity leaves
/// camera RGB untouched. The type is public so calibrated camera/light/film
/// profiles can be added without changing the persisted schema again.
public struct DensityCrosstalkMatrix: Codable, Hashable, Sendable {
    public var row0: RGBValue
    public var row1: RGBValue
    public var row2: RGBValue

    public init(row0: RGBValue, row1: RGBValue, row2: RGBValue) {
        self.row0 = row0
        self.row1 = row1
        self.row2 = row2
    }

    public static let identity = DensityCrosstalkMatrix(
        row0: RGBValue(red: 1, green: 0, blue: 0),
        row1: RGBValue(red: 0, green: 1, blue: 0),
        row2: RGBValue(red: 0, green: 0, blue: 1)
    )

    /// Rejects non-finite/singular matrices and normalizes every row so a
    /// neutral density remains neutral. This gate protects measured profiles
    /// and imported JSON.
    public var validatedForDensity: DensityCrosstalkMatrix {
        let values = [
            row0.red, row0.green, row0.blue,
            row1.red, row1.green, row1.blue,
            row2.red, row2.green, row2.blue
        ]
        guard values.allSatisfy(\.isFinite) else { return .identity }
        let sum0 = row0.red + row0.green + row0.blue
        let sum1 = row1.red + row1.green + row1.blue
        let sum2 = row2.red + row2.green + row2.blue
        guard abs(sum0) > 1e-6, abs(sum1) > 1e-6, abs(sum2) > 1e-6 else { return .identity }
        let normalized = DensityCrosstalkMatrix(
            row0: RGBValue(red: row0.red / sum0, green: row0.green / sum0, blue: row0.blue / sum0),
            row1: RGBValue(red: row1.red / sum1, green: row1.green / sum1, blue: row1.blue / sum1),
            row2: RGBValue(red: row2.red / sum2, green: row2.green / sum2, blue: row2.blue / sum2)
        )
        let determinant = normalized.row0.red * (
            normalized.row1.green * normalized.row2.blue
                - normalized.row1.blue * normalized.row2.green
        ) - normalized.row0.green * (
            normalized.row1.red * normalized.row2.blue
                - normalized.row1.blue * normalized.row2.red
        ) + normalized.row0.blue * (
            normalized.row1.red * normalized.row2.green
                - normalized.row1.green * normalized.row2.red
        )
        return determinant.isFinite && abs(determinant) >= 1e-6 ? normalized : .identity
    }

    public func applying(to value: RGBValue, strength: Double = 1) -> RGBValue {
        let amount = min(1, max(0, strength.isFinite ? strength : 0))
        let transformed = RGBValue(
            red: row0.red * value.red + row0.green * value.green + row0.blue * value.blue,
            green: row1.red * value.red + row1.green * value.green + row1.blue * value.blue,
            blue: row2.red * value.red + row2.green * value.green + row2.blue * value.blue
        )
        return RGBValue(
            red: value.red + (transformed.red - value.red) * amount,
            green: value.green + (transformed.green - value.green) * amount,
            blue: value.blue + (transformed.blue - value.blue) * amount
        )
    }
}

/// Physical references shared by frames from one fixed-exposure scan session.
/// A base sample alone already improves orange-mask normalization; a maximum-
/// density sample from a fully exposed leader makes the entire roll absolute.
public struct DensityCalibration: Codable, Hashable, Sendable {
    public var filmBase: DensityReference?
    public var maximumDensity: DensityReference?
    public var crosstalkMatrix: DensityCrosstalkMatrix?
    public var crosstalkStrength: Double?
    /// Per-channel density slopes relative to green, fitted from a ColorChecker.
    public var channelSlope: RGBValue?
    /// How well the chart calibration fits; informational.
    public var colorChart: ColorChartFit?
    /// How much denser than the densest part of the picture white is, as a
    /// factor on the density range. Keeps a quiet or dark scene from being
    /// stretched to white. Missing means 1; a chart calibration, which is
    /// anchored at white, ignores it.
    public var whiteHeadroom: Double?
    /// Chosen while developing instead of by hand. Absent otherwise.
    public var isHeadroomAutomatic: Bool?

    public static let headroomRange = 1.0...3.0

    public init(
        filmBase: DensityReference? = nil,
        maximumDensity: DensityReference? = nil,
        crosstalkMatrix: DensityCrosstalkMatrix? = nil,
        crosstalkStrength: Double? = nil,
        channelSlope: RGBValue? = nil,
        colorChart: ColorChartFit? = nil,
        whiteHeadroom: Double? = nil
    ) {
        self.whiteHeadroom = whiteHeadroom.flatMap(Self.headroom)
        self.filmBase = filmBase
        self.maximumDensity = maximumDensity
        self.crosstalkMatrix = crosstalkMatrix
        self.crosstalkStrength = crosstalkStrength.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        self.channelSlope = channelSlope
        self.colorChart = colorChart
    }

    public var hasColorChartCalibration: Bool {
        crosstalkMatrix != nil && channelSlope != nil
    }

    /// The value to store, nil for no headroom.
    public static func headroom(_ value: Double) -> Double? {
        guard value.isFinite, value > headroomRange.lowerBound + 0.001 else { return nil }
        return min(headroomRange.upperBound, value)
    }

    public var resolvedHeadroom: Double {
        hasColorChartCalibration ? 1 : whiteHeadroom.flatMap(Self.headroom) ?? 1
    }

    /// Replaces only the chart calibration, keeping Dmin/Dmax references.
    public func settingColorChart(
        matrix: DensityCrosstalkMatrix?,
        channelSlope: RGBValue?,
        strength: Double?,
        fit: ColorChartFit?
    ) -> DensityCalibration {
        var copy = self
        copy.crosstalkMatrix = matrix
        copy.channelSlope = channelSlope
        copy.crosstalkStrength = strength.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        copy.colorChart = fit
        return copy
    }

    /// True when nothing is left to store.
    public var isEmpty: Bool {
        filmBase == nil && maximumDensity == nil && crosstalkMatrix == nil && channelSlope == nil && whiteHeadroom == nil
    }

    /// Without what was chosen for this one frame while developing it.
    public var withoutAutomaticValues: DensityCalibration {
        var copy = withoutRollWhite
        if copy.isHeadroomAutomatic == true { copy.setHeadroom(nil) }
        return copy
    }

    public mutating func setHeadroom(_ value: Double?, isAutomatic: Bool = false) {
        whiteHeadroom = value.flatMap(Self.headroom)
        isHeadroomAutomatic = whiteHeadroom != nil && isAutomatic ? true : nil
    }

    /// What was taken over from the roll belongs to one frame only.
    public var withoutRollWhite: DensityCalibration {
        var copy = self
        if copy.maximumDensity?.isRollWhite == true { copy.maximumDensity = nil }
        if copy.filmBase?.isRollWhite == true { copy.filmBase = nil }
        return copy
    }

    public var hasAnyManualReference: Bool {
        filmBase != nil || maximumDensity != nil
    }

    public var hasTwoPointCalibration: Bool {
        filmBase != nil && maximumDensity != nil
    }

    public func filmBaseReference(for flatFieldRevision: UUID?) -> DensityReference? {
        guard filmBase?.sourceFlatFieldRevision == flatFieldRevision else { return nil }
        return filmBase
    }

    public func maximumDensityReference(for flatFieldRevision: UUID?) -> DensityReference? {
        guard maximumDensity?.sourceFlatFieldRevision == flatFieldRevision else { return nil }
        return maximumDensity
    }

    public func hasAnyManualReference(for flatFieldRevision: UUID?) -> Bool {
        filmBaseReference(for: flatFieldRevision) != nil
            || maximumDensityReference(for: flatFieldRevision) != nil
    }

    public func hasTwoPointCalibration(for flatFieldRevision: UUID?) -> Bool {
        filmBaseReference(for: flatFieldRevision) != nil
            && maximumDensityReference(for: flatFieldRevision) != nil
    }

    /// Keeps physical RGB references while removing coordinates belonging to a
    /// different source frame (preset export and virtual-frame creation).
    public var withoutSpatialMarkers: DensityCalibration {
        var copy = self
        copy.filmBase = filmBase?.withoutSpatialMarker()
        copy.maximumDensity = maximumDensity?.withoutSpatialMarker()
        return copy
    }
}

/// Where a frame's automatic film-base (Dmin) anchor came from.
public enum DensityFilmBaseSource: String, Codable, Hashable, Sendable {
    /// A uniform band outside a detected picture aperture that touches the
    /// image edge and is brighter than everything inside the picture.
    case filmBorder
    /// No trustworthy border was visible, so the brightest pixels inside the
    /// picture stand in for the base. That is a lower bound on the real base
    /// (the darkest scene tone, not clear film) and is usually too dense.
    case frameHighlight
}

/// How a frame's automatic maximum-density (Dmax) anchor was chosen.
public enum DensityMaximumSource: String, Codable, Hashable, Sendable {
    /// The densest 1% of the picture.
    case densestRegion
    /// The densest region was coloured (a sunset sky, a lamp shade); a nearly
    /// as dense neutral highlight supplied the channel balance instead.
    case neutralHighlight
    /// Written only by 0.17 development builds, which also limited the tint of
    /// a coloured densest region without a neutral highlight. That proved
    /// unsafe for shaded coloured surfaces; the value is kept so such stored
    /// analyses still decode.
    case chromaLimited
}

/// Camera identity and copy settings. The absolute base needs an exact
/// match. Only a checked exposure series may span shutter or ISO changes.
public struct DensityScanSession: Codable, Hashable, Sendable {
    public var camera: String?
    public var exposureTimeSeconds: Double?
    public var apertureFNumber: Double?
    public var isoSpeed: Double?

    public init(
        camera: String? = nil,
        exposureTimeSeconds: Double? = nil,
        apertureFNumber: Double? = nil,
        isoSpeed: Double? = nil
    ) {
        let trimmed = camera?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.camera = trimmed?.isEmpty == false ? trimmed : nil
        self.exposureTimeSeconds = Self.positive(exposureTimeSeconds)
        self.apertureFNumber = Self.positive(apertureFNumber)
        self.isoSpeed = Self.positive(isoSpeed)
    }

    /// nil when nothing identifying is known.
    public var identifying: DensityScanSession? {
        camera == nil && exposureTimeSeconds == nil && apertureFNumber == nil && isoSpeed == nil ? nil : self
    }

    private static func positive(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0 else { return nil }
        return value
    }
}

/// Robust automatic anchors measured from Float32 linear scan data. Keeping
/// these separate from legacy perceptual percentiles avoids 8-bit dark-end
/// quantization before the logarithm is evaluated.
public struct DensityStatistics: Codable, Hashable, Sendable {
    public var filmBaseLinear: RGBValue
    public var maximumDensityLinear: RGBValue
    public var apertureSampleCount: Int
    public var filmBaseSampleCount: Int
    /// nil for analyses written before the border was verified (0.15–0.17
    /// pre-release); such statistics render unchanged but never feed or
    /// receive a roll-level base.
    public var filmBaseSource: DensityFilmBaseSource?
    /// Per-channel 99.5th percentile of the picture, excluding illuminated
    /// holes. Clear base can never be darker than this, so it is the test an
    /// external (roll-level) base must pass for this frame.
    public var apertureHighlightLinear: RGBValue?
    public var maximumDensitySource: DensityMaximumSource?
    /// The film base the Dmax chroma check was measured against: the frame's
    /// own border, or a roll base supplied at analysis time. nil when no
    /// trustworthy base was available and the plain densest region was kept.
    public var maximumDensityBaseLinear: RGBValue?
    /// The signal of the darkest tones of the scene, away from the edge of
    /// the picture. Absent in analyses before 0.32.
    public var shadowLinear: RGBValue?
    /// The per-channel median of its middle tones. Absent when there are none.
    public var middleLinear: RGBValue?
    /// Missing on pre-exposure-fit analyses. Deliberately independent of
    /// FilmAnalysis.version so opening a library never triggers migration.
    public var rollBaseRevision: Int?
    public static let currentRollBaseRevision = 1

    /// Capture settings of the scan, set by the platform pipeline.
    public var scanSession: DensityScanSession?
    /// The RAW decoder used for this measurement. Missing is legacy data.
    public var rawDecodeRevision: RawDecodeRevision?
    /// Densities of the picture in green light, in thousandths and before the
    /// base is taken off, at `NegativeHealth.shares`. Only for looking at the
    /// negative; nothing is rendered from it. Missing before 0.32.
    public var greenDensities: [Int]?

    public init(
        filmBaseLinear: RGBValue,
        maximumDensityLinear: RGBValue,
        apertureSampleCount: Int,
        filmBaseSampleCount: Int,
        filmBaseSource: DensityFilmBaseSource? = nil,
        apertureHighlightLinear: RGBValue? = nil,
        maximumDensitySource: DensityMaximumSource? = nil,
        maximumDensityBaseLinear: RGBValue? = nil,
        shadowLinear: RGBValue? = nil,
        middleLinear: RGBValue? = nil,
        scanSession: DensityScanSession? = nil,
        rawDecodeRevision: RawDecodeRevision? = nil,
        greenDensities: [Int]? = nil,
        rollBaseRevision: Int? = nil
    ) {
        self.rollBaseRevision = rollBaseRevision
        self.shadowLinear = shadowLinear?.sanitizedLinearReference
        self.middleLinear = middleLinear?.sanitizedLinearReference
        self.filmBaseLinear = filmBaseLinear.sanitizedLinearReference
        self.maximumDensityLinear = maximumDensityLinear.sanitizedLinearReference
        self.apertureSampleCount = max(0, apertureSampleCount)
        self.filmBaseSampleCount = max(0, filmBaseSampleCount)
        self.filmBaseSource = filmBaseSource
        self.apertureHighlightLinear = apertureHighlightLinear?.sanitizedLinearReference
        self.maximumDensitySource = maximumDensitySource
        self.maximumDensityBaseLinear = maximumDensityBaseLinear?.sanitizedLinearReference
        self.scanSession = scanSession?.identifying
        self.rawDecodeRevision = rawDecodeRevision
        self.greenDensities = greenDensities
    }

    /// The frame measured its own clear base. Legacy statistics without a
    /// source keep their 0.15 meaning: any border sample counted.
    public var hasOwnFilmBorder: Bool {
        filmBaseSource.map { $0 == .filmBorder } ?? (filmBaseSampleCount > 0)
    }
}

/// Automatic film-base anchor shared by the frames of one roll and scan
/// session. Clear base is identical along a roll, so frames scanned without a
/// visible border (tight crops, strip slices) can reuse the base measured on
/// sibling frames that show one. It is derived data, never persisted as a
/// calibration, and it never overrides a frame's own verified border or a
/// manual `DensityCalibration` sample.
public struct RollDensityReference: Codable, Hashable, Sendable {
    /// Sibling bases more than this far from the roll median (≈ ±8%, 0.03 D)
    /// suggest a different exposure or light and are left out.
    static let agreementTolerance = log(1.08)
    /// One frame alone is never trusted: its "border" could be scene content.
    public static let minimumContributingFrames = 2
    /// A frame whose picture is brighter than the roll base by more than this
    /// in any channel was scanned brighter and cannot use it.
    public static let frameDominanceTolerance = 1.2

    public var filmBaseLinear: RGBValue
    public var contributingFrameCount: Int
    public var sourceFlatFieldRevision: UUID?
    public var scanSession: DensityScanSession?
    /// nil is the original absolute median. true is scaled for this
    /// exact session. false carries colour alone and can never be applied.
    public internal(set) var exposureVerified: Bool?
    /// An old exact-setting median can remain valid for an existing
    /// analysis even though the roll now reveals unrecorded gain changes.
    private var legacyOnly: Bool?
    /// All contributing analyses must use the same RAW decode revision.
    public var rawDecodeRevision: RawDecodeRevision?

    public init(
        filmBaseLinear: RGBValue,
        contributingFrameCount: Int,
        sourceFlatFieldRevision: UUID?,
        scanSession: DensityScanSession? = nil,
        rawDecodeRevision: RawDecodeRevision? = nil
    ) {
        self.filmBaseLinear = filmBaseLinear.sanitizedLinearReference
        self.contributingFrameCount = max(0, contributingFrameCount)
        self.sourceFlatFieldRevision = sourceFlatFieldRevision
        self.scanSession = scanSession?.identifying
        self.rawDecodeRevision = rawDecodeRevision
    }

    /// Combines the verified borders of `analyses` (one per frame) measured
    /// under `flatFieldRevision`. An exact session needs two agreeing
    /// borders. Across exposures, require three and check the whole
    /// series against the requested decoder and camera settings.
    public static func make(
        from analyses: [FilmAnalysis],
        flatFieldRevision: UUID?,
        scanSession: DensityScanSession? = nil,
        decoder: RawDecodeEngine = .platform,
        rawDecodeRevision: RawDecodeRevision? = nil
    ) -> RollDensityReference? {
        let session = scanSession?.identifying
        let borders = analyses.filter {
            $0.sourceFlatFieldRevision == flatFieldRevision && $0.densityStatistics?.filmBaseSource == .filmBorder
        }
        let contributing = borders.filter { $0.densityStatistics?.scanSession == session }
        // Keep the original computation (including its rounding and outlier
        // rejection) ahead of any cross-exposure inference.
        let exact = absolute(contributing, flatFieldRevision, session, decoder)
        if let exact, session == nil || contributing.count == borders.count { return exact }
        // An old unclipped base can still serve an *exact* session as
        // before. It cannot calibrate a different decoder's response.
        let series = borders.filter { $0.densityStatistics?.scanSession?.camera == session?.camera }
        guard let revision = rawDecodeRevision ?? series.first?.effectiveRawDecodeRevision else { return exact }
        let group = series.filter {
            $0.effectiveRawDecodeRevision == revision && ($0.densityStatistics?.rawDecodeRevision ?? .legacy) == revision
        }
        let measurements = group.compactMap(\.densityStatistics)
        guard rawDecodeRevision != nil || group.count == series.count,
              let fit = RollExposure(measurements) else { return exact }
        if var exact {
            // A repeated shutter does not prove a repeated exposure if
            // the camera series contradicts it (e.g. a manual diaphragm).
            if fit.perUnit == nil && RollExposure.varies(measurements) { exact.legacyOnly = true }
            return exact
        }
        let predicted = fit.predictedBase(session)
        guard predicted != nil || (session == nil && contributing.count == group.count) else { return nil }
        let count = measurements.count { fit.measuredBase($0) != nil }
        var result = RollDensityReference(
            filmBaseLinear: predicted ?? fit.colour, contributingFrameCount: count,
            sourceFlatFieldRevision: flatFieldRevision, scanSession: session, rawDecodeRevision: revision)
        result.exposureVerified = predicted != nil
        return result
    }

    private static func absolute(_ contributing: [FilmAnalysis], _ flatFieldRevision: UUID?,
                                 _ session: DensityScanSession?, _ decoder: RawDecodeEngine) -> RollDensityReference? {
        let decodeRevision = contributing.first?.effectiveRawDecodeRevision
        guard contributing.dropFirst().allSatisfy({
            guard let decodeRevision else { return true }
            return $0.effectiveRawDecodeRevision.isEquivalent(to: decodeRevision, engine: decoder)
        }) else { return nil }
        let bases = contributing.compactMap { analysis -> RGBValue? in
            analysis.densityStatistics?.filmBaseLinear
        }
        guard bases.count >= minimumContributingFrames else { return nil }
        let median = RGBValue(
            red: LinearDensityAnalyzer.median(bases.map(\.red)),
            green: LinearDensityAnalyzer.median(bases.map(\.green)),
            blue: LinearDensityAnalyzer.median(bases.map(\.blue))
        )
        let agreeing = bases.filter { LinearDensityAnalyzer.agrees($0, median, tolerance: agreementTolerance) }
        guard agreeing.count >= minimumContributingFrames,
              Double(agreeing.count) >= Double(bases.count) * 0.6 else { return nil }
        return RollDensityReference(
            filmBaseLinear: RGBValue(
                red: LinearDensityAnalyzer.median(agreeing.map(\.red)),
                green: LinearDensityAnalyzer.median(agreeing.map(\.green)),
                blue: LinearDensityAnalyzer.median(agreeing.map(\.blue))
            ),
            contributingFrameCount: agreeing.count,
            sourceFlatFieldRevision: flatFieldRevision,
            scanSession: session,
            rawDecodeRevision: decodeRevision
        )
    }

    /// True when this frame lacks its own border, comes from the same scan
    /// session and flat field, and nothing inside its picture is brighter than
    /// the roll base (clear film is the brightest thing a negative transmits).
    public func applies(
        to statistics: DensityStatistics, flatFieldRevision: UUID?, decoder: RawDecodeEngine = .platform
    ) -> Bool {
        base(for: statistics, flatFieldRevision: flatFieldRevision, decoder: decoder) != nil
    }

    /// Sharing the range is an explicit request to keep differences in
    /// brightness, including shadows. Automatic development protects those
    /// shadows. Neither mode can supply missing exposure evidence.
    public enum Use { case automatic, sharedRange }

    public func base(for statistics: DensityStatistics, flatFieldRevision: UUID?,
                     decoder: RawDecodeEngine = .platform, use: Use = .automatic) -> RGBValue? {
        guard statistics.filmBaseSource == .frameHighlight, let highlight = statistics.apertureHighlightLinear else { return nil }
        return base(session: statistics.scanSession, flatFieldRevision: flatFieldRevision,
                    revision: statistics.rawDecodeRevision ?? .legacy, decoder: decoder,
                    rule: statistics.rollBaseRevision, highlight: highlight, use: use)
    }

    /// Shared by fresh Dmax analysis, stored profiles and render caches.
    func base(session: DensityScanSession?, flatFieldRevision: UUID?, revision: RawDecodeRevision,
              decoder: RawDecodeEngine, rule: Int?, highlight: RGBValue, use: Use = .automatic) -> RGBValue? {
        guard sourceFlatFieldRevision == flatFieldRevision, scanSession == session,
              legacyOnly != true || rule == nil,
              revision.isEquivalent(to: rawDecodeRevision ?? .legacy, engine: decoder) else { return nil }
        if let exposureVerified {
            guard exposureVerified, revision == rawDecodeRevision,
                  Self.acceptsPrediction(filmBaseLinear, rule: rule, highlight: highlight, use: use) else { return nil }
        } else if !LinearDensityAnalyzer.dominates(filmBaseLinear, highlight, tolerance: Self.frameDominanceTolerance) {
            return nil
        }
        return filmBaseLinear
    }

    /// In the borderless chart sweep, lending across exposures helped when
    /// even the clearest picture tone was dense (at least 1 D in green).
    /// With shadows present it lifted them too far. This veto never sets or
    /// adjusts a gain: the prediction comes solely from borders and EXIF.
    static func acceptsPrediction(_ base: RGBValue, rule: Int?, highlight: RGBValue?, use: Use) -> Bool {
        guard rule == DensityStatistics.currentRollBaseRevision, let highlight, highlight.isFinitePositive,
              LinearDensityAnalyzer.dominates(base, highlight, tolerance: frameDominanceTolerance) else { return false }
        return use == .sharedRange || highlight.green <= base.green * 0.1
    }
}

/// Cross-platform Float32 reference analyzer for density-domain inversion.
/// Pixels are interleaved linear RGBA in source order. Percentiles are robust
/// to individual dust/sprocket pixels and preserve sub-8-bit shadow signals.
public enum LinearDensityAnalyzer {
    /// Picture pixels may exceed a border candidate by this factor before it
    /// stops counting as clear base. It absorbs camera-scan vignetting at the
    /// frame edge and toe noise, but not real scene content: the darkest scene
    /// tone of a tight crop is several times brighter than a mid-tone border.
    static let borderDominanceTolerance = 1.3
    /// Unexposed base is flat: at least `borderMinimumPlateauFraction` of a
    /// side's base-like pixels lie within ±8% of its estimate in every channel.
    static let borderPlateauTolerance = log(1.08)
    static let borderMinimumPlateauFraction = 0.2
    static let borderMinimumSideSamples = 24
    /// Side pixels this far below the brightest picture tone in every channel
    /// are holder, mask or dense edge print, never clear base.
    static let borderMinimumRelativeSignal = 0.4
    /// Picture pixels brighter than a border candidate by this factor in every
    /// channel transmit more than film can: holes or leaks. Up to
    /// `holeMaximumFraction` of the picture may be set aside as such.
    static let holeMinimumExcess = 1.12
    static let holeMaximumFraction = 0.02
    static let gapMaximumFraction = 0.05

    /// Chroma is compared as normalized density ratios (d / mean d, ≈ 1 per
    /// channel). A ratio difference of 0.05 already reads as a strong cast.
    static let maximumDensitySeparation = 0.03
    static let maximumDensityNeutralTolerance = 0.03
    /// Dmax moves at most this far from the densest region's own chroma.
    static let maximumDensityNeutralShift = 0.06
    /// A measured neutral replacement must be about as dense as the densest
    /// region; candidates and the densest region's area are taken from 85%.
    static let maximumDensityReplacementLevel = 0.95
    static let maximumDensityNearTopLevel = 0.85
    /// Only a large densest region (a sky, not a white object or highlight)
    /// may be replaced; a small one is the most trustworthy white there is.
    static let maximumDensityMinimumTopArea = 0.03

    /// `searchesFilmBorder` is false when the aperture is only the detector's
    /// near-full-frame fallback: there is no evidence of a border, and the
    /// band around it is picture. `externalFilmBase` (a roll base) is used for
    /// the Dmax chroma check of a frame without its own border.
    public static func analyze(
        rgba: [Float],
        width: Int,
        height: Int,
        aperture: NormalizedRect,
        rowOrder: RGBA8RowOrder = .bottomToTop,
        searchesFilmBorder: Bool = true,
        externalFilmBase: RGBValue? = nil
    ) -> DensityStatistics? {
        analyze(rgba: rgba, width: width, height: height, aperture: aperture, rowOrder: rowOrder,
                searchesFilmBorder: searchesFilmBorder, externalFilmBase: externalFilmBase, film: nil)
    }

    /// `film` was found on the same raster.
    static func analyze(
        rgba: [Float],
        width: Int,
        height: Int,
        aperture: NormalizedRect,
        rowOrder: RGBA8RowOrder,
        searchesFilmBorder: Bool,
        externalFilmBase: RGBValue?,
        film: FilmPerforations?,
        rollBase: ((RGBValue) -> RGBValue?)? = nil
    ) -> DensityStatistics? {
        guard width >= 16, height >= 12, width <= Int.max / height / 4 else { return nil }
        let requiredPixels = width * height * 4
        guard rgba.count >= requiredPixels else { return nil }
        let memoryAperture = rowOrder == .topToBottom
            ? aperture.verticallyFlipped().clamped()
            : aperture.clamped()
        let insetX = max(1, Int(Double(width) * 0.01))
        let insetY = max(1, Int(Double(height) * 0.01))
        let minX = min(width - 2, max(1, Int(memoryAperture.x * Double(width)) + insetX))
        let maxX = max(minX + 1, min(width - 1, Int(memoryAperture.maxX * Double(width)) - insetX))
        let minY = min(height - 2, max(1, Int(memoryAperture.y * Double(height)) + insetY))
        let maxY = max(minY + 1, min(height - 1, Int(memoryAperture.maxY * Double(height)) - insetY))
        // The ring within one inset of the aperture edge, on either side,
        // belongs to neither the picture nor the border.
        let outerMinX = Int(memoryAperture.x * Double(width)) - insetX
        let outerMaxX = Int(memoryAperture.maxX * Double(width)) + insetX
        let outerMinY = Int(memoryAperture.y * Double(height)) - insetY
        let outerMaxY = Int(memoryAperture.maxY * Double(height)) + insetY

        var apertureSamples: [RGBValue] = []
        apertureSamples.reserveCapacity((maxX - minX) * (maxY - minY))
        // Base candidates per image side (memory order: first rows, last rows,
        // left columns, right columns). Corners belong to the row bands.
        var sideSamples = Array(repeating: [RGBValue](), count: 4)
        // The detected frame often holds a strip of clear film or a holder.
        var innerSamples: [RGBValue] = []
        let innerX = (maxX - minX) / 14, innerY = (maxY - minY) / 14

        for y in 0..<height {
            for x in 0..<width {
                if film?.openLight[y * width + x] == true { continue }
                let offset = (y * width + x) * 4
                guard let red = validSignal(rgba[offset]),
                      let green = validSignal(rgba[offset + 1]),
                      let blue = validSignal(rgba[offset + 2]) else { continue }
                let sample = RGBValue(red: red, green: green, blue: blue)
                if x >= minX && x < maxX && y >= minY && y < maxY {
                    apertureSamples.append(sample)
                    if x >= minX + innerX, x < maxX - innerX, y >= minY + innerY, y < maxY - innerY,
                       !looksLikeIlluminatedHole(sample, above: film?.base) {
                        innerSamples.append(sample)
                    }
                } else if searchesFilmBorder, looksLikeFilmBase(sample) {
                    let side: Int
                    if y < outerMinY {
                        side = 0
                    } else if y >= outerMaxY {
                        side = 1
                    } else if x < outerMinX {
                        side = 2
                    } else if x >= outerMaxX {
                        side = 3
                    } else {
                        continue
                    }
                    sideSamples[side].append(sample)
                }
            }
        }

        guard apertureSamples.count >= 128 else { return nil }
        // Neutral illuminated holes inside a loose aperture are not picture.
        var pictureSamples = apertureSamples.filter { !looksLikeIlluminatedHole($0, above: film?.base) }
        if let film {
            // Nor is the light of a gap beside the film. The red of both may
            // be clipped, so green and blue tell.
            let dimmer = pictureSamples.filter {
                $0.green <= film.base.green * holeMinimumExcess || $0.blue <= film.base.blue * holeMinimumExcess
            }
            if Double(pictureSamples.count - dimmer.count) <= Double(pictureSamples.count) * gapMaximumFraction { pictureSamples = dimmer }
        }
        let picture = pictureSamples.count >= 128 ? pictureSamples : apertureSamples
        let highlight = channelPercentile(picture, fraction: 0.995)

        // Out-of-aperture pixels are clear base only when they look like it:
        // a flat band at the image edge that nothing in the picture outshines.
        // On a tight crop they are scene content, typically several times
        // denser than the real base.
        let sides = sideSamples.compactMap { borderSide($0, picture: picture, highlight: highlight) }
        var borderSamples: [RGBValue] = []
        if let brightest = sides.max(by: { $0.estimate.geometricMean < $1.estimate.geometricMean }) {
            // Pool only sides that agree with the brightest one, so a dimmer
            // flat side (holder shadow, dark backdrop) cannot drag it down.
            borderSamples = sides
                .filter { agrees($0.estimate, brightest.estimate, tolerance: borderPlateauTolerance) }
                .flatMap(\.samples)
        }
        // Beside the perforations the film is clear for certain, unless the
        // picture is brighter: then they were something else.
        let clearFilm = film.flatMap { dominates($0.base, highlight, tolerance: borderDominanceTolerance) ? $0 : nil }
        let hasBorderBase = clearFilm != nil || borderSamples.count >= 32
        let base: RGBValue
        if let clearFilm {
            // A copy light and its lens are darker towards the edge, where the
            // holes are. Nothing in the picture transmits more than clear film.
            let film = clearFilm.base
            let share = max(1, min(highlight.red / film.red, highlight.green / film.green, highlight.blue / film.blue))
            base = RGBValue(red: film.red * share, green: film.green * share, blue: film.blue * share)
        } else if hasBorderBase {
            base = channelPercentile(borderSamples, fraction: 0.75)
        } else {
            // When a tight crop contains no border, keep the fallback anchor
            // paired to one bright group. Independent 99.5th-percentile
            // channels can otherwise combine three unrelated colored objects.
            let brightCandidateCount = min(picture.count, max(8, Int(Double(picture.count) * 0.005)))
            let brightCandidates = picture.sorted { lhs, rhs in
                lhs.red + lhs.green + lhs.blue > rhs.red + rhs.green + rhs.blue
            }.prefix(brightCandidateCount)
            base = channelMedian(brightCandidates)
        }

        // The Dmax chroma check needs a trustworthy base: densities measured
        // from the darkest scene tone are shifted per channel.
        let chromaBase: RGBValue?
        if hasBorderBase {
            chromaBase = base
        } else if let externalFilmBase = rollBase?(highlight) ?? externalFilmBase,
                  dominates(externalFilmBase, highlight, tolerance: RollDensityReference.frameDominanceTolerance) {
            chromaBase = externalFilmBase.sanitizedLinearReference
        } else {
            chromaBase = nil
        }
        let maximum = maximumDensity(samples: apertureSamples, base: chromaBase ?? base, checksChroma: chromaBase != nil)
        let tones = tones(innerSamples, base: chromaBase ?? base, dense: maximum.linear)
        return DensityStatistics(
            filmBaseLinear: base,
            maximumDensityLinear: maximum.linear,
            apertureSampleCount: apertureSamples.count,
            filmBaseSampleCount: clearFilm?.baseSampleCount ?? (hasBorderBase ? borderSamples.count : 0),
            filmBaseSource: hasBorderBase ? .filmBorder : .frameHighlight,
            apertureHighlightLinear: highlight,
            maximumDensitySource: maximum.source,
            maximumDensityBaseLinear: chromaBase,
            shadowLinear: tones?.shadow,
            middleLinear: tones?.middle,
            greenDensities: NegativeHealth.summary(green: picture.map(\.green)),
            rollBaseRevision: DensityStatistics.currentRollBaseRevision
        )
    }

    /// What `RollCast` and `SceneHeadroom` need to know about a frame.
    private static func tones(_ samples: [RGBValue], base: RGBValue, dense: RGBValue) -> (shadow: RGBValue, middle: RGBValue?)? {
        let range = density(of: dense, base: base)
        guard samples.count >= 128, min(range.red, range.green, range.blue) >= DensityDevelopmentProfile.minimumDensityRange else { return nil }
        let ranked = samples.map { sample in
            let value = density(of: sample, base: base)
            return (sample: sample, level: (value.red / range.red + value.green / range.green + value.blue / range.blue) / 3)
        }.sorted { $0.level < $1.level }
        // About the second percentile: past dust, scratches and light leaks.
        let shadow = ranked[(samples.count / 100)..<max(samples.count / 100 + 1, samples.count * 3 / 100)].map(\.sample)
        let middle = ranked.filter { $0.level > 0.15 && $0.level < 0.8 }.map(\.sample)
        return (channelMedian(shadow), middle.count >= max(32, samples.count / 50) ? channelMedian(middle) : nil)
    }

    // MARK: Film base

    private static func looksLikeFilmBase(_ sample: RGBValue) -> Bool {
        // Clear C-41 base is chromatic; near-neutral high values are usually
        // illuminated sprocket holes and must not become Dmin. Bare light can
        // be slightly tinted by the white balance, so close to the top of the
        // range a little chroma does not make it a base.
        let maximum = max(sample.red, sample.green, sample.blue)
        let minimum = min(sample.red, sample.green, sample.blue)
        let relativeChroma = (maximum - minimum) / max(maximum, 0.000_001)
        let looksLikeColorBase = relativeChroma > (maximum >= 0.85 ? 0.10 : 0.035)
        let looksLikeNeutralFilmBase = relativeChroma <= 0.035
            && maximum > 0.08
            && maximum < 0.90
        return maximum > 0.002 && maximum < 8 && (looksLikeColorBase || looksLikeNeutralFilmBase)
    }

    private static func looksLikeIlluminatedHole(_ sample: RGBValue, above clearFilm: RGBValue? = nil) -> Bool {
        if let clearFilm { return FilmHole.isIlluminated(sample, above: clearFilm) }
        let maximum = max(sample.red, sample.green, sample.blue)
        let minimum = min(sample.red, sample.green, sample.blue)
        return maximum >= 0.90 && (maximum - minimum) / maximum <= 0.035
    }

    /// One image side's clear-base estimate, or nil when the side is picture,
    /// holder or too small to tell.
    private static func borderSide(
        _ candidates: [RGBValue],
        picture: [RGBValue],
        highlight: RGBValue
    ) -> (estimate: RGBValue, samples: [RGBValue])? {
        let samples = candidates.filter { sample in
            max(
                sample.red / highlight.red,
                sample.green / highlight.green,
                sample.blue / highlight.blue
            ) >= borderMinimumRelativeSignal
        }
        guard samples.count >= borderMinimumSideSamples else { return nil }
        let estimate = channelPercentile(samples, fraction: 0.75)

        // Nothing inside a negative transmits more than clear base, except
        // holes or leaks. A small population brighter than the candidate in
        // every channel is set aside; a large one means the candidate is not
        // clear base at all.
        let holeThreshold = RGBValue(
            red: estimate.red * holeMinimumExcess,
            green: estimate.green * holeMinimumExcess,
            blue: estimate.blue * holeMinimumExcess
        )
        let film = picture.filter { !dominates($0, holeThreshold, tolerance: 1) }
        let excess = picture.count - film.count
        let pictureHighlight = excess > 0 && Double(excess) <= Double(picture.count) * holeMaximumFraction
            ? channelPercentile(film, fraction: 0.995)
            : highlight
        guard dominates(estimate, pictureHighlight, tolerance: borderDominanceTolerance) else { return nil }

        let plateau = samples.reduce(0) { count, sample in
            agrees(sample, estimate, tolerance: borderPlateauTolerance) ? count + 1 : count
        }
        guard Double(plateau) >= Double(samples.count) * borderMinimumPlateauFraction else { return nil }
        return (estimate, samples)
    }

    // MARK: Maximum density

    /// Selects one joint set of the densest pixels after normalizing by the
    /// estimated base. Independent channel percentiles can combine three
    /// unrelated colored objects into a physically impossible Dmax.
    ///
    /// Per-channel normalization renders Dmax neutral, so a coloured densest
    /// region (a sunset sky as dense as any white) would tint every neutral.
    /// Pixel statistics alone cannot tell a family of greys from one smoothly
    /// shaded coloured surface (a face, a sky gradient), so the densest region
    /// is replaced only on strong evidence: it is large; another chroma is
    /// measured at the same density; that chroma also appears at shadow and
    /// highlight levels, at clearly more levels than the densest region's
    /// own; and Dmax moves at most a bounded step toward it.
    private static func maximumDensity(
        samples: [RGBValue],
        base: RGBValue,
        checksChroma: Bool
    ) -> (linear: RGBValue, source: DensityMaximumSource) {
        let denseCandidateCount = min(samples.count, max(8, Int(Double(samples.count) * 0.01)))
        let ranked = samples
            .map { (sample: $0, key: normalizedSignal($0, base: base)) }
            .sorted { $0.key < $1.key }
            .map(\.sample)
        let dense = channelMedian(ranked.prefix(denseCandidateCount))
        let topDensity = density(of: dense, base: base)
        let topLevel = topDensity.average
        guard checksChroma, topLevel >= 0.15,
              min(topDensity.red, topDensity.green, topDensity.blue) > 0.02 else {
            return (dense, .densestRegion)
        }
        let topRatio = densityRatio(topDensity)

        // Density ratios (d / mean d) of every usable pixel, densest first.
        let points = ranked.compactMap { sample -> ChromaPoint? in
            let value = density(of: sample, base: base)
            let level = value.average
            guard level > 0, min(value.red, value.green, value.blue) > 0.02 else { return nil }
            return ChromaPoint(sample: sample, level: level, ratio: densityRatio(value))
        }
        let support = ChromaSupport(points: points, topLevel: topLevel)
        guard support.isUsable else { return (dense, .densestRegion) }
        let minimumGroup = max(8, denseCandidateCount / 3)
        let nearTop = points.filter { $0.level >= topLevel * maximumDensityNearTopLevel }
        let topArea = nearTop.reduce(0) { count, point in
            chromaDistance(point.ratio, topRatio) <= maximumDensityNeutralTolerance ? count + 1 : count
        }
        guard Double(topArea) >= Double(points.count) * maximumDensityMinimumTopArea else {
            return (dense, .densestRegion)
        }

        // A measured, equally dense highlight of another chroma. Several
        // may share the near-top levels (a blue sky and a white card), so
        // each dominant chroma competes on its own.
        let alternative = nearTop.filter {
            $0.level >= topLevel * maximumDensityReplacementLevel
                && chromaDistance($0.ratio, topRatio) > maximumDensitySeparation
        }
        let winner = ChromaSupport.modes(of: alternative.map(\.ratio), limit: 3, minimumCount: minimumGroup)
            .map { (ratio: $0, duel: support.duel($0, against: topRatio)) }
            .filter { $0.duel.wins(minimumLevels: 3, margin: 2) }
            .max { $0.duel.candidateLevels < $1.duel.candidateLevels }
        if let winner {
            let neutral = alternative
                .filter { chromaDistance($0.ratio, winner.ratio) <= maximumDensityNeutralTolerance }
                .prefix(denseCandidateCount)
            if neutral.count >= minimumGroup {
                let measured = densityRatio(density(of: channelMedian(ArraySlice(neutral.map(\.sample))), base: base))
                return (
                    linear(ratio: step(from: topRatio, toward: measured, limit: maximumDensityNeutralShift), level: topLevel, base: base),
                    .neutralHighlight
                )
            }
        }

        return (dense, .densestRegion)
    }

    private struct ChromaPoint {
        var sample: RGBValue
        var level: Double
        var ratio: RGBValue
    }

    /// Density levels (bins from 25% to 105% of the densest level) in which a
    /// chroma has a real population.
    private struct ChromaSupport {
        struct Duel {
            var candidateLevels = 0
            var topLevels = 0
            var candidateReachesShadows = false
            var candidateReachesHighlights = false

            func wins(minimumLevels: Int, margin: Int) -> Bool {
                candidateReachesShadows && candidateReachesHighlights
                    && candidateLevels >= minimumLevels
                    && candidateLevels >= topLevels + margin
            }
        }

        static let lowerLevel = 0.25
        static let binWidth = 0.10
        static let binCount = 8
        /// Bins whose upper edge is at most 55% / whose lower edge is at least
        /// 75% of the densest level.
        static let shadowBins = 0..<3
        static let highlightBins = 5..<8
        static let modeCell = 0.01

        var bins: [[RGBValue]]
        var minimumCount: Int

        init(points: [ChromaPoint], topLevel: Double) {
            var bins = Array(repeating: [RGBValue](), count: Self.binCount)
            for point in points {
                let relative = point.level / topLevel
                let index = Int(((relative - Self.lowerLevel) / Self.binWidth).rounded(.down))
                guard index >= 0, index < Self.binCount else { continue }
                bins[index].append(point.ratio)
            }
            self.bins = bins
            minimumCount = max(8, points.count / 500)
        }

        var isUsable: Bool {
            bins.filter { $0.count >= minimumCount }.count >= 3
        }

        /// Neutral ratios drift slightly toward the toe (unequal layer speeds),
        /// so the match tolerance widens in the shadows.
        static func tolerance(bin index: Int) -> Double {
            let center = lowerLevel + (Double(index) + 0.5) * binWidth
            return 0.025 + 0.035 * min(1, max(0, (0.6 - center) / 0.35))
        }

        /// Each pixel supports whichever of the two chromas it is closer to.
        func duel(_ candidate: RGBValue, against top: RGBValue) -> Duel {
            var result = Duel()
            for (index, bin) in bins.enumerated() where bin.count >= minimumCount {
                let tolerance = Self.tolerance(bin: index)
                var candidateCount = 0
                var topCount = 0
                for ratio in bin {
                    let toCandidate = LinearDensityAnalyzer.chromaDistance(ratio, candidate)
                    let toTop = LinearDensityAnalyzer.chromaDistance(ratio, top)
                    if toCandidate <= tolerance, toCandidate < toTop {
                        candidateCount += 1
                    } else if toTop <= tolerance, toTop <= toCandidate {
                        topCount += 1
                    }
                }
                if candidateCount >= minimumCount {
                    result.candidateLevels += 1
                    if Self.shadowBins.contains(index) { result.candidateReachesShadows = true }
                    if Self.highlightBins.contains(index) { result.candidateReachesHighlights = true }
                }
                if topCount >= minimumCount { result.topLevels += 1 }
            }
            return result
        }

        /// Up to `limit` distinct dominant chromas: peaks of a coarse 2D
        /// histogram of the red and blue ratios (3×3 cells), each refined by
        /// the median of its members. Later peaks must lie clear of earlier ones.
        static func modes(of ratios: [RGBValue], limit: Int, minimumCount: Int) -> [RGBValue] {
            var cells: [Int: Int] = [:]
            for value in ratios {
                cells[cellKey(value), default: 0] += 1
            }
            func neighbourhood(_ key: Int) -> Int {
                let red = key >> 16
                let blue = key & 0xFFFF
                var count = 0
                for dr in -1...1 {
                    for db in -1...1 where red + dr >= 0 && blue + db >= 0 {
                        count += cells[((red + dr) << 16) | (blue + db)] ?? 0
                    }
                }
                return count
            }
            let peaks = cells.keys
                .map { (key: $0, count: neighbourhood($0)) }
                .sorted { $0.count != $1.count ? $0.count > $1.count : $0.key < $1.key }
            var result: [RGBValue] = []
            for peak in peaks where result.count < limit && peak.count >= minimumCount {
                let centerRed = Double(peak.key >> 16) * modeCell
                let centerBlue = Double(peak.key & 0xFFFF) * modeCell
                let members = ratios.filter {
                    abs($0.red - centerRed) <= modeCell * 1.5 && abs($0.blue - centerBlue) <= modeCell * 1.5
                }
                guard !members.isEmpty else { continue }
                let mode = LinearDensityAnalyzer.ratioMedian(members)
                if result.allSatisfy({ LinearDensityAnalyzer.chromaDistance($0, mode) > LinearDensityAnalyzer.maximumDensitySeparation }) {
                    result.append(mode)
                }
            }
            return result
        }

        private static func cellKey(_ ratio: RGBValue) -> Int {
            let red = min(0xFFFF, max(0, Int((ratio.red / modeCell).rounded())))
            let blue = min(0xFFFF, max(0, Int((ratio.blue / modeCell).rounded())))
            return (red << 16) | blue
        }
    }

    /// Moves `from` toward `target` by at most `limit` (largest channel change).
    private static func step(from: RGBValue, toward target: RGBValue, limit: Double) -> RGBValue {
        let distance = chromaDistance(from, target)
        guard distance > 0 else { return from }
        let amount = min(1, limit / distance)
        return densityRatio(RGBValue(
            red: from.red + (target.red - from.red) * amount,
            green: from.green + (target.green - from.green) * amount,
            blue: from.blue + (target.blue - from.blue) * amount
        ))
    }

    private static func ratioMedian(_ ratios: [RGBValue]) -> RGBValue {
        densityRatio(RGBValue(
            red: median(ratios.map(\.red)),
            green: median(ratios.map(\.green)),
            blue: median(ratios.map(\.blue))
        ))
    }

    /// Normalized density ratios (each channel over the mean, ≈ 1).
    private static func densityRatio(_ value: RGBValue) -> RGBValue {
        let level = max(value.average, 0.000_001)
        return RGBValue(red: value.red / level, green: value.green / level, blue: value.blue / level)
    }

    private static func chromaDistance(_ lhs: RGBValue, _ rhs: RGBValue) -> Double {
        max(abs(lhs.red - rhs.red), abs(lhs.green - rhs.green), abs(lhs.blue - rhs.blue))
    }

    private static func density(of sample: RGBValue, base: RGBValue) -> RGBValue {
        let floor = DensityDevelopmentProfile.minimumSignal
        return RGBValue(
            red: log10(max(base.red, floor) / max(sample.red, floor)),
            green: log10(max(base.green, floor) / max(sample.green, floor)),
            blue: log10(max(base.blue, floor) / max(sample.blue, floor))
        )
    }

    private static func linear(ratio: RGBValue, level: Double, base: RGBValue) -> RGBValue {
        RGBValue(
            red: base.red * pow(10, -ratio.red * level),
            green: base.green * pow(10, -ratio.green * level),
            blue: base.blue * pow(10, -ratio.blue * level)
        )
    }

    // MARK: Shared helpers

    /// True when `base` is at least `value / tolerance` in every channel.
    static func dominates(_ base: RGBValue, _ value: RGBValue, tolerance: Double) -> Bool {
        value.red <= base.red * tolerance
            && value.green <= base.green * tolerance
            && value.blue <= base.blue * tolerance
    }

    /// True when every channel of `lhs` is within a log `tolerance` of `rhs`.
    static func agrees(_ lhs: RGBValue, _ rhs: RGBValue, tolerance: Double) -> Bool {
        abs(log(lhs.red / rhs.red)) <= tolerance
            && abs(log(lhs.green / rhs.green)) <= tolerance
            && abs(log(lhs.blue / rhs.blue)) <= tolerance
    }

    private static func channelMedian<Samples: Collection>(_ samples: Samples) -> RGBValue where Samples.Element == RGBValue {
        channelPercentile(Array(samples), fraction: 0.5)
    }

    private static func channelPercentile(_ samples: [RGBValue], fraction: Double) -> RGBValue {
        RGBValue(
            red: percentile(samples.map(\.red), fraction: fraction),
            green: percentile(samples.map(\.green), fraction: fraction),
            blue: percentile(samples.map(\.blue), fraction: fraction)
        )
    }

    private static func validSignal(_ value: Float) -> Double? {
        let result = Double(value)
        guard result.isFinite, result >= 0 else { return nil }
        return max(DensityDevelopmentProfile.minimumSignal, result)
    }

    static func median(_ values: [Double]) -> Double {
        percentile(values, fraction: 0.5)
    }

    private static func percentile(_ values: [Double], fraction: Double) -> Double {
        guard !values.isEmpty else { return DensityDevelopmentProfile.minimumSignal }
        let sorted = values.sorted()
        let position = min(1, max(0, fraction)) * Double(sorted.count - 1)
        let lower = Int(position.rounded(.down))
        let upper = Int(position.rounded(.up))
        guard lower != upper else { return sorted[lower] }
        let amount = position - Double(lower)
        return sorted[lower] + (sorted[upper] - sorted[lower]) * amount
    }

    private static func normalizedSignal(_ value: RGBValue, base: RGBValue) -> Double {
        value.red / max(base.red, DensityDevelopmentProfile.minimumSignal)
            + value.green / max(base.green, DensityDevelopmentProfile.minimumSignal)
            + value.blue / max(base.blue, DensityDevelopmentProfile.minimumSignal)
    }
}

/// Which film-base (Dmin) anchor a resolved profile uses, in priority order.
public enum DensityFilmBaseOrigin: String, Codable, Hashable, Sendable {
    /// A Dmin sample the user picked (`DensityCalibration`).
    case manual
    /// This frame's own verified unexposed border.
    case filmBorder
    /// Verified borders of sibling frames on the same roll.
    case roll
    /// The brightest picture pixels; no border was available. The real base
    /// is brighter, so shadows clip and the mask can leave a cast.
    case frameHighlight
}

/// Fully resolved density inputs shared by CPU and GPU implementations.
public struct DensityDevelopmentProfile: Hashable, Sendable {
    public static let minimumSignal = 1e-6
    public static let minimumDensityRange = 0.025

    public var baseLinear: RGBValue
    public var denseLinear: RGBValue
    public var densityRange: RGBValue
    public var crosstalkMatrix: DensityCrosstalkMatrix
    public var crosstalkStrength: Double
    /// Set when a ColorChecker calibration applies; `densityRange` is then
    /// the plain Dmin→Dmax range and the matrix acts on (Dmax − density).
    public var channelSlope: RGBValue?
    public var usesManualBase: Bool
    public var usesManualMaximumDensity: Bool
    public var filmBaseOrigin: DensityFilmBaseOrigin
    public var isValid: Bool

    /// `rollReference` supplies the base only for a frame without its own
    /// verified border or manual Dmin sample, and only when the frame passes
    /// `RollDensityReference.applies(to:flatFieldRevision:)`.
    public init(
        analysis: FilmAnalysis,
        calibration: DensityCalibration? = nil,
        sourceFlatFieldRevision: UUID? = nil,
        rollReference: RollDensityReference? = nil,
        decoder: RawDecodeEngine = .platform
    ) {
        var automaticBase: RGBValue
        let automaticDense: RGBValue
        var automaticOrigin: DensityFilmBaseOrigin
        if let statistics = analysis.densityStatistics {
            automaticBase = statistics.filmBaseLinear
            automaticDense = statistics.maximumDensityLinear
            automaticOrigin = statistics.hasOwnFilmBorder ? .filmBorder : .frameHighlight
            if let base = rollReference?.base(for: statistics, flatFieldRevision: sourceFlatFieldRevision, decoder: decoder),
               Self.isValidPair(base: base, dense: automaticDense) {
                automaticBase = base
                automaticOrigin = .roll
            }
        } else {
            automaticOrigin = analysis.filmBaseSampleCount >= 16 ? .filmBorder : .frameHighlight
            // Transitional fallback for callers that opt an old in-memory
            // analysis into density mode before a full reanalysis is available.
            let perceptual = analysis.filmBaseSampleCount >= 16
                ? RGBValue(
                    red: analysis.filmBase.red,
                    green: analysis.filmBase.green,
                    blue: analysis.filmBase.blue
                )
                : analysis.high
            automaticBase = perceptual.decodedSRGB
            automaticDense = analysis.low.decodedSRGB
        }
        let manualBase = calibration?.filmBaseReference(for: sourceFlatFieldRevision)
        let manualDense = calibration?.maximumDensityReference(for: sourceFlatFieldRevision)
        let selectedBase = manualBase?.linearRGB ?? automaticBase
        let selectedDense = manualDense?.linearRGB ?? automaticDense
        let matrix = (calibration?.crosstalkMatrix ?? .identity).validatedForDensity
        // A chart calibration without an explicit strength applies fully.
        let strength = min(1, max(0, calibration?.crosstalkStrength ?? (calibration?.channelSlope != nil ? 1 : 0)))

        baseLinear = selectedBase.sanitizedLinearReference
        let headroom = calibration?.resolvedHeadroom ?? 1
        denseLinear = headroom == 1 ? selectedDense.sanitizedLinearReference : RGBValue(
            red: selectedBase.red * pow(selectedDense.red / selectedBase.red, headroom),
            green: selectedBase.green * pow(selectedDense.green / selectedBase.green, headroom),
            blue: selectedBase.blue * pow(selectedDense.blue / selectedBase.blue, headroom)
        ).sanitizedLinearReference
        crosstalkMatrix = matrix
        crosstalkStrength = strength
        usesManualBase = manualBase != nil
        usesManualMaximumDensity = manualDense != nil
        filmBaseOrigin = manualBase != nil ? .manual : automaticOrigin

        let rawRange = RGBValue(
            red: Self.relativeDensity(base: baseLinear.red, signal: denseLinear.red),
            green: Self.relativeDensity(base: baseLinear.green, signal: denseLinear.green),
            blue: Self.relativeDensity(base: baseLinear.blue, signal: denseLinear.blue)
        )
        let slope = calibration?.channelSlope.flatMap { slope -> RGBValue? in
            guard calibration?.crosstalkMatrix != nil,
                  [slope.red, slope.green, slope.blue].allSatisfy({ $0.isFinite && $0 > 0.05 }),
                  matrix.applying(to: rawRange).green >= Self.minimumDensityRange
            else { return nil }
            return slope
        }
        channelSlope = slope
        densityRange = slope == nil ? matrix.applying(to: rawRange, strength: strength) : rawRange
        isValid = Self.validChannel(base: baseLinear.red, dense: denseLinear.red, range: densityRange.red)
            && Self.validChannel(base: baseLinear.green, dense: denseLinear.green, range: densityRange.green)
            && Self.validChannel(base: baseLinear.blue, dense: denseLinear.blue, range: densityRange.blue)
    }

    public func normalizedDensity(forLinearRGB source: RGBValue) -> RGBValue {
        guard isValid else { return .init(red: 0, green: 0, blue: 0) }
        let unbounded = unboundedNormalizedDensity(forLinearRGB: source)
        return RGBValue(
            red: Self.clamp(unbounded.red),
            green: Self.clamp(unbounded.green),
            blue: Self.clamp(unbounded.blue)
        )
    }

    /// Retains over/under-range density for future versioned toe/shoulder
    /// curves. `densityV1` deliberately clamps only when applying its paper
    /// curve so the underlying optical-density measurement is not destroyed.
    public func unboundedNormalizedDensity(forLinearRGB source: RGBValue) -> RGBValue {
        guard isValid else { return .init(red: 0, green: 0, blue: 0) }
        let raw = Self.rawDensity(base: baseLinear, signal: source)
        if let channelSlope {
            let plain = RGBValue(
                red: raw.red / densityRange.red,
                green: raw.green / densityRange.green,
                blue: raw.blue / densityRange.blue
            )
            let calibrated = Self.calibratedNormalizedDensity(
                raw: raw,
                rawRange: densityRange,
                matrix: crosstalkMatrix,
                channelSlope: channelSlope
            )
            return RGBValue(
                red: plain.red + (calibrated.red - plain.red) * crosstalkStrength,
                green: plain.green + (calibrated.green - plain.green) * crosstalkStrength,
                blue: plain.blue + (calibrated.blue - plain.blue) * crosstalkStrength
            )
        }
        let unmixed = crosstalkMatrix.applying(to: raw, strength: crosstalkStrength)
        return RGBValue(
            red: unmixed.red / densityRange.red,
            green: unmixed.green / densityRange.green,
            blue: unmixed.blue / densityRange.blue
        )
    }

    /// Exponential paper curve used by the MIT-licensed simple-inversion
    /// reference. It preserves exact endpoints and approaches linear as grade
    /// approaches zero.
    public static func paperCurve(_ value: Double, grade: Double) -> Double {
        let x = clamp(value)
        let g = min(8, max(0.001, grade.isFinite ? grade : 1))
        if g < 0.002 { return x }
        let denominator = pow(10, g) - 1
        guard denominator.isFinite, denominator > 1e-9 else { return x }
        return clamp((pow(10, x * g) - 1) / denominator)
    }

    /// log10(base / signal) per channel.
    public static func rawDensity(base: RGBValue, signal: RGBValue) -> RGBValue {
        RGBValue(
            red: relativeDensity(base: base.red, signal: signal.red),
            green: relativeDensity(base: base.green, signal: signal.green),
            blue: relativeDensity(base: base.blue, signal: signal.blue)
        )
    }

    /// Chart-calibrated normalisation, anchored at Dmax (1) with each
    /// channel's contrast fixed by its calibrated slope. A different light
    /// or exposure then only shifts the channels, which Dmax and the
    /// neutral picker absorb, instead of bending their contrast. The film
    /// base only sets green's overall scale.
    public static func calibratedNormalizedDensity(
        raw: RGBValue,
        rawRange: RGBValue,
        matrix: DensityCrosstalkMatrix,
        channelSlope: RGBValue
    ) -> RGBValue {
        let gap = matrix.applying(to: RGBValue(
            red: rawRange.red - raw.red,
            green: rawRange.green - raw.green,
            blue: rawRange.blue - raw.blue
        ))
        let scale = max(minimumSignal, matrix.applying(to: rawRange).green)
        return RGBValue(
            red: 1 - gap.red / (scale * max(0.05, channelSlope.red)),
            green: 1 - gap.green / (scale * max(0.05, channelSlope.green)),
            blue: 1 - gap.blue / (scale * max(0.05, channelSlope.blue))
        )
    }

    private static func relativeDensity(base: Double, signal: Double) -> Double {
        let safeBase = max(minimumSignal, base.isFinite ? base : minimumSignal)
        let safeSignal = max(minimumSignal, signal.isFinite ? signal : minimumSignal)
        return log10(safeBase / safeSignal)
    }

    private static func isValidPair(base: RGBValue, dense: RGBValue) -> Bool {
        validChannel(base: base.red, dense: dense.red, range: relativeDensity(base: base.red, signal: dense.red))
            && validChannel(base: base.green, dense: dense.green, range: relativeDensity(base: base.green, signal: dense.green))
            && validChannel(base: base.blue, dense: dense.blue, range: relativeDensity(base: base.blue, signal: dense.blue))
    }

    private static func validChannel(base: Double, dense: Double, range: Double) -> Bool {
        base.isFinite && dense.isFinite && range.isFinite
            && base > dense * 1.01
            && range >= minimumDensityRange
    }

    private static func clamp(_ value: Double) -> Double {
        min(1, max(0, value.isFinite ? value : 0))
    }
}

extension RGBValue {
    var sanitizedLinearReference: RGBValue {
        RGBValue(
            red: max(DensityDevelopmentProfile.minimumSignal, red.isFinite ? red : DensityDevelopmentProfile.minimumSignal),
            green: max(DensityDevelopmentProfile.minimumSignal, green.isFinite ? green : DensityDevelopmentProfile.minimumSignal),
            blue: max(DensityDevelopmentProfile.minimumSignal, blue.isFinite ? blue : DensityDevelopmentProfile.minimumSignal)
        )
    }

    var decodedSRGB: RGBValue {
        RGBValue(red: Self.decode(red), green: Self.decode(green), blue: Self.decode(blue))
    }

    var geometricMean: Double {
        cbrt(max(0, red) * max(0, green) * max(0, blue))
    }

    static func decode(_ encoded: Double) -> Double {
        let value = max(0, encoded.isFinite ? encoded : 0)
        if value <= 0.04045 { return value / 12.92 }
        return pow((value + 0.055) / 1.055, 2.4)
    }
}
