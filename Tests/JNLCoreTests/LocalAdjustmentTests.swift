import Foundation
import JNLCore
import Testing

@Suite("JNLCore local adjustments")
struct LocalAdjustmentTests {
    @Test("Normalized points round trip through display orientation")
    func pointOrientationRoundTrip() {
        let source = NormalizedPoint(x: 0.17, y: 0.73)
        for turns in -4...4 {
            for flipped in [false, true] {
                let display = source
                    .verticallyFlipped()
                    .oriented(quarterTurns: turns, horizontallyFlipped: flipped)
                let restored = display
                    .unoriented(quarterTurns: turns, horizontallyFlipped: flipped)
                    .verticallyFlipped()
                #expect(abs(restored.x - source.x) < 0.000_001)
                #expect(abs(restored.y - source.y) < 0.000_001)
            }
        }
    }

    @Test("Preview mapper round trips full and cropped coordinates in all orientations")
    func previewCoordinateMapperRoundTrip() {
        let viewports = [
            NormalizedRect(x: 0, y: 0, width: 1, height: 1),
            NormalizedRect(x: 0.13, y: 0.21, width: 0.68, height: 0.57)
        ]
        let source = NormalizedPoint(x: 0.41, y: 0.52)
        let radii = NormalizedPoint(x: 0.14, y: 0.09)

        for viewport in viewports {
            for turns in 0..<4 {
                for flipped in [false, true] {
                    let mapper = PreviewCoordinateMapper(
                        sourceViewport: viewport,
                        quarterTurns: turns,
                        horizontallyFlipped: flipped
                    )
                    let restored = mapper.sourcePoint(
                        forDisplayPoint: mapper.displayPoint(forSourcePoint: source)
                    )
                    #expect(abs(restored.x - source.x) < 0.000_001)
                    #expect(abs(restored.y - source.y) < 0.000_001)

                    let restoredRadii = mapper.sourceRadii(
                        forDisplayRadii: mapper.displayRadii(forSourceRadii: radii)
                    )
                    #expect(abs(restoredRadii.x - radii.x) < 0.000_001)
                    #expect(abs(restoredRadii.y - radii.y) < 0.000_001)
                }
            }
        }
    }

    @Test("Radial masks have a smooth deterministic feather")
    func radialMaskWeights() {
        let mask = RadialMask(
            center: .center,
            radiusX: 0.4,
            radiusY: 0.2,
            feather: 0.5
        )
        #expect(mask.weight(at: .center) == 1)
        #expect(abs(mask.weight(at: NormalizedPoint(x: 0.8, y: 0.5)) - 0.5) < 0.000_001)
        #expect(mask.weight(at: NormalizedPoint(x: 0.9, y: 0.5)) == 0)
        #expect(mask.weight(at: NormalizedPoint(x: 0.5, y: 0.7)) == 0)
    }

    @Test("Neutral picker balances a valid patch and rejects clipped samples")
    func neutralWhiteBalance() throws {
        let sample = RGBValue(red: 0.8, green: 0.4, blue: 0.2)
        let correction = try #require(
            NeutralWhiteBalanceSampler.correction(at: .center, sampledColor: sample)
        )
        let balanced = LocalAdjustmentProcessor.applyNeutralWhiteBalance(
            to: sample,
            correction: correction
        )

        #expect(abs(balanced.red - balanced.green) < 0.000_001)
        #expect(abs(balanced.green - balanced.blue) < 0.000_001)
        #expect(NeutralWhiteBalanceSampler.correction(
            at: .center,
            sampledColor: RGBValue(red: 1, green: 1, blue: 1)
        ) == nil)
        #expect(NeutralWhiteBalanceSampler.correction(
            at: .center,
            sampledColor: RGBValue(red: 0, green: 0, blue: 0)
        ) == nil)
    }

    @Test("Local tone changes only masked pixels and skin protection attenuates it")
    func maskedToneAndSkinProtection() {
        let adjustment = RadialLocalAdjustment(
            mask: RadialMask(center: .center, radiusX: 0.3, radiusY: 0.3, feather: 0.5),
            tone: LocalToneAdjustment(exposure: 1, temperature: -0.5, exposureModel: nil)
        )
        let skin = RGBValue(red: 0.72, green: 0.45, blue: 0.32)
        let outside = LocalAdjustmentProcessor.apply(
            to: skin,
            at: NormalizedPoint(x: 0.05, y: 0.05),
            adjustments: [adjustment]
        )
        let unprotected = LocalAdjustmentProcessor.apply(
            to: skin,
            at: .center,
            adjustments: [adjustment]
        )
        let protected = LocalAdjustmentProcessor.apply(
            to: skin,
            at: .center,
            adjustments: [adjustment],
            skinProtection: 1
        )

        #expect(outside == skin)
        #expect(unprotected != skin)
        #expect(colorDistance(protected, skin) < colorDistance(unprotected, skin))
        #expect(SkinToneProtection.confidence(for: skin) > 0.5)
        #expect(SkinToneProtection.confidence(
            for: RGBValue(red: 0.18, green: 0.32, blue: 0.82)
        ) < 0.05)
    }

    @Test("Skin protection attenuates encoded color edits after linear exposure")
    func linearLocalSkinProtection() {
        let skin = RGBValue(red: 0.72, green: 0.45, blue: 0.32)
        let tone = LocalToneAdjustment(exposure: 1, contrast: 0.2, temperature: -0.5, tint: 0.4)
        let output = LocalAdjustmentProcessor.apply(
            to: skin, at: .center, adjustments: [RadialLocalAdjustment(tone: tone)], skinProtection: 0.7
        )
        let weight = 1 - 0.7 * SkinToneProtection.confidence(for: skin)
        let warmth = -0.5 * weight * 0.12
        let magenta = 0.4 * weight * 0.08
        func expected(_ channel: Double) -> Double {
            (encodeExtendedSRGB(decodeExtendedSRGB(channel) * 2) - 0.5) * 1.2 + 0.5
        }
        #expect(abs(output.red - (expected(skin.red) + warmth + magenta / 2)) < 1e-12)
        #expect(abs(output.green - (expected(skin.green) - magenta)) < 1e-12)
        #expect(abs(output.blue - (expected(skin.blue) - warmth + magenta / 2)) < 1e-12)
    }

    @Test("Local EV scales linear light, including halfway through the feather")
    func localExposure() throws {
        let grey = encodeExtendedSRGB(0.18)
        let input = RGBValue(red: grey, green: grey, blue: grey)
        let mask = RadialMask(radiusX: 0.5, feather: 0.5)
        func render(_ tone: LocalToneAdjustment, at point: NormalizedPoint = .center) -> Double {
            let output = LocalAdjustmentProcessor.apply(
                to: input, at: point, adjustments: [RadialLocalAdjustment(mask: mask, tone: tone)]
            )
            return decodeExtendedSRGB(output.red)
        }
        let legacyJSON = #"{"exposure":1,"contrast":0,"saturation":0,"temperature":0,"tint":0}"#
        let legacy = try JSONDecoder().decode(LocalToneAdjustment.self, from: Data(legacyJSON.utf8))
        #expect(legacy.exposureModel == nil)
        #expect(legacy.resolvedExposureModel == .encodedLegacy)
        #expect(legacy.exposureRange == -2...2)
        #expect(legacy.clamped.exposureModel == nil)
        #expect(LocalToneAdjustment(exposure: -3, exposureModel: nil).clamped.exposure == -2)
        #expect(abs(render(legacy) - 0.833_106_729_079_802) < 1e-12)
        #expect(abs(render(LocalToneAdjustment(exposure: 0)) - 0.18) < 1e-12)
        #expect(abs(render(LocalToneAdjustment(exposure: 1)) - 0.36) < 1e-12)
        #expect(abs(render(LocalToneAdjustment(exposure: -1)) - 0.09) < 1e-12)
        #expect(abs(render(LocalToneAdjustment(exposure: 4)) - 2.88) < 1e-12)
        #expect(abs(render(LocalToneAdjustment(exposure: -4)) - 0.01125) < 1e-12)
        let halfway = NormalizedPoint(x: 0.875, y: 0.5)
        #expect(abs(render(LocalToneAdjustment(exposure: 1), at: halfway) - 0.18 * sqrt(2)) < 1e-12)
    }

    @Test("Local exposure preserves signed extended sRGB between masks")
    func extendedLocalExposure() {
        let input = RGBValue(red: encodeExtendedSRGB(1.5), green: encodeExtendedSRGB(-0.12), blue: -0.01)
        let boost = RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: 1))
        let undo = RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: -1))
        let output = LocalAdjustmentProcessor.apply(to: input, at: .center, adjustments: [boost])
        #expect(abs(decodeExtendedSRGB(output.red) - 3) < 1e-12)
        #expect(abs(decodeExtendedSRGB(output.green) + 0.24) < 1e-12)
        #expect(abs(output.blue + 0.02) < 1e-12)
        let restored = LocalAdjustmentProcessor.apply(to: input, at: .center, adjustments: [boost, undo])
        #expect(colorDistance(restored, input) < 1e-12)
        let outside = LocalAdjustmentProcessor.apply(to: input, at: .init(x: 0, y: 0), adjustments: [boost])
        #expect(outside == input)

        // A later legacy mask floors negative inputs but can pull super-whites back down.
        let legacy = RadialLocalAdjustment(
            tone: LocalToneAdjustment(exposure: -1, contrast: -0.5, exposureModel: nil)
        )
        let mixed = LocalAdjustmentProcessor.apply(to: input, at: .center, adjustments: [boost, legacy])
        #expect(abs(mixed.red - (0.25 * encodeExtendedSRGB(3) + 0.25)) < 1e-12)
        #expect(abs(mixed.green - 0.25) < 1e-12)
    }

    @Test("Inactive linear masks leave legacy clipping unchanged")
    func inactiveLinearMasks() {
        let input = RGBValue(red: 1.2, green: -0.1, blue: 0.5)
        let legacy = RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: -1, exposureModel: nil))
        let disabled = RadialLocalAdjustment(isEnabled: false)
        let neutral = RadialLocalAdjustment(tone: LocalToneAdjustment(exposure: 0))
        let expected = LocalAdjustmentProcessor.apply(to: input, at: .center, adjustments: [legacy])
        #expect(expected.red == 0.5)
        for extra in [disabled, neutral] {
            let output = LocalAdjustmentProcessor.apply(to: input, at: .center, adjustments: [legacy, extra])
            #expect(output == expected)
        }
    }

    @Test("New mask defaults, exposure bounds and model survive JSON")
    func localExposurePersistence() throws {
        let created = RadialLocalAdjustment()
        #expect(created.tone.exposure == 0.5)
        #expect(created.tone.exposureRange == -4...4)
        #expect(created.tone.exposureModel == .linearV1)
        #expect(LocalToneAdjustment(exposure: 5).clamped.exposure == 4)
        #expect(LocalToneAdjustment(exposure: -5).clamped.exposure == -4)
        let data = try JSONEncoder().encode(created)
        let decoded = try JSONDecoder().decode(RadialLocalAdjustment.self, from: data)
        #expect(decoded.tone.exposureModel == .linearV1)
        #expect(decoded == created)
    }

    @Test("Skin protection preserves extended creative values")
    func skinProtectionPreservesExtendedValues() {
        let original = RGBValue(red: 0.72, green: 0.45, blue: 0.32)
        let transformed = RGBValue(red: -0.18, green: 1.24, blue: 0.38)

        #expect(LocalAdjustmentProcessor.blendCreativeEffect(
            original: original,
            transformed: transformed,
            skinProtection: 0
        ) == transformed)

        let nonSkin = RGBValue(red: 0.18, green: 0.32, blue: 0.82)
        let protected = LocalAdjustmentProcessor.blendCreativeEffect(
            original: nonSkin,
            transformed: transformed,
            skinProtection: 1
        )
        #expect(abs(protected.red - transformed.red) < 0.000_001)
        #expect(abs(protected.green - transformed.green) < 0.000_001)
        #expect(abs(protected.blue - transformed.blue) < 0.000_001)
    }

    @Test("Skin protection blends creative effects in linear sRGB")
    func skinProtectionUsesLinearBlend() {
        let original = RGBValue(red: 0.72, green: 0.45, blue: 0.32)
        let transformed = RGBValue(red: 0.12, green: 0.86, blue: 0.18)
        let strength = 0.65
        let restore = strength * SkinToneProtection.confidence(for: original)
        let result = LocalAdjustmentProcessor.blendCreativeEffect(
            original: original,
            transformed: transformed,
            skinProtection: strength
        )

        let expectedRed = encodeExtendedSRGB(
            decodeExtendedSRGB(transformed.red) * (1 - restore)
                + decodeExtendedSRGB(original.red) * restore
        )
        let encodedSpaceRed = transformed.red * (1 - restore) + original.red * restore
        #expect(abs(result.red - expectedRed) < 0.000_001)
        #expect(abs(result.red - encodedSpaceRed) > 0.001)
    }

    @Test("Legacy adjustment JSON decodes without local fields")
    func legacyJSONCompatibility() throws {
        let json = """
        {
          "exposure": 0.25, "contrast": 0.08, "highlights": -0.2,
          "shadows": 0.15, "whites": 0.08, "blacks": -0.06,
          "temperature": 200, "tint": 5, "saturation": 0,
          "gamma": 0.88, "preserveSprockets": true,
          "borderTone": "warmWhite"
        }
        """
        let decoded = try JSONDecoder().decode(
            FilmAdjustments.self,
            from: Data(json.utf8)
        )
        #expect(decoded.neutralWhiteBalance == nil)
        #expect(decoded.resolvedLocalAdjustments.isEmpty)
        #expect(decoded.resolvedSkinProtection == 0)

        let legacySettings = """
        {
          "gammaScale": 0.9, "saturation": 0.42,
          "preserveSprockets": true, "borderTone": "warmWhite",
          "colorGrading": {
            "shadows": {"hueDegrees": 0, "amount": 0},
            "midtones": {"hueDegrees": 0, "amount": 0},
            "highlights": {"hueDegrees": 0, "amount": 0}
          }
        }
        """
        let settings = try JSONDecoder().decode(
            NegativeDevelopmentSettings.self,
            from: Data(legacySettings.utf8)
        )
        #expect(settings.localAdjustments.isEmpty)
        #expect(settings.neutralWhiteBalance == nil)
        #expect(settings.skinProtection == 0)
    }

    @Test("Applying a reusable preset preserves per-frame local corrections")
    func presetPreservesLocalCorrections() {
        let local = RadialLocalAdjustment(
            id: UUID(uuidString: "14000000-0000-0000-0000-000000000001")!,
            mask: RadialMask(center: NormalizedPoint(x: 0.2, y: 0.8))
        )
        let whiteBalance = NeutralWhiteBalance(
            point: NormalizedPoint(x: 0.3, y: 0.7),
            sampledColor: RGBValue(red: 0.5, green: 0.4, blue: 0.3),
            gains: RGBValue(red: 0.8, green: 1, blue: 1.2)
        )
        let source = FilmAdjustments(
            neutralWhiteBalance: whiteBalance,
            localAdjustments: [local],
            skinProtection: 0.7
        )
        let applied = source.applyingPreset(DevelopmentPresetCatalog.builtIn[1].adjustments)

        #expect(applied.neutralWhiteBalance == whiteBalance)
        #expect(applied.localAdjustments == [local])
        #expect(applied.skinProtection == 0.7)
        #expect(applied.matchesPreset(DevelopmentPresetCatalog.builtIn[1].adjustments))
    }

    @Test("Reusable presets and virtual frames scrub unsafe spatial values")
    func spatialValueScrubbing() {
        let source = FilmAdjustments(
            rotationQuarterTurns: 2,
            isHorizontallyFlipped: true,
            neutralWhiteBalance: NeutralWhiteBalance(
                point: .center,
                sampledColor: RGBValue(red: 0.4, green: 0.5, blue: 0.6),
                gains: RGBValue(red: 1.2, green: 1, blue: 0.8)
            ),
            localAdjustments: [RadialLocalAdjustment()],
            skinProtection: 0.6
        )
        let preset = source.reusablePresetAdjustments
        #expect(preset.rotationQuarterTurns == nil)
        #expect(preset.isHorizontallyFlipped == nil)
        #expect(preset.neutralWhiteBalance == nil)
        #expect(preset.localAdjustments == nil)
        #expect(preset.skinProtection == nil)

        let child = source.adjustmentsForVirtualFrame
        #expect(child.rotationQuarterTurns == 2)
        #expect(child.isHorizontallyFlipped == true)
        #expect(child.neutralWhiteBalance == nil)
        #expect(child.localAdjustments == nil)
        #expect(child.skinProtection == nil)
    }

    @Test("CPU development keeps white balance and local masks inside the aperture")
    func sharedDeveloperApertureBoundary() throws {
        let image = try RGBA8Image(
            width: 3,
            height: 1,
            pixels: [
                128, 128, 128, 255,
                128, 128, 128, 255,
                128, 128, 128, 255
            ]
        )
        let analysis = FilmAnalysis(
            aperture: NormalizedRect(x: 1.0 / 3.0, y: 0, width: 2.0 / 3.0, height: 1),
            low: RGBValue(red: 0.2, green: 0.2, blue: 0.2),
            high: RGBValue(red: 0.8, green: 0.8, blue: 0.8),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 1,
            filmBaseSampleCount: 1
        )
        let local = RadialLocalAdjustment(
            mask: RadialMask(center: NormalizedPoint(x: 0.5, y: 0.5), radiusX: 0.3, radiusY: 1, feather: 0),
            tone: LocalToneAdjustment(exposure: 1)
        )
        let output = try NegativeDeveloper.develop(
            image,
            analysis: analysis,
            settings: NegativeDevelopmentSettings(
                gammaScale: 1,
                saturation: 1,
                preserveSprockets: true,
                localAdjustments: [local]
            )
        )

        #expect(Array(output.pixels[0..<3]) == [34, 31, 29])
        #expect(output.pixels[4] > output.pixels[8])
    }

    private func colorDistance(_ lhs: RGBValue, _ rhs: RGBValue) -> Double {
        sqrt(
            pow(lhs.red - rhs.red, 2)
                + pow(lhs.green - rhs.green, 2)
                + pow(lhs.blue - rhs.blue, 2)
        )
    }

    private func decodeExtendedSRGB(_ value: Double) -> Double {
        let magnitude = abs(value)
        if magnitude <= 0.040_45 { return value / 12.92 }
        let linear = pow((magnitude + 0.055) / 1.055, 2.4)
        return value < 0 ? -linear : linear
    }

    private func encodeExtendedSRGB(_ value: Double) -> Double {
        let magnitude = abs(value)
        if magnitude <= 0.003_130_8 { return value * 12.92 }
        let encoded = 1.055 * pow(magnitude, 1 / 2.4) - 0.055
        return value < 0 ? -encoded : encoded
    }
}
