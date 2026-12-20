import CMonocypher
import Foundation
import JNLStudio

package struct WindowsUpdateVerifier: UpdateSignatureVerifying {
    package static let feedURL = URL(string: "https://apps.jiguang.fun/updates/negative-lab-windows/update.json")!
    package static let publicKey = "XxKfJyK8rnKVd7RqGaKFTLkd3HMSvM3pEGlcVM//Q1k="
    private let key: Data?

    package init(publicKey: String = Self.publicKey) {
        key = Data(base64Encoded: publicKey)
    }

    package func verify(signature: String, data: Data) -> Bool {
        guard let key, key.count == 32, let sig = Data(base64Encoded: signature), sig.count == 64 else {
            return false
        }
        return key.withUnsafeBytes { k in
            sig.withUnsafeBytes { s in
                data.withUnsafeBytes { m in
                    crypto_ed25519_check(s.bindMemory(to: UInt8.self).baseAddress,
                                         k.bindMemory(to: UInt8.self).baseAddress,
                                         m.bindMemory(to: UInt8.self).baseAddress, m.count) == 0
                }
            }
        }
    }
}

/// The real feed names a PE. UpdateController presently permits only .zip
/// names, so hand it a private, path-safe cache key. The host downloads the
/// original sibling URL and never unpacks or executes a synthetic archive.
struct WindowsFeed: Sendable {
    let manifest: UpdateManifest
    let installer: URL
    let cacheURL: URL

    init(data: Data, url: URL) throws {
        struct Digest: Decodable { let sha256: String }
        let json = JSONDecoder()
        let original = try json.decode(UpdateManifest.self, from: data)
        let hash = try json.decode(Digest.self, from: data).sha256.lowercased()
        guard hash.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              (1...536_870_912).contains(original.length), (1...65535).contains(original.build),
              Data(base64Encoded: original.signature)?.count == 64,
              original.archive.hasSuffix(".exe"), original.archive.first?.isLetter == true,
              original.archive.count < 200,
              original.archive.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
        else { throw StudioUpdateError.invalidManifest }
        manifest = UpdateManifest(version: original.version, build: original.build,
            minimumSystemVersion: original.minimumSystemVersion, archive: hash + ".zip",
            length: original.length, signature: original.signature, notes: original.notes)
        guard let key = manifest.archiveURL(relativeTo: url) else { throw StudioUpdateError.invalidManifest }
        cacheURL = key
        installer = url.deletingLastPathComponent().appendingPathComponent(original.archive)
    }
}
