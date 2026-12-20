import JNLStudio
import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

enum UpdateConfiguration {
    static let feedURL = URL(string: "https://apps.jiguang.fun/updates/negative-lab/update.json")!
    /// Public half of the key kept by scripts/update-signing.swift;
    /// publish-update.sh refuses to publish when they differ.
    static let publicKey = "XxKfJyK8rnKVd7RqGaKFTLkd3HMSvM3pEGlcVM//Q1k="
    static let checkInterval: Duration = .seconds(4 * 60 * 60)
}

/// A verified copy of the next build, unpacked and waiting to be swapped in.
struct StagedUpdate: Sendable, Equatable {
    let manifest: UpdateManifest
    let bundleURL: URL
}

enum UpdateInstaller {
    enum UpdateError: LocalizedError {
        case invalidManifest
        case invalidSignature
        case invalidArchive
        case installFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidManifest: L10n.string(.updateInvalidManifest)
            case .invalidSignature: L10n.string(.updateInvalidSignature)
            case .invalidArchive: L10n.string(.updateInvalidArchive)
            case .installFailed(let message): L10n.string(.updateInstallFailed, message)
            }
        }
    }

    static func isValidSignature(_ signature: String, of data: Data, publicKey: String) -> Bool {
        guard let signatureData = Data(base64Encoded: signature),
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return false
        }
        return key.isValidSignature(signatureData, for: data)
    }

    /// Unpacks `archive` into `directory` once its length and signature check
    /// out, and accepts the app inside only if it is a correctly signed, newer
    /// build of this app. A Developer ID build also has to come from the same
    /// team (`teamIdentifier`); ad-hoc builds pass nil.
    static func stage(
        archive: URL,
        manifest: UpdateManifest,
        publicKey: String = UpdateConfiguration.publicKey,
        into directory: URL,
        bundleIdentifier: String,
        currentBuild: Int,
        teamIdentifier: String?
    ) throws -> StagedUpdate {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard Int64(data.count) == manifest.length else { throw UpdateError.invalidArchive }
        guard isValidSignature(manifest.signature, of: data, publicKey: publicKey) else {
            throw UpdateError.invalidSignature
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])

        let apps = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let bundleURL = apps.first,
              let info = infoDictionary(of: bundleURL),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              let build = (info["CFBundleVersion"] as? String).flatMap(Int.init),
              build == manifest.build, build > currentBuild,
              hasValidCodeSignature(bundleURL, teamIdentifier: teamIdentifier) else {
            throw UpdateError.invalidArchive
        }
        return StagedUpdate(manifest: manifest, bundleURL: bundleURL)
    }

    /// Checked again right before the swap. The staged bundle has sat in the
    /// caches folder since it was verified, possibly for days, and macOS or
    /// a cleaning tool may purge that folder piecemeal: a bundle that lost
    /// files would replace a working app with one that cannot launch.
    static func isStillInstallable(
        _ update: StagedUpdate,
        bundleIdentifier: String,
        teamIdentifier: String?
    ) -> Bool {
        guard let info = infoDictionary(of: update.bundleURL),
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              (info["CFBundleVersion"] as? String).flatMap(Int.init) == update.manifest.build else {
            return false
        }
        return hasValidCodeSignature(update.bundleURL, teamIdentifier: teamIdentifier)
    }

    /// The app at `appURL` was replaced while this copy ran (a manual
    /// install, a management tool) by a build at least as new as `update`.
    /// Installing the staged one then would be a downgrade.
    static func isSuperseded(_ update: StagedUpdate, byAppAt appURL: URL) -> Bool {
        guard let installed = (infoDictionary(of: appURL)?["CFBundleVersion"] as? String).flatMap(Int.init) else {
            return false
        }
        return installed >= update.manifest.build
    }

    /// Reads Info.plist from disk. `Bundle(url:)` caches by path and would
    /// answer for whichever app was unpacked into the same folder before.
    static func infoDictionary(of bundleURL: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: bundleURL.appendingPathComponent("Contents/Info.plist")) else {
            return nil
        }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// The Team ID of a bundle signed with an Apple-issued certificate, or nil
    /// for ad-hoc signatures such as the current builds.
    static func teamIdentifier(of bundleURL: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            return nil
        }
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
                == errSecSuccess,
              let information = information as? [String: Any] else {
            return nil
        }
        return information[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Whether the app can be replaced without an administrator password.
    /// Copies installed from a .pkg belong to root.
    static func canReplaceWithoutAuthorization(_ appURL: URL) -> Bool {
        access(appURL.deletingLastPathComponent().path, W_OK) == 0 && access(appURL.path, W_OK) == 0
    }

    /// An app run from a disk image or translocated by Gatekeeper can't be
    /// replaced in place.
    static func canUpdate(_ appURL: URL) -> Bool {
        guard !appURL.path.contains("/AppTranslocation/") else { return false }
        // statfs also catches the sealed system volume, which URL resource
        // values report as writable.
        var volume = statfs()
        if statfs(appURL.path, &volume) == 0, volume.f_flags & UInt32(MNT_RDONLY) != 0 {
            return false
        }
        let values = try? appURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly != true
    }

    /// The hidden name the new bundle takes next to the app before the swap,
    /// and the old one after it.
    static func swapURL(for appURL: URL) -> URL {
        appURL.deletingLastPathComponent().appendingPathComponent(".\(appURL.lastPathComponent).update")
    }

    /// Swaps the staged bundle in with one atomic rename, so the app is never
    /// missing or half-written.
    static func install(_ update: StagedUpdate, replacing appURL: URL) throws {
        let fileManager = FileManager.default
        let swapURL = swapURL(for: appURL)
        try? fileManager.removeItem(at: swapURL)
        do {
            try fileManager.moveItem(at: update.bundleURL, to: swapURL)
        } catch {
            throw UpdateError.installFailed(error.localizedDescription)
        }
        guard renamex_np(swapURL.path, appURL.path, UInt32(RENAME_SWAP)) == 0 else {
            let message = String(cString: strerror(errno))
            try? fileManager.removeItem(at: swapURL)
            throw UpdateError.installFailed(message)
        }
        try? fileManager.removeItem(at: swapURL)
    }

    /// Runs the replacement as root after macOS asks for an administrator
    /// password. The new bundle keeps the user as owner, so later updates need
    /// no password. Throws `CancellationError` when the user cancels.
    @MainActor
    static func installWithAdministratorPrivileges(_ update: StagedUpdate, replacing appURL: URL) throws {
        let app = shellQuoted(appURL.path)
        let old = shellQuoted(swapURL(for: appURL).path)
        let new = shellQuoted(update.bundleURL.path)
        let command = "/bin/rm -rf \(old) && /bin/mv \(app) \(old) && "
            + "{ /bin/mv \(new) \(app) || { /bin/mv \(old) \(app); exit 1; }; } && /bin/rm -rf \(old)"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var errorInfo: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?
            .executeAndReturnError(&errorInfo)
        if let errorInfo {
            if errorInfo[NSAppleScript.errorNumber] as? Int == Int(userCanceledErr) {
                throw CancellationError()
            }
            throw UpdateError.installFailed(errorInfo[NSAppleScript.errorMessage] as? String ?? "")
        }
    }

    /// Opens the app again once this process has exited. The caller stops the
    /// helper if quitting is cancelled after all.
    static func relaunch(_ appURL: URL) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
            "sh", String(getpid()), appURL.path
        ]
        try process.run()
        return process
    }

    private static func hasValidCodeSignature(_ bundleURL: URL, teamIdentifier: String?) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            return false
        }
        var requirement: SecRequirement?
        if let teamIdentifier {
            // Team IDs are ten uppercase letters or digits; anything else
            // cannot be spliced into a requirement safely.
            guard teamIdentifier.count == 10,
                  teamIdentifier.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }),
                  SecRequirementCreateWithString(
                      "anchor apple generic and certificate leaf[subject.OU] = \"\(teamIdentifier)\"" as CFString,
                      [],
                      &requirement
                  ) == errSecSuccess else {
                return false
            }
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.invalidArchive }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
