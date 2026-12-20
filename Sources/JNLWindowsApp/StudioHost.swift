import CJNLWindowsShell
import Dispatch
import Foundation
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsBridge
import JNLWindowsCodecs
import JNLWindowsUpdate

@MainActor
final class WindowsStudio {
    private var bridge: StudioBridge?
    private var updates: (host: WindowsUpdateHost, controller: UpdateController)?
    nonisolated let window = WindowMailbox<WindowsHost> { jnl_wake() }
    nonisolated init() {}

    func disconnect() { bridge?.disconnect() }

    func flush(terminating: Bool) -> Bool {
        guard let bridge else { return true }
        if terminating { bridge.disconnect() }
        AppDefaults.store.synchronize()
        return bridge.store.flushPendingSave()
    }

    /// Signed installer updates, only for an Inno installation outside tests.
    /// The web UI confirms restarts and shows results, so the native notice
    /// and confirmation callbacks never present anything.
    private func makeUpdates(version: String, root: URL, env: [String: String])
        -> (host: WindowsUpdateHost, controller: UpdateController)? {
        guard env["JNL_E2E"] == nil, env["JNL_DEFAULTS_SUITE"] == nil,
              let executable = Bundle.main.executableURL else { return nil }
        let parts = version.split(separator: ".")
        let build = parts.count == 4 ? Int(parts[3]) : nil
        let directory = root.appendingPathComponent("Updates", isDirectory: true)
        let verifier = WindowsUpdateVerifier()
        let transport = WindowsUpdateTransport(cache: directory.appendingPathComponent("Partial", isDirectory: true)) { _, _ in }
        let window = window
        let host = WindowsUpdateHost(app: executable, transport: transport, verifier: verifier,
            notice: { notice in FileHandle.standardError.write(Data("update notice: \(notice)\n".utf8)) },
            confirm: { _ in false },
            quit: { relaunch in
                // Inno waits for this process and relaunches after an upgrade.
                // Only an already superseding installation is reopened here.
                if relaunch { _ = try Process.run(executable, arguments: []) }
                window.submit { _ in try check(jnl_window(3), "Quit to update") }
            })
        guard host.canUpdate else { return nil }
        let controller = UpdateController(host: host, verifier: verifier, feedURL: WindowsUpdateVerifier.feedURL,
            updatesDirectory: directory.appendingPathComponent("Staged", isDirectory: true),
            currentVersion: parts.prefix(3).joined(separator: "."), currentBuild: build)
        return (host, controller)
    }

    func receive(_ input: Data, version: String, runtime: String, shared: Bool, root: String) async {
        if bridge == nil {
            let window = window
            let env = ProcessInfo.processInfo.environment
            let directory = URL(fileURLWithPath: root, isDirectory: true)
            let platform = WebPlatform(environment: env, root: directory, defaults: AppDefaults.store, choose: { panel in
                let kind: String
                var name = ""
                switch panel {
                case .importPhotos: kind = "import"
                case .flatField: kind = "flat"
                case .importPresets: kind = "preset"
                case .exportPreset(let filename): kind = "savePreset"; name = filename
                case .importLooks: kind = "cube"
                case .exportFolder, .relink: kind = "folder"
                }
                return try window.onWindow { [name] host in
                    try host.pickPaths(kind: kind, name: name).map { URL(fileURLWithPath: $0) }
                }
            }, reveal: { url in window.submit { _ in _ = try hostCall("host.reveal", ["url": url.absoluteString]) } },
            open: { url in window.submit { _ in _ = try hostCall("host.openURL", ["url": url.absoluteString]) } },
            badge: { label in
                window.submit { _ in _ = try hostCall("host.badge", ["count": Int(label ?? "") ?? 0]) }
            }, attention: { window.submit { _ in jnl_attention() } })
            if updates == nil { updates = makeUpdates(version: version, root: directory, env: env) }
            let updateHost = updates?.host
            bridge = StudioBridge(platform: platform, version: version, runtime: runtime, sharedBuffers: shared,
                updater: updates?.controller,
                installOnQuit: { controller in
                    if let updateHost { updateHost.installOnQuit(controller) } else { controller.installReadyUpdateOnQuit() }
                },
                makeEngine: { PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: version)) },
                post: { data in
                    window.submit { _ in try check(jnl_post(String(decoding: data, as: UTF8.self).wide), "Studio message") }
                }, pixels: { request, raster in
                    try window.onWindow { host in
                        let frame = try PixelFrame(data: raster.data, width: raster.width, height: raster.height,
                            rowBytes: raster.rowBytes, format: "rgba8", colorSpace: "display-p3",
                            purpose: request.purpose, revision: request.revision)
                        try host.send(frame)
                    }
                })
            updates?.controller.start()
        }
        await bridge?.receive(input)
    }
}
