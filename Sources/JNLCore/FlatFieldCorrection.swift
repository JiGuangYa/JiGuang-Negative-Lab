import Foundation

/// Versioned color domain for a stored flat-field map. The first JNL format is
/// deliberately post-decode linear sRGB so a later CFA/RAW implementation can
/// coexist without silently changing old libraries.
public enum FlatFieldDomain: String, Codable, Hashable, Sendable {
    case linearSRGBPostDecodeV1
}

/// An absent model preserves the coordinates of the original double-orientation decoder.
public enum RAWSourceOrientation: String, Codable, Hashable, Sendable {
    case sensor
}

/// The decoder contract that produced (and must later consume) a flat-field
/// map. RAW and already-rendered files are deliberately separate: a JPEG/TIFF
/// may contain baked lens shading while JNL RAW decoding explicitly disables
/// the system lens-correction pass whenever a flat field is active.
public enum FlatFieldDecodeClass: String, Codable, Hashable, Sendable {
    /// Only used when decoding a pre-v2 profile that did not persist decoder
    /// provenance. It is never accepted for rendering.
    case legacyUnspecifiedV0
    case rawLinearWithLensCorrectionDisabledV1
    case renderedImageLinearV1

    public var isCurrent: Bool {
        self == .rawLinearWithLensCorrectionDisabledV1 || self == .renderedImageLinearV1
    }
}

/// Optional capture metadata that prevents a calibration made with one
/// camera/lens geometry from being silently reused for another. Every field is
/// optional so v1 libraries and decoders with incomplete metadata remain
/// compatible. A field only participates in matching when both sides know it.
public struct FlatFieldCaptureSignature: Codable, Hashable, Sendable {
    public var camera: String?
    public var cameraSerial: String?
    public var lens: String?
    public var lensSerial: String?
    public var focalLengthMM: Double?
    public var apertureFNumber: Double?
    /// EXIF orientation, including mirrored variants (1...8).
    public var sourceOrientation: Int?

    public init(
        camera: String? = nil,
        cameraSerial: String? = nil,
        lens: String? = nil,
        lensSerial: String? = nil,
        focalLengthMM: Double? = nil,
        apertureFNumber: Double? = nil,
        sourceOrientation: Int? = nil
    ) {
        self.camera = camera
        self.cameraSerial = cameraSerial
        self.lens = lens
        self.lensSerial = lensSerial
        self.focalLengthMM = focalLengthMM
        self.apertureFNumber = apertureFNumber
        self.sourceOrientation = sourceOrientation
    }

    public var isValid: Bool {
        Self.isValidPositiveMeasurement(focalLengthMM)
            && Self.isValidPositiveMeasurement(apertureFNumber)
            && sourceOrientation.map { (1...8).contains($0) } != false
    }

    public func isCompatible(
        with candidate: FlatFieldCaptureSignature, ignoringOrientation: Bool = false
    ) -> Bool {
        guard isValid, candidate.isValid else { return false }
        guard Self.match(camera, candidate.camera),
              Self.match(cameraSerial, candidate.cameraSerial),
              Self.match(lens, candidate.lens),
              Self.match(lensSerial, candidate.lensSerial)
        else { return false }

        if let reference = focalLengthMM, let value = candidate.focalLengthMM {
            let tolerance = max(1, max(reference, value) * 0.05)
            guard abs(reference - value) <= tolerance else { return false }
        }
        if let reference = apertureFNumber, let value = candidate.apertureFNumber {
            // Exposure-stop distance between two f-numbers is
            // log2(N2² / N1²), not their linear numeric difference.
            let stopDistance = abs(2 * log2(reference / value))
            guard stopDistance <= 0.15 else { return false }
        }
        if !ignoringOrientation, let reference = sourceOrientation, let value = candidate.sourceOrientation,
           reference != value {
            return false
        }
        return true
    }

    private static func isValidPositiveMeasurement(_ value: Double?) -> Bool {
        guard let value else { return true }
        return value.isFinite && value > 0
    }

    private static func match(_ reference: String?, _ candidate: String?) -> Bool {
        guard let reference = normalized(reference),
              let candidate = normalized(candidate) else {
            return true
        }
        return reference == candidate
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        return normalized.isEmpty ? nil : normalized
    }
}

public struct FlatFieldDiagnostics: Codable, Hashable, Sendable {
    public var centerReference: RGBValue
    public var maximumCompensationEV: Double
    public var residualTextureEV: Double
    public var validPixelFraction: Double
    public var clippedPixelFraction: Double
    /// Display-only measurement. Outside the v3 checksum so older versions
    /// that omit it can still authenticate and apply the same correction.
    public var bandingPercent: Double?

    public init(
        centerReference: RGBValue,
        maximumCompensationEV: Double,
        residualTextureEV: Double,
        validPixelFraction: Double,
        clippedPixelFraction: Double,
        bandingPercent: Double? = nil
    ) {
        self.centerReference = centerReference
        self.maximumCompensationEV = maximumCompensationEV
        self.residualTextureEV = residualTextureEV
        self.validPixelFraction = validPixelFraction
        self.clippedPixelFraction = clippedPixelFraction
        self.bandingPercent = bandingPercent
    }
}

/// A compact, self-contained low-frequency correction map for one camera rig.
/// Values are cell-centered, row-major, bottom-to-top RGB Int16 log2 gains at
/// 1/8192 EV. Cell-center semantics matter at the outer half-cell: readers must
/// linearly extend the two edge samples instead of treating them as endpoints.
/// Storing the map rather than an external file keeps queued exports and moved
/// libraries reproducible.
public struct FlatFieldProfile: Codable, Hashable, Identifiable, Sendable {
    /// 3: rows measured from correctly ordered rasters. Every version 2 map
    /// was written by a macOS build that read Core Image rasters (top row
    /// first) as bottom row first, so its rows are upside down; see
    /// `upgradedFromMirroredRows()`.
    public static let currentVersion = 3
    public static let quantizationScale = 8_192.0
    public static let maximumCompensationEV = 2.0

    public var version: Int
    public var id: UUID
    public var renderRevision: UUID
    public var domain: FlatFieldDomain
    public var decodeClass: FlatFieldDecodeClass
    public var rawSourceOrientation: RAWSourceOrientation?
    public var sourceFilename: String
    /// Full-resolution source dimensions after EXIF orientation is applied.
    /// These are not the downsampled dimensions used to estimate the grid.
    public var sourcePixelWidth: Int
    public var sourcePixelHeight: Int
    public var gridWidth: Int
    public var gridHeight: Int
    public var log2GainData: Data
    public var captureSignature: FlatFieldCaptureSignature?
    public var diagnostics: FlatFieldDiagnostics
    public var isEnabled: Bool
    public var createdAt: Date
    /// IEEE CRC-32 of v3 profile fields, excluding this checksum and display-only banding.
    /// This includes `isEnabled`; callers must use `setEnabled(_:)` so the
    /// mutable UI state remains authenticated as well.
    public private(set) var payloadCRC32: UInt32

    public init(
        version: Int = FlatFieldProfile.currentVersion,
        id: UUID = UUID(),
        renderRevision: UUID = UUID(),
        domain: FlatFieldDomain = .linearSRGBPostDecodeV1,
        decodeClass: FlatFieldDecodeClass = .renderedImageLinearV1,
        rawSourceOrientation: RAWSourceOrientation? = nil,
        sourceFilename: String,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        gridWidth: Int,
        gridHeight: Int,
        log2GainData: Data,
        captureSignature: FlatFieldCaptureSignature? = nil,
        diagnostics: FlatFieldDiagnostics,
        isEnabled: Bool = true,
        createdAt: Date = .now,
        payloadCRC32: UInt32? = nil
    ) {
        self.version = version
        self.id = id
        self.renderRevision = renderRevision
        self.domain = domain
        self.decodeClass = decodeClass
        self.rawSourceOrientation = rawSourceOrientation
        self.sourceFilename = sourceFilename
        self.sourcePixelWidth = sourcePixelWidth
        self.sourcePixelHeight = sourcePixelHeight
        self.gridWidth = gridWidth
        self.gridHeight = gridHeight
        self.log2GainData = log2GainData
        self.captureSignature = captureSignature
        self.diagnostics = diagnostics
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.payloadCRC32 = 0
        self.payloadCRC32 = payloadCRC32 ?? computedPayloadCRC32
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case id
        case renderRevision
        case domain
        case decodeClass
        case rawSourceOrientation
        case sourceFilename
        case sourcePixelWidth
        case sourcePixelHeight
        case gridWidth
        case gridHeight
        case log2GainData
        case captureSignature
        case diagnostics
        case isEnabled
        case createdAt
        case payloadCRC32
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        id = try values.decode(UUID.self, forKey: .id)
        renderRevision = try values.decode(UUID.self, forKey: .renderRevision)
        domain = try values.decode(FlatFieldDomain.self, forKey: .domain)
        // Missing or unknown decoder provenance must not make an entire
        // library unreadable, but the profile itself fails closed in isValid.
        decodeClass = (try? values.decodeIfPresent(FlatFieldDecodeClass.self, forKey: .decodeClass))
            ?? .legacyUnspecifiedV0
        do {
            rawSourceOrientation = try values.decodeIfPresent(RAWSourceOrientation.self, forKey: .rawSourceOrientation)
        } catch {
            decodeClass = .legacyUnspecifiedV0
        }
        sourceFilename = try values.decode(String.self, forKey: .sourceFilename)
        sourcePixelWidth = try values.decode(Int.self, forKey: .sourcePixelWidth)
        sourcePixelHeight = try values.decode(Int.self, forKey: .sourcePixelHeight)
        gridWidth = try values.decode(Int.self, forKey: .gridWidth)
        gridHeight = try values.decode(Int.self, forKey: .gridHeight)
        log2GainData = try values.decode(Data.self, forKey: .log2GainData)
        captureSignature = try values.decodeIfPresent(
            FlatFieldCaptureSignature.self,
            forKey: .captureSignature
        )
        diagnostics = try values.decode(FlatFieldDiagnostics.self, forKey: .diagnostics)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
        // A missing, malformed or out-of-range checksum is represented as zero
        // so the containing roll still opens and the bad profile can be removed.
        payloadCRC32 = (try? values.decodeIfPresent(UInt32.self, forKey: .payloadCRC32)) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(id, forKey: .id)
        try values.encode(renderRevision, forKey: .renderRevision)
        try values.encode(domain, forKey: .domain)
        try values.encode(decodeClass, forKey: .decodeClass)
        try values.encodeIfPresent(rawSourceOrientation, forKey: .rawSourceOrientation)
        try values.encode(sourceFilename, forKey: .sourceFilename)
        try values.encode(sourcePixelWidth, forKey: .sourcePixelWidth)
        try values.encode(sourcePixelHeight, forKey: .sourcePixelHeight)
        try values.encode(gridWidth, forKey: .gridWidth)
        try values.encode(gridHeight, forKey: .gridHeight)
        try values.encode(log2GainData, forKey: .log2GainData)
        try values.encodeIfPresent(captureSignature, forKey: .captureSignature)
        try values.encode(diagnostics, forKey: .diagnostics)
        try values.encode(isEnabled, forKey: .isEnabled)
        try values.encode(createdAt, forKey: .createdAt)
        try values.encode(payloadCRC32, forKey: .payloadCRC32)
    }

    /// Updates the only supported mutable persisted field and refreshes the
    /// payload checksum atomically on this value.
    public mutating func setEnabled(_ enabled: Bool) {
        // Never let a UI toggle bless unrelated corrupt bytes by recomputing a
        // checksum over an already-invalid profile.
        guard isValid else {
            isEnabled = enabled
            return
        }
        isEnabled = enabled
        payloadCRC32 = computedPayloadCRC32
    }

    public var effectiveRenderRevision: UUID? {
        isEnabled && isValid ? renderRevision : nil
    }

    public var expectedDataCount: Int {
        guard gridWidth > 0, gridHeight > 0 else { return 0 }
        let (cellCount, cellOverflow) = gridWidth.multipliedReportingOverflow(by: gridHeight)
        let (channelCount, channelOverflow) = cellCount.multipliedReportingOverflow(by: 3)
        let (byteCount, byteOverflow) = channelCount.multipliedReportingOverflow(
            by: MemoryLayout<Int16>.size
        )
        return cellOverflow || channelOverflow || byteOverflow ? 0 : byteCount
    }

    public var isValid: Bool {
        version == Self.currentVersion && hasValidPayload
    }

    /// Everything `isValid` checks except the version, so an older map can
    /// be verified (checksum included) before it is migrated.
    private var hasValidPayload: Bool {
        guard domain == .linearSRGBPostDecodeV1
            && decodeClass.isCurrent
            && (rawSourceOrientation == nil || decodeClass == .rawLinearWithLensCorrectionDisabledV1)
            && sourcePixelWidth > 0
            && sourcePixelHeight > 0
            && gridWidth >= 2
            && gridHeight >= 2
            && gridWidth <= 128
            && gridHeight <= 128
            && log2GainData.count == expectedDataCount
            && captureSignature?.isValid != false
            && Self.isFinitePositive(diagnostics.centerReference.red)
            && Self.isFinitePositive(diagnostics.centerReference.green)
            && Self.isFinitePositive(diagnostics.centerReference.blue)
            && diagnostics.maximumCompensationEV.isFinite
            && diagnostics.maximumCompensationEV >= 0
            && diagnostics.maximumCompensationEV <= Self.maximumCompensationEV + 0.01
            && diagnostics.residualTextureEV.isFinite
            && diagnostics.residualTextureEV >= 0
            && diagnostics.validPixelFraction.isFinite
            && (0...1).contains(diagnostics.validPixelFraction)
            && diagnostics.clippedPixelFraction.isFinite
            && (0...1).contains(diagnostics.clippedPixelFraction)
            && payloadCRC32 == computedPayloadCRC32
        else { return false }

        guard let encodedMaximum = encodedMaximumCompensationEV,
              encodedMaximum <= Self.maximumCompensationEV + (0.5 / Self.quantizationScale),
              abs(encodedMaximum - diagnostics.maximumCompensationEV) <= 0.01
        else { return false }
        return true
    }

    /// Version 2 maps are upside down (see `currentVersion`). An intact one
    /// is flipped once and becomes version 3 with a revision derived from
    /// the old one: everything measured through the old map (Dmin/Dmax and
    /// white-balance samples, analyses) is then stale, and the derivation
    /// lets the library, its backup and queued exports agree on the new
    /// revision and find samples taken with the old one. Any other map,
    /// including a damaged version 2 map, is returned unchanged so that a
    /// checksum is never recomputed over bytes that failed it.
    public func upgradedFromMirroredRows() -> FlatFieldProfile {
        guard version == 2, hasValidPayload else { return self }
        let rowLength = gridWidth * 3 * MemoryLayout<Int16>.size
        let bytes = [UInt8](log2GainData)
        var flipped: [UInt8] = []
        flipped.reserveCapacity(bytes.count)
        for row in (0..<gridHeight).reversed() {
            flipped.append(contentsOf: bytes[(row * rowLength)..<((row + 1) * rowLength)])
        }
        return FlatFieldProfile(
            version: 3,
            id: id,
            renderRevision: Self.renderRevision(afterRowFixOf: renderRevision),
            domain: domain,
            decodeClass: decodeClass,
            rawSourceOrientation: rawSourceOrientation,
            sourceFilename: sourceFilename,
            sourcePixelWidth: sourcePixelWidth,
            sourcePixelHeight: sourcePixelHeight,
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            log2GainData: Data(flipped),
            captureSignature: captureSignature,
            diagnostics: diagnostics,
            isEnabled: isEnabled,
            createdAt: createdAt
        )
    }

    /// The render revision a version 2 map gets when its rows are fixed. The
    /// mapping is its own inverse, so `renderRevision(beforeRowFixOf:)`
    /// recovers the revision older samples were keyed to.
    public static func renderRevision(afterRowFixOf revision: UUID) -> UUID {
        var bytes = revision.uuid
        withUnsafeMutableBytes(of: &bytes) { raw in
            for index in raw.indices {
                raw[index] ^= rowFixRevisionMask[index]
            }
        }
        return UUID(uuid: bytes)
    }

    public static func renderRevision(beforeRowFixOf revision: UUID) -> UUID {
        renderRevision(afterRowFixOf: revision)
    }

    /// Leaves the UUID version nibble (byte 6) and variant bits (byte 8)
    /// untouched.
    private static let rowFixRevisionMask: [UInt8] = [
        0x5a, 0x17, 0xc3, 0x2e, 0x91, 0x6b, 0x0d, 0xa4,
        0x2c, 0x77, 0xe8, 0x39, 0x46, 0xb2, 0x1f, 0xd5
    ]

    public func isCompatible(
        pixelWidth: Int,
        pixelHeight: Int,
        decodeClass candidateDecodeClass: FlatFieldDecodeClass,
        rawSourceOrientation target: RAWSourceOrientation? = nil,
        captureSignature candidateSignature: FlatFieldCaptureSignature? = nil
    ) -> Bool {
        guard isValid, pixelWidth > 0, pixelHeight > 0,
              decodeClass == candidateDecodeClass, candidateDecodeClass.isCurrent else { return false }
        let sensorPair = rawSourceOrientation == .sensor && target == .sensor
        // Saved sizes include the EXIF swap even when the grid stays on sensor axes.
        func axes(_ width: Int, _ height: Int, _ flag: Int?) -> (Int, Int)? {
            guard sensorPair else { return (width, height) }
            guard let flag else { return nil }
            return (5...8).contains(flag) ? (height, width) : (width, height)
        }
        // Same-aspect full-frame and crop modes are not geometrically
        // interchangeable: grid coordinates refer to the full native raster.
        guard let reference = axes(sourcePixelWidth, sourcePixelHeight, captureSignature?.sourceOrientation),
              let candidate = axes(pixelWidth, pixelHeight, candidateSignature?.sourceOrientation),
              reference == candidate else { return false }
        if let referenceSignature = captureSignature, let candidateSignature {
            return referenceSignature.isCompatible(with: candidateSignature, ignoringOrientation: sensorPair)
        }
        return true
    }

    /// Returns nil when a RAW grid cannot be placed in the target coordinates.
    public func decodedLog2Gains(
        for target: RAWSourceOrientation?, sourceOrientation: Int?
    ) -> [RGBValue]? {
        if rawSourceOrientation == target { return decodedLog2Gains() }
        guard decodeClass == .rawLinearWithLensCorrectionDisabledV1,
              let flag = captureSignature?.sourceOrientation, flag == sourceOrientation,
              var values = decodedLog2Gains() else { return nil }
        // Only 6 and 8 yield a half-turn when applied twice. Reversing the
        // row-major cells flips both axes before edge extension.
        if flag == 6 || flag == 8 { values.reverse() }
        return values
    }

    public func decodedLog2Gains() -> [RGBValue]? {
        guard isValid else { return nil }
        let bytes = [UInt8](log2GainData)
        var values: [RGBValue] = []
        values.reserveCapacity(gridWidth * gridHeight)
        var offset = 0
        for _ in 0..<(gridWidth * gridHeight) {
            let red = Self.decodeInt16(bytes, offset: offset)
            let green = Self.decodeInt16(bytes, offset: offset + 2)
            let blue = Self.decodeInt16(bytes, offset: offset + 4)
            offset += 6
            values.append(
                RGBValue(
                    red: Double(red) / Self.quantizationScale,
                    green: Double(green) / Self.quantizationScale,
                    blue: Double(blue) / Self.quantizationScale
                )
            )
        }
        return values
    }

    public func log2Gain(at point: NormalizedPoint) -> RGBValue? {
        guard let values = decodedLog2Gains() else { return nil }
        let point = point.clamped()
        // A grid value is the robust mean of one rectangular source cell, so
        // its coordinate is (index + 0.5) / count. Preserve that geometry and
        // linearly extend the outer pair across each half-cell. The old
        // endpoint mapping caused up to 10% under-correction at image edges.
        let x = point.x * Double(gridWidth) - 0.5
        let y = point.y * Double(gridHeight) - 0.5
        let x0 = min(gridWidth - 2, max(0, Int(floor(x))))
        let y0 = min(gridHeight - 2, max(0, Int(floor(y))))
        let x1 = x0 + 1
        let y1 = y0 + 1
        let fx = x - Double(x0)
        let fy = y - Double(y0)

        func sample(_ sampleX: Int, _ sampleY: Int) -> RGBValue {
            values[sampleY * gridWidth + sampleX]
        }
        let bottom = Self.mix(sample(x0, y0), sample(x1, y0), amount: fx)
        let top = Self.mix(sample(x0, y1), sample(x1, y1), amount: fx)
        return Self.clampedGain(Self.mix(bottom, top, amount: fy))
    }

    public func correcting(_ linearRGB: RGBValue, at point: NormalizedPoint) -> RGBValue {
        guard isEnabled, let logGain = log2Gain(at: point) else { return linearRGB }
        return RGBValue(
            red: linearRGB.red * exp2(logGain.red),
            green: linearRGB.green * exp2(logGain.green),
            blue: linearRGB.blue * exp2(logGain.blue)
        )
    }

    private static func decodeInt16(_ bytes: [UInt8], offset: Int) -> Int16 {
        let raw = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
        return Int16(bitPattern: raw)
    }

    private var encodedMaximumCompensationEV: Double? {
        guard log2GainData.count == expectedDataCount else { return nil }
        let bytes = [UInt8](log2GainData)
        var maximum = 0
        for offset in stride(from: 0, to: bytes.count, by: 2) {
            maximum = max(maximum, abs(Int(Self.decodeInt16(bytes, offset: offset))))
        }
        return Double(maximum) / Self.quantizationScale
    }

    private var computedPayloadCRC32: UInt32 {
        var payload = Data()
        Self.append("JNL.FlatFieldProfile.CRC32.v1", to: &payload)
        Self.append(version, to: &payload)
        Self.append(id.uuidString.lowercased(), to: &payload)
        Self.append(renderRevision.uuidString.lowercased(), to: &payload)
        Self.append(domain.rawValue, to: &payload)
        Self.append(decodeClass.rawValue, to: &payload)
        // Keep the exact checksum payload of every pre-sensor map.
        if let rawSourceOrientation { Self.append(rawSourceOrientation.rawValue, to: &payload) }
        Self.append(sourceFilename, to: &payload)
        Self.append(sourcePixelWidth, to: &payload)
        Self.append(sourcePixelHeight, to: &payload)
        Self.append(gridWidth, to: &payload)
        Self.append(gridHeight, to: &payload)
        Self.append(log2GainData, to: &payload)
        Self.append(captureSignature, to: &payload)
        Self.append(diagnostics.centerReference.red, to: &payload)
        Self.append(diagnostics.centerReference.green, to: &payload)
        Self.append(diagnostics.centerReference.blue, to: &payload)
        Self.append(diagnostics.maximumCompensationEV, to: &payload)
        Self.append(diagnostics.residualTextureEV, to: &payload)
        Self.append(diagnostics.validPixelFraction, to: &payload)
        Self.append(diagnostics.clippedPixelFraction, to: &payload)
        payload.append(isEnabled ? 1 : 0)
        Self.append(createdAt.timeIntervalSinceReferenceDate, to: &payload)
        return Self.crc32(payload)
    }

    private static func append(_ value: Int, to data: inout Data) {
        var bits = Int64(value).littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: Double, to data: inout Data) {
        var bits = value.bitPattern.littleEndian
        withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
    }

    private static func append(_ value: String, to data: inout Data) {
        append(Data(value.utf8), to: &data)
    }

    private static func append(_ value: Data, to data: inout Data) {
        append(value.count, to: &data)
        data.append(value)
    }

    private static func append(_ signature: FlatFieldCaptureSignature?, to data: inout Data) {
        guard let signature else {
            data.append(0)
            return
        }
        data.append(1)
        append(signature.camera, to: &data)
        append(signature.cameraSerial, to: &data)
        append(signature.lens, to: &data)
        append(signature.lensSerial, to: &data)
        append(signature.focalLengthMM, to: &data)
        append(signature.apertureFNumber, to: &data)
        append(signature.sourceOrientation, to: &data)
    }

    private static func append(_ value: String?, to data: inout Data) {
        guard let value else {
            data.append(0)
            return
        }
        data.append(1)
        append(value, to: &data)
    }

    private static func append(_ value: Double?, to data: inout Data) {
        guard let value else {
            data.append(0)
            return
        }
        data.append(1)
        append(value, to: &data)
    }

    private static func append(_ value: Int?, to data: inout Data) {
        guard let value else {
            data.append(0)
            return
        }
        data.append(1)
        append(value, to: &data)
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc = UInt32.max
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
            }
        }
        return ~crc
    }

    private static func isFinitePositive(_ value: Double) -> Bool {
        value.isFinite && value > 0
    }

    private static func clampedGain(_ value: RGBValue) -> RGBValue {
        RGBValue(
            red: min(maximumCompensationEV, max(-maximumCompensationEV, value.red)),
            green: min(maximumCompensationEV, max(-maximumCompensationEV, value.green)),
            blue: min(maximumCompensationEV, max(-maximumCompensationEV, value.blue))
        )
    }

    private static func mix(_ first: RGBValue, _ second: RGBValue, amount: Double) -> RGBValue {
        RGBValue(
            red: first.red + (second.red - first.red) * amount,
            green: first.green + (second.green - first.green) * amount,
            blue: first.blue + (second.blue - first.blue) * amount
        )
    }
}

public enum FlatFieldCalibrationError: LocalizedError, Equatable {
    case invalidRaster
    case insufficientSignal
    case clippedReference
    case sceneTexture
    case excessiveCompensation

    public var errorDescription: String? {
        switch self {
        case .invalidRaster:
            InterfaceText.localized("平场图像数据无效或尺寸过小")
        case .insufficientSignal:
            InterfaceText.localized("平场图过暗，请提高曝光但避免高光剪切")
        case .clippedReference:
            InterfaceText.localized("平场图存在明显高光剪切，请降低曝光后重拍")
        case .sceneTexture:
            InterfaceText.localized("参考图包含明显纹理，请在无胶片时拍摄均匀灯面")
        case .excessiveCompensation:
            InterfaceText.localized("灯箱或镜头不均匀超过 2 EV，请先检查翻拍装置")
        }
    }
}

/// Cross-platform builder used by macOS after it decodes a reference image to
/// Float32 linear RGBA. The output contains only low-frequency illumination and
/// color shading. Robust per-cell estimation rejects dust and hot pixels while
/// the coarse grid itself removes sensor-scale noise. Only isolated grid-cell
/// outliers are replaced; genuine low-frequency falloff is not blurred away.
public enum FlatFieldCalibrator {
    public static func build(
        linearRGBA: [Float],
        width: Int,
        height: Int,
        sourceFilename: String,
        sourcePixelWidth: Int,
        sourcePixelHeight: Int,
        decodeClass: FlatFieldDecodeClass = .renderedImageLinearV1,
        rawSourceOrientation: RAWSourceOrientation? = nil,
        captureSignature: FlatFieldCaptureSignature? = nil,
        rowOrder: RGBA8RowOrder = .bottomToTop,
        targetLongEdge: Int = 64
    ) throws -> FlatFieldProfile {
        let (pixelCount, pixelCountOverflow) = width.multipliedReportingOverflow(by: height)
        let (componentCount, componentCountOverflow) = pixelCount.multipliedReportingOverflow(by: 4)
        guard width >= 32, height >= 24,
              !pixelCountOverflow, !componentCountOverflow,
              linearRGBA.count == componentCount,
              sourcePixelWidth > 0, sourcePixelHeight > 0,
              decodeClass.isCurrent,
              rawSourceOrientation == nil || decodeClass == .rawLinearWithLensCorrectionDisabledV1,
              captureSignature?.isValid != false else {
            throw FlatFieldCalibrationError.invalidRaster
        }

        let requestedLongEdge = min(96, max(16, targetLongEdge))
        // Never invent more grid cells than decoded samples. Apart from being
        // wasteful, overlapping one source pixel across several cells breaks
        // the cell-center coordinate contract used during interpolation.
        let longEdge = min(requestedLongEdge, max(width, height))
        let gridWidth: Int
        let gridHeight: Int
        if width >= height {
            gridWidth = longEdge
            gridHeight = max(8, Int((Double(longEdge) * Double(height) / Double(width)).rounded()))
        } else {
            gridHeight = longEdge
            gridWidth = max(8, Int((Double(longEdge) * Double(width) / Double(height)).rounded()))
        }

        var cells = [RGBValue]()
        cells.reserveCapacity(gridWidth * gridHeight)
        var validPixelCount = 0
        var clippedPixelCount = 0

        for gridY in 0..<gridHeight {
            let logicalY0 = gridY * height / gridHeight
            let logicalY1 = max(logicalY0 + 1, (gridY + 1) * height / gridHeight)
            for gridX in 0..<gridWidth {
                let x0 = gridX * width / gridWidth
                let x1 = max(x0 + 1, (gridX + 1) * width / gridWidth)
                var channels = Array(repeating: [Double](), count: 3)
                let capacity = max(1, (x1 - x0) * (logicalY1 - logicalY0))
                for index in channels.indices { channels[index].reserveCapacity(capacity) }

                for logicalY in logicalY0..<min(height, logicalY1) {
                    let memoryY = rowOrder == .bottomToTop ? logicalY : (height - 1 - logicalY)
                    for x in x0..<min(width, x1) {
                        let offset = (memoryY * width + x) * 4
                        let red = Double(linearRGBA[offset])
                        let green = Double(linearRGBA[offset + 1])
                        let blue = Double(linearRGBA[offset + 2])
                        guard red.isFinite, green.isFinite, blue.isFinite,
                              red > 0, green > 0, blue > 0 else { continue }
                        validPixelCount += 1
                        // A RAW decoder may legitimately retain values above
                        // one or smoothly cross it. Only samples quantized onto
                        // the exact 1.0 plateau count as clipped; a plateau in
                        // just one channel is still sufficient evidence.
                        if [red, green, blue].contains(where: { abs($0 - 1) <= 1e-6 }) {
                            clippedPixelCount += 1
                        }
                        channels[0].append(red)
                        channels[1].append(green)
                        channels[2].append(blue)
                    }
                }

                guard let red = robustMean(channels[0]),
                      let green = robustMean(channels[1]),
                      let blue = robustMean(channels[2]) else {
                    throw FlatFieldCalibrationError.invalidRaster
                }
                cells.append(RGBValue(red: red, green: green, blue: blue))
            }
        }

        let totalPixels = pixelCount
        let validFraction = Double(validPixelCount) / Double(max(1, totalPixels))
        let clippedFraction = Double(clippedPixelCount) / Double(max(1, validPixelCount))
        guard validFraction >= 0.95 else { throw FlatFieldCalibrationError.invalidRaster }
        guard clippedFraction <= 0.02 else { throw FlatFieldCalibrationError.clippedReference }

        let centerCells = cells.enumerated().compactMap { index, value -> RGBValue? in
            let x = index % gridWidth
            let y = index / gridWidth
            let normalizedX = (Double(x) + 0.5) / Double(gridWidth)
            let normalizedY = (Double(y) + 0.5) / Double(gridHeight)
            return normalizedX >= 0.25 && normalizedX <= 0.75
                && normalizedY >= 0.25 && normalizedY <= 0.75 ? value : nil
        }
        let reference = RGBValue(
            red: median(centerCells.map(\.red)),
            green: median(centerCells.map(\.green)),
            blue: median(centerCells.map(\.blue))
        )
        guard min(reference.red, reference.green, reference.blue) >= 0.005 else {
            throw FlatFieldCalibrationError.insufficientSignal
        }

        let rawLog = cells.map { cell in
            RGBValue(
                red: log2(reference.red / max(cell.red, 1e-6)),
                green: log2(reference.green / max(cell.green, 1e-6)),
                blue: log2(reference.blue / max(cell.blue, 1e-6))
            )
        }
        let profileLog = replacingIsolatedOutliers(rawLog, width: gridWidth, height: gridHeight)

        let maximumEV = profileLog.flatMap { [abs($0.red), abs($0.green), abs($0.blue)] }.max() ?? 0
        guard maximumEV <= FlatFieldProfile.maximumCompensationEV
                + (0.5 / FlatFieldProfile.quantizationScale) else {
            throw FlatFieldCalibrationError.excessiveCompensation
        }

        // Keep the low-pass image only as a texture diagnostic. Applying it to
        // the saved map blurred legitimate radial falloff and caused 5–10%
        // edge residuals. Cell aggregation already supplies the required
        // low-pass operation at approximately 64 samples on the long edge.
        let lowPass = gaussianFiltered(
            gaussianFiltered(rawLog, width: gridWidth, height: gridHeight),
            width: gridWidth,
            height: gridHeight
        )

        // Per channel, then the worst one: pooled into one median, texture
        // in a single channel (two thirds of the values are then zero) was
        // invisible and went into the map as an inverse gain.
        let residualTextureEV = max(
            median(zip(rawLog, lowPass).map { abs($0.red - $1.red) }),
            median(zip(rawLog, lowPass).map { abs($0.green - $1.green) }),
            median(zip(rawLog, lowPass).map { abs($0.blue - $1.blue) })
        )
        guard residualTextureEV <= 0.35 else { throw FlatFieldCalibrationError.sceneTexture }

        var bytes = Data(capacity: gridWidth * gridHeight * 6)
        for value in profileLog {
            appendQuantized(value.red, to: &bytes)
            appendQuantized(value.green, to: &bytes)
            appendQuantized(value.blue, to: &bytes)
        }

        return FlatFieldProfile(
            decodeClass: decodeClass,
            rawSourceOrientation: rawSourceOrientation,
            sourceFilename: sourceFilename,
            sourcePixelWidth: max(1, sourcePixelWidth),
            sourcePixelHeight: max(1, sourcePixelHeight),
            gridWidth: gridWidth,
            gridHeight: gridHeight,
            log2GainData: bytes,
            captureSignature: captureSignature,
            diagnostics: FlatFieldDiagnostics(
                centerReference: reference,
                maximumCompensationEV: maximumEV,
                residualTextureEV: residualTextureEV,
                validPixelFraction: validFraction,
                clippedPixelFraction: clippedFraction,
                bandingPercent: FlatFieldHealth.bands(linearRGBA, width: width, height: height)
            )
        )
    }

    /// A median/MAD inlier mean retains the precision of an average for a
    /// smooth cell but is not pulled by dust, dead pixels or isolated extended
    /// values. Unlike fixed trimming it also works for the smallest 2×2 cells.
    private static func robustMean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let center = median(values)
        let absoluteDeviations = values.map { abs($0 - center) }
        let mad = median(absoluteDeviations)
        let robustSigma = 1.4826 * mad
        // Preserve up to four percent of genuine within-cell gradient even
        // when a plateau makes MAD artificially tiny. The adaptive eight-sigma
        // term widens for sensor noise; dust and hot pixels remain far outside
        // both bands.
        let cutoff = max(abs(center) * 0.04, robustSigma * 8, 1e-9)
        let inliers = values.filter { abs($0 - center) <= cutoff }
        guard inliers.count >= max(1, values.count / 2) else { return center }
        return inliers.reduce(0, +) / Double(inliers.count)
    }

    private static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2)
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }

    private static func replacingIsolatedOutliers(
        _ values: [RGBValue],
        width: Int,
        height: Int
    ) -> [RGBValue] {
        let neighborhoodMedian = medianFiltered(values, width: width, height: height)
        let residuals = zip(values, neighborhoodMedian).flatMap { value, local in
            [
                abs(value.red - local.red),
                abs(value.green - local.green),
                abs(value.blue - local.blue)
            ]
        }
        let residualCenter = median(residuals)
        let residualMAD = median(residuals.map { abs($0 - residualCenter) })
        // A quarter stop is far larger than normal cell-to-cell change in a
        // 64-sample flat field, yet small enough to remove a cell dominated by
        // a dust clump. The adaptive term avoids touching noisy low-res input.
        let threshold = max(0.25, residualCenter + 12 * 1.4826 * residualMAD)

        func replacing(_ value: Double, with local: Double) -> Double {
            abs(value - local) > threshold ? local : value
        }
        return zip(values, neighborhoodMedian).map { value, local in
            RGBValue(
                red: replacing(value.red, with: local.red),
                green: replacing(value.green, with: local.green),
                blue: replacing(value.blue, with: local.blue)
            )
        }
    }

    private static func medianFiltered(_ values: [RGBValue], width: Int, height: Int) -> [RGBValue] {
        var output = values
        for y in 0..<height {
            for x in 0..<width {
                var red: [Double] = []
                var green: [Double] = []
                var blue: [Double] = []
                for sampleY in max(0, y - 1)...min(height - 1, y + 1) {
                    for sampleX in max(0, x - 1)...min(width - 1, x + 1) {
                        let value = values[sampleY * width + sampleX]
                        red.append(value.red)
                        green.append(value.green)
                        blue.append(value.blue)
                    }
                }
                output[y * width + x] = RGBValue(
                    red: median(red),
                    green: median(green),
                    blue: median(blue)
                )
            }
        }
        return output
    }

    private static func gaussianFiltered(_ values: [RGBValue], width: Int, height: Int) -> [RGBValue] {
        let weights = [1.0, 2.0, 1.0]
        var output = values
        for y in 0..<height {
            for x in 0..<width {
                var red = 0.0
                var green = 0.0
                var blue = 0.0
                var total = 0.0
                for offsetY in -1...1 {
                    for offsetX in -1...1 {
                        let sampleX = min(width - 1, max(0, x + offsetX))
                        let sampleY = min(height - 1, max(0, y + offsetY))
                        let weight = weights[offsetX + 1] * weights[offsetY + 1]
                        let value = values[sampleY * width + sampleX]
                        red += value.red * weight
                        green += value.green * weight
                        blue += value.blue * weight
                        total += weight
                    }
                }
                output[y * width + x] = RGBValue(
                    red: red / total,
                    green: green / total,
                    blue: blue / total
                )
            }
        }
        return output
    }

    private static func appendQuantized(_ value: Double, to data: inout Data) {
        let safe = min(
            FlatFieldProfile.maximumCompensationEV,
            max(-FlatFieldProfile.maximumCompensationEV, value.isFinite ? value : 0)
        )
        let signed = Int16((safe * FlatFieldProfile.quantizationScale).rounded())
        let bits = UInt16(bitPattern: signed).littleEndian
        data.append(UInt8(bits & 0x00ff))
        data.append(UInt8((bits & 0xff00) >> 8))
    }
}
