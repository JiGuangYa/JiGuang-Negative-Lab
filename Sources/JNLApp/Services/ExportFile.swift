import Darwin
import Foundation

/// Only the staging name is disposable. Even a destination selected a moment
/// ago may already belong to another process.
struct ExportFile {
    private static let ownerAttribute = "com.jiguang.negative-lab.export-job"
    private static let prefix = ".jnl-export-"
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var markerWriteError: Int32?
    @TaskLocal static var exclusiveRenameError: Int32?
    #endif
    private let jobID: UUID
    let temporaryURL: URL
    private var committed = false

    init(for job: ExportJob) throws {
        let folder = job.destinationURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        jobID = job.id
        // Leave room for ImageIO's XMP copy even with a long export template.
        temporaryURL = folder.appendingPathComponent("\(Self.prefix)\(job.id.uuidString)-image.\(job.recipe.fileExtension)")
        let descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard descriptor >= 0 else { throw Self.error(errno) }
        close(descriptor)
    }

    func discardIfNeeded() {
        if !committed { unlink(temporaryURL.path) }
    }

    /// False means the caller must reserve and persist another destination.
    mutating func commit(to destination: URL) throws -> Bool {
        // Embedding XMP may replace the staging inode, so mark it afterwards.
        // A missing marker only costs crash recovery. Storage errors still
        // put the integrity of the image itself in doubt.
        if let code = writeOwnerMarker(), [ENOSPC, EDQUOT, EIO, EROFS, ENXIO, ENODEV, ESTALE].contains(code) {
            throw Self.error(code)
        }
        try Task.checkCancellation()
        if let code = renameExclusively(to: destination) {
            if code == EEXIST { return false }
            guard Self.unsupported(code) else { throw Self.error(code) }
            guard try publishWithoutExclusiveRename(to: destination) else { return false }
        }
        committed = true
        return true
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

    private func publishWithoutExclusiveRename(to destination: URL) throws -> Bool {
        try Task.checkCancellation()
        if link(temporaryURL.path, destination.path) == 0 {
            // The destination is complete even if orphan cleanup has to wait.
            unlink(temporaryURL.path)
            return true
        }
        let code = errno
        if code == EEXIST { return false }
        guard Self.unsupported(code) || code == EPERM || code == EACCES else { throw Self.error(code) }

        // FAT and some shares have neither exclusive rename nor hard links.
        // lstat catches dangling symlinks too, but a creator racing the final
        // rename in this narrow window cannot be excluded on these volumes.
        try Task.checkCancellation()
        var info = stat()
        if lstat(destination.path, &info) == 0 { return false }
        guard errno == ENOENT else { throw Self.error(errno) }
        if rename(temporaryURL.path, destination.path) == 0 { return true }
        if errno == EEXIST { return false }
        throw Self.error(errno)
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

    /// No queue worker has started yet. Staging files from interrupted jobs
    /// and orphans from jobs that are no longer running are both disposable.
    static func removeStaleFiles(for jobs: [ExportJob]) {
        let folders = Dictionary(grouping: jobs) { $0.destinationURL.deletingLastPathComponent() }
        for (folder, jobs) in folders {
            let destinations = Set(jobs.map(\.filename))
            let running = Set(jobs.lazy.filter { $0.status == .running }.map(\.filename))
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where name.hasPrefix(".jnl-") && !destinations.contains(name) {
                if suffix(of: name, after: prefix) == nil {
                    guard let target = suffix(of: name, after: ".jnl-metadata-"),
                          running.contains(target) || suffix(of: target, after: prefix) != nil else { continue }
                }
                // Never recursively remove a directory that resembles a file.
                unlink(folder.appendingPathComponent(name).path)
            }
        }
    }

    private static func suffix(of name: String, after prefix: String) -> String? {
        guard name.hasPrefix(prefix) else { return nil }
        let tail = name.dropFirst(prefix.count)
        guard UUID(uuidString: String(tail.prefix(36))) != nil,
              tail.dropFirst(36).first == "-", !tail.dropFirst(37).isEmpty else { return nil }
        return String(tail.dropFirst(37))
    }
}
