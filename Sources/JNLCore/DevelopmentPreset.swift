import Foundation

public enum BorderTone: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case warmWhite
    case charcoal
    case transparent

    public var id: String { rawValue }
}

public enum DevelopmentSection: String, Codable, CaseIterable, Sendable {
    case tone, whiteBalance, curve, grading, lut, monochrome, mixer, local, dust
}

/// Non-destructive settings shared by the macOS library and future Windows UI.
/// Aperture analysis remains separate because it is specific to each source frame.
public struct FilmAdjustments: Codable, Hashable, Sendable {
    public var highlightRollOff: Double?
    public var shadowRollOff: Double?
    public var colorMixer: [MixerBand]?
    public var pausedSections: [DevelopmentSection]?

    /// Pause only at render time. Snapshots and versions keep the original settings.
    public var rendered: Self {
        guard let pausedSections else { return self }
        var a = self
        for section in pausedSections {
            switch section {
            case .tone:
                a.exposure = 0
                a.contrast = 0
                a.highlightRollOff = nil
                a.shadowRollOff = nil
                a.highlights = 0
                a.shadows = 0
                a.whites = 0
                a.blacks = 0
                a.gamma = 1
                a.saturation = 0
            case .whiteBalance:
                a.temperature = 0
                a.tint = 0
                a.neutralWhiteBalance = nil
            case .curve: a.toneCurve = nil
            case .grading: a.colorGrading = nil
            case .lut: a.colorLookID = nil
            case .monochrome: a.monochrome = nil
            case .mixer: a.colorMixer = nil
            case .local: a.localAdjustments = nil
            case .dust: a.healSpots = nil
            }
        }
        a.pausedSections = nil
        return a
    }

    /// A master always needs density measurements, even on legacy frames.
    /// Leave the geometry, calibration and enabled dust repairs intact.
    public var forFlatMaster: Self {
        var a = rendered
        a.negativeConversionMethod = .densityV1
        a.pausedSections = DevelopmentSection.allCases.filter { $0 != .dust }
        a.chromaNoiseReduction = nil
        a.paperResponse = nil
        return a.rendered
    }

    /// Keep aperture, geometry, flat field and enabled repairs. A synthetic
    /// border would replace transmitted light with a display colour.
    public var forLinearNegative: Self {
        var a = forFlatMaster
        a.filmEdgeChoice = FilmEdgeChoice.none
        return a
    }

    public var exposure: Double
    public var contrast: Double
    public var highlights: Double
    public var shadows: Double
    public var whites: Double
    public var blacks: Double
    public var temperature: Double
    public var tint: Double
    public var saturation: Double
    public var gamma: Double
    /// Whether the scan's own edge is rendered. Off with `.roll`, whose picture
    /// is rendered bare and then mounted; turning it on chooses the own edge.
    public var preserveSprockets: Bool {
        didSet {
            if filmEdgeChoice == FilmEdgeChoice.roll, preserveSprockets { filmEdgeChoice = nil }
        }
    }
    /// Optional so older libraries retain their exact edge behaviour. When
    /// absent, `preserveSprockets` resolves to `.own` or `.none`.
    public var filmEdgeChoice: FilmEdgeChoice? {
        didSet {
            if filmEdgeChoice == FilmEdgeChoice.own { filmEdgeChoice = nil; preserveSprockets = true }
            else if filmEdgeChoice == FilmEdgeChoice.none { filmEdgeChoice = nil; preserveSprockets = false }
            else if filmEdgeChoice == FilmEdgeChoice.roll { preserveSprockets = false }
        }
    }
    public var borderTone: BorderTone
    /// Optional so libraries written before orientation controls decode without migration.
    public var rotationQuarterTurns: Int?
    public var isHorizontallyFlipped: Bool?
    /// Optional so v0.11 and earlier libraries decode without migration.
    public var colorGrading: ThreeWayColorGrading?
    /// References a LUT stored once in JNL's separate color-look catalog.
    public var colorLookID: UUID?
    /// Optional so v0.13 and earlier libraries decode without migration.
    public var neutralWhiteBalance: NeutralWhiteBalance?
    /// Spatial corrections are per-frame and deliberately optional for legacy JSON.
    public var localAdjustments: [RadialLocalAdjustment]?
    /// 0...1 automatic protection applied to local and creative color effects.
    public var skinProtection: Double?
    /// Optional so v0.14 and earlier libraries retain their pixel-identical
    /// adaptive render until the user explicitly reconverts the frame.
    public var negativeConversionMethod: NegativeConversionMethod?
    /// Per-frame/roll physical references for density-domain inversion.
    public var densityCalibration: DensityCalibration?
    /// Optional so presets written before colour paper response was added
    /// continue to decode and render as before.
    public var paperResponse: ColorPaperResponse?
    /// Fine rotation in degrees, clockwise positive, applied after quarter
    /// turns and flip. Optional so libraries before 0.17 decode unchanged.
    public var straightenDegrees: Double?
    /// Keystone correction (−1...1); optional so older libraries decode.
    public var keystoneVertical: Double?
    public var keystoneHorizontal: Double?
    /// Missing in libraries before 0.29, where the frame was cut before the
    /// scan was turned.
    public var geometryOrder: GeometryOrder?
    /// Dust and scratch repairs in source coordinates. Per-frame only;
    /// optional so libraries before 0.18 decode unchanged.
    public var healSpots: [HealSpot]?
    /// Aspect-ratio crop of the corrected picture. Per-frame only.
    public var crop: FrameCrop?
    /// Missing in libraries and presets written before 0.22, whose whites,
    /// blacks and highlights keep their established rendering until one of
    /// those sliders is edited or a current preset is applied.
    public var toneModel: ToneModel?
    /// Optional so libraries and presets before 0.26 stay in colour.
    public var monochrome: MonochromeSettings?
    /// Optional so libraries and presets before 0.27 keep a straight curve.
    public var toneCurve: ToneCurve?
    /// Optional so older libraries keep their original grain and colour.
    public var chromaNoiseReduction: Double?

    public init(
        exposure: Double = 0.25,
        contrast: Double = 0.08,
        highlights: Double = -0.20,
        shadows: Double = 0.15,
        whites: Double = 0.08,
        blacks: Double = -0.06,
        temperature: Double = -400,
        tint: Double = -5,
        saturation: Double = 0,
        gamma: Double = 0.88,
        preserveSprockets: Bool = true,
        filmEdgeChoice: FilmEdgeChoice? = nil,
        borderTone: BorderTone = .warmWhite,
        rotationQuarterTurns: Int? = nil,
        isHorizontallyFlipped: Bool? = nil,
        colorGrading: ThreeWayColorGrading? = nil,
        colorLookID: UUID? = nil,
        neutralWhiteBalance: NeutralWhiteBalance? = nil,
        localAdjustments: [RadialLocalAdjustment]? = nil,
        skinProtection: Double? = nil,
        negativeConversionMethod: NegativeConversionMethod? = .densityV1,
        densityCalibration: DensityCalibration? = nil,
        paperResponse: ColorPaperResponse? = nil,
        straightenDegrees: Double? = nil,
        keystoneVertical: Double? = nil,
        keystoneHorizontal: Double? = nil,
        healSpots: [HealSpot]? = nil,
        crop: FrameCrop? = nil,
        toneModel: ToneModel? = .levelsV1,
        monochrome: MonochromeSettings? = nil,
        toneCurve: ToneCurve? = nil,
        chromaNoiseReduction: Double? = nil,
        geometryOrder: GeometryOrder? = nil
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.whites = whites
        self.blacks = blacks
        self.temperature = temperature
        self.tint = tint
        self.saturation = saturation
        self.gamma = gamma
        self.preserveSprockets = preserveSprockets
        self.filmEdgeChoice = filmEdgeChoice
        self.borderTone = borderTone
        self.rotationQuarterTurns = rotationQuarterTurns
        self.isHorizontallyFlipped = isHorizontallyFlipped
        self.colorGrading = colorGrading
        self.colorLookID = colorLookID
        self.neutralWhiteBalance = neutralWhiteBalance
        self.localAdjustments = localAdjustments
        self.skinProtection = skinProtection
        self.negativeConversionMethod = negativeConversionMethod
        self.densityCalibration = densityCalibration
        self.paperResponse = paperResponse
        self.straightenDegrees = straightenDegrees
        self.keystoneVertical = keystoneVertical
        self.keystoneHorizontal = keystoneHorizontal
        self.healSpots = healSpots
        self.crop = crop
        self.toneModel = toneModel
        self.monochrome = monochrome
        self.toneCurve = toneCurve
        self.chromaNoiseReduction = chromaNoiseReduction.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        self.geometryOrder = geometryOrder
        if let filmEdgeChoice {
            setFilmEdgeChoice(filmEdgeChoice)
        }
    }

    public static let neutral = FilmAdjustments(
        exposure: 0,
        contrast: 0,
        highlights: 0,
        shadows: 0,
        whites: 0,
        blacks: 0,
        temperature: 0,
        tint: 0,
        saturation: 0,
        gamma: 1,
        preserveSprockets: true,
        borderTone: .warmWhite
    )

    /// The new three-way choice, with a source-compatible fallback for old
    /// libraries that only stored `preserveSprockets`.
    public var resolvedFilmEdgeChoice: FilmEdgeChoice {
        filmEdgeChoice == FilmEdgeChoice.roll ? .roll : (preserveSprockets ? .own : .none)
    }

    public mutating func setFilmEdgeChoice(_ choice: FilmEdgeChoice) {
        switch choice {
        case .roll:
            // The picture itself is rendered without an edge and then mounted.
            filmEdgeChoice = .roll
            preserveSprockets = false
        case .own:
            filmEdgeChoice = nil
            preserveSprockets = true
        case .none:
            filmEdgeChoice = nil
            preserveSprockets = false
        }
    }

    /// Applies a reusable look without changing per-frame orientation.
    public func applyingPreset(_ preset: FilmAdjustments) -> FilmAdjustments {
        var applied = preset
        applied.pausedSections = pausedSections
        applied.rotationQuarterTurns = rotationQuarterTurns
        applied.isHorizontallyFlipped = isHorizontallyFlipped
        applied.straightenDegrees = straightenDegrees
        applied.keystoneVertical = keystoneVertical
        applied.keystoneHorizontal = keystoneHorizontal
        applied.geometryOrder = geometryOrder
        applied.healSpots = healSpots
        applied.crop = crop
        applied.neutralWhiteBalance = neutralWhiteBalance
        applied.localAdjustments = localAdjustments
        applied.skinProtection = skinProtection
        applied.negativeConversionMethod = negativeConversionMethod
        applied.densityCalibration = densityCalibration
        return applied
    }

    /// How the picture sits in the frame: turns, mirror, straightening,
    /// keystone, crop and dust repairs. Everything else is development.
    public func withFraming(of other: FilmAdjustments) -> FilmAdjustments {
        var result = self
        result.rotationQuarterTurns = other.rotationQuarterTurns
        result.isHorizontallyFlipped = other.isHorizontallyFlipped
        result.straightenDegrees = other.straightenDegrees
        result.keystoneVertical = other.keystoneVertical
        result.keystoneHorizontal = other.keystoneHorizontal
        result.geometryOrder = other.geometryOrder
        result.crop = other.crop
        result.healSpots = other.healSpots
        return result
    }

    /// Preset matching deliberately ignores per-frame orientation, and the
    /// tone model: a photo edited before 0.22 still shows the preset whose
    /// slider values it carries.
    public func matchesPreset(_ preset: FilmAdjustments) -> Bool {
        var applied = applyingPreset(preset)
        applied.toneModel = toneModel
        return applied == self
    }

    public var resolvedColorGrading: ThreeWayColorGrading {
        colorGrading ?? .neutral
    }

    /// The black-and-white rendering to apply, or nil for colour.
    public var activeMonochrome: MonochromeSettings? {
        monochrome.flatMap { $0.isEnabled ? $0 : nil }
    }

    /// The table to apply to finished display values, or nil for a straight
    /// line. Channel curves never tint a black-and-white picture, whose paper
    /// grade comes before the curve.
    public var toneCurveTable: [RGBValue]? {
        if let mono = activeMonochrome, mono.changesContrast { return gradedCurveTable(mono) }
        guard let toneCurve else { return nil }
        let isMono = activeMonochrome != nil
        guard isMono ? !ToneCurve.isLine(toneCurve.master) : !toneCurve.isNeutral else { return nil }
        return toneCurve.table(masterOnly: isMono)
    }

    private func gradedCurveTable(_ mono: MonochromeSettings) -> [RGBValue] {
        let inputs = (0...ToneCurve.tableSteps).map { Double($0) / Double(ToneCurve.tableSteps) }
        var values = PaperGrade.values(shadows: mono.shadowPaperGrade, highlights: mono.highlightPaperGrade, at: inputs)
        if let master = toneCurve?.master, !ToneCurve.isLine(master) { values = ToneCurve.values(master, at: values) }
        return values.map { RGBValue(red: $0, green: $0, blue: $0) }
    }

    public var resolvedLocalAdjustments: [RadialLocalAdjustment] {
        Array((localAdjustments ?? []).prefix(RadialLocalAdjustment.maximumCount))
    }

    public var resolvedSkinProtection: Double {
        min(1, max(0, skinProtection ?? 0))
    }

    /// Missing means the asset predates v0.15, so its established rendering
    /// must remain unchanged until the user asks JNL to reconvert it.
    public var resolvedNegativeConversionMethod: NegativeConversionMethod {
        negativeConversionMethod ?? .adaptiveLegacy
    }

    /// Missing means the adjustments predate 0.22.
    public var resolvedToneModel: ToneModel {
        toneModel ?? .offsetLegacy
    }

    /// Both renderers skip the table entirely when it changes nothing.
    public var toneLevels: ToneLevels? {
        let levels = ToneLevels(self)
        return levels.isIdentity ? nil : levels
    }

    /// Removes all fields whose coordinates or meaning belong to one frame.
    /// Development presets may safely retain global look settings only.
    public var reusablePresetAdjustments: FilmAdjustments {
        var reusable = self
        reusable.pausedSections = nil
        reusable.rotationQuarterTurns = nil
        reusable.isHorizontallyFlipped = nil
        reusable.straightenDegrees = nil
        reusable.keystoneVertical = nil
        reusable.keystoneHorizontal = nil
        reusable.geometryOrder = nil
        reusable.healSpots = nil
        reusable.crop = nil
        reusable.neutralWhiteBalance = nil
        reusable.localAdjustments = nil
        reusable.skinProtection = nil
        reusable.negativeConversionMethod = nil
        reusable.densityCalibration = nil
        return reusable
    }

    /// Back to what the person chose, before a photo is measured again.
    public mutating func removeAutomaticBalance() {
        if neutralWhiteBalance?.isAutomatic == true { neutralWhiteBalance = nil }
        let calibration = densityCalibration?.withoutAutomaticValues
        densityCalibration = calibration?.isEmpty == false ? calibration : nil
    }

    /// A newly created virtual frame has a different coordinate system from
    /// its source strip, so spatial corrections must start empty.
    public var adjustmentsForVirtualFrame: FilmAdjustments {
        var child = self
        child.neutralWhiteBalance = nil
        child.localAdjustments = nil
        child.healSpots = nil
        child.crop = nil
        child.skinProtection = nil
        child.densityCalibration = densityCalibration?.withoutAutomaticValues.withoutSpatialMarkers
        return child
    }
}

public struct DevelopmentPreset: Codable, Hashable, Identifiable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var name: String
    public var summary: String
    public var adjustments: FilmAdjustments
    public var createdAt: Date
    public var updatedAt: Date
    public var isBuiltIn: Bool
    /// A hint for portable presets. Only the local ID can identify a LUT.
    public var colorLookSourceFilename: String?

    public init(
        version: Int = DevelopmentPreset.currentVersion,
        id: UUID = UUID(),
        name: String,
        summary: String = "",
        adjustments: FilmAdjustments,
        createdAt: Date = .now,
        updatedAt: Date = .now,
        isBuiltIn: Bool = false
    ) {
        self.version = version
        self.id = id
        self.name = name
        self.summary = summary
        self.adjustments = adjustments
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isBuiltIn = isBuiltIn
    }
}

public struct DevelopmentPresetDocument: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var presets: [DevelopmentPreset]

    public init(
        schemaVersion: Int = DevelopmentPresetDocument.currentSchemaVersion,
        presets: [DevelopmentPreset]
    ) {
        self.schemaVersion = schemaVersion
        self.presets = presets
    }
}

public enum DevelopmentPresetCatalog {
    public static let builtIn: [DevelopmentPreset] = [
        DevelopmentPreset(
            id: UUID(uuidString: "9A000001-4A4E-4C42-9000-000000000001")!,
            name: "JNL 自然暖调",
            summary: "适合 Kodak Gold 与日常整卷翻拍",
            adjustments: FilmAdjustments(),
            isBuiltIn: true
        ),
        DevelopmentPreset(
            id: UUID(uuidString: "9A000002-4A4E-4C42-9000-000000000002")!,
            name: "清透日光",
            summary: "更中性的白平衡与轻微通透感",
            adjustments: FilmAdjustments(
                exposure: 0.15,
                contrast: 0.04,
                highlights: -0.12,
                shadows: 0.08,
                whites: 0.04,
                blacks: -0.03,
                temperature: 0,
                tint: 0,
                saturation: 0.04,
                gamma: 0.94
            ),
            isBuiltIn: true
        ),
        DevelopmentPreset(
            id: UUID(uuidString: "9A000003-4A4E-4C42-9000-000000000003")!,
            name: "柔和人像",
            summary: "压低高光、提升阴影并略微暖化肤色",
            adjustments: FilmAdjustments(
                exposure: 0.30,
                contrast: -0.02,
                highlights: -0.28,
                shadows: 0.22,
                whites: 0.03,
                blacks: -0.02,
                temperature: -550,
                tint: -8,
                saturation: -0.04,
                gamma: 0.90
            ),
            isBuiltIn: true
        ),
        DevelopmentPreset(
            id: UUID(uuidString: "9A000004-4A4E-4C42-9000-000000000004")!,
            name: "高对比街拍",
            summary: "更深黑位、更强层次与少量色彩增益",
            adjustments: FilmAdjustments(
                exposure: 0.20,
                contrast: 0.18,
                highlights: -0.12,
                shadows: 0.05,
                whites: 0.12,
                blacks: -0.15,
                temperature: -80,
                tint: -2,
                saturation: 0.06,
                gamma: 0.84
            ),
            isBuiltIn: true
        ),
        DevelopmentPreset(
            id: UUID(uuidString: "9A000005-4A4E-4C42-9000-000000000005")!,
            name: "中性扫描",
            summary: "不叠加额外明暗与白平衡，便于后续精修",
            adjustments: .neutral,
            isBuiltIn: true
        )
    ]
}
