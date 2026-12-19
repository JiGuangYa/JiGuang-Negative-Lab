import Darwin
import Foundation
import Observation

@MainActor @Observable
final class LibraryBackupStatus {
    private let url: URL
    private var didWarn = false
    private(set) var date: Date?
    var warning: String?

    init(url: URL) {
        self.url = url
        refresh()
    }

    func refresh() {
        date = Self.modificationDate(at: url)
    }

    fileprivate nonisolated static func modificationDate(at url: URL) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.modificationDate] as? Date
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

/// Lock a stable sibling: atomic catalog writes replace the catalog inode.
/// Never unlink it on close, or a new writer could lock a different inode.
private final class LibraryWriteLock {
    private var descriptor: Int32 = -1
    private(set) var message: String?

    init(library: URL) {
        do {
            try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(library.appendingPathExtension("lock").path, O_CREAT | O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0o644)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard let code = Self.lockError(fd) else {
                descriptor = fd
                return
            }
            close(fd)
            // Some network volumes offer no advisory locks.
            if code == ENOTSUP || code == EOPNOTSUPP { return }
            if code == EWOULDBLOCK {
                message = "图库正被另一个 JNL 窗口或进程使用。本窗口的修改不会保存，导出队列不会启动。"
                return
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        } catch {
            message = "无法锁定图库（\(error.localizedDescription)）。本窗口的修改不会保存，导出队列不会启动。"
        }
    }

    private static func lockError(_ fd: Int32) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = LibraryWriter.simulatedLockError { return code }
        #endif
        return flock(fd, LOCK_EX | LOCK_NB) == 0 ? nil : errno
    }

    deinit {
        if descriptor >= 0 { close(descriptor) }
    }
}

/// All access to the generation and result is confined to the serial queue.
/// The main actor orders submissions but never has to run a completion to unblock a flush.
final class LibraryWriter: @unchecked Sendable {
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var simulatedLockError: Int32?
    #endif

    struct Snapshot: Sendable {
        let generation: UInt64
        let rolls: [FilmRoll]
        let allowsBackup: Bool
    }

    private let queue = DispatchQueue(label: "com.jiguang.negative-lab.library-writer", qos: .utility)
    private let url: URL
    // Pending background writes retain the lock even after the store closes.
    private let lock: LibraryWriteLock
    var lockMessage: String? { lock.message }
    let backupStatus: LibraryBackupStatus
    let backupURL: URL
    private var writtenGeneration: UInt64 = 0
    private var lastResult: Result<Void, Error> = .success(())

    @MainActor
    init(url: URL) {
        self.url = url
        lock = LibraryWriteLock(library: url)
        backupURL = url.deletingLastPathComponent().appendingPathComponent("library.backup.json")
        backupStatus = LibraryBackupStatus(url: backupURL)
    }

    @MainActor
    func submit(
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
    func writeAndWait(_ snapshot: Snapshot) -> Result<Void, Error> {
        // Dispatch sync can execute on the caller. Only read the result there.
        submit(snapshot)
        return queue.sync { lastResult }
    }

    @MainActor
    func waitForPendingWrites() {
        queue.sync {}
    }

    private func commit(_ snapshot: Snapshot) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard lockMessage == nil else { throw CocoaError(.fileWriteNoPermission) }
        guard snapshot.generation > writtenGeneration else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot.rolls)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        writtenGeneration = snapshot.generation
        // After a load failure the backup may be the only good copy left.
        if snapshot.allowsBackup { backUpIfNeeded(data) }
    }

    /// Preserve the bytes as read, before any migration can be saved.
    func backUpOriginal(_ data: Data) {
        guard lockMessage == nil else { return }
        queue.async { [self] in backUpIfNeeded(data) }
    }

    private func backUpIfNeeded(_ data: Data) {
        if let modified = LibraryBackupStatus.modificationDate(at: backupURL),
           Date.now.timeIntervalSince(modified) < 24 * 60 * 60 {
            return
        }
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
