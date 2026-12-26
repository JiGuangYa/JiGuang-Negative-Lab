import Foundation
import JNLCore

/// Update keys in Support/Localization/<language>.lproj/Localizable.strings.
/// Inspector and command keys are derived from their respective catalogues.
package enum LocalizationKey: String, CaseIterable {
    case updateCheck = "update.check"
    case updateChecking = "update.checking"
    case updateDownloading = "update.downloading"
    case updateReceived = "update.received"
    case updateUnderMinute = "update.underMinute"
    case updateMinutesLeft = "update.minutesLeft"
    case updateInterrupted = "update.interrupted"
    case updateVerifying = "update.verifying"
    case updateHide = "update.hide"
    case updateReady = "update.ready"
    case updateReadyDetail = "update.readyDetail"
    case updatePasswordDetail = "update.passwordDetail"
    case updateRestart = "update.restart"
    case updateRestartBusy = "update.restartBusy"
    case updateDismiss = "update.dismiss"
    case updateLater = "update.later"
    case updateOK = "update.ok"
    case updateReadyMessage = "update.readyMessage"
    case updateReadyPasswordMessage = "update.readyPasswordMessage"
    case updateReadyBusyMessage = "update.readyBusyMessage"
    case updateUpToDateTitle = "update.upToDateTitle"
    case updateUpToDateMessage = "update.upToDateMessage"
    case updateFailedTitle = "update.failedTitle"
    case updateMoveToApplications = "update.moveToApplications"
    case updateInvalidManifest = "update.invalidManifest"
    case updateInvalidSignature = "update.invalidSignature"
    case updateInvalidArchive = "update.invalidArchive"
    case updateInstallFailed = "update.installFailed"
}

package enum L10n {
    /// The existing app uses its original Chinese titles. A host can also
    /// look up the localized base label before adding dynamic values.
    package static func catalogueTitle(_ key: String, fallback: String, in bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: key, value: fallback, table: nil)
    }

    /// Interface text written in Chinese, in the chosen language. See `InterfaceText`.
    package static func text(_ source: String) -> String { InterfaceText.localized(source) }

    package static func text(_ source: String, _ values: Any...) -> String {
        InterfaceText.fill(InterfaceText.localized(source), with: values.map { String(describing: $0) })
    }

    /// The sentence for a key of a `StudioMessage`; nil where the host brings no tables.
    static func message(_ key: String, in bundle: Bundle = .main) -> String? {
        for key in ["windows." + key, key] {
            let text = bundle.localizedString(forKey: key, value: "", table: nil)
            if !text.isEmpty, text != key { return text }
        }
        return nil
    }

    package static func string(_ key: LocalizationKey) -> String {
        Bundle.main.localizedString(forKey: key.rawValue, value: nil, table: nil)
    }

    package static func string(_ key: LocalizationKey, _ arguments: CVarArg...) -> String {
        String(format: string(key), arguments: arguments)
    }
}
