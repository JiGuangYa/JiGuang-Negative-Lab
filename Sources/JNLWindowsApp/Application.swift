import CJNLWindowsShell
import Foundation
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
    private var pending: [String] = []
    private var ready = false
    private var fallback: [String: Data] = [:]
    private let mode: Int32
    private var runtime = ""
    private var version = ""
    private var diagnostic = false
    private var completed = false
    private(set) var report: Object = [:]

    init(mode: Int32) { self.mode = mode }

    private func post(_ object: Object) throws {
        try check(jnl_post(try encode(object).wide), "PostWebMessageAsJson")
    }

    func send(event: String, payload: Object) throws {
        try post(Router.event(event, payload: payload))
    }

    func send(_ frame: PixelFrame, forceURL: Bool = false) throws {
        if !forceURL && jnl_can_share() != 0 {
            let buffer = try SharedBuffer(frame.data)
            let metadata = try encode(frame.metadata)
            try withExtendedLifetime(buffer) {
                try check(jnl_buffer_post(buffer.handle, metadata.wide), "PostSharedBufferToScript")
            }
        } else {
            // Bound unread frames even when the renderer stops fetching.
            guard fallback.count < 8 else { throw BridgeError("busy", "Too many pending pixel transfers.") }
            fallback[frame.id] = frame.data
            do { try post(frame.metadata) }
            catch { fallback[frame.id] = nil; throw error }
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
            case "reset":
                ready = false
                fallback.removeAll()
            case "message":
                var incoming: (String, Object)?
                let response = Router.route(text, studio: BootstrapEndpoint(version: version, runtime: runtime,
                    sharedBuffers: jnl_can_share() != 0), host: hostCall, event: { incoming = ($0, $1) })
                if let response { try post(response) }
                if let (name, payload) = incoming { try handleEvent(name, payload) }
            case "open":
                guard let paths = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String] else { return }
                pending.append(contentsOf: paths.filter { !$0.isEmpty && !$0.utf16.contains(0) })
                try deliverOpenRequests()
            case "drop":
                try send(event: "host.filesDropped", payload: ["paths": text.components(separatedBy: "\n")])
            case "close": try send(event: "host.closeRequested", payload: [:])
            case "theme": try send(event: "host.themeChanged", payload: themeInfo())
            case "pixel":
                let hr = fallback.removeValue(forKey: text)?.withUnsafeBytes {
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
        var arguments = Array(CommandLine.arguments.dropFirst())
        var devtools = arguments.contains("--devtools")
        #if DEBUG
        devtools = true
        #endif
        arguments.removeAll { $0 == "--devtools" }
        let mode: Int32 = arguments.first == "--self-test" ? 1 : arguments.first == "--smoke-screenshot" ? 2 : 0
        let host = WindowsHost(mode: mode)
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
        if mode != 0 {
            report["status"] = status == 0 ? "pass" : "fail"
            print((try? encode(report)) ?? #"{"status":"fail"}"#)
        }
        exit(status)
    }
}
