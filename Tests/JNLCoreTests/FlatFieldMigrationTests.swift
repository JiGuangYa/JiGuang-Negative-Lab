import Foundation
import JNLCore
import Testing

/// Version 2 maps were built by the macOS pipeline from Core Image rasters
/// read as if they were bottom row first, so their rows are upside down.
@Suite("JNLCore flat-field row-order migration")
struct FlatFieldMigrationTests {
    @Test("A version 2 map is flipped once, with a derived render revision")
    func versionTwoMapIsFlippedOnce() throws {
        let correct = try topBrightProfile()
        #expect(correct.version == FlatFieldProfile.currentVersion)
        let oldRevision = UUID(uuidString: "0F1A7000-0000-4000-8000-000000000002")!
        let saved = mirroredVersionTwo(of: correct, renderRevision: oldRevision)
        #expect(!saved.isValid, "an unmigrated version 2 map must not render")

        let upgraded = saved.upgradedFromMirroredRows()
        #expect(upgraded.version == FlatFieldProfile.currentVersion)
        #expect(upgraded.isValid)
        #expect(upgraded.log2GainData == correct.log2GainData)
        #expect(upgraded.id == saved.id)
        #expect(upgraded.createdAt == saved.createdAt)
        #expect(upgraded.renderRevision != oldRevision)
        #expect(upgraded.renderRevision == FlatFieldProfile.renderRevision(afterRowFixOf: oldRevision))
        #expect(FlatFieldProfile.renderRevision(beforeRowFixOf: upgraded.renderRevision) == oldRevision)
        #expect(upgraded.upgradedFromMirroredRows() == upgraded, "upgrading twice must not flip back")

        // The light box is brighter at the top, so the map darkens the top.
        let top = try #require(upgraded.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.9)))
        let bottom = try #require(upgraded.log2Gain(at: NormalizedPoint(x: 0.5, y: 0.1)))
        #expect(top.green < bottom.green - 0.3)

        let decoded = try JSONDecoder().decode(FlatFieldProfile.self, from: JSONEncoder().encode(upgraded))
        #expect(decoded == upgraded)
        #expect(decoded.isValid)
    }

    @Test("Disabled maps stay disabled; damaged version 2 maps are left alone")
    func disabledAndDamagedMaps() throws {
        let correct = try topBrightProfile()
        // Saved by the old build with its checksum over isEnabled = false.
        let disabled = mirroredVersionTwo(of: correct, renderRevision: UUID(), isEnabled: false)
        let upgradedDisabled = disabled.upgradedFromMirroredRows()
        #expect(upgradedDisabled.version == FlatFieldProfile.currentVersion)
        #expect(!upgradedDisabled.isEnabled)
        #expect(upgradedDisabled.isValid)
        #expect(upgradedDisabled.effectiveRenderRevision == nil)

        var object = try #require(
            JSONSerialization.jsonObject(
                with: JSONEncoder().encode(mirroredVersionTwo(of: correct, renderRevision: UUID()))
            ) as? [String: Any]
        )
        object["payloadCRC32"] = 1
        let damaged = try JSONDecoder().decode(
            FlatFieldProfile.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
        let untouched = damaged.upgradedFromMirroredRows()
        #expect(untouched == damaged, "a checksum must never be recomputed over damaged bytes")
        #expect(!untouched.isValid)
    }

    @Test("Maps built now are already upright and never flipped")
    func currentMapsAreUnchanged() throws {
        let correct = try topBrightProfile()
        #expect(correct.upgradedFromMirroredRows() == correct)
    }

    /// A light box 0.8 EV brighter at the top, built from a bottom-first
    /// raster the way the current pipeline orders rows.
    private func topBrightProfile() throws -> FlatFieldProfile {
        let width = 96
        let height = 64
        var pixels = [Float](repeating: 1, count: width * height * 4)
        for y in 0..<height {
            let level = Float(0.25 * pow(2, 0.8 * (Double(y) + 0.5) / Double(height)))
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = level
                pixels[offset + 1] = level
                pixels[offset + 2] = level
            }
        }
        return try FlatFieldCalibrator.build(
            linearRGBA: pixels,
            width: width,
            height: height,
            sourceFilename: "light-box.tif",
            sourcePixelWidth: width,
            sourcePixelHeight: height,
            rowOrder: .bottomToTop,
            targetLongEdge: 24
        )
    }

    /// What a pre-fix macOS build stored for the same light box.
    private func mirroredVersionTwo(
        of profile: FlatFieldProfile,
        renderRevision: UUID,
        isEnabled: Bool = true
    ) -> FlatFieldProfile {
        let rowLength = profile.gridWidth * 3 * MemoryLayout<Int16>.size
        let bytes = [UInt8](profile.log2GainData)
        var flipped: [UInt8] = []
        for row in (0..<profile.gridHeight).reversed() {
            flipped.append(contentsOf: bytes[(row * rowLength)..<((row + 1) * rowLength)])
        }
        return FlatFieldProfile(
            version: 2,
            id: profile.id,
            renderRevision: renderRevision,
            domain: profile.domain,
            decodeClass: profile.decodeClass,
            sourceFilename: profile.sourceFilename,
            sourcePixelWidth: profile.sourcePixelWidth,
            sourcePixelHeight: profile.sourcePixelHeight,
            gridWidth: profile.gridWidth,
            gridHeight: profile.gridHeight,
            log2GainData: Data(flipped),
            captureSignature: profile.captureSignature,
            diagnostics: profile.diagnostics,
            isEnabled: isEnabled,
            createdAt: profile.createdAt
        )
    }
}
