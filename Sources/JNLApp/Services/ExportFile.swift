import Darwin
import Foundation

/// Only the staging name is disposable. Even a destination selected a moment
/// ago may already belong to another process.
struct ExportFile {
    private static let ownerAttribute = "com.jiguang.negative-lab.export-job"
    private static let prefix = ".jnl-export-"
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
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        close(descriptor)
    }

    func discardIfNeeded() {
        if !committed { unlink(temporaryURL.path) }
    }

    /// False means the caller must reserve and persist another destination.
    mutating func commit(to destination: URL) throws -> Bool {
        // Embedding XMP may replace the staging inode, so mark it afterwards.
        let owner = jobID.uuidString
        let result = owner.withCString {
            setxattr(temporaryURL.path, Self.ownerAttribute, $0, owner.utf8.count, 0, XATTR_NOFOLLOW)
        }
        guard result == 0 else { throw OwnershipError(code: errno) }
        try Task.checkCancellation()
        guard renamex_np(temporaryURL.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
            if errno == EEXIST { return false }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        committed = true
        return true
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

    private struct OwnershipError: LocalizedError {
        let code: Int32

        var errorDescription: String? {
            let reason = POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO).localizedDescription
            return "无法写入任务标记，请选择支持扩展属性的可写文件夹。\(reason)"
        }
    }
}
