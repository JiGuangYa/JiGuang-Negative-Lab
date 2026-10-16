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

    /// Global look settings that are always safe to share across a roll.
    public static let standard: AdjustmentSyncGroups = [
        .negativeConversion, .tone, .whiteBalance, .colorGrading,
        .colorLook, .skinProtection, .sprocketBorder
    ]

    public static let all: AdjustmentSyncGroups = [
        .standard, .localAdjustments, .orientation
    ]

    /// Stable display order for selective-paste UIs.
    public static let orderedGroups: [AdjustmentSyncGroups] = [
        .negativeConversion, .tone, .whiteBalance, .colorGrading,
        .colorLook, .skinProtection, .sprocketBorder, .localAdjustments, .orientation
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
            result.densityCalibration = source.densityCalibration?.withoutSpatialMarkers
        }
        if groups.contains(.tone) {
            result.exposure = source.exposure
            result.contrast = source.contrast
            result.highlights = source.highlights
            result.shadows = source.shadows
            result.whites = source.whites
            result.blacks = source.blacks
        }
        if groups.contains(.whiteBalance) {
            result.temperature = source.temperature
            result.tint = source.tint
        }
        if groups.contains(.colorGrading) {
            let grading = source.colorGrading
            result.colorGrading = grading?.isNeutral == true ? nil : grading
        }
        if groups.contains(.colorLook) {
            result.colorLookID = source.colorLookID
        }
        if groups.contains(.skinProtection) {
            result.skinProtection = source.skinProtection
        }
        if groups.contains(.sprocketBorder) {
            result.preserveSprockets = source.preserveSprockets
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
            result.rotationQuarterTurns = source.rotationQuarterTurns
            result.isHorizontallyFlipped = source.isHorizontallyFlipped
            result.straightenDegrees = source.straightenDegrees
            result.keystoneVertical = source.keystoneVertical
            result.keystoneHorizontal = source.keystoneHorizontal
        }
        return result
    }
}
