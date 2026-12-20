import Foundation
import JNLStudio
@testable import JNLWindowsUpdate
import Testing
#if canImport(CryptoKit)
import CryptoKit
#endif

@Suite struct SignatureTests {
    @Test func macSignedBytesOnWindows() {
        // Captured with scripts/update-signing.swift's sign case on macOS.
        // Only the key lookup was replaced, using a throwaway CryptoKit key.
        let verifier = WindowsUpdateVerifier(publicKey: "Vb5IiZr5V/YikHXf050zYFxCt2GhLwNBpXPrskBrU4o=")
        let signature = "VGsB3yrHBlEmQDNCwKRq7F8wp5ue7kF3ETup/CXl9HZ8YXxb3SWrETgRVZDX4qxU9c7LvjDb+kHmE5EtyMQNBA=="
        let bytes = Data("JNL Windows setup".utf8) + Data([0, 1, 2, 3])
        #expect(verifier.verify(signature: signature, data: bytes))
        #expect(!verifier.verify(signature: signature, data: bytes.dropLast()))
    }

    @Test func rfc8032() {
        func base64(_ hex: String) -> String {
            Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(hex.dropFirst($0).prefix(2), radix: 16)! })
                .base64EncodedString()
        }
        let vectors: [(String, String, [UInt8])] = [
            ("d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
             "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155" +
             "5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b", []),
            ("3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c",
             "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da" +
             "085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00", [0x72])
        ]
        for (key, sig, message) in vectors {
            let verifier = WindowsUpdateVerifier(publicKey: base64(key))
            #expect(verifier.verify(signature: base64(sig), data: Data(message)))
            #expect(!verifier.verify(signature: base64(sig), data: Data(message + [0])))
            #expect(!verifier.verify(signature: "!", data: Data(message)))
            #expect(!WindowsUpdateVerifier().verify(signature: base64(sig), data: Data(message)))
        }
    }

    #if canImport(CryptoKit)
    @Test func macSigner() throws {
        // Exercise the production sign operation on a one-use key without
        // consulting the developer's login keychain.
        let key = Curve25519.Signing.PrivateKey()
        let data = Data((0..<524289).map { UInt8(truncatingIfNeeded: $0) })
        let signature = try key.signature(for: data)
        let verifier = WindowsUpdateVerifier(publicKey: key.publicKey.rawRepresentation.base64EncodedString())
        #expect(verifier.verify(signature: signature.base64EncodedString(), data: data))
        #expect(!verifier.verify(signature: signature.base64EncodedString(), data: data.dropLast()))
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/JNLApp/Services/UpdateInstaller.swift")
        #expect(try String(contentsOf: source, encoding: .utf8).contains(WindowsUpdateVerifier.publicKey))
    }
    #endif

    @Test func restrictFeedPaths() throws {
        let feed = URL(string: "http://127.0.0.1:9999/feed/update.json")!
        func parse(_ name: String, hash: String = String(repeating: "A0", count: 32)) throws -> WindowsFeed {
            let doc: [String: Any] = ["archive": name, "length": 9, "sha256": hash, "minimumSystemVersion": "10.0",
                "signature": Data(repeating: 1, count: 64).base64EncodedString(), "build": 9, "version": "1.2.3"]
            return try WindowsFeed(data: JSONSerialization.data(withJSONObject: doc), url: feed)
        }
        let parsed = try parse("JNL-setup.exe")
        #expect(parsed.installer.path == "/feed/JNL-setup.exe")
        #expect(parsed.cacheURL == parsed.manifest.archiveURL(relativeTo: feed))
        for name in ["../setup.exe", "app.exe:other.exe", "https://example.org/a.exe", "%2F.exe", "a.zip"] {
            #expect(throws: StudioUpdateError.self) { try parse(name) }
        }
        #expect(throws: StudioUpdateError.self) { try parse("setup.exe", hash: "abc") }
    }
}
