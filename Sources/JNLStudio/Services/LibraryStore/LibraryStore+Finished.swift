import Foundation

// MARK: - Telling that a long job is over

package extension LibraryStore {
    static let notifiesDefaultsKey = "JNLNotifiesWhenFinished"
    /// Whoever started a shorter job is still waiting for it.
    internal static let noticeDelay: TimeInterval = 20

    var notifiesWhenFinished: Bool {
        get { platform.defaults.object(forKey: Self.notifiesDefaultsKey) as? Bool ?? true }
        set { platform.defaults.set(newValue, forKey: Self.notifiesDefaultsKey) }
    }

    /// One system notification for a job that took a while and ended with JNL
    /// in the background. Names of photos and rolls stay out of it: it may be
    /// read on a locked screen. Not for jobs the user stopped.
    internal func finished(since start: TimeInterval, _ message: StudioMessage, open: @escaping @MainActor (LibraryStore) -> Void = { _ in }) {
        guard notifiesWhenFinished, !platform.isInFront, uptime() - start > Self.noticeDelay else {
            return platform.requestAttentionIfInactive()
        }
        platform.notify(message, opened: { [weak self] in
            if let self { open(self) }
        }, refused: { [weak self] in
            self?.platform.requestAttentionIfInactive()
        })
    }

    internal func exportFinished(since start: TimeInterval, completed: Int, failed: Int) {
        var message = completed == 0 ? StudioMessage("shell.exportfailed", "%@ 张导出失败", failed)
            : StudioMessage("shell.exported", "%@ 张已导出", completed) + Self.alsoFailed(failed)
        if pendingMasterSkips > 0 { message += .literal(" · ") + .skippedMasters(pendingMasterSkips, includesDNG: pendingDNGSkips) }
        finished(since: start, message) { store in
            if failed > 0 { store.showExportQueue() } else if let file = store.lastExportedFile { store.revealExport(file) }
        }
    }

    internal func exportPaused(since start: TimeInterval) {
        finished(since: start, StudioMessage("shell.exportpaused", "导出已暂停，还剩 %@ 张", pendingExportCount)) { $0.showExportQueue() }
    }

    internal func batchFinished(since start: TimeInterval, completed: Int, failed: Int) {
        let message = completed == 0 && failed > 0 ? StudioMessage("shell.convertfailed", "%@ 张去色罩失败", failed)
            : StudioMessage("shell.converted", "%@ 张已去色罩", completed) + Self.alsoFailed(failed)
        finished(since: start, message) { store in
            if failed > 0, !store.hasOpenPanel { store.showBatchFailures() }
        }
    }

    private static func alsoFailed(_ count: Int) -> StudioMessage {
        count == 0 ? .empty : StudioMessage("shell.alsofailed", "，%@ 张失败", count)
    }

    /// Settings somebody was working on when they left stay open.
    private func showExportQueue() {
        if !hasOpenPanel { isShowingExportQueue = true }
    }
}

package extension StudioMessage {
    /// In the language of the app, for places outside its window.
    var systemText: String {
        let formats = parts.map { L10n.catalogueTitle("windows." + $0.key, fallback: "") }
        // A build without its string tables, as in the tests.
        guard !formats.contains(where: { $0.isEmpty || $0.hasPrefix("windows.") }) else { return text }
        return zip(parts, formats).map { part, format in
            part.arguments.reduce(format) { text, value in
                text.range(of: "%@").map { text.replacingCharacters(in: $0, with: value) } ?? text
            }
        }.joined()
    }
}
