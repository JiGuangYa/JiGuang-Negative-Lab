import Foundation
import JNLCore

// MARK: - Author and copyright in exported files

package extension LibraryStore {
    internal static let authorDefaultsKey = "JNLExportAuthor"
    internal static let copyrightDefaultsKey = "JNLExportCopyright"
    static let signatureLimit = 200

    internal func storeSignature(_ text: String, forKey key: String) {
        // Absent while unused, like every optional setting.
        if text.isEmpty { platform.defaults.removeObject(forKey: key) } else {
            platform.defaults.set(String(text.prefix(Self.signatureLimit)), forKey: key)
        }
    }

    /// One plain line, or nil when nothing is left of it.
    internal static func signatureLine(_ text: String) -> String? {
        let line = text.components(separatedBy: CharacterSet.controlCharacters.union(.newlines)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? nil : String(line.prefix(signatureLimit))
    }

    /// `{year}` stands for the year the frame was exposed, or else for this one.
    internal func signedMetadata(_ metadata: ExportMetadata, date: Date) -> ExportMetadata {
        var signed = metadata
        signed.creator = Self.signatureLine(exportAuthor)
        signed.rights = Self.signatureLine(exportCopyright).map { text in
            let year = metadata.record?.exposedAt.map { String($0.prefix(4)) }
                ?? String(Calendar(identifier: .gregorian).component(.year, from: date))
            return text.replacingOccurrences(of: "{year}", with: year)
        }
        return signed
    }
}
