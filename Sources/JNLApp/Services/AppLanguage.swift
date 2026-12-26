import AppKit
import JNLCore
import JNLStudio

/// The interface language chosen for JNL alone. It is kept where macOS keeps
/// it for one app, so System Settings > Language & Region shows the same choice.
@MainActor
enum AppLanguage {
    private static let key = "AppleLanguages"
    /// The bundle picks its tables once, when the app starts.
    static let atLaunch = chosen

    static var chosen: InterfaceLanguage {
        get {
            // Only the domain of this app: a plain read would find the list of the whole Mac.
            let domain = ProcessInfo.processInfo.environment["JNL_DEFAULTS_SUITE"] ?? Bundle.main.bundleIdentifier ?? ""
            let own = AppDefaults.store.persistentDomain(forName: domain)?[key] as? [String]
            return own?.first.flatMap(InterfaceLanguage.init(identifier:)) ?? .system
        }
        set {
            if newValue == .system { AppDefaults.store.removeObject(forKey: key) }
            else { AppDefaults.store.set([newValue.rawValue], forKey: key) }
        }
    }

    /// Quits as the menu does, with its questions, and opens JNL again.
    static func restart() {
        let relauncher = try? UpdateInstaller.relaunch(Bundle.main.bundleURL)
        NSApp.terminate(nil)
        // Quitting was cancelled.
        relauncher?.terminate()
    }
}
