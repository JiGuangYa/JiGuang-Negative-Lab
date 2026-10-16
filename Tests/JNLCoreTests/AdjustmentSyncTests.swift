import Foundation
import JNLCore
import Testing

@Suite("JNLCore adjustment sync")
struct AdjustmentSyncTests {
    private static let sourceFrameID = UUID()

    private func developedSource() -> FilmAdjustments {
        FilmAdjustments(
            exposure: 0.8,
            contrast: -0.2,
            highlights: -0.6,
            shadows: 0.4,
            whites: 0.3,
            blacks: -0.3,
            temperature: -900,
            tint: 22,
            saturation: 0.12,
            gamma: 0.7,
            preserveSprockets: false,
            borderTone: .charcoal,
            rotationQuarterTurns: 1,
            isHorizontallyFlipped: true,
            colorGrading: ThreeWayColorGrading(
                shadows: TonalColorAdjustment(hueDegrees: 210, amount: 0.3)
            ),
            colorLookID: UUID(),
            neutralWhiteBalance: NeutralWhiteBalance(
                point: NormalizedPoint(x: 0.4, y: 0.6),
                sampledColor: RGBValue(red: 0.5, green: 0.45, blue: 0.4),
                gains: RGBValue(red: 0.9, green: 1, blue: 1.1)
            ),
            localAdjustments: [
                RadialLocalAdjustment(
                    name: "天空",
                    mask: RadialMask(center: NormalizedPoint(x: 0.5, y: 0.8))
                )
            ],
            skinProtection: 0.6,
            negativeConversionMethod: .densityV1,
            densityCalibration: DensityCalibration(
                filmBase: DensityReference(
                    linearRGB: RGBValue(red: 0.8, green: 0.5, blue: 0.3),
                    point: NormalizedPoint(x: 0.02, y: 0.5),
                    sourceAssetID: Self.sourceFrameID
                )
            )
        )
    }

    @Test("Standard paste copies the global look and keeps frame geometry")
    func standardPasteKeepsFrameSpecificFields() {
        let source = developedSource()
        let target = FilmAdjustments(
            rotationQuarterTurns: 3,
            isHorizontallyFlipped: false,
            negativeConversionMethod: .adaptiveLegacy
        )

        let pasted = target.pasting(source, groups: .standard)

        #expect(pasted.exposure == source.exposure)
        #expect(pasted.blacks == source.blacks)
        #expect(pasted.temperature == source.temperature)
        #expect(pasted.tint == source.tint)
        #expect(pasted.gamma == source.gamma)
        #expect(pasted.saturation == source.saturation)
        #expect(pasted.negativeConversionMethod == .densityV1)
        #expect(pasted.colorGrading == source.colorGrading)
        #expect(pasted.colorLookID == source.colorLookID)
        #expect(pasted.skinProtection == source.skinProtection)
        #expect(pasted.preserveSprockets == false)
        #expect(pasted.borderTone == .charcoal)

        #expect(pasted.rotationQuarterTurns == 3)
        #expect(pasted.isHorizontallyFlipped == false)
        #expect(pasted.localAdjustments == nil)
        #expect(pasted.neutralWhiteBalance == nil)
    }

    @Test("Density references are shared without the source picker marker")
    func densityMarkersStayOnSourceFrame() {
        let pasted = FilmAdjustments().pasting(developedSource(), groups: .negativeConversion)
        let base = pasted.densityCalibration?.filmBase
        #expect(base?.linearRGB == RGBValue(red: 0.8, green: 0.5, blue: 0.3))
        #expect(base?.point == nil)
    }

    @Test("Unselected groups are untouched")
    func onlySelectedGroupsChange() {
        let target = FilmAdjustments(exposure: -1, temperature: 500)
        let pasted = target.pasting(developedSource(), groups: [.whiteBalance])
        #expect(pasted.exposure == -1)
        #expect(pasted.temperature == -900)
        #expect(pasted.tint == 22)
        #expect(pasted.gamma == target.gamma)
        #expect(pasted.colorLookID == nil)
    }

    @Test("Opt-in masks and orientation paste with fresh mask identities")
    func optInSpatialGroups() {
        let source = developedSource()
        let pasted = FilmAdjustments().pasting(source, groups: [.localAdjustments, .orientation])
        #expect(pasted.rotationQuarterTurns == 1)
        #expect(pasted.isHorizontallyFlipped == true)
        let masks = pasted.resolvedLocalAdjustments
        #expect(masks.count == 1)
        #expect(masks.first?.name == "天空")
        #expect(masks.first?.mask == source.resolvedLocalAdjustments.first?.mask)
        #expect(masks.first?.id != source.resolvedLocalAdjustments.first?.id)
        #expect(pasted.neutralWhiteBalance == nil)
    }

    @Test("Neutral grading and an empty LUT clear the destination")
    func neutralValuesClearDestination() {
        let target = FilmAdjustments(
            colorGrading: ThreeWayColorGrading(highlights: TonalColorAdjustment(hueDegrees: 40, amount: 0.5)),
            colorLookID: UUID(),
            localAdjustments: [RadialLocalAdjustment()]
        )
        let pasted = target.pasting(FilmAdjustments(), groups: .all)
        #expect(pasted.colorGrading == nil)
        #expect(pasted.colorLookID == nil)
        #expect(pasted.localAdjustments == nil)
    }

    @Test("Group order lists every group exactly once")
    func orderedGroupsCoverAll() {
        let union = AdjustmentSyncGroups.orderedGroups.reduce(AdjustmentSyncGroups()) { $0.union($1) }
        #expect(union == .all)
        #expect(Set(AdjustmentSyncGroups.orderedGroups.map(\.rawValue)).count == AdjustmentSyncGroups.orderedGroups.count)
    }
}
