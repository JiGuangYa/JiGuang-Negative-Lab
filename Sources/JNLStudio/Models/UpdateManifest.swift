import Foundation

/// `update.json` on the update server: the newest build and its signed
/// archive, which sits in the same folder.
package struct UpdateManifest: Codable, Sendable, Equatable {
    package let version: String
    package let build: Int
    package let minimumSystemVersion: String
    package let archive: String
    package let length: Int64
    /// Ed25519 signature of every byte of the archive, Base64.
    package let signature: String
    package let notes: String?

    package init(
        version: String,
        build: Int,
        minimumSystemVersion: String,
        archive: String,
        length: Int64,
        signature: String,
        notes: String? = nil
    ) {
        self.version = version
        self.build = build
        self.minimumSystemVersion = minimumSystemVersion
        self.archive = archive
        self.length = length
        self.signature = signature
        self.notes = notes
    }

    /// The archive must be a plain file name, so a manifest can only point
    /// next to itself.
    package func archiveURL(relativeTo feedURL: URL) -> URL? {
        guard !archive.isEmpty, !archive.hasPrefix("."), !archive.contains("/"),
              !archive.contains("\\"), !archive.contains(":"), !archive.contains("\0"),
              archive.hasSuffix(".zip") else {
            return nil
        }
        return feedURL.deletingLastPathComponent().appendingPathComponent(archive)
    }

    package var runsOnThisSystem: Bool {
        let parts = minimumSystemVersion.split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard !parts.isEmpty, parts.count <= 3, !parts.contains(nil) else { return false }
        let version = OperatingSystemVersion(
            majorVersion: parts[0] ?? 0,
            minorVersion: parts.count > 1 ? parts[1] ?? 0 : 0,
            patchVersion: parts.count > 2 ? parts[2] ?? 0 : 0
        )
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(version)
    }
}
