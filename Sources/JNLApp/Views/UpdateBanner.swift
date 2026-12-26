import JNLStudio
import AppKit
import SwiftUI

/// Shown above the contact sheet once a newer build has been downloaded and
/// verified. Dismissing only hides it; the update still installs on quit.
// jnl-feature: update.ready
struct UpdateBanner: View {
    let update: StagedUpdate
    let currentVersion: String
    let needsPassword: Bool
    let canRestart: Bool
    let restart: () -> Void
    let dismiss: () -> Void

    var body: some View {
        // One row when the contact sheet is wide enough; otherwise the text
        // wraps and the restart button moves under it, so nothing truncates.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                icon
                labels.fixedSize()
                Spacer(minLength: 8)
                restartButton
                dismissButton
            }
            HStack(alignment: .top, spacing: 10) {
                icon
                VStack(alignment: .leading, spacing: 6) {
                    labels
                    restartButton
                }
                Spacer(minLength: 0)
                dismissButton
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.accentColor.opacity(0.12)), in: .rect(cornerRadius: 12))
        .padding(10)
    }

    private var icon: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.title3)
            .foregroundStyle(.tint)
    }

    private var labels: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: L10n.string(.updateReady, update.manifest.version))
                .font(.callout.weight(.semibold))
            Text(verbatim: L10n.string(needsPassword ? .updatePasswordDetail : .updateReadyDetail, currentVersion))
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryLabel)
        }
        .fixedSize(horizontal: false, vertical: true)
        .help(update.manifest.notes ?? "")
    }

    // jnl-feature: update.restart
    private var restartButton: some View {
        Button(L10n.string(.updateRestart), action: restart)
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .disabled(!canRestart)
            .help(canRestart ? "" : L10n.string(.updateRestartBusy))
    }

    // jnl-feature: update.dismiss
    private var dismissButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .textControlSize(.small)
        .help(L10n.string(.updateDismiss))
        .accessibilityLabel(L10n.string(.updateDismiss))
    }
}

/// The check the user asked for, from the first request to the finished
/// download. Hiding it leaves the download running.
// jnl-feature: update.progress
struct UpdateProgressBanner: View {
    let progress: UpdateProgress
    let hide: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: progress.phase == .interrupted ? "wifi.exclamationmark" : "arrow.down.circle")
                .font(.title3)
                .foregroundStyle(progress.phase == .interrupted ? AnyShapeStyle(.orange) : AnyShapeStyle(.tint))
                .contentTransition(.symbolEffect(.replace))
                // The two symbols differ in width.
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.callout.weight(.semibold))
                if progress.total > 0 {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                    Text(verbatim: detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ProgressView()
                        .progressViewStyle(.linear)
                }
            }
            // jnl-feature: update.hide
            Button(action: hide) {
                Image(systemName: "xmark")
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .textControlSize(.small)
            .help(L10n.string(.updateHide))
            .accessibilityLabel(L10n.string(.updateHide))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular.tint(.accentColor.opacity(0.12)), in: .rect(cornerRadius: 12))
        .padding(10)
        .accessibilityElement(children: .contain)
    }

    private var title: String {
        switch progress.phase {
        case .checking: L10n.string(.updateChecking)
        case .downloading, .interrupted: L10n.string(.updateDownloading, progress.version)
        case .verifying: L10n.string(.updateVerifying, progress.version)
        }
    }

    private var detail: String {
        if progress.phase == .interrupted { return L10n.string(.updateInterrupted) }
        let size = L10n.string(.updateReceived, UpdateProgress.megabytes(progress.received),
                               UpdateProgress.megabytes(progress.total))
        guard progress.phase == .downloading, let minutes = progress.minutesLeft else { return size }
        return size + " · " + (minutes == 1 ? L10n.string(.updateUnderMinute)
            : L10n.string(.updateMinutesLeft, String(minutes)))
    }
}

@MainActor
enum UpdateAlerts {
    static func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateReady, update.manifest.version)
        alert.informativeText = withNotes(
            L10n.string(needsPassword ? .updateReadyPasswordMessage : .updateReadyMessage),
            update
        )
        alert.addButton(withTitle: L10n.string(.updateRestart))
        alert.addButton(withTitle: L10n.string(.updateLater))
        return alert.runModal() == .alertFirstButtonReturn
    }

    // jnl-feature: update.busy
    static func showReadyWhileBusy(_ update: StagedUpdate) {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateReady, update.manifest.version)
        alert.informativeText = withNotes(L10n.string(.updateReadyBusyMessage), update)
        alert.addButton(withTitle: L10n.string(.updateOK))
        alert.runModal()
    }

    // jnl-feature: update.current
    static func showUpToDate(version: String) {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateUpToDateTitle)
        alert.informativeText = L10n.string(.updateUpToDateMessage, version)
        alert.addButton(withTitle: L10n.string(.updateOK))
        alert.runModal()
    }

    static func showMoveToApplications() {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateFailedTitle)
        alert.informativeText = L10n.string(.updateMoveToApplications)
        alert.addButton(withTitle: L10n.string(.updateOK))
        alert.runModal()
    }

    // jnl-feature: update.failed
    static func showFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string(.updateFailedTitle)
        alert.informativeText = error.localizedDescription
        alert.addButton(withTitle: L10n.string(.updateOK))
        alert.runModal()
    }

    private static func withNotes(_ message: String, _ update: StagedUpdate) -> String {
        guard let notes = update.manifest.notes, !notes.isEmpty else { return message }
        return message + "\n\n" + notes
    }
}
