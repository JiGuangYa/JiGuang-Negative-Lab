import AppKit
import JNLStudio
import UserNotifications

/// The one notification that tells that a long job is over.
@MainActor
final class FinishedNotifier: NSObject, UNUserNotificationCenterDelegate {
    private static let identifier = "finished"
    private var opened: (@MainActor @Sendable () -> Void)?

    /// The notification centre needs an app bundle and stops programs without one.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
            && !AppKitPlatformServices.isBackgroundDiagnostic ? .current() : nil
    }

    /// The system asks for permission the first time, and only once.
    func show(_ text: String, opened: @escaping @MainActor @Sendable () -> Void, refused: @escaping @MainActor @Sendable () -> Void) {
        guard let center else { return refused() }
        center.delegate = self
        Task {
            guard (try? await center.requestAuthorization(options: [.alert])) == true else { return refused() }
            // The answer may have taken a while.
            guard !NSApp.isActive else { return }
            let content = UNMutableNotificationContent()
            content.body = text
            self.opened = opened
            center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
            do {
                try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil))
            } catch {
                refused()
            }
        }
    }

    private func open() {
        NSApp.activate()
        let opened = opened
        self.opened = nil
        opened?()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isClick = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        Task { @MainActor in
            if isClick { self.open() }
        }
        completionHandler()
    }
}
