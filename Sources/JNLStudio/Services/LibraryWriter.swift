import Dispatch
import Foundation
import Observation

@MainActor @Observable
package final class LibraryBackupStatus {
    private let url: URL
    package var filename: String { url.lastPathComponent }
    private var didWarn = false
    package private(set) var date: Date?
    package var warning: String?

    package init(url: URL) {
        self.url = url
        refresh()
    }

    package func refresh() {
        date = Self.modificationDate(at: url)
    }

    fileprivate nonisolated static func modificationDate(at url: URL) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        guard let date = attributes[.modificationDate] as? Date,
              date.timeIntervalSinceNow <= 5 * 60 else { return nil }
        return date
    }

    fileprivate func record(date: Date?, failure: String?) {
        self.date = date
        guard let failure else {
            warning = nil
            return
        }
        guard !didWarn else { return }
        didWarn = true
        warning = L10n.text("图库每日备份失败：%@ 图库仍可保存，下次保存时会重试。", failure)
    }
}

/// All access to the generation and result is confined to the serial queue.
/// The main actor orders submissions but never has to run a completion to unblock a flush.
package final class LibraryWriter: @unchecked Sendable {
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var simulatedLockError: Int32?
    #endif

    package struct Snapshot: Sendable {
        let generation: UInt64
        let rolls: [FilmRoll]
        let allowsBackup: Bool
        var lookNames: [String: String] = [:]
        /// Only the atomic import snapshot depends on this exact request.
        var importRevision: SourceFileRevision?
    }

    private let queue = DispatchQueue(label: "com.jiguang.negative-lab.library-writer", qos: .utility)
    private let url: URL
    // Pending background writes retain the lock even after the store closes.
    private let lock: LibraryWriteLock
    @MainActor package var lockNotice: StudioMessage? { lock.status.notice }
    @MainActor package var lockMessage: String? { lock.status.message }

    @MainActor
    package func observeLockLoss(_ handler: @escaping () -> Void) {
        lock.status.onLoss = handler
    }

    @MainActor
    package func canWrite() -> Bool { !installing && lock.status.notice == nil && lock.checkAccess() }

    @MainActor private var installing = false
    func holdsLock() -> Bool { lock.isValid() }
    func ownsImports() -> Bool { lock.hasExclusiveAccess }

    /// No side file can be used or written during a partial restore.
    @MainActor func installPending(_ storage: LibraryStorageLocations) async -> Bool {
        guard canWrite() else { return false }
        installing = true
        defer { installing = false }
        do {
            try await Task.detached(priority: .userInitiated) { [self] in
                try LibraryArchive.install(at: storage, allowed: holdsLock)
            }.value
            return true
        } catch {
            lock.status.notice = StudioMessage("studio.installFailed", safetyText("studio.installFailed", "恢复未完成。请检查磁盘空间和权限，重新打开 JNL 以继续。"))
            return false
        }
    }

    @MainActor
    package func writeSideFile(_ data: Data, to url: URL) throws {
        // The lock created the library folder. A separate queue or catalogue
        // may live on a drive that has disappeared since the last save.
        guard canWrite() else { throw CocoaError(.fileWriteNoPermission) }
        try VerifiedStorage.write(data, to: url, allowed: lock.isValid)
    }

    package let backupStatus: LibraryBackupStatus
    package let backupURL: URL
    private var writtenGeneration: UInt64 = 0
    /// What the library and its journal hold together.
    private var saved: Snapshot?
    private var journal: LibraryJournal
    private let journalThreshold: Int
    private let snapshotDelay: DispatchTimeInterval
    private var awaitsSnapshot = false
    private var lastResult: Result<Void, Error> = .success(())

    @MainActor
    package init(url: URL, journalThreshold: Int = 1 << 20, snapshotDelay: DispatchTimeInterval = .seconds(30)) {
        self.url = url
        // Smaller libraries are written whole. That costs next to nothing.
        self.journalThreshold = journalThreshold
        self.snapshotDelay = snapshotDelay
        journal = LibraryJournal(library: url)
        lock = LibraryWriteLock(library: url)
        backupURL = url.deletingPathExtension().appendingPathExtension("backup.json")
        backupStatus = LibraryBackupStatus(url: backupURL)
    }

    @MainActor
    package func submit(
        _ snapshot: Snapshot,
        complete: Bool = false,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        queue.async { [self] in
            let result = Result { try commit(snapshot, complete: complete) }
            lastResult = result
            if let completion {
                Task { @MainActor in completion(result) }
            }
        }
    }

    @MainActor
    package func writeAndWait(_ snapshot: Snapshot) -> Result<Void, Error> {
        // Dispatch sync can execute on the caller. Only read the result there.
        submit(snapshot, complete: true)
        return queue.sync { lastResult }
    }

    /// Staging, streaming and verification ran off the main actor. Serialize
    /// the last checks and same-directory publication with ordinary saves.
    @MainActor
    func publishCheck(_ prepared: LibraryCheckPlan.Prepared, generation: UInt64) throws {
        guard canWrite() else { throw LibraryCheckPlan.Failure.stale }
        try queue.sync { [self] in
            guard generation > writtenGeneration, journal.count == 0, lock.hasExclusiveAccess else {
                throw LibraryCheckPlan.Failure.stale
            }
            try prepared.revalidate()
            guard lock.hasExclusiveAccess else { throw LibraryCheckPlan.Failure.stale }
            try VerifiedStorage.publish(prepared.stage, to: url, replace: true)
            journal.stop()
            saved = nil
            writtenGeneration = generation
            lastResult = .success(())
        }
    }

    /// Finish what is under way and fold the journal into the library.
    @MainActor
    package func settle() -> Result<Void, Error> {
        queue.async { [self] in lastResult = Result { try foldJournal() } }
        return queue.sync { lastResult }
    }

    private func commit(_ snapshot: Snapshot, complete: Bool) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
        guard snapshot.generation > writtenGeneration else { return }
        if !complete, let saved, journal.append(from: saved.rolls, to: snapshot.rolls) {
            self.saved = snapshot
            writtenGeneration = snapshot.generation
            foldJournalLater()
            return
        }
        try write(snapshot)
    }

    /// A writer nobody holds any more leaves the journal to the next start.
    /// It must not keep the library locked until then.
    private func foldJournalLater() {
        guard !awaitsSnapshot else { return }
        awaitsSnapshot = true
        queue.asyncAfter(deadline: .now() + snapshotDelay) { [weak self] in
            guard let self else { return }
            awaitsSnapshot = false
            // The edits are safe in the journal. The next save reports a failure.
            try? foldJournal()
        }
    }

    private func foldJournal() throws {
        guard journal.count > 0, let saved, lock.isValid() else { return }
        try write(saved)
    }

    private func write(_ snapshot: Snapshot) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot.rolls)
        guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
        let hasJournal = (try? FileManager.default.attributesOfItem(atPath: journal.url.path)[.type] as? FileAttributeType) == .typeRegular
        // Undo can return to the exact base. In that case the base is
        // already in place and removing the journal is itself the commit.
        if hasJournal, try Data(contentsOf: url) == data {
            guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
            try FileManager.default.removeItem(at: journal.url)
        } else {
            try VerifiedStorage.write(data, to: url, allowed: {
                guard lock.isValid() else { return false }
                guard let expected = snapshot.importRevision else { return true }
                return lock.hasExclusiveAccess && SourceFileRevision(url.appendingPathExtension("import")) == expected
            })
            if hasJournal, lock.isValid() { try? FileManager.default.removeItem(at: journal.url) }
        }
        // A failed fold must still be pending on the next settle, even if
        // the user did not make another edit before quitting.
        journal.stop()
        writtenGeneration = snapshot.generation
        saved = snapshot
        saved?.importRevision = nil
        if data.count >= journalThreshold { journal.start(after: data, rolls: snapshot.rolls) }
        // After a load failure the backup may be the only good copy left.
        if snapshot.allowsBackup { backUpIfNeeded(data, rolls: snapshot.rolls, looks: snapshot.lookNames) }
    }

    /// Preserve the bytes as read, before any migration can be saved.
    func backUpOriginal(_ data: Data, rolls: [FilmRoll], looks: [String: String], replayed: Bool) {
        guard lock.isValid() else { return }
        queue.async { [self] in
            let original = replayed ? try? JSONEncoder().encode(rolls) : data
            if let original { backUpIfNeeded(original, rolls: rolls, looks: looks, onLoad: true) }
        }
    }

    private func backUpIfNeeded(_ data: Data, rolls: [FilmRoll], looks: [String: String], onLoad: Bool = false) {
        let current = LibraryBackupStatus.modificationDate(at: backupURL).map(Calendar.current.isDateInToday) == true
        if current && !onLoad { return }
        guard lock.isValid() else { return }
        var failure: String?
        do {
            let history = HistoryBackup(library: url)
            if !history.entries().contains(where: { Calendar.current.isDateInToday($0.date) }) {
                try history.save(.init(rolls: rolls, looks: looks), allowed: lock.isValid)
            }
            if !current { try VerifiedStorage.write(data, to: backupURL, allowed: lock.isValid) }
        } catch {
            // A failed backup must not turn a committed catalog into a failed save.
            failure = error.localizedDescription
        }
        let date = LibraryBackupStatus.modificationDate(at: backupURL)
        DispatchQueue.main.async { [backupStatus, failure] in
            backupStatus.record(date: date, failure: failure)
        }
    }
}
