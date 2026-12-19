import Foundation
import JNLCore
import Testing

@Suite("JNLCore development presets")
struct DevelopmentPresetTests {
    @Test("Built-in presets have stable unique identities and useful names")
    func builtInCatalogIsStable() {
        let presets = DevelopmentPresetCatalog.builtIn
        #expect(presets.count == 5)
        #expect(Set(presets.map(\.id)).count == presets.count)
        #expect(Set(presets.map(\.name)).count == presets.count)
        #expect(presets.allSatisfy { $0.isBuiltIn })
        #expect(presets.allSatisfy { !$0.name.isEmpty && !$0.summary.isEmpty })
    }

    @Test("Applying a preset preserves frame orientation")
    func presetPreservesOrientation() {
        let source = FilmAdjustments(
            exposure: -0.5,
            rotationQuarterTurns: 3,
            isHorizontallyFlipped: true
        )
        let look = DevelopmentPresetCatalog.builtIn[2].adjustments
        let applied = source.applyingPreset(look)

        #expect(applied.exposure == look.exposure)
        #expect(applied.temperature == look.temperature)
        #expect(applied.preserveSprockets == look.preserveSprockets)
        #expect(applied.colorGrading == look.colorGrading)
        #expect(applied.colorLookID == look.colorLookID)
        #expect(applied.rotationQuarterTurns == 3)
        #expect(applied.isHorizontallyFlipped == true)
        #expect(applied.matchesPreset(look))
    }

    @Test("Preset matching ignores frame-specific geometry and local corrections")
    func presetMatchingIgnoresFrameSpecificCorrections() {
        let preset = DevelopmentPresetCatalog.builtIn[1].adjustments
        var oriented = preset
        oriented.rotationQuarterTurns = 1
        oriented.isHorizontallyFlipped = true
        oriented.localAdjustments = [RadialLocalAdjustment()]
        oriented.skinProtection = 0.65
        #expect(oriented.matchesPreset(preset))

        oriented.exposure += 0.01
        #expect(!oriented.matchesPreset(preset))
    }

    @Test("Preset documents round trip without losing adjustment values")
    func presetDocumentRoundTrip() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let custom = DevelopmentPreset(
            id: UUID(uuidString: "09000000-0000-0000-0000-000000000001")!,
            name: "My 400-speed look",
            summary: "Camera scan preset",
            adjustments: FilmAdjustments(
                exposure: 0.4,
                gamma: 0.91,
                borderTone: .charcoal,
                colorGrading: ThreeWayColorGrading(
                    shadows: TonalColorAdjustment(hueDegrees: 220, amount: 0.2)
                ),
                colorLookID: UUID(uuidString: "C0120000-0000-0000-0000-000000000002")!
            ),
            createdAt: date,
            updatedAt: date
        )
        let document = DevelopmentPresetDocument(presets: [custom])
        let decoded = try JSONDecoder().decode(
            DevelopmentPresetDocument.self,
            from: JSONEncoder().encode(document)
        )

        #expect(decoded == document)
        #expect(decoded.presets[0].colorLookSourceFilename == nil)
        var portable = custom
        portable.colorLookSourceFilename = "warm.cube"
        let imported = try JSONDecoder().decode(DevelopmentPreset.self, from: JSONEncoder().encode(portable))
        #expect(imported == portable)
        #expect(decoded.presets[0].adjustments.borderTone == .charcoal)
        #expect(decoded.presets[0].adjustments.gamma == 0.91)
        #expect(decoded.presets[0].adjustments.colorGrading?.shadows.amount == 0.2)
        #expect(decoded.presets[0].adjustments.colorLookID == UUID(uuidString: "C0120000-0000-0000-0000-000000000002"))
    }
}
