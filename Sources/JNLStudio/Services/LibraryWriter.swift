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
        warning = "图库每日备份失败：\(failure) 图库仍可保存，下次保存时会重试。"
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
    package func canWrite() -> Bool { lock.checkAccess() }

    @MainActor
    package func writeSideFile(_ data: Data, to url: URL) throws {
        guard canWrite() else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard canWrite() else { throw CocoaError(.fileWriteNoPermission) }
        try data.write(to: url, options: .atomic)
    }

    package let backupStatus: LibraryBackupStatus
    package let backupURL: URL
    private var writtenGeneration: UInt64 = 0
    private var lastResult: Result<Void, Error> = .success(())

    @MainActor
    package init(url: URL) {
        self.url = url
        lock = LibraryWriteLock(library: url)
        backupURL = url.deletingPathExtension().appendingPathExtension("backup.json")
        backupStatus = LibraryBackupStatus(url: backupURL)
    }

    @MainActor
    package func submit(
        _ snapshot: Snapshot,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        queue.async { [self] in
            let result = Result { try commit(snapshot) }
            lastResult = result
            if let completion {
                Task { @MainActor in completion(result) }
            }
        }
    }

    @MainActor
    package func writeAndWait(_ snapshot: Snapshot) -> Result<Void, Error> {
        // Dispatch sync can execute on the caller. Only read the result there.
        submit(snapshot)
        return queue.sync { lastResult }
    }

    @MainActor
    package func waitForPendingWrites() {
        queue.sync {}
    }

    private func commit(_ snapshot: Snapshot) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
        guard snapshot.generation > writtenGeneration else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot.rolls)
        guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard lock.isValid() else { throw CocoaError(.fileWriteNoPermission) }
        try data.write(to: url, options: .atomic)
        writtenGeneration = snapshot.generation
        // After a load failure the backup may be the only good copy left.
        if snapshot.allowsBackup { backUpIfNeeded(data) }
    }

    /// Preserve the bytes as read, before any migration can be saved.
    package func backUpOriginal(_ data: Data) {
        guard lock.isValid() else { return }
        queue.async { [self] in backUpIfNeeded(data) }
    }

    private func backUpIfNeeded(_ data: Data) {
        if let modified = LibraryBackupStatus.modificationDate(at: backupURL),
           Date.now.timeIntervalSince(modified) < 24 * 60 * 60 {
            return
        }
        guard lock.isValid() else { return }
        var failure: String?
        do {
            try data.write(to: backupURL, options: .atomic)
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
