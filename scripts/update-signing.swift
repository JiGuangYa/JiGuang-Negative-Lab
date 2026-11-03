// Ed25519 key that signs update archives. The private half lives only in this
// Mac's login keychain; the public half is compiled into the app
// (`UpdateConfiguration.publicKey` in Sources/JNLApp/Services/UpdateInstaller.swift).
//
//   xcrun swift scripts/update-signing.swift create-key    create the key unless it exists, print the public key
//   xcrun swift scripts/update-signing.swift public-key    print the public key
//   xcrun swift scripts/update-signing.swift sign <file>   print the file's signature (Base64)
//
// Without this key no installed copy accepts another update, so back it up:
// Keychain Access › login › "JiGuang Negative Lab update signing".

import CryptoKit
import Foundation
import Security

let service = "JiGuang Negative Lab update signing"
let account = "com.jiguang.negative-lab"

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func baseQuery() -> [String: Any] {
    [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
}

func storedKey() -> Curve25519.Signing.PrivateKey? {
    var query = baseQuery()
    query[kSecReturnData as String] = true
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess,
          let encoded = result as? Data,
          let seed = Data(base64Encoded: encoded),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
        fail("无法从钥匙串读取更新签名密钥（\(status)）")
    }
    return key
}

func createKey() -> Curve25519.Signing.PrivateKey {
    let key = Curve25519.Signing.PrivateKey()
    var query = baseQuery()
    query[kSecAttrLabel as String] = service
    query[kSecAttrComment as String] = "Public key: \(key.publicKey.rawRepresentation.base64EncodedString())"
    query[kSecValueData as String] = key.rawRepresentation.base64EncodedData()
    let status = SecItemAdd(query as CFDictionary, nil)
    guard status == errSecSuccess else { fail("无法把更新签名密钥存入钥匙串（\(status)）") }
    FileHandle.standardError.write(Data("已在登录钥匙串中新建更新签名密钥\n".utf8))
    return key
}

func existingKey() -> Curve25519.Signing.PrivateKey {
    guard let key = storedKey() else {
        fail("钥匙串里没有更新签名密钥。请从备份恢复；新建的密钥与已安装的副本不匹配。")
    }
    return key
}

let arguments = CommandLine.arguments.dropFirst()
switch arguments.first {
case "create-key":
    let key = storedKey() ?? createKey()
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public-key":
    print(existingKey().publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard arguments.count == 2, let path = arguments.last else { fail("用法：sign <文件>") }
    let key = existingKey()
    guard let data = FileManager.default.contents(atPath: path) else { fail("无法读取 \(path)") }
    let signature = try key.signature(for: data)
    guard key.publicKey.isValidSignature(signature, for: data) else { fail("新签名未通过验证") }
    print(signature.base64EncodedString())
default:
    fail("用法：update-signing.swift create-key | public-key | sign <文件>")
}
