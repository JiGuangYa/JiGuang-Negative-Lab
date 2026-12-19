import Foundation
import Testing
import JNLCore

@Suite("JNLCore flat-field correction")
struct FlatFieldCorrectionTests {
    @Test("Uniform references produce a unit map and survive persistence")
    func uniformReference() throws {
        let width = 96
        let height = 64
        let color = RGBValue(red: 0.62, green: 0.48, blue: 0.31)
        let pixels = raster(width: width, height: height) { _, _ in color }
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: "uniform.dng",
            sourcePixelWidth: 6_048,
            sourcePixelHeight: 4_032,
            targetLongEdge: 24
        )

        #expect(profile.isValid)
        #expect(profile.effectiveRenderRevision == profile.renderRevision)
        #expect(profile.log2GainData.count == profile.expectedDataCount)
        let corrected = profile.correcting(color, at: .center)
        expect(corrected, equals: color, tolerance: 0.000_2)

        let decoded = try JSONDecoder().decode(
            FlatFieldProfile.self,
            from: JSONEncoder().encode(profile)
        )
        #expect(decoded == profile)
        #expect(decoded.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .renderedImageLinearV1
        ))
        #expect(!decoded.isCompatible(
            pixelWidth: 3_000,
            pixelHeight: 2_000,
            decodeClass: .renderedImageLinearV1
        ))
        #expect(!decoded.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1
        ))
    }

    @Test("Changing RAW grid coordinates invalidates the saved checksum")
    func rawGridChecksum() throws {
        let legacy = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: 96, height: 64) { _, _ in RGBValue(red: 0.6, green: 0.5, blue: 0.4) },
            width: 96, height: 64, sourceFilename: "legacy.arw",
            sourcePixelWidth: 4_000, sourcePixelHeight: 6_000,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(sourceOrientation: 8)
        )
        let data = try JSONEncoder().encode(legacy)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["rawSourceOrientation"] == nil)
        json["rawSourceOrientation"] = "sensor"
        let edited = try JSONDecoder().decode(
            FlatFieldProfile.self, from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(!edited.isValid)
    }

    @Test("RAW flat fields cross coordinate models only with matching orientation", arguments: 1...8)
    func rawGridMapping(flag: Int) throws {
        let pixels = raster(width: 96, height: 64) { x, y in
            RGBValue(red: 0.45 + x * 0.2, green: 0.33 + y * 0.2, blue: 0.31)
        }
        let models: [RAWSourceOrientation?] = [nil, .sensor]
        for model in models {
            let profile = try FlatFieldCalibrator.build(
                linearRGBA: pixels, width: 96, height: 64, sourceFilename: "light.arw",
                sourcePixelWidth: flag >= 5 ? 4_000 : 6_000, sourcePixelHeight: flag >= 5 ? 6_000 : 4_000,
                decodeClass: .rawLinearWithLensCorrectionDisabledV1, rawSourceOrientation: model,
                captureSignature: FlatFieldCaptureSignature(sourceOrientation: flag)
            )
            let saved = try JSONDecoder().decode(FlatFieldProfile.self, from: JSONEncoder().encode(profile))
            #expect(saved == profile)
            let original = try #require(saved.decodedLog2Gains())
            #expect(original.first != original.last)
            for target in models {
                let rotate = model != target && (flag == 6 || flag == 8)
                let cells = try #require(saved.decodedLog2Gains(for: target, sourceOrientation: flag))
                #expect(cells == (rotate ? Array(original.reversed()) : original))
                if model != target {
                    #expect(saved.decodedLog2Gains(for: target, sourceOrientation: nil) == nil)
                    #expect(saved.decodedLog2Gains(for: target, sourceOrientation: 9 - flag) == nil)
                }
            }
        }
    }

    @Test("Sensor maps compare native sensor axes and the rig, independent of EXIF", arguments: 1...8)
    func sensorCompatibility(flag: Int) throws {
        let reference = FlatFieldCaptureSignature(
            camera: "Camera", cameraSerial: "Body", lens: "Macro", lensSerial: "Lens",
            focalLengthMM: 90, apertureFNumber: 8, sourceOrientation: flag
        )
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: 96, height: 64) { x, y in
                RGBValue(red: 0.45 + x * 0.2, green: 0.33 + y * 0.2, blue: 0.31)
            },
            width: 96, height: 64, sourceFilename: "light.dng",
            sourcePixelWidth: flag >= 5 ? 4_000 : 6_000, sourcePixelHeight: flag >= 5 ? 6_000 : 4_000,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1, rawSourceOrientation: .sensor,
            captureSignature: reference, targetLongEdge: 16
        )
        let original = try #require(profile.decodedLog2Gains())
        func matches(_ candidate: FlatFieldCaptureSignature, width: Int = 6_000, height: Int = 4_000) -> Bool {
            let swap = (candidate.sourceOrientation ?? 1) >= 5
            return profile.isCompatible(
                pixelWidth: swap ? height : width, pixelHeight: swap ? width : height,
                decodeClass: .rawLinearWithLensCorrectionDisabledV1,
                rawSourceOrientation: .sensor, captureSignature: candidate
            )
        }
        var candidate = reference
        for target in 1...8 {
            candidate.sourceOrientation = target
            #expect(matches(candidate))
            #expect(!matches(candidate, width: 4_000, height: 6_000))
            #expect(!matches(candidate, width: 6_192, height: 4_128))
            #expect(profile.decodedLog2Gains(for: .sensor, sourceOrientation: target) == original)
            #expect(profile.isCompatible(
                pixelWidth: profile.sourcePixelWidth, pixelHeight: profile.sourcePixelHeight,
                decodeClass: profile.decodeClass, captureSignature: candidate
            ) == (target == flag))
        }
        candidate.sourceOrientation = 9 - flag
        for key in [\FlatFieldCaptureSignature.camera, \.cameraSerial, \.lens, \.lensSerial] {
            var changed = candidate
            changed[keyPath: key] = "different"
            #expect(!matches(changed))
        }
        candidate.focalLengthMM = 110
        #expect(!matches(candidate))
        candidate.focalLengthMM = 90
        candidate.apertureFNumber = 5.6
        #expect(!matches(candidate))
    }

    @Test("Capture signatures are tolerant of missing metadata but reject rig changes")
    func captureSignatureCompatibility() throws {
        let reference = FlatFieldCaptureSignature(
            camera: "Nikon  Z 8",
            cameraSerial: "  BODY-001 ",
            lens: "NIKKOR Z MC 105mm f/2.8 VR S",
            lensSerial: "LENS-009",
            focalLengthMM: 105,
            apertureFNumber: 8,
            sourceOrientation: 1
        )
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: 96, height: 64) { _, _ in
                RGBValue(red: 0.55, green: 0.42, blue: 0.3)
            },
            width: 96,
            height: 64,
            sourceFilename: "signed.dng",
            sourcePixelWidth: 6_048,
            sourcePixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: reference,
            targetLongEdge: 24
        )

        let normalizedMatch = FlatFieldCaptureSignature(
            camera: " nikon z 8 ",
            cameraSerial: "body-001",
            lens: "nikkor z mc 105MM F/2.8 vr s",
            lensSerial: " lens-009 ",
            focalLengthMM: 109,
            apertureFNumber: 8.4,
            sourceOrientation: 1
        )
        #expect(profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: normalizedMatch
        ))
        #expect(profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(camera: "Nikon Z 8")
        ))
        // Unknown candidate metadata does not make an otherwise geometrically
        // compatible legacy image fail.
        #expect(profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .renderedImageLinearV1
        ))

        let persisted = try JSONDecoder().decode(
            FlatFieldProfile.self,
            from: JSONEncoder().encode(profile)
        )
        #expect(persisted == profile)

        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(cameraSerial: "BODY-002")
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(camera: "Canon EOS R5")
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(lensSerial: "LENS-010")
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(focalLengthMM: 111)
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(apertureFNumber: 9)
        ))
        #expect(!profile.isCompatible(
            pixelWidth: 6_048,
            pixelHeight: 4_032,
            decodeClass: .rawLinearWithLensCorrectionDisabledV1,
            captureSignature: FlatFieldCaptureSignature(sourceOrientation: 8)
        ))
    }

    @Test("Legacy JSON without a capture signature remains decodable")
    func legacyProfilePersistence() throws {
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: 64, height: 48) { _, _ in
                RGBValue(red: 0.5, green: 0.4, blue: 0.3)
            },
            width: 64,
            height: 48,
            sourceFilename: "legacy.dng",
            sourcePixelWidth: 4_000,
            sourcePixelHeight: 3_000,
            targetLongEdge: 16
        )
        var object = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(profile)) as? [String: Any]
        )
        object.removeValue(forKey: "captureSignature")
        let legacyData = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        let decoded = try JSONDecoder().decode(FlatFieldProfile.self, from: legacyData)

        #expect(decoded.captureSignature == nil)
        #expect(decoded.isValid)
        #expect(decoded.isCompatible(
            pixelWidth: 4_000,
            pixelHeight: 3_000,
            decodeClass: .renderedImageLinearV1
        ))
    }

    @Test("Radial luminance and color shading are removed in linear space")
    func radialShading() throws {
        let width = 160
        let height = 120
        let base = RGBValue(red: 0.72, green: 0.54, blue: 0.36)
        let pixels = raster(width: width, height: height) { x, y in
            shaded(base, x: x, y: y)
        }
        let profile = try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: "lightbox.tiff",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            targetLongEdge: 40
        )

        var corrected: [RGBValue] = []
        for y in 0...8 {
            for x in 0...10 {
                let point = NormalizedPoint(x: Double(x) / 10, y: Double(y) / 8)
                corrected.append(profile.correcting(shaded(base, point: point), at: point))
            }
        }
        for keyPath in [\RGBValue.red, \RGBValue.green, \RGBValue.blue] {
            let channel = corrected.map { $0[keyPath: keyPath] }
            let mean = channel.reduce(0, +) / Double(channel.count)
            let maximumRelativeError = channel.map { abs($0 - mean) / mean }.max() ?? 1
            #expect(maximumRelativeError < 0.03)
        }
        #expect(profile.diagnostics.maximumCompensationEV > 0.25)
        #expect(profile.diagnostics.maximumCompensationEV < 1.5)
    }

    @Test("Smooth 0.5, 1 and 2 EV falloff is reconstructed without flattening it")
    func compensationRange() throws {
        let width = 192
        let height = 144
        let base = RGBValue(red: 0.52, green: 0.39, blue: 0.27)

        for falloffEV in [0.5, 1.0, 2.0] {
            let pixels = raster(width: width, height: height) { x, y in
                smoothEVShaded(base, falloffEV: falloffEV, x: x, y: y)
            }
            let profile = try FlatFieldCalibrator.build(
                linearRGBA: pixels,
                width: width,
                height: height,
                sourceFilename: "falloff-\(falloffEV)ev.dng",
                sourcePixelWidth: width,
                sourcePixelHeight: height,
                targetLongEdge: 32
            )

            var corrected: [RGBValue] = []
            for y in 0...10 {
                for x in 0...14 {
                    let point = NormalizedPoint(x: Double(x) / 14, y: Double(y) / 10)
                    let source = smoothEVShaded(
                        base,
                        falloffEV: falloffEV,
                        x: point.x,
                        y: point.y
                    )
                    corrected.append(profile.correcting(source, at: point))
                }
            }
            expectUniform(corrected, maximumRelativeError: 0.012)
            #expect(profile.diagnostics.maximumCompensationEV > falloffEV * 0.7)
            #expect(profile.diagnostics.maximumCompensationEV <= falloffEV + 0.01)
        }
    }

    @Test("Sensor noise, dust and hot pixels do not enter the reusable map")
    func dustAndNoiseRejection() throws {
        let width = 256
        let height = 192
        let base = RGBValue(red: 0.48, green: 0.35, blue: 0.24)
        var pixels = raster(width: width, height: height) { x, y in
            smoothEVShaded(base, falloffEV: 1.1, x: x, y: y)
        }

        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                // Deterministic, channel-dependent sensor noise (about 1.5%).
                let hash = (x &* 73_856_093) ^ (y &* 19_349_663)
                let noise = (Double(abs(hash % 2_001)) / 1_000 - 1) * 0.015
                pixels[offset] *= Float(1 + noise)
                pixels[offset + 1] *= Float(1 - noise * 0.7)
                pixels[offset + 2] *= Float(1 + noise * 0.45)

                // Sparse dark dust and bright sensor outliers.
                if hash.isMultiple(of: 503) {
                    pixels[offset] *= 0.08
                    pixels[offset + 1] *= 0.08
                    pixels[offset + 2] *= 0.08
                } else if hash.isMultiple(of: 701) {
                    pixels[offset] *= 4.7
                    pixels[offset + 1] *= 4.7
                    pixels[offset + 2] *= 4.7
                }
            }
        }
        // A dense 4×4 dust clump covers 25% of one 8×8 grid cell and is a
        // stronger regression than isolated salt-and-pepper noise.
        for y in 82..<86 {
            for x in 122..<126 {
                let offset = (y * width + x) * 4
                pixels[offset] *= 0.04
                pixels[offset + 1] *= 0.04
                pixels[offset + 2] *= 0.04
            }
        }

        let profile = try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: "dusty-flat.dng",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            targetLongEdge: 32
        )
        var corrected: [RGBValue] = []
        for y in 0...8 {
            for x in 0...12 {
                let point = NormalizedPoint(x: Double(x) / 12, y: Double(y) / 8)
                let clean = smoothEVShaded(base, falloffEV: 1.1, x: point.x, y: point.y)
                corrected.append(profile.correcting(clean, at: point))
            }
        }
        expectUniform(corrected, maximumRelativeError: 0.022)
        #expect(profile.diagnostics.validPixelFraction == 1)
    }

    @Test("Top-first and bottom-first inputs preserve bottom-left map orientation")
    func rowOrder() throws {
        let width = 96
        let height = 64
        let bottomFirst = raster(width: width, height: height) { x, y in
            RGBValue(
                red: 0.22 + x * 0.42,
                green: 0.24 + y * 0.44,
                blue: 0.2 + x * 0.25 + y * 0.12
            )
        }
        let topFirst = verticallyFlipped(bottomFirst, width: width, height: height)
        let bottomProfile = try FlatFieldCalibrator.build(
            linearRGBA: bottomFirst,
            width: width,
            height: height,
            sourceFilename: "bottom.tif",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            rowOrder: .bottomToTop,
            targetLongEdge: 24
        )
        let topProfile = try FlatFieldCalibrator.build(
            linearRGBA: topFirst,
            width: width,
            height: height,
            sourceFilename: "top.tif",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            rowOrder: .topToBottom,
            targetLongEdge: 24
        )

        for point in [NormalizedPoint(x: 0.2, y: 0.1), .center, NormalizedPoint(x: 0.8, y: 0.9)] {
            let first = try #require(bottomProfile.log2Gain(at: point))
            let second = try #require(topProfile.log2Gain(at: point))
            expect(first, equals: second, tolerance: 0.000_2)
        }
        let bottomGain = try #require(bottomProfile.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.05)))
        let topGain = try #require(bottomProfile.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.95)))
        #expect(bottomGain.green > topGain.green)
        let leftGain = try #require(bottomProfile.log2Gain(at: NormalizedPoint(x: 0.05, y: 0.5)))
        let rightGain = try #require(bottomProfile.log2Gain(at: NormalizedPoint(x: 0.95, y: 0.5)))
        #expect(leftGain.red > rightGain.red)
        #expect(leftGain.blue > rightGain.blue)
    }

    @Test("Invalid, dark, clipped and extreme references fail safely")
    func invalidReferences() {
        #expect(throws: FlatFieldCalibrationError.invalidRaster) {
            try FlatFieldCalibrator.build(
                linearRGBA: [],
                width: 64,
                height: 48,
                sourceFilename: "empty.tif",
                sourcePixelWidth: 64,
                sourcePixelHeight: 48
            )
        }
        #expect(throws: FlatFieldCalibrationError.invalidRaster) {
            try FlatFieldCalibrator.build(
                linearRGBA: [Float](repeating: 0.5, count: 64 * 48 * 4 + 1),
                width: 64,
                height: 48,
                sourceFilename: "wrong-stride.tif",
                sourcePixelWidth: 64,
                sourcePixelHeight: 48
            )
        }
        #expect(throws: FlatFieldCalibrationError.invalidRaster) {
            try FlatFieldCalibrator.build(
                linearRGBA: [],
                width: .max,
                height: 48,
                sourceFilename: "overflow.tif",
                sourcePixelWidth: 64,
                sourcePixelHeight: 48
            )
        }
        #expect(throws: FlatFieldCalibrationError.insufficientSignal) {
            try FlatFieldCalibrator.build(
                linearRGBA: raster(width: 64, height: 48) { _, _ in
                    RGBValue(red: 0.001, green: 0.001, blue: 0.001)
                },
                width: 64,
                height: 48,
                sourceFilename: "dark.tif",
                sourcePixelWidth: 64,
                sourcePixelHeight: 48
            )
        }
        #expect(throws: FlatFieldCalibrationError.clippedReference) {
            try FlatFieldCalibrator.build(
                linearRGBA: raster(width: 64, height: 48) { _, _ in
                    // Only red is clipped; the other two channels still carry
                    // plausible linear detail.
                    RGBValue(red: 1, green: 0.73, blue: 0.41)
                },
                width: 64,
                height: 48,
                sourceFilename: "clipped.tif",
                sourcePixelWidth: 64,
                sourcePixelHeight: 48
            )
        }
        #expect(throws: FlatFieldCalibrationError.excessiveCompensation) {
            try FlatFieldCalibrator.build(
                linearRGBA: raster(width: 128, height: 96) { x, y in
                    smoothEVShaded(
                        RGBValue(red: 0.55, green: 0.42, blue: 0.3),
                        falloffEV: 3,
                        x: x,
                        y: y
                    )
                },
                width: 128,
                height: 96,
                sourceFilename: "over-two-stops.tif",
                sourcePixelWidth: 128,
                sourcePixelHeight: 96,
                targetLongEdge: 32
            )
        }
        #expect(throws: FlatFieldCalibrationError.sceneTexture) {
            try FlatFieldCalibrator.build(
                linearRGBA: raster(width: 128, height: 96) { x, y in
                    let gridX = min(31, Int(x * 32))
                    let gridY = min(23, Int(y * 24))
                    let value = (gridX + gridY).isMultiple(of: 2) ? 0.24 : 0.68
                    return RGBValue(red: value, green: value * 0.82, blue: value * 0.64)
                },
                width: 128,
                height: 96,
                sourceFilename: "checkerboard-not-flat.tif",
                sourcePixelWidth: 128,
                sourcePixelHeight: 96,
                targetLongEdge: 32
            )
        }
        // Texture in one channel only: pooled with two smooth channels it
        // used to pass and went into the map as an inverse gain.
        #expect(throws: FlatFieldCalibrationError.sceneTexture) {
            try FlatFieldCalibrator.build(
                linearRGBA: raster(width: 128, height: 96) { x, y in
                    let gridX = min(31, Int(x * 32))
                    let gridY = min(23, Int(y * 24))
                    let red = (gridX + gridY).isMultiple(of: 2) ? 0.2 : 0.6
                    return RGBValue(red: red, green: 0.34, blue: 0.3)
                },
                width: 128,
                height: 96,
                sourceFilename: "red-checkerboard-not-flat.tif",
                sourcePixelWidth: 128,
                sourcePixelHeight: 96,
                targetLongEdge: 32
            )
        }
    }

    @Test("Extended linear values survive while sparse non-finite pixels are ignored")
    func extendedLinearAndNonFiniteValues() throws {
        let width = 128
        let height = 96
        let extended = RGBValue(red: 1.4, green: 1.22, blue: 1.63)
        var pixels = raster(width: width, height: height) { _, _ in extended }
        var invalidPixelCount = 0
        for pixel in stride(from: 0, to: width * height, by: 251) {
            let offset = pixel * 4
            if invalidPixelCount.isMultiple(of: 2) {
                pixels[offset] = .nan
            } else {
                pixels[offset + 1] = .infinity
            }
            invalidPixelCount += 1
        }

        let profile = try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: "extended-linear.dng",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            targetLongEdge: 16
        )
        #expect(profile.isValid)
        #expect(profile.diagnostics.validPixelFraction > 0.99)
        #expect(profile.diagnostics.clippedPixelFraction == 0)
        expect(profile.correcting(extended, at: .center), equals: extended, tolerance: 0.000_3)

        // Smooth extended-range data may cross 1.0 without being clipped. A
        // broad near-one threshold would incorrectly reject this reference.
        let crossing = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: width, height: height) { x, y in
                RGBValue(
                    red: 0.97 + 0.08 * x,
                    green: 1.08 + 0.12 * y,
                    blue: 0.82 + 0.06 * x
                )
            },
            width: width,
            height: height,
            sourceFilename: "crossing-one.dng",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            targetLongEdge: 16
        )
        #expect(crossing.isValid)
        #expect(crossing.diagnostics.clippedPixelFraction < 0.001)

        var mostlyInvalid = pixels
        for pixel in 0..<(width * height / 10) {
            mostlyInvalid[pixel * 4 + 2] = -.infinity
        }
        #expect(throws: FlatFieldCalibrationError.invalidRaster) {
            try FlatFieldCalibrator.build(
                linearRGBA: mostlyInvalid,
                width: width,
                height: height,
                sourceFilename: "corrupt.dng",
                sourcePixelWidth: width,
                sourcePixelHeight: height,
                targetLongEdge: 16
            )
        }
    }

    @Test("Truncated or out-of-range gain payloads fail closed")
    func corruptedProfileData() throws {
        let source = RGBValue(red: 0.6, green: 0.45, blue: 0.3)
        let valid = try FlatFieldCalibrator.build(
            linearRGBA: raster(width: 64, height: 48) { _, _ in source },
            width: 64,
            height: 48,
            sourceFilename: "valid.dng",
            sourcePixelWidth: 64,
            sourcePixelHeight: 48,
            targetLongEdge: 16
        )

        var truncated = valid
        truncated.log2GainData.removeLast()
        #expect(!truncated.isValid)
        #expect(truncated.decodedLog2Gains() == nil)
        #expect(truncated.correcting(source, at: .center) == source)

        var outOfRange = valid
        outOfRange.log2GainData.replaceSubrange(0..<2, with: [0xff, 0x7f])
        #expect(!outOfRange.isValid)
        #expect(outOfRange.log2Gain(at: .center) == nil)
        #expect(outOfRange.correcting(source, at: .center) == source)

        // Preserve length, value range and the encoded maximum. This mutation
        // passed the pre-CRC structural checks and proves every interior byte
        // is now authenticated rather than only the largest gain.
        var interiorBitFlip = valid
        let middle = interiorBitFlip.log2GainData.count / 2
        interiorBitFlip.log2GainData[middle] ^= 0x01
        #expect(!interiorBitFlip.isValid)
        #expect(interiorBitFlip.decodedLog2Gains() == nil)
        interiorBitFlip.setEnabled(false)
        #expect(!interiorBitFlip.isValid)

        var corruptDiagnostics = valid
        corruptDiagnostics.diagnostics.validPixelFraction = 1.5
        #expect(!corruptDiagnostics.isValid)

        var invalidSignature = valid
        invalidSignature.captureSignature = FlatFieldCaptureSignature(sourceOrientation: 9)
        #expect(!invalidSignature.isValid)

        var metadataTamper = valid
        metadataTamper.sourceFilename = "different-source.dng"
        #expect(!metadataTamper.isValid)

        var directToggleTamper = valid
        directToggleTamper.isEnabled = false
        #expect(!directToggleTamper.isValid)
        var authenticatedToggle = valid
        let originalCRC = authenticatedToggle.payloadCRC32
        authenticatedToggle.setEnabled(false)
        #expect(authenticatedToggle.isValid)
        #expect(authenticatedToggle.payloadCRC32 != originalCRC)
        authenticatedToggle.setEnabled(true)
        #expect(authenticatedToggle.isValid)
        #expect(authenticatedToggle.payloadCRC32 == originalCRC)

        var json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any]
        )
        json.removeValue(forKey: "payloadCRC32")
        let missingCRC = try JSONDecoder().decode(
            FlatFieldProfile.self,
            from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(!missingCRC.isValid)

        json = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(valid)) as? [String: Any]
        )
        json.removeValue(forKey: "decodeClass")
        let legacyDecodeClass = try JSONDecoder().decode(
            FlatFieldProfile.self,
            from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(legacyDecodeClass.decodeClass == .legacyUnspecifiedV0)
        #expect(!legacyDecodeClass.isValid)
    }

    @Test("Density references only apply to their exact input revision")
    func densityRevisionGate() {
        let revision = UUID()
        let base = DensityReference(
            linearRGB: RGBValue(red: 0.8, green: 0.6, blue: 0.4),
            sourceFlatFieldRevision: revision
        )
        let dense = DensityReference(
            linearRGB: RGBValue(red: 0.08, green: 0.06, blue: 0.04),
            sourceFlatFieldRevision: revision
        )
        let calibration = DensityCalibration(filmBase: base, maximumDensity: dense)
        let analysis = FilmAnalysis(
            aperture: .nearlyFullFrame,
            low: RGBValue(red: 0.03, green: 0.03, blue: 0.03),
            high: RGBValue(red: 0.7, green: 0.7, blue: 0.7),
            channelGamma: RGBValue(red: 1, green: 1, blue: 1),
            filmBase: .fallback,
            confidence: 1,
            apertureSampleCount: 100,
            filmBaseSampleCount: 100,
            densityStatistics: DensityStatistics(
                filmBaseLinear: RGBValue(red: 0.7, green: 0.7, blue: 0.7),
                maximumDensityLinear: RGBValue(red: 0.03, green: 0.03, blue: 0.03),
                apertureSampleCount: 100,
                filmBaseSampleCount: 100
            )
        )
        let matching = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: calibration,
            sourceFlatFieldRevision: revision
        )
        let stale = DensityDevelopmentProfile(
            analysis: analysis,
            calibration: calibration,
            sourceFlatFieldRevision: UUID()
        )
        #expect(matching.usesManualBase && matching.usesManualMaximumDensity)
        #expect(!stale.usesManualBase && !stale.usesManualMaximumDensity)
    }

    private func raster(
        width: Int,
        height: Int,
        color: (_ normalizedX: Double, _ normalizedY: Double) -> RGBValue
    ) -> [Float] {
        var pixels = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = color(
                    (Double(x) + 0.5) / Double(width),
                    (Double(y) + 0.5) / Double(height)
                )
                let offset = (y * width + x) * 4
                pixels[offset] = Float(value.red)
                pixels[offset + 1] = Float(value.green)
                pixels[offset + 2] = Float(value.blue)
                pixels[offset + 3] = 1
            }
        }
        return pixels
    }

    private func shaded(_ base: RGBValue, x: Double, y: Double) -> RGBValue {
        let dx = (x - 0.5) * 2
        let dy = (y - 0.5) * 2
        let radius = min(1, dx * dx + dy * dy)
        return RGBValue(
            red: base.red * (1 - 0.38 * radius) * (0.94 + 0.06 * x),
            green: base.green * (1 - 0.30 * radius) * (0.96 + 0.04 * y),
            blue: base.blue * (1 - 0.46 * radius) * (1.04 - 0.08 * x)
        )
    }

    private func shaded(_ base: RGBValue, point: NormalizedPoint) -> RGBValue {
        shaded(base, x: point.x, y: point.y)
    }

    private func smoothEVShaded(
        _ base: RGBValue,
        falloffEV: Double,
        x: Double,
        y: Double
    ) -> RGBValue {
        let dx = (x - 0.5) * 2
        let dy = (y - 0.5) * 2
        let normalizedRadiusSquared = (dx * dx + dy * dy) / 2
        let multiplier = exp2(-falloffEV * normalizedRadiusSquared)
        return RGBValue(
            red: base.red * multiplier,
            green: base.green * multiplier,
            blue: base.blue * multiplier
        )
    }

    private func verticallyFlipped(_ pixels: [Float], width: Int, height: Int) -> [Float] {
        var output = pixels
        for y in 0..<height {
            let sourceOffset = y * width * 4
            let destinationOffset = (height - 1 - y) * width * 4
            output.replaceSubrange(
                destinationOffset..<(destinationOffset + width * 4),
                with: pixels[sourceOffset..<(sourceOffset + width * 4)]
            )
        }
        return output
    }

    private func expect(_ value: RGBValue, equals expected: RGBValue, tolerance: Double) {
        #expect(abs(value.red - expected.red) < tolerance)
        #expect(abs(value.green - expected.green) < tolerance)
        #expect(abs(value.blue - expected.blue) < tolerance)
    }

    private func expectUniform(_ values: [RGBValue], maximumRelativeError: Double) {
        let channels: [KeyPath<RGBValue, Double>] = [\.red, \.green, \.blue]
        for keyPath in channels {
            let samples = values.map { $0[keyPath: keyPath] }
            let mean = samples.reduce(0, +) / Double(samples.count)
            let measured = samples.map { abs($0 - mean) / mean }.max() ?? .infinity
            #expect(measured < maximumRelativeError)
        }
    }
}
