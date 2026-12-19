import Darwin
import Foundation
import Observation

@MainActor @Observable
final class LibraryBackupStatus {
    private let url: URL
    var filename: String { url.lastPathComponent }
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

/// Lock a stable sibling: atomic catalog writes replace the catalog inode.
/// Never unlink it on close, or a new writer could lock a different inode.
private final class LibraryWriteLock: @unchecked Sendable {
    @MainActor @Observable
    final class Status {
        var message: String?
        @ObservationIgnored var onLoss: (() -> Void)?

        func lost() {
            guard message == nil else { return }
            message = "图库文件夹已被移动、替换，或锁文件被删除。本窗口的修改不会再保存，请退出后重新打开 JNL。"
            onLoss?()
        }
    }

    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    let status: Status
    private let path: String
    private let folder: String
    private var folderIdentity: Identity?
    private var descriptor: Int32 = -1
    private var identity: Identity?
    private var watchers: [DispatchSourceFileSystemObject] = []
    // Only this latch changes after initialization. Both the writer queue
    // and the main actor must refuse writes even if the old path reappears.
    private let mutex = NSLock()
    private var invalid = false

    @MainActor
    init(library: URL) {
        status = Status()
        path = library.appendingPathExtension("lock").path
        folder = library.deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
            let fd = open(path, O_CREAT | O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0o644)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard let code = Self.lockError(fd) else {
                descriptor = fd
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                identity = Identity(info)
                // Moving the same lock inode into a replacement folder must
                // not authorize a snapshot loaded from the original folder.
                guard stat(folder, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                folderIdentity = Identity(info)
                watch(path)
                watch(folder)
                _ = checkAccess()
                return
            }
            close(fd)
            // Some network volumes offer no advisory locks.
            if code == ENOTSUP || code == EOPNOTSUPP { return }
            if code == EWOULDBLOCK {
                invalid = true
                status.message = "图库正被另一个 JNL 窗口或进程使用。本窗口的修改不会保存，导出队列不会启动。"
                return
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        } catch {
            invalid = true
            status.message = "无法锁定图库（\(error.localizedDescription)）。本窗口的修改不会保存，导出队列不会启动。"
        }
    }

    // Show a loss even while idle. A separate event descriptor lets deinit
    // release flock immediately, without waiting for dispatch cancellation.
    @MainActor
    private func watch(_ path: String) {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { _ = self?.checkAccess() }
        }
        source.setCancelHandler { close(fd) }
        watchers.append(source)
        source.resume()
    }

    @MainActor
    func checkAccess() -> Bool {
        if isValid() { return true }
        status.lost()
        return false
    }

    func isValid() -> Bool {
        mutex.withLock {
            guard !invalid else { return false }
            guard let identity else { return true } // No flock support.
            var info = stat()
            guard lstat(path, &info) == 0, identity == Identity(info),
                  stat(folder, &info) == 0, folderIdentity == Identity(info) else {
                invalid = true
                DispatchQueue.main.async { [status] in status.lost() }
                return false
            }
            return true
        }
    }

    private static func lockError(_ fd: Int32) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = LibraryWriter.simulatedLockError { return code }
        #endif
        return flock(fd, LOCK_EX | LOCK_NB) == 0 ? nil : errno
    }

    deinit {
        for source in watchers { source.cancel() }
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
    @MainActor var lockMessage: String? { lock.status.message }

    @MainActor
    func observeLockLoss(_ handler: @escaping () -> Void) {
        lock.status.onLoss = handler
    }

    @MainActor
    func canWrite() -> Bool { lock.checkAccess() }

    @MainActor
    func writeSideFile(_ data: Data, to url: URL) throws {
        guard canWrite() else { throw CocoaError(.fileWriteNoPermission) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard canWrite() else { throw CocoaError(.fileWriteNoPermission) }
        try data.write(to: url, options: .atomic)
    }

    let backupStatus: LibraryBackupStatus
    let backupURL: URL
    private var writtenGeneration: UInt64 = 0
    private var lastResult: Result<Void, Error> = .success(())

    @MainActor
    init(url: URL) {
        self.url = url
        lock = LibraryWriteLock(library: url)
        backupURL = url.deletingPathExtension().appendingPathExtension("backup.json")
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
    func backUpOriginal(_ data: Data) {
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
