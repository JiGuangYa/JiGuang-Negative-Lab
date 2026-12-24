#if os(Windows)
import CJNLWindowsUpdate
import Foundation
import JNLStudio

package struct WindowsUpdateInstaller: Sendable {
    let verifier: WindowsUpdateVerifier

    package init(verifier: WindowsUpdateVerifier = WindowsUpdateVerifier()) { self.verifier = verifier }

    private func version(_ url: URL) throws -> (String, Int) {
        var parts = [UInt16](repeating: 0, count: 4)
        try WindowsServiceError.check(url.path.withCString(encodedAs: UTF16.self) { jnl_file_version($0, &parts) })
        return (parts.prefix(3).map(String.init).joined(separator: "."), Int(parts[3]))
    }

    package func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate {
        let manifest = archive.manifest
        guard manifest.build > currentBuild, try version(archive.url) == (manifest.version, manifest.build) else {
            throw StudioUpdateError.invalidArchive
        }
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let exe = directory.appendingPathComponent("Setup-\(UUID().uuidString).exe")
        try fm.moveItem(at: archive.url, to: exe)
        return StagedUpdate(manifest: manifest, bundleURL: exe)
    }

    package func readiness(_ update: StagedUpdate, installed: URL) -> UpdateReadiness {
        guard let (_, build) = try? version(installed) else { return .damaged }
        if build >= update.manifest.build { return .superseded }
        guard (try? version(update.bundleURL).1) == update.manifest.build else { return .damaged }
        return .installable
    }

    package func run(_ update: StagedUpdate, restart: Bool) throws {
        // The staged installer may have been replaced since download. Hold a
        // deny-write, deny-delete handle through the last check and launch.
        try update.bundleURL.path.withCString(encodedAs: UTF16.self) { path in
            guard let lock = jnl_lock_installer(path) else { throw StudioUpdateError.invalidArchive }
            defer { jnl_unlock_installer(lock) }
            let data = try Data(contentsOf: update.bundleURL, options: .mappedIfSafe)
            let m = update.manifest
            try WindowsUpdateTransport.checkDigest(data, m)
            guard verifier.verify(signature: m.signature, data: data),
                  try version(update.bundleURL) == (m.version, m.build) else { throw StudioUpdateError.invalidSignature }
            try WindowsServiceError.check(jnl_install(path, restart ? 1 : 0))
        }
    }
}

@MainActor
package final class WindowsUpdateHost: StudioUpdateHost {
    package enum Notice {
        case failure(Error), current(String), portable, busy(StagedUpdate)
    }

    private let app: URL
    private let transport: WindowsUpdateTransport
    private let installer: WindowsUpdateInstaller
    private let notice: (Notice) -> Void
    private let confirm: (StagedUpdate) -> Bool
    private let quit: (Bool) throws -> Void
    private var pending: WindowsFeed?
    private var launched = false
    private var quitting = false
    package let needsPassword = false
    package var canUpdate: Bool {
        FileManager.default.fileExists(atPath: app.deletingLastPathComponent().appendingPathComponent("unins000.exe").path)
    }

    /// quit receives true only if an already superseding app should be
    /// launched by the host. Inno owns normal post-upgrade relaunch.
    package init(
        app: URL, transport: WindowsUpdateTransport, verifier: WindowsUpdateVerifier,
        notice: @escaping (Notice) -> Void, confirm: @escaping (StagedUpdate) -> Bool,
        quit: @escaping (Bool) throws -> Void
    ) {
        self.app = app
        self.transport = transport
        self.installer = WindowsUpdateInstaller(verifier: verifier)
        self.notice = notice
        self.confirm = confirm
        self.quit = quit
    }

    package func clearSwap() { pending = nil; launched = false }
    package func fetch(_ url: URL, timeout: TimeInterval) async throws -> (Data, Int) {
        let feed = try await transport.feed(at: url, timeout: timeout)
        pending = feed
        return (try JSONEncoder().encode(feed.manifest), 200)
    }
    package func download(_ url: URL, length: Int64, timeout: TimeInterval,
                          progress: @escaping @Sendable (Int64) -> Void) async throws -> (URL, Int) {
        guard let feed = pending, url == feed.cacheURL else { throw StudioUpdateError.invalidManifest }
        return (try await transport.download(feed, timeout: timeout, progress: progress), 200)
    }
    nonisolated package func stage(_ archive: VerifiedUpdateArchive, into directory: URL, currentBuild: Int) throws -> StagedUpdate {
        try installer.stage(archive, into: directory, currentBuild: currentBuild)
    }
    package func readiness(of update: StagedUpdate) -> UpdateReadiness {
        installer.readiness(update, installed: app)
    }
    package func install(_ update: StagedUpdate, elevated: Bool) throws {
        guard !elevated, canUpdate else { throw StudioUpdateError.invalidArchive }
        try installer.run(update, restart: !quitting)
        launched = true
    }
    package func installOnQuit(_ controller: UpdateController) {
        quitting = true
        defer { quitting = false }
        controller.installReadyUpdateOnQuit()
    }
    package func relaunch() throws { try quit(!launched) }
    package func showFailure(_ error: Error) { notice(.failure(error)) }
    package func showUpToDate(version: String) { notice(.current(version)) }
    package func showMoveToApplications() { notice(.portable) }
    package func showReadyWhileBusy(_ update: StagedUpdate) { notice(.busy(update)) }
    package func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool { confirm(update) }
}
#endif
