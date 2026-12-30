import CJNLWindowsShare
import CJNLWindowsShell
import Dispatch
import Foundation
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge
import JNLWindowsBridge
import JNLWindowsCodecs
import JNLWindowsImage
import JNLWindowsUpdate

@MainActor
final class WindowsStudio {
    private var bridge: StudioBridge?
    private var updates: (host: WindowsUpdateHost, controller: UpdateController)?
    nonisolated let window = WindowMailbox<WindowsHost> { jnl_wake() }
    nonisolated init() {}

    func disconnect() { bridge?.disconnect() }
    func noticeOpened() { bridge?.noticeOpened() }
    func displaysDidChange() { bridge?.platform.displaysDidChange() }
    func closeSecondDisplay() { bridge?.store.closeSecondDisplay() }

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
        let transport = WindowsUpdateTransport(cache: directory.appendingPathComponent("Partial", isDirectory: true))
        let window = window
        let host = WindowsUpdateHost(app: executable, transport: transport, verifier: verifier,
            notice: { notice in FileHandle.standardError.write(Data("update notice: \(notice)\n".utf8)) },
            confirm: { _ in false },
            quit: { relaunch in
                // Inno waits for this process and relaunches after an upgrade.
                // Only an already superseding installation is reopened here.
                if relaunch { try check(jnl_restart(), "Restart after update") }
                window.submit { _ in try check(jnl_window(3), "Quit to update") }
            })
        guard host.canUpdate else { return nil }
        let controller = UpdateController(host: host, verifier: verifier, feedURL: WindowsUpdateVerifier.feedURL,
            updatesDirectory: directory.appendingPathComponent("Staged", isDirectory: true),
            currentVersion: parts.prefix(3).joined(separator: "."), currentBuild: build)
        return (host, controller)
    }

    /// Absolute paths, each ended by a NUL and the list by another one.
    private nonisolated static func pathList(_ files: [URL]) -> [UInt16] {
        var list: [UInt16] = []
        for file in files { list += file.path.wide }
        return list + [0]
    }

    func receive(_ input: Data, version: String, runtime: String, shared: Bool, root: String) async {
        if bridge == nil {
            let window = window
            let env = ProcessInfo.processInfo.environment
            let directory = URL(fileURLWithPath: root, isDirectory: true)
            let platform = WebPlatform(environment: env, root: directory, defaults: AppDefaults.store, choose: { panel in
                let (kind, name) = panel.webPicker
                return try window.onWindow { host in
                    try host.pickPaths(kind: kind, name: name).map { URL(fileURLWithPath: $0) }
                }
            }, reveal: { url in window.submit { _ in _ = try hostCall("host.reveal", ["url": url.absoluteString]) } },
            open: { url in window.submit { _ in _ = try hostCall("host.openURL", ["url": url.absoluteString]) } },
            badge: { label in
                window.submit { _ in _ = try hostCall("host.badge", ["count": Int(label ?? "") ?? 0]) }
            }, attention: { window.submit { _ in jnl_attention() } })
            platform.videoEncoder = WindowsVideoEncoder()
            platform.memoryIsShort = { jnl_memory_is_short() != 0 }
            platform.isActive = { jnl_in_front() != 0 }
            platform.showNotice = { message in
                let shown: Bool? = try? window.onWindow { _ in
                    var text = ""
                    for part in message.parts {
                        var words: String = try nativeText { jnl_notice_text(part.key.wide, $0) }
                        for value in part.arguments {
                            if let place = words.range(of: "%@") { words.replaceSubrange(place, with: value) }
                        }
                        text += words
                    }
                    return jnl_notify(text.wide) == 0
                }
                return shown == true
            }
            platform.clipboardCount = { Int(jnl_share_revision()) }
            platform.writePhotos = { files in
                let paths = Self.pathList(files)
                try window.onWindow { _ in try check(jnl_share_copy(paths), "Copy photos") }
            }
            platform.startProgram = { files, program in
                let paths = Self.pathList(files), program = program.path.wide
                try window.onWindow { _ in try check(jnl_open_with(program, paths), "Open in another program") }
            }
            platform.startPrinting = { _ in
                let page: WindowsPrinter.Device? = try window.onWindow { _ in
                    var printer = JNLPrinter()
                    let result = jnl_print_begin(PrintJob.title.wide, &printer)
                    try check(result, "Print")
                    guard result == 0, let dc = printer.dc else { return nil }
                    return .init(dc: UInt(bitPattern: dc), paper: PrinterPaper(
                        width: printer.width, height: printer.height, left: printer.left, top: printer.top,
                        right: printer.right, bottom: printer.bottom))
                }
                return page.map(WindowsPrinter.init)
            }
            platform.dragFiles = { files, done in
                let paths = Self.pathList(files), drag = PhotoDrag(done: done)
                window.submit { _ in
                    let context = Unmanaged.passRetained(drag)
                    let started = jnl_share_drag(paths, { context, outcome in
                        guard let context else { return }
                        Unmanaged<PhotoDrag>.fromOpaque(context).takeRetainedValue().finish(outcome)
                    }, context.toOpaque())
                    guard started < 0 else { return }
                    context.release()
                    drag.finish(started)
                }
            }
            platform.listDisplays = {
                let list = (try? nativeText { jnl_displays($0) }) ?? ""
                return list.split(separator: "\n").compactMap { line in
                    let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                    return parts.count == 3 ? ConnectedDisplay(id: parts[0], name: parts[1], hasWorkspace: parts[2] == "1") : nil
                }
            }
            platform.placeSecondDisplay = { id in
                window.submit { _ in
                    try check(id.map { jnl_second_display($0.wide) } ?? jnl_second_display(nil), "Second display")
                }
            }
            platform.pointerOutside = { jnl_share_pointer_outside() != 0 }
            // Both calls must run on the same thread.
            platform.activity = { active in window.submit { _ in jnl_keep_awake(active ? 1 : 0) } }
            if updates == nil { updates = makeUpdates(version: version, root: directory, env: env) }
            let updateHost = updates?.host
            bridge = StudioBridge(platform: platform, version: version, runtime: runtime, sharedBuffers: shared,
                updater: updates?.controller,
                installOnQuit: { controller in
                    if let updateHost { updateHost.installOnQuit(controller) } else { controller.installReadyUpdateOnQuit() }
                },
                makeEngine: { PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: version),
                                              text: WindowsTextRasterizer(), softProofAdapter: LittleCMSSoftProofAdapter()) },
                post: { data in
                    window.submit { _ in try check(jnl_post(String(decoding: data, as: UTF8.self).wide), "Studio message") }
                }, pixels: { request, raster in
                    try window.onWindow { host in
                        let frame = try PixelFrame(data: raster.data, width: raster.width, height: raster.height,
                            rowBytes: raster.rowBytes, format: "rgba8", colorSpace: request.previewColorSpace,
                            purpose: request.purpose, revision: request.revision)
                        try host.send(frame)
                    }
                })
            let changelog = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("CHANGELOG.md")
            bridge?.store.configureRelease(version.split(separator: ".").prefix(3).joined(separator: "."), changelog: changelog)
            updates?.controller.start()
            bridge?.store.startScanChecks()
        }
        await bridge?.receive(input)
    }
}

/// Carries the end of a drag from the window thread back to Studio.
private final class PhotoDrag: Sendable {
    private let done: @MainActor @Sendable (DragOutcome) -> Void
    init(done: @escaping @MainActor @Sendable (DragOutcome) -> Void) { self.done = done }

    func finish(_ outcome: Int32) {
        let result: DragOutcome = switch outcome {
        case 0: .dropped
        case 2: .released
        case ..<0: .failed("HRESULT 0x" + String(UInt32(bitPattern: outcome), radix: 16))
        default: .cancelled
        }
        Task { @MainActor [done] in done(result) }
    }
}

/// Pages go to the spooler as they are made, away from the window thread.
@MainActor
private final class WindowsPrinter: PagePrinter {
    struct Device: Sendable {
        let dc: UInt
        let paper: PrinterPaper
    }

    private let device: Device
    private var isOpen = true
    var paper: PrinterPaper { device.paper }

    init(_ device: Device) { self.device = device }

    func print(_ picture: PrintRaster, in rect: PrintRect) async throws {
        let dc = device.dc
        try await Task.detached(priority: .userInitiated) {
            try check(jnl_print_page(UnsafeMutableRawPointer(bitPattern: dc), picture.rgba, Int32(picture.width), Int32(picture.height),
                                     rect.x, rect.y, rect.width, rect.height), "Print page")
        }.value
    }

    func finish() async throws { try end(complete: true) }
    func cancel() { try? end(complete: false) }

    private func end(complete: Bool) throws {
        guard isOpen else { return }
        isOpen = false
        try check(jnl_print_end(UnsafeMutableRawPointer(bitPattern: device.dc), complete ? 1 : 0), "Finish printing")
    }
}
