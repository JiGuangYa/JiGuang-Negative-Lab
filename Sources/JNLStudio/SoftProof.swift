import Foundation

/// The ICC rendering intents exposed by the soft-proof preview.  The raw
/// values are the four ICC intent numbers and are kept stable for settings
/// written by older builds.
package enum SoftProofIntent: Int, Codable, CaseIterable, Sendable {
    case perceptual = 0
    case relativeColorimetric = 1
    case saturation = 2
    case absoluteColorimetric = 3

    package var titleKey: String {
        switch self {
        case .perceptual: "softProof.intent.perceptual"
        case .relativeColorimetric: "softProof.intent.relative"
        case .saturation: "softProof.intent.saturation"
        case .absoluteColorimetric: "softProof.intent.absolute"
        }
    }
}

/// Settings are deliberately kept in defaults rather than in a photo or
/// recipe.  A soft proof changes the view only and can never affect exports,
/// thumbnails, print payloads or source pixels.
package struct SoftProofSettings: Codable, Equatable, Sendable {
    package var enabled: Bool
    package var profilePath: String?
    package var intent: SoftProofIntent
    package var gamutWarning: Bool

    package init(enabled: Bool = false, profilePath: String? = nil,
                 intent: SoftProofIntent = .relativeColorimetric,
                 gamutWarning: Bool = false) {
        self.enabled = enabled
        self.profilePath = profilePath
        self.intent = intent
        self.gamutWarning = gamutWarning
    }

    package var profileURL: URL? {
        guard let profilePath, !profilePath.isEmpty else { return nil }
        return URL(fileURLWithPath: profilePath)
    }

    package var isConfigured: Bool { profileURL != nil }
}

/// A transport-friendly view of soft-proof settings.  It is absent from the
/// bridge when soft proofing has never been configured, preserving old state
/// payloads and making the feature opt-in.
package struct SoftProofPreferences: Codable, Equatable, Sendable {
    package let enabled: Bool
    package let profilePath: String?
    package let profileName: String?
    package let intent: SoftProofIntent
    package let gamutWarning: Bool
    package let available: Bool
    package let error: String?

    package init(_ settings: SoftProofSettings, error: String? = nil) {
        enabled = settings.enabled
        profilePath = settings.profilePath
        profileName = settings.profileURL?.lastPathComponent
        intent = settings.intent
        gamutWarning = settings.gamutWarning
        available = settings.profileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        self.error = error
    }
}

/// Errors are intentionally stable because the bridge and accessibility text
/// use the code to explain a disabled preview.
package enum SoftProofError: Error, Equatable, Sendable {
    case missingProfile
    case unreadableProfile
    case malformedProfile(String)
    case unsupportedAdapter
    case transformUnavailable
    case stalePhoto
}

package extension SoftProofError {
    var code: String {
        switch self {
        case .missingProfile: "softProof.missing"
        case .unreadableProfile: "softProof.unreadable"
        case .malformedProfile: "softProof.malformed"
        case .unsupportedAdapter: "softProof.unsupported"
        case .transformUnavailable: "softProof.transform"
        case .stalePhoto: "softProof.stalePhoto"
        }
    }
}

/// Structural validation common to both adapters.  It rejects a moved or
/// malformed profile before a platform CMM sees it.  The synthetic profile
/// used by the proof harness is a v2 printer profile, so the checks follow the
/// v2 header and tag-directory layout instead of relying on one CMM's parser.
package enum SoftProofProfile {
    private static let maxProfileBytes = 64 * 1024 * 1024

    private static let requiredTags: Set<Data> = [
        Data("desc".utf8), Data("cprt".utf8), Data("wtpt".utf8),
        Data("A2B0".utf8), Data("A2B1".utf8), Data("A2B2".utf8),
        Data("B2A0".utf8), Data("B2A1".utf8), Data("B2A2".utf8), Data("gamt".utf8)
    ]

    private static let lutTags: Set<Data> = [
        Data("A2B0".utf8), Data("A2B1".utf8), Data("A2B2".utf8),
        Data("B2A0".utf8), Data("B2A1".utf8), Data("B2A2".utf8), Data("gamt".utf8)
    ]

    private static let validDeviceSpaces: Set<Data> = [
        Data("RGB ".utf8), Data("CMYK".utf8), Data("GRAY".utf8),
        Data("XYZ ".utf8), Data("Lab ".utf8), Data("Luv ".utf8),
        Data("YCbr".utf8), Data("Yxy ".utf8), Data("HSV ".utf8),
        Data("HLS ".utf8), Data("CMY ".utf8),
        Data("2CLR".utf8), Data("3CLR".utf8), Data("4CLR".utf8),
        Data("5CLR".utf8), Data("6CLR".utf8), Data("7CLR".utf8),
        Data("8CLR".utf8), Data("9CLR".utf8), Data("ACLR".utf8),
        Data("BCLR".utf8), Data("CCLR".utf8), Data("DCLR".utf8),
        Data("ECLR".utf8), Data("FCLR".utf8)
    ]

    package static func read(_ url: URL) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SoftProofError.missingProfile }
        let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        if values?.isRegularFile == false { throw SoftProofError.unreadableProfile }
        if let size = values?.fileSize, size > maxProfileBytes { throw SoftProofError.malformedProfile("size") }
        let data: Data
        do { data = try Data(contentsOf: url, options: [.mappedIfSafe]) }
        catch { throw SoftProofError.unreadableProfile }
        try validate(data)
        return data
    }

    package static func validate(_ data: Data) throws {
        guard data.count >= 132, data.count <= maxProfileBytes else { throw SoftProofError.malformedProfile("header") }
        try data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            func u16(_ offset: Int) -> Int {
                Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
            }
            func u32(_ offset: Int) -> UInt32 {
                UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                    | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
            }
            func fourCC(_ offset: Int) -> Data { Data(bytes[offset..<(offset + 4)]) }

            guard Int(u32(0)) == data.count, fourCC(36) == Data("acsp".utf8) else {
                throw SoftProofError.malformedProfile("size")
            }
            guard bytes[8] == 2 || bytes[8] == 4 else {
                throw SoftProofError.malformedProfile("version")
            }
            guard fourCC(12) == Data("prtr".utf8) else {
                throw SoftProofError.malformedProfile("class")
            }
            guard validDeviceSpaces.contains(fourCC(16)) else {
                throw SoftProofError.malformedProfile("device-space")
            }
            let pcs = fourCC(20)
            guard pcs == Data("XYZ ".utf8) || pcs == Data("Lab ".utf8) else {
                throw SoftProofError.malformedProfile("pcs")
            }
            // ICC headers store the D50 illuminant at bytes 68…79.  Accept the
            // normal rounded values used by v2 profiles and reject D65 profiles.
            let x = u32(68), y = u32(72), z = u32(76)
            guard abs(Int64(x) - Int64(0x0000_f6d6)) <= 2,
                  abs(Int64(y) - Int64(0x0001_0000)) <= 2,
                  abs(Int64(z) - Int64(0x0000_d32d)) <= 2 else {
                throw SoftProofError.malformedProfile("pcs-white")
            }
            let count = Int(u32(128))
            guard count > 0, count <= 4096, 132 + count * 12 <= data.count else {
                throw SoftProofError.malformedProfile("directory")
            }
            var tags = [Data: (offset: Int, size: Int)]()
            tags.reserveCapacity(count)
            for index in 0..<count {
                let base = 132 + index * 12
                let sig = fourCC(base)
                let offset = Int(u32(base + 4)), size = Int(u32(base + 8))
                guard tags[sig] == nil, offset >= 132 + count * 12,
                      offset % 4 == 0, size >= 8, offset <= data.count,
                      size <= data.count - offset else {
                    throw SoftProofError.malformedProfile("tag-directory")
                }
                tags[sig] = (offset, size)
            }
            guard requiredTags.allSatisfy({ tags[$0] != nil }) else {
                throw SoftProofError.malformedProfile("required-tags")
            }

            func checkedPower(_ base: Int, _ exp: Int, limit: Int) -> Int? {
                var value = 1
                for _ in 0..<exp {
                    let (next, overflow) = value.multipliedReportingOverflow(by: base)
                    if overflow || next > limit { return nil }
                    value = next
                }
                return value
            }

            func validateMLUC(offset: Int, size: Int) throws {
                guard size >= 16 else { throw SoftProofError.malformedProfile("mluc") }
                let records = Int(u32(offset + 8)), recordSize = Int(u32(offset + 12))
                guard recordSize >= 12 else { throw SoftProofError.malformedProfile("mluc") }
                let (tableBytes, overflow) = records.multipliedReportingOverflow(by: recordSize)
                guard !overflow, tableBytes <= size - 16 else { throw SoftProofError.malformedProfile("mluc") }
            }

            if let wtpt = tags[Data("wtpt".utf8)] {
                guard fourCC(wtpt.offset) == Data("XYZ ".utf8), wtpt.size >= 20 else {
                    throw SoftProofError.malformedProfile("wtpt")
                }
            }
            if let desc = tags[Data("desc".utf8)] {
                let type = fourCC(desc.offset)
                if type == Data("desc".utf8) {
                    guard desc.size >= 12, Int(u32(desc.offset + 8)) <= desc.size - 12 else {
                        throw SoftProofError.malformedProfile("desc")
                    }
                } else if type == Data("mluc".utf8) {
                    try validateMLUC(offset: desc.offset, size: desc.size)
                } else {
                    throw SoftProofError.malformedProfile("desc")
                }
            }
            if let cprt = tags[Data("cprt".utf8)] {
                let type = fourCC(cprt.offset)
                if type == Data("text".utf8) {
                    guard cprt.size >= 8 else { throw SoftProofError.malformedProfile("cprt") }
                } else if type == Data("mluc".utf8) {
                    try validateMLUC(offset: cprt.offset, size: cprt.size)
                } else {
                    throw SoftProofError.malformedProfile("cprt")
                }
            }
            for sig in lutTags {
                guard let entry = tags[sig] else { continue }
                let offset = entry.offset, size = entry.size
                let type = fourCC(offset)
                let isGamt = sig == Data("gamt".utf8)
                if type == Data("mft1".utf8) {
                    guard size >= 48 else { throw SoftProofError.malformedProfile("lut") }
                    let inCh = Int(bytes[offset + 8]), outCh = Int(bytes[offset + 9]), grid = Int(bytes[offset + 10])
                    guard inCh >= 1, inCh <= 16, outCh >= 1, outCh <= 16, grid >= 1,
                          (!isGamt || outCh == 1),
                          let gridPoints = checkedPower(grid, inCh, limit: size),
                          case let (clutBytes, o1) = gridPoints.multipliedReportingOverflow(by: outCh), !o1 else {
                        throw SoftProofError.malformedProfile("lut")
                    }
                    let needed = 48 + 256 * inCh + clutBytes + 256 * outCh
                    guard needed <= size else { throw SoftProofError.malformedProfile("lut") }
                } else if type == Data("mft2".utf8) {
                    guard size >= 52 else { throw SoftProofError.malformedProfile("lut") }
                    let inCh = Int(bytes[offset + 8]), outCh = Int(bytes[offset + 9]), grid = Int(bytes[offset + 10])
                    let inEntries = u16(offset + 48), outEntries = u16(offset + 50)
                    guard inCh >= 1, inCh <= 16, outCh >= 1, outCh <= 16, grid >= 1,
                          inEntries >= 2, outEntries >= 2, (!isGamt || outCh == 1),
                          let gridPoints = checkedPower(grid, inCh, limit: size),
                          case let (clutSamples, o1) = gridPoints.multipliedReportingOverflow(by: outCh), !o1,
                          case let (clutBytes, o2) = clutSamples.multipliedReportingOverflow(by: 2), !o2 else {
                        throw SoftProofError.malformedProfile("lut")
                    }
                    let needed = 52 + inEntries * 2 * inCh + clutBytes + outEntries * 2 * outCh
                    guard needed <= size else { throw SoftProofError.malformedProfile("lut") }
                } else if type == Data("mAB ".utf8) || type == Data("mBA ".utf8) {
                    guard size >= 32 else { throw SoftProofError.malformedProfile("lut") }
                    let inCh = Int(bytes[offset + 8]), outCh = Int(bytes[offset + 9])
                    guard inCh >= 1, inCh <= 16, outCh >= 1, outCh <= 16, (!isGamt || outCh == 1) else {
                        throw SoftProofError.malformedProfile("lut")
                    }
                    for field in 0..<5 {
                        let sub = Int(u32(offset + 12 + field * 4))
                        guard sub == 0 || (sub >= 32 && sub % 4 == 0 && sub < size) else {
                            throw SoftProofError.malformedProfile("lut")
                        }
                    }
                    let clut = Int(u32(offset + 24))
                    if clut != 0 {
                        guard clut <= size - 20 else { throw SoftProofError.malformedProfile("lut") }
                        let precision = Int(bytes[offset + clut + 16])
                        guard precision == 1 || precision == 2 else { throw SoftProofError.malformedProfile("lut") }
                        var points = 1
                        for ch in 0..<inCh {
                            let dim = Int(bytes[offset + clut + ch])
                            guard dim >= 1 else { throw SoftProofError.malformedProfile("lut") }
                            let (next, overflow) = points.multipliedReportingOverflow(by: dim)
                            guard !overflow, next <= size else { throw SoftProofError.malformedProfile("lut") }
                            points = next
                        }
                        let (clutSamples, o1) = points.multipliedReportingOverflow(by: outCh)
                        let (clutBytes, o2) = clutSamples.multipliedReportingOverflow(by: precision)
                        guard !o1, !o2, clutBytes <= size - clut - 20 else {
                            throw SoftProofError.malformedProfile("lut")
                        }
                    }
                } else {
                    throw SoftProofError.malformedProfile("lut")
                }
            }
        }
    }
}
