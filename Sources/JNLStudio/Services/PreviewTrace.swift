import Foundation

/// The real-host latency test joins these timestamps with DOM event times.
/// Never log request bodies, user content or paths.
package enum PreviewTrace {
    private static let enabled: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["JNL_E2E"] == "1" && env["JNL_DEFAULTS_SUITE"]?.isEmpty == false
            && env["JNL_PREVIEW_TRACE"] == "1"
    }()

    package static func record(_ event: @autoclosure () -> String) {
        guard enabled else { return }
        let ms = Date().timeIntervalSince1970 * 1000
        FileHandle.standardError.write(Data("preview \(ms) \(event())\n".utf8))
    }
}
