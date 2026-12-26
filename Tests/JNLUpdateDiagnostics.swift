@testable import JNLStudio
import CryptoKit
import Foundation
import Synchronization

/// Headless checks for automatic updates: the update.json model, Ed25519
/// signatures, staging (length, signature, single app, bundle ID, build,
/// code signature, Team ID), the atomic swap, where an app can update from,
/// and that every localization has every update string. Works in a temporary
/// folder with throwaway apps built from /usr/bin/true; never touches the
/// installed app or the network.
private enum UpdateDiagnosticFailure: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): message
        }
    }
}

@main
struct JNLUpdateDiagnostics {
    private static let bundleIdentifier = "com.jiguang.negative-lab"
    private static let feed = URL(string: "https://apps.jiguang.fun/updates/negative-lab/update.json")!
    private static let key = Curve25519.Signing.PrivateKey()
    private static var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else {
            throw UpdateDiagnosticFailure.failed("用法：jnl-update-diagnostics <项目目录>")
        }
        let projectDirectory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jnl-update-diagnostics-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try checkManifest()
        print("✓ update.json 解码、archive 只能是同目录的 .zip 纯文件名")
        try checkMinimumSystemVersion()
        print("✓ 最低系统版本判断")
        try checkSignatures()
        print("✓ Ed25519 签名：正确、内容被改、别的密钥、非 Base64")
        try checkStaging(root: root)
        print("✓ staging：正常、篡改、长度不符、别的密钥、旧/相同 build、build 与 manifest 不符、bundle ID 不同、无签名、多个 app、Team ID")
        try checkInstall(root: root)
        print("✓ renamex_np 原子替换，旧包与临时名不留痕迹")
        try await checkDownload(root: root)
        print("✓ 下载：断线与退出后接着下载、服务器不支持续传时重来、拒绝超长与错位的内容")
        try checkUpdateLocations(root: root)
        print("✓ Translocation、磁盘映像与系统卷、需要管理员密码的判断")
        try checkLocalizations(projectDirectory: projectDirectory)
        print("✓ 中英文更新文案齐全，格式参数一致")
        print("✓ JNL Update Diagnostics 全部通过")
    }

    // MARK: - Manifest

    private static func checkManifest() throws {
        let json = """
        {"version":"0.19.0","build":95,"minimumSystemVersion":"27.0",
         "archive":"JiGuang-Negative-Lab-0.19.0-95.zip","length":123,"signature":"c2ln","notes":"自动更新"}
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        try require(manifest.version == "0.19.0" && manifest.build == 95 && manifest.length == 123, "manifest 字段解码错误")
        try require(manifest.notes == "自动更新", "notes 解码错误")
        try require(
            manifest.archiveURL(relativeTo: feed)?.absoluteString
                == "https://apps.jiguang.fun/updates/negative-lab/JiGuang-Negative-Lab-0.19.0-95.zip",
            "archive 应解析到 update.json 同目录"
        )

        let withoutNotes = """
        {"version":"0.19.0","build":95,"minimumSystemVersion":"27.0","archive":"a.zip","length":1,"signature":""}
        """
        try require(
            try JSONDecoder().decode(UpdateManifest.self, from: Data(withoutNotes.utf8)).notes == nil,
            "没有 notes 的 manifest 应能解码"
        )
        let missingBuild = #"{"version":"0.19.0","minimumSystemVersion":"27.0","archive":"a.zip","length":1,"signature":""}"#
        try require(
            (try? JSONDecoder().decode(UpdateManifest.self, from: Data(missingBuild.utf8))) == nil,
            "缺少 build 的 manifest 不应解码"
        )

        for archive in ["../other.zip", "sub/JNL.zip", "/var/www/JNL.zip", ".hidden.zip", ".zip", "JNL.dmg", ""] {
            try require(sampleManifest(archive: archive).archiveURL(relativeTo: feed) == nil, "应拒绝 archive \"\(archive)\"")
        }
    }

    private static func checkMinimumSystemVersion() throws {
        let current = ProcessInfo.processInfo.operatingSystemVersion
        for version in ["\(current.majorVersion)", "\(current.majorVersion).0", "\(current.majorVersion).0.0", "10.15"] {
            try require(sampleManifest(minimumSystemVersion: version).runsOnThisSystem, "\(version) 应满足当前系统")
        }
        for version in ["\(current.majorVersion + 1).0", "99", "next", "", "27..0", "27.0.0.1", "-1"] {
            try require(!sampleManifest(minimumSystemVersion: version).runsOnThisSystem, "\"\(version)\" 不应满足当前系统")
        }
    }

    // MARK: - Signatures

    private static func checkSignatures() throws {
        let data = Data("archive".utf8)
        let signature = try key.signature(for: data).base64EncodedString()
        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

        try require(UpdateInstaller.isValidSignature(signature, of: data, publicKey: publicKey), "正确的签名应通过")
        try require(!UpdateInstaller.isValidSignature(signature, of: Data("archivE".utf8), publicKey: publicKey), "内容被改后应拒绝")
        try require(!UpdateInstaller.isValidSignature(signature, of: data, publicKey: otherKey), "别的密钥应拒绝")
        try require(!UpdateInstaller.isValidSignature("not base64", of: data, publicKey: publicKey), "非 Base64 签名应拒绝")
        try require(!UpdateInstaller.isValidSignature(signature, of: data, publicKey: "short"), "无效公钥应拒绝")
    }

    // MARK: - Staging

    private static func checkStaging(root: URL) throws {
        let (archive, manifest) = try makeUpdate(root: root, build: 45)
        let update = try stage(archive, manifest, root: root, currentBuild: 44)
        try require(update.manifest == manifest, "staging 应保留 manifest")
        try require(update.bundleURL.lastPathComponent == "JiGuang Negative Lab.app", "staging 应找到 app")
        try require(UpdateInstaller.infoDictionary(of: update.bundleURL)?["CFBundleVersion"] as? String == "45", "staging 的 build 错误")

        let (tampered, tamperedManifest) = try makeUpdate(root: root, build: 45)
        var data = try Data(contentsOf: tampered)
        data[data.count / 2] ^= 0xFF
        try data.write(to: tampered)
        try requireRejection(.invalidSignature, "被篡改的更新包") {
            try stage(tampered, tamperedManifest, root: root, currentBuild: 44)
        }

        let (truncated, truncatedManifest) = try makeUpdate(root: root, build: 45)
        try Data(try Data(contentsOf: truncated).dropLast()).write(to: truncated)
        try requireRejection(.invalidArchive, "长度不符的更新包") {
            try stage(truncated, truncatedManifest, root: root, currentBuild: 44)
        }

        let (foreign, foreignManifest) = try makeUpdate(root: root, build: 45)
        try requireRejection(.invalidSignature, "别的密钥签名的更新包") {
            try UpdateInstaller.stage(
                archive: foreign,
                manifest: foreignManifest,
                publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
                into: root.appendingPathComponent("staged"),
                bundleIdentifier: bundleIdentifier,
                currentBuild: 44,
                teamIdentifier: nil
            )
        }

        // Every case below unpacks into the same folder as the accepted build
        // above, so none of them may pass on that app's cached Info.plist.
        // A genuine old build must not be offered as new, even under a
        // manifest that claims it is.
        let (old, oldManifest) = try makeUpdate(root: root, build: 40)
        try requireRejection(.invalidArchive, "比当前旧的 build") { try stage(old, oldManifest, root: root, currentBuild: 44) }
        let (same, sameManifest) = try makeUpdate(root: root, build: 44)
        try requireRejection(.invalidArchive, "与当前相同的 build") { try stage(same, sameManifest, root: root, currentBuild: 44) }
        let (mislabeled, mislabeledManifest) = try makeUpdate(root: root, build: 45, manifestBuild: 46)
        try requireRejection(.invalidArchive, "build 与 manifest 不符") {
            try stage(mislabeled, mislabeledManifest, root: root, currentBuild: 44)
        }
        let (other, otherManifest) = try makeUpdate(root: root, build: 45, bundleIdentifier: "com.example.Other")
        try requireRejection(.invalidArchive, "bundle ID 不同") { try stage(other, otherManifest, root: root, currentBuild: 44) }
        let (unsigned, unsignedManifest) = try makeUpdate(root: root, build: 45, codesign: false)
        try requireRejection(.invalidArchive, "没有代码签名") { try stage(unsigned, unsignedManifest, root: root, currentBuild: 44) }
        let (twoApps, twoAppsManifest) = try makeUpdate(root: root, build: 45, extraApp: true)
        try requireRejection(.invalidArchive, "包含两个 app") { try stage(twoApps, twoAppsManifest, root: root, currentBuild: 44) }

        // A Developer ID copy only takes builds from its own team; these
        // ad-hoc apps have none.
        let (adHoc, adHocManifest) = try makeUpdate(root: root, build: 45)
        try requireRejection(.invalidArchive, "Team ID 不符") {
            try UpdateInstaller.stage(
                archive: adHoc,
                manifest: adHocManifest,
                publicKey: publicKey,
                into: root.appendingPathComponent("staged"),
                bundleIdentifier: bundleIdentifier,
                currentBuild: 44,
                teamIdentifier: "ABCDE12345"
            )
        }
        try require(UpdateInstaller.teamIdentifier(of: update.bundleURL) == nil, "ad-hoc 签名不应有 Team ID")
    }

    // MARK: - Installing

    private static func checkInstall(root: URL) throws {
        let (archive, manifest) = try makeUpdate(root: root, build: 45)
        let update = try stage(archive, manifest, root: root, currentBuild: 44)
        let installed = root.appendingPathComponent("Applications/JiGuang Negative Lab.app")
        try makeApp(at: installed, build: 44)
        let oldOnly = installed.appendingPathComponent("Contents/Resources/old-only.txt")
        try FileManager.default.createDirectory(at: oldOnly.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("old".utf8).write(to: oldOnly)

        // Checked again right before the swap.
        try require(
            UpdateInstaller.isStillInstallable(update, bundleIdentifier: bundleIdentifier, teamIdentifier: nil),
            "完好的暂存更新应可安装"
        )
        try require(!UpdateInstaller.isSuperseded(update, byAppAt: installed), "build 44 的安装不应挡住 build 45")

        // A staged bundle that lost a file in the caches folder is refused.
        let purgedRoot = root.appendingPathComponent("purged", isDirectory: true)
        try FileManager.default.createDirectory(at: purgedRoot, withIntermediateDirectories: true)
        let (purgedArchive, purgedManifest) = try makeUpdate(root: purgedRoot, build: 46)
        let purged = try stage(purgedArchive, purgedManifest, root: purgedRoot, currentBuild: 44)
        let executables = try FileManager.default.contentsOfDirectory(
            at: purged.bundleURL.appendingPathComponent("Contents/MacOS"),
            includingPropertiesForKeys: nil
        )
        try require(!executables.isEmpty, "诊断用的更新包应含可执行文件")
        try FileManager.default.removeItem(at: executables[0])
        try require(
            !UpdateInstaller.isStillInstallable(purged, bundleIdentifier: bundleIdentifier, teamIdentifier: nil),
            "暂存后丢失文件的更新不应被安装"
        )
        try require(
            !UpdateInstaller.isStillInstallable(update, bundleIdentifier: "com.example.Other", teamIdentifier: nil),
            "bundle ID 不符的暂存更新不应被安装"
        )

        // An app replaced by a newer build while this copy ran is not downgraded.
        let newer = root.appendingPathComponent("Newer/JiGuang Negative Lab.app")
        try makeApp(at: newer, build: 47)
        try require(UpdateInstaller.isSuperseded(update, byAppAt: newer), "磁盘上已有更新的 build 时不应降级")
        let same = root.appendingPathComponent("Same/JiGuang Negative Lab.app")
        try makeApp(at: same, build: 45)
        try require(UpdateInstaller.isSuperseded(update, byAppAt: same), "磁盘上已是同一 build 时无需再装")

        try UpdateInstaller.install(update, replacing: installed)

        try require(UpdateInstaller.infoDictionary(of: installed)?["CFBundleVersion"] as? String == "45", "替换后应为新 build")
        try require(!FileManager.default.fileExists(atPath: oldOnly.path), "旧包的文件不应留在新包里")
        try require(!FileManager.default.fileExists(atPath: UpdateInstaller.swapURL(for: installed).path), "临时名应被删除")
        try require(!FileManager.default.fileExists(atPath: update.bundleURL.path), "staging 里的新包应已移走")
        try require(
            UpdateInstaller.swapURL(for: installed).lastPathComponent == ".JiGuang Negative Lab.app.update",
            "临时名应为隐藏的 .<App>.app.update"
        )
        try run("/usr/bin/codesign", "--verify", "--deep", "--strict", installed.path)
    }

    private static func checkUpdateLocations(root: URL) throws {
        let local = root.appendingPathComponent("Applications/JiGuang Negative Lab.app")
        try require(UpdateInstaller.canUpdate(local), "可写位置的 app 应能更新")
        try require(UpdateInstaller.canReplaceWithoutAuthorization(local), "当前用户的 app 不应需要密码")

        let translocated = URL(fileURLWithPath: "/private/var/folders/xy/abc/T/AppTranslocation/1234/d/JiGuang Negative Lab.app")
        try require(!UpdateInstaller.canUpdate(translocated), "被 Gatekeeper 转移的 app 不应更新")

        // An app opened straight from a disk image.
        let source = root.appendingPathComponent("dmg-source", isDirectory: true)
        try makeApp(at: source.appendingPathComponent("JiGuang Negative Lab.app"), build: 44)
        let image = root.appendingPathComponent("JNL.dmg")
        let mountPoint = root.appendingPathComponent("mounted", isDirectory: true)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        try run("/usr/bin/hdiutil", "create", "-quiet", "-srcfolder", source.path, "-format", "UDZO", "-volname", "JNL", image.path)
        try run("/usr/bin/hdiutil", "attach", "-quiet", "-nobrowse", "-readonly", "-mountpoint", mountPoint.path, image.path)
        defer { try? run("/usr/bin/hdiutil", "detach", "-quiet", "-force", mountPoint.path) }
        try require(
            !UpdateInstaller.canUpdate(mountPoint.appendingPathComponent("JiGuang Negative Lab.app")),
            "磁盘映像里的 app 不应更新"
        )

        // /System/Applications sits on the sealed system volume and belongs
        // to root.
        let system = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        if FileManager.default.fileExists(atPath: system.path) {
            try require(!UpdateInstaller.canUpdate(system), "系统卷上的 app 不应更新")
            try require(!UpdateInstaller.canReplaceWithoutAuthorization(system), "root 的 app 应需要管理员密码")
        }
    }

    // MARK: - Download

    /// Serves one package from memory. No request leaves the process.
    private final class Server: URLProtocol, @unchecked Sendable {
        struct Plan: Sendable {
            var status = 206
            /// Bytes sent before the connection breaks; nil sends everything.
            var breaksAfter: Int?
            var shift = 0
            var extra = 0
        }
        nonisolated(unsafe) static var plan = Plan()
        nonisolated(unsafe) static var ranges: [String?] = []
        static let package = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            let plan = Self.plan
            let range = request.value(forHTTPHeaderField: "Range")
            Self.ranges.append(range)
            let asked = range.flatMap { Int($0.dropFirst(6).dropLast()) } ?? 0
            let offset = plan.status == 206 ? asked : 0
            let status = plan.status == 206 && range == nil ? 200 : plan.status
            let headers = status == 206
                ? ["Content-Range": "bytes \(offset + plan.shift)-\(Self.package.count - 1)/\(Self.package.count)"] : [:]
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            let rest = Self.package.dropFirst(offset) + Data(count: plan.extra)
            client?.urlProtocol(self, didLoad: Data(rest.prefix(plan.breaksAfter ?? rest.count)))
            if plan.breaksAfter == nil { client?.urlProtocolDidFinishLoading(self) }
            else {
                // A line goes quiet before it is given up. URLSession drops
                // what nobody has read by then.
                Thread.sleep(forTimeInterval: 0.05)
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        }
    }

    private static func checkDownload(root: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Server.self]
        let folder = root.appendingPathComponent("partial", isDirectory: true)
        // A new value each time, the way a relaunched app has one.
        func attempt(_ plan: Server.Plan, _ name: String = "new.zip") async throws -> (Result<Data, any Error>, [String?], [Int64]) {
            Server.plan = plan
            Server.ranges = []
            let seen = Mutex<[Int64]>([])
            var result: Result<Data, any Error>
            do {
                let file = try await UpdateDownload(folder: folder, session: URLSession(configuration: configuration))
                    .fetch(URL(string: "https://updates.invalid/\(name)")!, length: Int64(Server.package.count),
                           timeout: 5) { bytes in seen.withLock { $0.append(bytes) } }
                result = .success(try Data(contentsOf: file))
                try FileManager.default.removeItem(at: file)
            } catch { result = .failure(error) }
            return (result, Server.ranges, seen.withLock { $0 })
        }
        func files() throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path) }
        func code(_ result: Result<Data, any Error>) -> URLError.Code? {
            if case .failure(let error as URLError) = result { error.code } else { nil }
        }

        _ = try await attempt(.init(breaksAfter: 10), "old.zip")
        try require(try files() == ["old.zip.part"], "断开的下载应留下 .part")
        var (result, ranges, seen) = try await attempt(.init(breaksAfter: 40_000))
        try require(code(result) == .networkConnectionLost && ranges == [nil], "第一次请求不应带 Range")
        try require(seen.first == 0 && seen.last == 40_000, "断线前收到的内容应全部计入")
        try require(try files() == ["new.zip.part"], "旧版本的 .part 应清除")
        (result, ranges, seen) = try await attempt(.init(status: 503))
        try require(code(result) == .badServerResponse && seen.isEmpty, "503 应报告失败")
        (result, ranges, seen) = try await attempt(.init(breaksAfter: 7_000))
        try require(ranges == ["bytes=40000-"] && seen.last == 47_000, "拒绝之后仍应从断开处继续")
        (result, ranges, seen) = try await attempt(.init())
        try require(try result.get() == Server.package && ranges == ["bytes=47000-"], "续传的文件应与原包一致")
        try require(try files().isEmpty, "完成后不应留下文件")

        _ = try await attempt(.init(breaksAfter: 40_000))
        (result, ranges, seen) = try await attempt(.init(status: 200))
        try require(try result.get() == Server.package && seen.first == 0, "服务器不支持续传时应从头下载")
        _ = try await attempt(.init(breaksAfter: 40_000))
        (result, ranges, seen) = try await attempt(.init(shift: 1))
        try require(code(result) == .badServerResponse, "错位的续传内容应拒绝")
        (result, ranges, seen) = try await attempt(.init(extra: 1))
        try require(ranges == [nil], "错位之后应从头下载")
        guard case .failure(StudioUpdateError.invalidArchive) = result else {
            throw UpdateDiagnosticFailure.failed("超过清单长度的内容应拒绝")
        }
        (result, ranges, seen) = try await attempt(.init())
        try require(ranges == [nil], "超长的内容不应保留")
    }

    // MARK: - Localization

    private static func checkLocalizations(projectDirectory: URL) throws {
        let expected = Set(LocalizationKey.allCases.map(\.rawValue))
        var tables: [String: [String: String]] = [:]
        var catalogueKeys: Set<String>?
        let controls = Set(AdjustmentControlSpec.ID.allCases.map { "inspector." + $0.rawValue })
            .union(["inspector.localExposureLegacy"])
        for language in ["zh-Hans", "en"] {
            let url = projectDirectory.appendingPathComponent("Support/Localization/\(language).lproj/Localizable.strings")
            guard let table = NSDictionary(contentsOf: url) as? [String: String] else {
                throw UpdateDiagnosticFailure.failed("无法读取 \(url.path)")
            }
            let updateKeys = Set(table.keys.filter { $0.hasPrefix("update.") })
            try require(updateKeys == expected, "\(language) 的键与 LocalizationKey 不一致")
            tables[language] = table
            let keys = Set(table.keys).subtracting(updateKeys)
            // `inspector.info.` holds the texts of the Info panel, not sliders.
            try require(controls == keys.filter { $0.hasPrefix("inspector.") && !$0.hasPrefix("inspector.info.") }, "\(language) 的检查器控件键不完整")
            try require(table.values.allSatisfy { !$0.isEmpty }, "\(language) 的控件或命令名称为空")
            if let catalogueKeys {
                try require(catalogueKeys == keys, "\(language) 的控件和命令翻译键不一致")
            }
            catalogueKeys = keys
        }
        for key in expected {
            let counts = tables.values.map { $0[key, default: ""].components(separatedBy: "%@").count }
            try require(Set(counts).count == 1, "\(key) 在各语言中的 %@ 数量不同")
        }
    }

    // MARK: - Helpers

    private static func stage(_ archive: URL, _ manifest: UpdateManifest, root: URL, currentBuild: Int) throws -> StagedUpdate {
        try UpdateInstaller.stage(
            archive: archive,
            manifest: manifest,
            publicKey: publicKey,
            into: root.appendingPathComponent("staged"),
            bundleIdentifier: bundleIdentifier,
            currentBuild: currentBuild,
            teamIdentifier: nil
        )
    }

    private static func makeUpdate(
        root: URL,
        build: Int,
        manifestBuild: Int? = nil,
        bundleIdentifier: String = JNLUpdateDiagnostics.bundleIdentifier,
        codesign: Bool = true,
        extraApp: Bool = false
    ) throws -> (URL, UpdateManifest) {
        let folder = root.appendingPathComponent("build-\(UUID().uuidString)", isDirectory: true)
        try makeApp(
            at: folder.appendingPathComponent("JiGuang Negative Lab.app"),
            bundleIdentifier: bundleIdentifier,
            build: build,
            codesign: codesign
        )
        if extraApp {
            try makeApp(at: folder.appendingPathComponent("Other.app"), build: build)
        }
        let archive = root.appendingPathComponent("JiGuang-Negative-Lab-\(UUID().uuidString).zip")
        if extraApp {
            try run("/usr/bin/ditto", "-c", "-k", folder.path, archive.path)
        } else {
            try run("/usr/bin/ditto", "-c", "-k", "--keepParent", folder.appendingPathComponent("JiGuang Negative Lab.app").path, archive.path)
        }

        let data = try Data(contentsOf: archive)
        return (archive, UpdateManifest(
            version: "0.\(build).0",
            build: manifestBuild ?? build,
            minimumSystemVersion: "27.0",
            archive: archive.lastPathComponent,
            length: Int64(data.count),
            signature: try key.signature(for: data).base64EncodedString()
        ))
    }

    private static func makeApp(
        at url: URL,
        bundleIdentifier: String = JNLUpdateDiagnostics.bundleIdentifier,
        build: Int,
        codesign: Bool = true
    ) throws {
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let executable = macOS.appendingPathComponent("JiGuangNegativeLab")
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: executable.path)
        let info: [String: Any] = [
            "CFBundleExecutable": "JiGuangNegativeLab",
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "0.\(build).0",
            "CFBundleVersion": String(build)
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: url.appendingPathComponent("Contents/Info.plist"))
        if codesign {
            try run("/usr/bin/codesign", "--force", "--sign", "-", url.path)
        } else {
            try run("/usr/bin/codesign", "--remove-signature", executable.path)
        }
    }

    private static func sampleManifest(archive: String = "JNL.zip", minimumSystemVersion: String = "27.0") -> UpdateManifest {
        UpdateManifest(
            version: "0.19.0",
            build: 95,
            minimumSystemVersion: minimumSystemVersion,
            archive: archive,
            length: 1,
            signature: ""
        )
    }

    private static func requireRejection(
        _ expected: UpdateInstaller.UpdateError,
        _ label: String,
        _ body: () throws -> StagedUpdate
    ) throws {
        do {
            _ = try body()
        } catch let error as UpdateInstaller.UpdateError {
            switch (error, expected) {
            case (.invalidSignature, .invalidSignature), (.invalidArchive, .invalidArchive):
                return
            default:
                throw UpdateDiagnosticFailure.failed("\(label)：错误类型不符（\(error)）")
            }
        }
        throw UpdateDiagnosticFailure.failed("\(label) 应被拒绝")
    }

    private static func run(_ executable: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try require(process.terminationStatus == 0, "\(executable) \(arguments.joined(separator: " ")) 失败")
    }

    private static func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        guard try condition() else { throw UpdateDiagnosticFailure.failed(message) }
    }
}
