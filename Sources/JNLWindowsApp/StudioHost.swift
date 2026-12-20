import CJNLWindowsShell
import Dispatch
import Foundation
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsBridge
import Synchronization

/// Swift's main executor services Studio tasks independently of the COM
/// message loop. Only the STA drains this mailbox. No pointers cross HWND
/// message boundaries and no WebView2 callback waits on Swift's main actor.
final class WindowMailbox: Sendable {
    typealias Work = @Sendable (WindowsHost) throws -> Void
    private let queue = Mutex<[Work]>([])

    func submit(_ action: @escaping Work) {
        queue.withLock { $0.append(action) }
        jnl_wake()
    }

    func drain(_ host: WindowsHost) throws {
        let work = queue.withLock { actions in
            let pending = actions
            actions.removeAll()
            return pending
        }
        for action in work { try action(host) }
    }

    func onWindow<T: Sendable>(_ operation: @escaping @Sendable (WindowsHost) throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Result<T, Error>?>(nil)
        submit { window in
            let output = Result { try operation(window) }
            result.withLock { $0 = output }
            done.signal()
        }
        done.wait()
        return try result.withLock { try $0!.get() }
    }
}

@MainActor
final class WindowsStudio {
    private var bridge: StudioBridge?
    nonisolated let window = WindowMailbox()
    nonisolated init() {}

    func disconnect() { bridge?.disconnect() }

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
            bridge = StudioBridge(platform: platform, version: version, runtime: runtime, sharedBuffers: shared,
                makeEngine: { PortableEngine(decoder: WindowsScanDecoder(), encoder: CompositeEncoder(jpeg: compressJPEG)) },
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
        }
        await bridge?.receive(input)
    }
}
