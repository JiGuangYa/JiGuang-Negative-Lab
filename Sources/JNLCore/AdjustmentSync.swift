import Foundation

/// Independently selectable parts of a development that can be copied from
/// one frame to others ("copy/paste settings"). Shared with the future Windows
/// UI so both platforms paste exactly the same fields.
public struct AdjustmentSyncGroups: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    /// Conversion method, gamma, saturation and the roll's measured density
    /// references (without the per-frame picker markers).
    public static let negativeConversion = AdjustmentSyncGroups(rawValue: 1 << 0)
    /// Exposure, contrast, highlights, shadows, whites and blacks.
    public static let tone = AdjustmentSyncGroups(rawValue: 1 << 1)
    /// Global temperature and tint sliders.
    public static let whiteBalance = AdjustmentSyncGroups(rawValue: 1 << 2)
    /// Shadow / midtone / highlight color wheels.
    public static let colorGrading = AdjustmentSyncGroups(rawValue: 1 << 3)
    /// The referenced Cube LUT, or explicitly no LUT.
    public static let colorLook = AdjustmentSyncGroups(rawValue: 1 << 4)
    /// Automatic skin-tone protection strength.
    public static let skinProtection = AdjustmentSyncGroups(rawValue: 1 << 5)
    /// Sprocket preservation and border tone.
    public static let sprocketBorder = AdjustmentSyncGroups(rawValue: 1 << 6)
    /// Radial masks. Their coordinates are relative to the source frame, so
    /// this group is opt-in and only meaningful for matching compositions.
    public static let localAdjustments = AdjustmentSyncGroups(rawValue: 1 << 7)
    /// Quarter-turn rotation, horizontal flip, straightening and keystone.
    /// Opt-in for the same reason.
    public static let orientation = AdjustmentSyncGroups(rawValue: 1 << 8)
    /// The aspect-ratio crop. Opt-in: framing is a per-picture decision.
    public static let crop = AdjustmentSyncGroups(rawValue: 1 << 9)
    /// Dust and scratch repairs at the same source positions. Opt-in and
    /// only useful for dust that sits still across frames (sensor or
    /// light-table dust); dust on the film never repeats.
    public static let healSpots = AdjustmentSyncGroups(rawValue: 1 << 10)

    /// Black and white, lens filter, toning and paper.
    public static let monochrome = AdjustmentSyncGroups(rawValue: 1 << 11)

    /// Master and channel curves.
    public static let toneCurve = AdjustmentSyncGroups(rawValue: 1 << 12)
    /// Chroma noise suppression strength.
    public static let chromaNoiseReduction = AdjustmentSyncGroups(rawValue: 1 << 13)

    /// Global look settings that are always safe to share across a roll.
    public static let standard: AdjustmentSyncGroups = [
        .negativeConversion, .tone, .whiteBalance, .colorGrading,
        .colorLook, .skinProtection, .sprocketBorder, .monochrome, .toneCurve, .chromaNoiseReduction
    ]

    public static let all: AdjustmentSyncGroups = [
        .standard, .localAdjustments, .orientation, .crop, .healSpots
    ]

    /// Stable display order for selective-paste UIs.
    public static let orderedGroups: [AdjustmentSyncGroups] = [
        .negativeConversion, .tone, .toneCurve, .chromaNoiseReduction, .whiteBalance, .monochrome, .colorGrading,
        .colorLook, .skinProtection, .sprocketBorder, .localAdjustments, .orientation,
        .crop, .healSpots
    ]
}

extension FilmAdjustments {
    /// Returns these adjustments with the selected groups replaced by the
    /// matching fields of `source`. Fields outside `groups` are untouched and
    /// per-frame data that can never be transplanted safely is never copied:
    /// regional white-balance samples and density picker markers stay with the
    /// frame they were measured on.
    public func pasting(
        _ source: FilmAdjustments,
        groups: AdjustmentSyncGroups
    ) -> FilmAdjustments {
        var result = self

        if groups.contains(.negativeConversion) {
            result.negativeConversionMethod = source.negativeConversionMethod
            result.gamma = source.gamma
            result.saturation = source.saturation
            result.paperResponse = source.paperResponse
            var calibration = source.densityCalibration?.withoutAutomaticValues.withoutSpatialMarkers
            // The white of a frame without one of its own stays with that frame.
            if let own = densityCalibration?.maximumDensity, own.isRollWhite == true, calibration?.maximumDensity == nil {
                calibration = calibration ?? DensityCalibration()
                calibration?.maximumDensity = own
            }
            // The same for a base and range it shares with its roll.
            if let own = densityCalibration?.filmBase, own.isRollWhite == true, calibration?.filmBase == nil {
                calibration = calibration ?? DensityCalibration()
                calibration?.filmBase = own
            }
            // So does the headroom its own scene asked for.
            if let own = densityCalibration, own.isHeadroomAutomatic == true, calibration?.whiteHeadroom == nil {
                calibration = calibration ?? DensityCalibration()
                calibration?.setHeadroom(own.whiteHeadroom, isAutomatic: true)
            }
            result.densityCalibration = calibration?.isEmpty == false ? calibration : nil
        }
        if groups.contains(.tone) {
            result.exposure = source.exposure
            result.contrast = source.contrast
            result.highlightRollOff = source.highlightRollOff
            result.shadowRollOff = source.shadowRollOff
            result.highlights = source.highlights
            result.shadows = source.shadows
            result.whites = source.whites
            result.blacks = source.blacks
            // The sliders mean what they meant on the source photo.
            result.toneModel = source.toneModel
        }
        if groups.contains(.whiteBalance) {
            result.temperature = source.temperature
            result.tint = source.tint
        }
        if groups.contains(.colorGrading) {
            result.colorMixer = source.activeMixer
            let grading = source.colorGrading
            result.colorGrading = grading?.isNeutral == true ? nil : grading
        }
        if groups.contains(.toneCurve) {
            result.toneCurve = source.toneCurve
        }
        if groups.contains(.chromaNoiseReduction) {
            result.chromaNoiseReduction = source.chromaNoiseReduction
        }
        if groups.contains(.monochrome) {
            result.monochrome = source.monochrome
        }
        if groups.contains(.colorLook) {
            result.colorLookID = source.colorLookID
        }
        if groups.contains(.skinProtection) {
            result.skinProtection = source.skinProtection
        }
        if groups.contains(.sprocketBorder) {
            result.setFilmEdgeChoice(source.resolvedFilmEdgeChoice)
            result.borderTone = source.borderTone
        }
        if groups.contains(.localAdjustments) {
            let masks = source.resolvedLocalAdjustments.map { entry -> RadialLocalAdjustment in
                // Fresh identities keep undo, selection and UI state of the
                // destination frame independent from the source frame.
                var copy = entry
                copy.id = UUID()
                return copy.clamped
            }
            result.localAdjustments = masks.isEmpty ? nil : masks
        }
        if groups.contains(.orientation) {
            // A crop that is not pasted keeps covering the same content.
            if !groups.contains(.crop), let crop = result.crop {
                result.crop = crop.reoriented(
                    fromQuarterTurns: rotationQuarterTurns ?? 0,
                    flipped: isHorizontallyFlipped == true,
                    toQuarterTurns: source.rotationQuarterTurns ?? 0,
                    flipped: source.isHorizontallyFlipped == true
                )
            }
            result.rotationQuarterTurns = source.rotationQuarterTurns
            result.isHorizontallyFlipped = source.isHorizontallyFlipped
            result.straightenDegrees = source.straightenDegrees
            result.keystoneVertical = source.keystoneVertical
            result.keystoneHorizontal = source.keystoneHorizontal
            result.geometryOrder = source.geometryOrder
        }
        if groups.contains(.crop) {
            // The crop is defined on the source's orientation; follow the
            // destination's when orientation itself is not pasted.
            if groups.contains(.orientation) {
                result.crop = source.crop
            } else {
                result.crop = source.crop?.reoriented(
                    fromQuarterTurns: source.rotationQuarterTurns ?? 0,
                    flipped: source.isHorizontallyFlipped == true,
                    toQuarterTurns: rotationQuarterTurns ?? 0,
                    flipped: isHorizontallyFlipped == true
                )
            }
        }
        if groups.contains(.healSpots) {
            let spots = source.resolvedHealSpots.map { spot -> HealSpot in
                var copy = spot
                copy.id = UUID()
                return copy.clamped
            }
            result.healSpots = spots.isEmpty ? nil : spots
        }
        return result
    }
}

public extension FilmAdjustments {
    /// An edit in the inspector changes only the controls that moved. Never
    /// replace a neighbour's framing, samples, calibration, masks or repairs.
    func matchingChanges(from old: Self, to new: Self) -> Self {
        var result = self
        func copy<T: Equatable>(_ key: WritableKeyPath<Self, T>) {
            if old[keyPath: key] != new[keyPath: key] { result[keyPath: key] = new[keyPath: key] }
        }
        for (key, _) in SharedRecipe.ranges { copy(key) }
        copy(\.highlightRollOff)
        copy(\.shadowRollOff)
        copy(\.toneModel)
        copy(\.negativeConversionMethod)
        copy(\.paperResponse)
        copy(\.skinProtection)
        copy(\.colorLookID)
        copy(\.borderTone)
        if let before = old.neutralWhiteBalance, let after = new.neutralWhiteBalance,
           before.strength != after.strength {
            result.neutralWhiteBalance?.strength = after.strength
        }
        if old.densityCalibration?.whiteHeadroom != new.densityCalibration?.whiteHeadroom,
           resolvedNegativeConversionMethod == .densityV1 {
            var calibration = densityCalibration ?? DensityCalibration()
            calibration.setHeadroom(new.densityCalibration?.whiteHeadroom)
            result.densityCalibration = calibration.isEmpty ? nil : calibration
        }
        if old.colorMixer != new.colorMixer {
            let a = old.mixerBands, b = new.mixerBands
            var bands = mixerBands
            for i in bands.indices {
                if a[i].hue != b[i].hue { bands[i].hue = b[i].hue }
                if a[i].saturation != b[i].saturation { bands[i].saturation = b[i].saturation }
                if a[i].luminance != b[i].luminance { bands[i].luminance = b[i].luminance }
            }
            result.colorMixer = bands
            result.colorMixer = result.activeMixer
        }
        if old.colorGrading != new.colorGrading {
            var wheels = resolvedColorGrading
            for range in TonalRange.allCases {
                let a = old.resolvedColorGrading[range], b = new.resolvedColorGrading[range]
                if a.hueDegrees != b.hueDegrees { wheels[range].hueDegrees = b.hueDegrees }
                if a.amount != b.amount { wheels[range].amount = b.amount }
            }
            result.colorGrading = wheels.isNeutral ? nil : wheels
        }
        if old.toneCurve != new.toneCurve {
            var curve = toneCurve ?? ToneCurve()
            let a = old.toneCurve ?? ToneCurve(), b = new.toneCurve ?? ToneCurve()
            for channel in CurveChannel.allCases where a[channel] != b[channel] {
                curve[channel] = b[channel]
            }
            result.toneCurve = curve == ToneCurve() ? nil : curve
        }
        if old.monochrome != new.monochrome {
            let off = MonochromeSettings(isEnabled: false)
            let a = old.monochrome ?? off, b = new.monochrome ?? off
            var mono = monochrome ?? off
            if a.isEnabled != b.isEnabled { mono.isEnabled = b.isEnabled }
            if a.filter != b.filter { mono.filter = b.filter }
            if a.filterStrength != b.filterStrength { mono.filterStrength = b.filterStrength }
            if a.toning != b.toning { mono.toning = b.toning }
            if a.toningStrength != b.toningStrength { mono.toningStrength = b.toningStrength }
            if a.paperWarmth != b.paperWarmth { mono.paperWarmth = b.paperWarmth }
            if a.paperGrade != b.paperGrade { mono.paperGrade = b.paperGrade }
            if a.highlightGrade != b.highlightGrade { mono.highlightGrade = b.highlightGrade }
            result.monochrome = mono == off ? nil : mono
        }
        if old.pausedSections != new.pausedSections {
            let changed = Set(old.pausedSections ?? []).symmetricDifference(new.pausedSections ?? [])
                .subtracting([.dust, .local])
            let paused = DevelopmentSection.allCases.filter {
                (changed.contains($0) ? new.pausedSections : pausedSections)?.contains($0) == true
            }
            result.pausedSections = paused.isEmpty ? nil : paused
        }
        return result
    }
}
