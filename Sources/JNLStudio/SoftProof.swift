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
    private static let requiredTags: Set<Data> = [
        Data("desc".utf8), Data("cprt".utf8), Data("wtpt".utf8), Data("chad".utf8),
        Data("A2B0".utf8), Data("A2B1".utf8), Data("A2B2".utf8),
        Data("B2A0".utf8), Data("B2A1".utf8), Data("B2A2".utf8), Data("gamt".utf8)
    ]

    package static func read(_ url: URL) throws -> Data {
        guard FileManager.default.fileExists(atPath: url.path) else { throw SoftProofError.missingProfile }
        let data: Data
        do { data = try Data(contentsOf: url, options: [.mappedIfSafe]) }
        catch { throw SoftProofError.unreadableProfile }
        try validate(data)
        return data
    }

    package static func validate(_ data: Data) throws {
        guard data.count >= 132 else { throw SoftProofError.malformedProfile("header") }
        let bytes = [UInt8](data)
        func u32(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
                | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
        }
        guard Int(u32(0)) == data.count, bytes[36..<40].elementsEqual(Data("acsp".utf8)) else {
            throw SoftProofError.malformedProfile("size")
        }
        guard bytes[84..<100].contains(where: { $0 != 0 }) else {
            throw SoftProofError.malformedProfile("profile-id")
        }
        guard bytes[12..<16].elementsEqual(Data("prtr".utf8)) else {
            throw SoftProofError.malformedProfile("class")
        }
        guard bytes[20..<24].elementsEqual(Data("XYZ ".utf8)) || bytes[20..<24].elementsEqual(Data("Lab ".utf8)) else {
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
        var tags = Set<Data>()
        for index in 0..<count {
            let base = 132 + index * 12
            let sig = Data(bytes[base..<base + 4])
            let offset = Int(u32(base + 4)), size = Int(u32(base + 8))
            guard tags.insert(sig).inserted, offset >= 132 + count * 12,
                  offset % 4 == 0, size >= 8, offset <= data.count,
                  size <= data.count - offset else {
                throw SoftProofError.malformedProfile("tag-directory")
            }
            // ICC tag blocks are padded to a 32-bit boundary in the file.  A
            // final unpadded payload is legal, while an offset into padding is
            // never legal and is a common symptom of a hand-written profile.
        }
        guard requiredTags.isSubset(of: tags) else { throw SoftProofError.malformedProfile("required-tags") }
    }
}
