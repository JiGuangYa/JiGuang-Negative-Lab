import AppKit
import SwiftUI

/// Shown above the contact sheet once a newer build has been downloaded and
/// verified. Dismissing only hides it; the update still installs on quit.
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

    private var restartButton: some View {
        Button(L10n.string(.updateRestart), action: restart)
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .disabled(!canRestart)
            .help(canRestart ? "" : L10n.string(.updateRestartBusy))
    }

    private var dismissButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help(L10n.string(.updateDismiss))
        .accessibilityLabel(L10n.string(.updateDismiss))
    }
}

extension LibraryStore {
    /// Work a restart would cut short: a batch conversion, queued or running
    /// exports, or edits a write-protected library would ask about on quit.
    var blocksUpdateRestart: Bool {
        isBatchRunning
            || pendingExportCount > 0
            || (isLibraryWriteProtected && hasUnsavedReadOnlyChanges)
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

    static func showReadyWhileBusy(_ update: StagedUpdate) {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateReady, update.manifest.version)
        alert.informativeText = withNotes(L10n.string(.updateReadyBusyMessage), update)
        alert.addButton(withTitle: L10n.string(.updateOK))
        alert.runModal()
    }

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
