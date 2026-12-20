import Darwin
import Foundation
import Synchronization

/// Even a destination selected a moment ago may already belong to another process.
struct ExportFile {
    private static let ownerAttribute = "com.jiguang.negative-lab.export-job"
    private static let prefix = ".jnl-export-"
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var markerWriteError: Int32?
    @TaskLocal static var exclusiveRenameError: Int32?
    @TaskLocal static var hardLinkError: Int32?
    @TaskLocal static var beforeFallbackRename: (@Sendable (URL) throws -> Void)?
    #endif
    private let jobID: UUID
    let temporaryURL: URL
    private var claim: StagingClaim?

    // ImageIO may replace the staging inode. Track the job across that change
    // so a second worker cannot mistake an active export for a crashed one.
    private final class StagingClaim {
        static let active = Mutex(Set<UUID>())
        let id: UUID

        init(_ id: UUID) throws {
            guard Self.active.withLock({ $0.insert(id).inserted }) else { throw ExportFile.error(EEXIST) }
            self.id = id
        }

        deinit {
            _ = Self.active.withLock { $0.remove(id) }
        }
    }

    init(for job: ExportJob, attemptID: UUID = UUID()) throws {
        let folder = job.destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        jobID = job.id
        // A new writer may recover this job while the old encoder is still running.
        let stem = "\(Self.prefix)\(job.id.uuidString)-"
        let image = "image.\(job.recipe.fileExtension)"
        temporaryURL = folder.appendingPathComponent("\(stem)\(attemptID.uuidString)-\(image)")
        claim = try StagingClaim(jobID)
        // Startup may have missed the pre-attempt layout on an offline volume.
        let legacy = folder.appendingPathComponent(stem + image).path
        var info = stat()
        if lstat(legacy, &info) == 0, info.st_mode & S_IFMT == S_IFREG {
            unlink(legacy)
        }
        let descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard descriptor >= 0 else { throw Self.error(errno) }
        close(descriptor)
    }

    func discardIfNeeded() {
        if claim != nil { unlink(temporaryURL.path) }
    }

    /// False means the caller must reserve and persist another destination.
    mutating func commit(to destination: URL, canPublish: () -> Bool = { true }) throws -> Bool {
        try Self.checkPublication(canPublish)
        // Embedding XMP may replace the staging inode, so mark it afterwards.
        // A missing marker only costs crash recovery. Storage errors still
        // put the integrity of the image itself in doubt.
        if let code = writeOwnerMarker(), [ENOSPC, EDQUOT, EIO, EROFS, ENXIO, ENODEV, ESTALE].contains(code) {
            throw Self.error(code)
        }
        try Self.checkPublication(canPublish)
        if let code = renameExclusively(to: destination) {
            if code == EEXIST { return false }
            guard Self.unsupported(code) else { throw Self.error(code) }
            guard try publishWithoutExclusiveRename(to: destination, canPublish: canPublish) else { return false }
        }
        claim = nil
        return true
    }

    // File-system notifications can be queued behind this synchronous commit.
    private static func checkPublication(_ canPublish: () -> Bool) throws {
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
    }

    private func writeOwnerMarker() -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.markerWriteError { return code }
        #endif
        // FAT emulates xattrs with AppleDouble files visible on other systems.
        var volume = statfs()
        if statfs(temporaryURL.path, &volume) == 0 {
            let type = withUnsafeBytes(of: volume.f_fstypename) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if type == "exfat" || type == "msdos" { return nil }
        }
        let owner = jobID.uuidString
        return owner.withCString {
            setxattr(temporaryURL.path, Self.ownerAttribute, $0, owner.utf8.count, 0, XATTR_NOFOLLOW) == 0 ? nil : errno
        }
    }

    private func renameExclusively(to destination: URL) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.exclusiveRenameError { return code }
        #endif
        return renamex_np(temporaryURL.path, destination.path, UInt32(RENAME_EXCL)) == 0 ? nil : errno
    }

    private func linkError(to destination: URL) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.hardLinkError { return code }
        #endif
        return link(temporaryURL.path, destination.path) == 0 ? nil : errno
    }

    private func publishWithoutExclusiveRename(to destination: URL, canPublish: () -> Bool) throws -> Bool {
        try Self.checkPublication(canPublish)
        guard let code = linkError(to: destination) else {
            // The destination is complete even if orphan cleanup has to wait.
            unlink(temporaryURL.path)
            return true
        }
        if code == EEXIST { return false }
        guard Self.unsupported(code) || code == EPERM || code == EACCES else { throw Self.error(code) }

        // Reserve the name against exclusive creators without copying the image
        // over the network again. A non-exclusive writer can still overwrite
        // the placeholder or replace it between the identity check and rename.
        try Self.checkPublication(canPublish)
        let path = destination.path
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw Self.error(errno)
        }
        var published = false
        defer {
            if !published, (try? Self.matches(descriptor, at: path)) == true { unlink(path) }
            close(descriptor)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.write(contentsOf: Self.placeholder(for: jobID))
        guard fsync(descriptor) == 0 else { throw Self.error(errno) }
        #if JNL_STORE_DIAGNOSTICS
        try Self.beforeFallbackRename?(destination)
        #endif
        try Self.checkPublication(canPublish)
        guard try Self.matches(descriptor, at: path) else { return false }
        guard rename(temporaryURL.path, path) == 0 else {
            if errno == EEXIST { return false }
            throw Self.error(errno)
        }
        published = true
        return true
    }

    private static func matches(_ descriptor: Int32, at path: String) throws -> Bool {
        var held = stat(), current = stat()
        guard fstat(descriptor, &held) == 0 else { throw error(errno) }
        guard lstat(path, &current) == 0 else {
            if errno == ENOENT { return false }
            throw error(errno)
        }
        return held.st_dev == current.st_dev && held.st_ino == current.st_ino
    }

    private static func placeholder(for jobID: UUID) -> Data {
        Data("JNL export placeholder \(jobID.uuidString)\n".utf8)
    }

    private static func removeInterruptedPlaceholder(for job: ExportJob) {
        let path = job.destinationURL.path
        let marker = placeholder(for: job.id)
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == marker.count else { return }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        // Read one extra byte so a file with only a matching prefix survives.
        var bytes = [UInt8](repeating: 0, count: marker.count + 1)
        guard read(descriptor, &bytes, marker.count + 1) == marker.count,
              bytes.prefix(marker.count).elementsEqual(marker),
              (try? matches(descriptor, at: path)) == true else { return }
        unlink(path)
    }

    private static func unsupported(_ code: Int32) -> Bool {
        [ENOTSUP, EOPNOTSUPP, ENOSYS, EINVAL].contains(code)
    }

    private static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    static func wasCommitted(_ job: ExportJob) -> Bool {
        let owner = job.id.uuidString
        var bytes = [UInt8](repeating: 0, count: owner.utf8.count)
        let count = getxattr(job.destinationURL.path, ownerAttribute, &bytes, owner.utf8.count, 0, XATTR_NOFOLLOW)
        return count == bytes.count && bytes.elementsEqual(owner.utf8)
    }

    /// A different queue may still be rendering into this shared folder.
    static func removeStaleFiles(for jobs: [ExportJob]) {
        let active = StagingClaim.active.withLock { $0 }
        let known = Set(jobs.map(\.id))
        let cutoff = time(nil) - 24 * 3600
        let folders = Dictionary(grouping: jobs) { $0.destinationURL.deletingLastPathComponent() }
        for (folder, jobs) in folders {
            let destinations = Set(jobs.map(\.filename))
            let interrupted = jobs.filter { $0.status == .running && !active.contains($0.id) }
            for job in interrupted { removeInterruptedPlaceholder(for: job) }
            let legacyTargets = Set(interrupted.map(\.filename))
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where name.hasPrefix(".jnl-") && !destinations.contains(name) {
                // The outer XMP UUID is random. Older queues embedded XMP
                // directly into the destination, before staging was added.
                let target = parts(of: name, after: ".jnl-metadata-")?.suffix
                let owner = parts(of: target ?? name, after: prefix)
                let path = folder.appendingPathComponent(name).path
                var info = stat()
                guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
                if let owner {
                    // Only a legacy name belongs to the job alone. Another
                    // process may still be writing its own attempt or XMP.
                    let legacy = parts(of: owner.suffix, after: "") == nil
                    guard !active.contains(owner.id),
                          (legacy && known.contains(owner.id)) || info.st_mtimespec.tv_sec < cutoff else { continue }
                } else {
                    guard let target, legacyTargets.contains(target) else { continue }
                }
                unlink(path)
            }
        }
    }

    private static func parts(of name: String, after prefix: String) -> (id: UUID, suffix: String)? {
        guard name.hasPrefix(prefix) else { return nil }
        let tail = name.dropFirst(prefix.count)
        guard let id = UUID(uuidString: String(tail.prefix(36))),
              tail.dropFirst(36).first == "-", !tail.dropFirst(37).isEmpty else { return nil }
        return (id, String(tail.dropFirst(37)))
    }
}
