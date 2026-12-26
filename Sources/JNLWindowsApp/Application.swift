import CJNLWindowsShell
import Foundation
import Dispatch
import Synchronization
import JNLWindowsBridge

private func encode(_ object: Any) throws -> String {
    String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self)
}

// Owned by the main thread. WebView2 has its own reference after a successful
// post. JS releases that reference with chrome.webview.releaseBuffer().
private final class SharedBuffer {
    let handle: UnsafeMutableRawPointer

    init(_ data: Data) throws {
        var buffer: UnsafeMutableRawPointer?
        var bytes: UnsafeMutableRawPointer?
        try check(jnl_buffer_create(data.count, &buffer, &bytes), "CreateSharedBuffer")
        guard let buffer, let bytes else { throw BridgeError("native_error", "Missing shared buffer.") }
        handle = buffer
        data.copyBytes(to: bytes.assumingMemoryBound(to: UInt8.self), count: data.count)
    }

    deinit { jnl_buffer_release(handle) }
}

final class WindowsHost {
    private let session = WindowsStudio()
    private var answers: [String: [[String]]]?

    func pickPaths(kind: String, name: String) throws -> [String] {
        if answers != nil {
            guard var list = answers?[kind], !list.isEmpty else {
                throw BridgeError("test_picker", "Missing picker answer for \(kind)")
            }
            let result = list.removeFirst()
            answers?[kind] = list
            return result
        }
        return try pick(kind: kind, name: name)
    }

    private func call(_ method: String, _ params: Object) throws -> Any {
        if method == "host.pick", let kind = params["kind"] as? String, answers != nil {
            return try pickPaths(kind: kind, name: "")
        }
        return try hostCall(method, params)
    }
    private var pending: [String] = []
    private var ready = false
    private var fallback = PixelTransfers()
    private var sharedBuffers: Bool { !forcePixelURLs && jnl_can_share() != 0 }
    private var forcePixelURLs = false
    private var expiryScheduled = false

    private func scheduleExpiry() {
        guard !expiryScheduled, !fallback.isEmpty else { return }
        expiryScheduled = true
        let window = session.window
        DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
            window.submit { host in
                host.expiryScheduled = false
                host.fallback.expire()
                host.scheduleExpiry()
            }
        }
    }
    private let mode: Int32
    private var runtime = ""
    private var version = ""
    // Runtime and controller capabilities are known before the first request.
    private lazy var studio: any StudioBridgeEndpoint = BootstrapEndpoint(
        version: version, runtime: runtime, sharedBuffers: jnl_can_share() != 0)
    private var diagnostic = false
    private var completed = false
    private(set) var report: Object = [:]

    init(mode: Int32) {
        self.mode = mode
        let env = ProcessInfo.processInfo.environment
        if env["JNL_E2E"] == "1", env["JNL_DEFAULTS_SUITE"] != nil {
            forcePixelURLs = env["JNL_E2E_PROVIDER"] == "pixelURL"
            answers = [:]
            if let json = env["JNL_E2E_PICKERS"] {
                answers = (try? JSONDecoder().decode([String: [[String]]].self, from: Data(json.utf8))) ?? [:]
            }
        }
    }

    private func post(_ object: Object) throws {
        try check(jnl_post(try encode(object).wide), "PostWebMessageAsJson")
    }

    func send(event: String, payload: Object) throws {
        try post(Router.event(event, payload: payload))
    }

    func send(_ frame: PixelFrame, forceURL: Bool = false) throws {
        if !forceURL && sharedBuffers {
            let buffer = try SharedBuffer(frame.data)
            let metadata = try encode(frame.metadata)
            try withExtendedLifetime(buffer) {
                try check(jnl_buffer_post(buffer.handle, metadata.wide), "PostSharedBufferToScript")
            }
        } else {
            try fallback.register(frame)
            scheduleExpiry()
            do { try post(frame.metadata) }
            catch { _ = fallback.take(frame.id); throw error }
        }
    }

    // Also covers a failed WebView, a closed window during bootstrap,
    // shutdown by Windows and an unexpected end of the native message loop.
    func flush(terminating: Bool) -> Bool {
        session.window.stop()
        defer { if !terminating { session.window.resume() } }
        let done = DispatchSemaphore(value: 0)
        let saved = Mutex(false)
        Task { @MainActor [session] in
            let success = session.flush(terminating: terminating)
            saved.withLock { $0 = success }
            done.signal()
        }
        done.wait()
        return saved.withLock { $0 }
    }

    private func recoverable(_ error: Error) {
        let message = (error as? BridgeError)?.message ?? error.localizedDescription
        do { try send(event: "studio.error", payload: ["code": "shell_service", "message": message]) }
        catch {
            // Reporting a failed web post must not recursively post another error.
            report["deliveryError"] = message
            FileHandle.standardError.write(Data((message + "\n").utf8))
        }
    }

    private func deliverOpenRequests() throws {
        if ready && !pending.isEmpty {
            try send(event: "host.openRequested", payload: ["paths": pending])
            pending.removeAll()
        }
    }

    private func handleEvent(_ name: String, _ payload: Object) throws {
        switch name {
        case "ui.releasePixels":
            if let id = payload["bufferId"] as? String { fallback.release(id) }
        case "ui.browserReady" where mode == 0:
            jnl_browser_ready()
        case "ui.ready" where !ready:
            ready = true
            try send(event: "host.themeChanged", payload: themeInfo())
            try deliverOpenRequests()
            if diagnostic {
                guard jnl_can_share() != 0 else { throw BridgeError("missing_api", "Shared buffers unavailable.") }
                for viaURL in [false, true] {
                    let frame = try PixelFrame(data: Data([240, 136, 48, 255, 16, 32, 64, 255]),
                        width: 2, height: 1, rowBytes: 8, format: "rgba8", colorSpace: "srgb",
                        purpose: viaURL ? "url" : "shared", revision: 42)
                    try send(frame, forceURL: viaURL)
                }
            } else { jnl_ready() }
        case "ui.testPassed" where diagnostic && ready && !completed:
            let checks = ["hello", "missing", "paths", "theme", "shared", "url"]
            guard fallback.isEmpty, checks.allSatisfy({ payload[$0] as? Bool == true }) else {
                throw BridgeError("test_failed", "Incomplete browser checks.")
            }
            completed = true
            report["checks"] = payload
            jnl_ready()
            if mode == 1 { jnl_finish(1) }
        case "ui.testFailed" where diagnostic:
            throw BridgeError("test_failed", payload["message"] as? String ?? "Browser check failed.")
        default: break
        }
    }

    func receive(_ event: String, _ text: String, _ request: UnsafeMutableRawPointer?) {
        do {
            switch event {
            case "runtime":
                runtime = text
                version = try nativeText { jnl_version($0) }
                report["version"] = version
                report["runtime"] = text
            case "page":
                diagnostic = text.contains("jnl-bridge-test.html")
                report["page"] = text
            case "drain": session.window.drain(self, report: recoverable)
            case "shutdownQuery":
                request?.assumingMemoryBound(to: Int32.self).pointee = flush(terminating: false) ? 1 : 0
            case "shellError": recoverable(BridgeError("shell_service", text))
            case "reset":
                Task { @MainActor [session] in session.disconnect() }
                ready = false
                fallback = PixelTransfers()
            case "message":
                let data = Data(text.utf8)
                if mode == 0, let envelope = try? JSONSerialization.jsonObject(with: data) as? Object,
                   (envelope["method"] as? String)?.hasPrefix("studio.") == true {
                    let shared = sharedBuffers
                    let root = try nativeText { jnl_path(3, $0) }
                    Task { @MainActor [session, version, runtime] in
                        await session.receive(data, version: version, runtime: runtime, shared: shared, root: root)
                    }
                    return
                }
                var incoming: (String, Object)?
                let response = Router.route(text, studio: studio, host: call, event: { incoming = ($0, $1) })
                if let response { try post(response) }
                if let (name, payload) = incoming { try handleEvent(name, payload) }
            case "open":
                guard let paths = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String] else { return }
                pending.append(contentsOf: paths.filter { !$0.isEmpty && !$0.utf16.contains(0) })
                try deliverOpenRequests()
            case "drop":
                let paths = text.components(separatedBy: "\n")
                if ready { try send(event: "host.filesDropped", payload: ["paths": paths]) }
                else { pending.append(contentsOf: paths) }
            case "displays": Task { @MainActor [session] in session.displaysDidChange() }
            case "secondClosed": Task { @MainActor [session] in session.closeSecondDisplay() }
            case "noticeOpened": Task { @MainActor [session] in session.noticeOpened() }
            case "close": try send(event: "host.closeRequested", payload: [:])
            case "theme": try send(event: "host.themeChanged", payload: themeInfo())
            case "pixel":
                let hr = fallback.take(text)?.withUnsafeBytes {
                    jnl_pixel_response(request, $0.baseAddress, $0.count)
                } ?? jnl_pixel_response(request, nil, 0)
                try check(hr, "CreateWebResourceResponse")
            case "caption", "capture100", "capture150": report[event] = text
            case "failure": report["error"] = text
            default: break
            }
        } catch {
            let message = (error as? BridgeError)?.message ?? error.localizedDescription
            report["error"] = message
            jnl_report_error(message.wide)
        }
    }
}

@main
private enum JNLWindowsApplication {
    static func main() {
        Thread.detachNewThread { runWindow() }
        dispatchMain()
    }

    nonisolated private static func runWindow() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var devtools = arguments.contains("--devtools")
        #if DEBUG
        devtools = true
        #endif
        arguments.removeAll { $0 == "--devtools" }
        if arguments.first == "--after" {
            // Restarted for another language: the first process still saves.
            if arguments.count > 1, let process = UInt32(arguments[1]) { jnl_wait_for_exit(process) }
            arguments.removeFirst(min(2, arguments.count))
        }
        let mode: Int32 = arguments.first == "--self-test" ? 1 : arguments.first == "--smoke-screenshot" ? 2 : 0
        let host = WindowsHost(mode: mode)
        let isTest = ProcessInfo.processInfo.environment["JNL_E2E"] == "1"
        // Tells where a test run stopped when the process outlives its window.
        func mark(_ stage: String) {
            if isTest, mode == 0 { FileHandle.standardError.write(Data("exit: \(stage)\n".utf8)) }
        }
        var status: Int32 = 1
        var report: Object
        do {
            var output = ""
            if mode == 2 {
                guard arguments.count == 2 else { throw BridgeError("usage", "Expected a screenshot directory.") }
                output = arguments[1]
                try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
            }
            let paths = mode == 0 ? arguments.map { URL(fileURLWithPath: $0).standardizedFileURL.path } : []
            status = jnl_run(mode, devtools ? 1 : 0, output.wide, try encode(paths).wide,
                             Unmanaged.passUnretained(host).toOpaque()) { context, event, text, request in
                guard let context, let event else { return }
                Unmanaged<WindowsHost>.fromOpaque(context).takeUnretainedValue().receive(
                    String(cString: event), text.map { String(decodingCString: $0, as: UTF16.self) } ?? "", request)
            }
            report = host.report
        } catch {
            report = ["error": (error as? BridgeError)?.message ?? error.localizedDescription]
        }
        mark("window closed")
        if !host.flush(terminating: true) {
            report["saveFailed"] = true
            FileHandle.standardError.write(Data("Studio could not flush pending writes at exit.\n".utf8))
        }
        mark("library saved")
        if mode != 0 || isTest {
            report["status"] = status == 0 ? "pass" : "fail"
            print((try? encode(report)) ?? #"{"status":"fail"}"#)
        }
        exit(status)
    }
}
