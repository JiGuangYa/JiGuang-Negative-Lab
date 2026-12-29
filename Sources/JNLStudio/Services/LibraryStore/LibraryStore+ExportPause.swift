import Foundation
import JNLCore

extension StudioMessage {
    static let reviewExportFolder = StudioMessage("studio.reviewFolder", "导出文件夹不可用。请重新连接磁盘或选择其他文件夹。")
    static let exportFolderChanged = StudioMessage("studio.exportFolderChanged", "此位置已换成另一个文件夹。请重新连接原来的磁盘，或重新选择文件夹以确认使用新位置。")
}

/// A live choice. Only the URL is ever saved. New programmatic leaves
/// belong to their original parent until the leaf itself can be verified.
struct ExportDestination: Equatable, Sendable {
    let folder: URL
    var directory: ExportDirectory?
    var newParent: ExportDirectory?

    static func requested(_ folder: URL) -> Self {
        if let directory = try? ExportDirectory(folder) { return Self(folder: folder, directory: directory) }
        guard ExportTargets.existing(at: folder) == .nothing else { return Self(folder: folder) }
        return Self(folder: folder, newParent: try? ExportDirectory(folder.deletingLastPathComponent()))
    }

    /// A missing leaf can still be preflighted. No other missing directory
    /// grants permission to create anything.
    func checked() throws -> Self {
        if let directory {
            try directory.check(folder)
            return self
        }
        if let newParent {
            try newParent.check(folder.deletingLastPathComponent())
            if ExportTargets.existing(at: folder) == .nothing { return self }
        }
        return Self(folder: folder, directory: try ExportDirectory(folder))
    }

    static func problem(_ error: Error) -> StudioMessage {
        error is ExportDirectory.Changed ? .exportFolderChanged : .reviewExportFolder
    }
}

/// A problem shared by the waiting jobs. Kept separately from a single failed photo.
struct ExportPause: Codable, Hashable, Sendable {
    enum Reason: String, Codable { case space, folder, permission }
    let root: URL
    let reason: Reason

    init(missingDestinationOf job: ExportJob) {
        root = job.rootFolder
        reason = .folder
    }

    func message(_ count: Int) -> StudioMessage {
        switch reason {
        case .space: StudioMessage("studio.fullDisk", "磁盘已满，还有 %@ 个文件没有导出", count)
        case .folder: StudioMessage("studio.lostFolder", "找不到导出文件夹，还有 %@ 个文件没有导出", count)
        case .permission: StudioMessage("studio.deniedFolder", "无法写入导出文件夹，还有 %@ 个文件没有导出", count)
        }
    }

    static func isDirectory(_ folder: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory) && directory.boolValue
    }

    /// Only create roll and plan subfolders, one component at a time. A
    /// recursive mkdir could recreate a root that vanished after the check.
    static func prepare(_ directories: Set<URL>, in root: URL, identity: ExportDirectory) throws -> [URL: ExportDirectory] {
        let base = root.standardizedFileURL
        var prepared = [URL: ExportDirectory]()
        for folder in directories {
            let parts = folder.standardizedFileURL.pathComponents
            guard parts.starts(with: base.pathComponents) else { throw CocoaError(.fileWriteInvalidFileName) }
            var parent = base
            for part in parts.dropFirst(base.pathComponents.count) {
                parent.appendPathComponent(part, isDirectory: true)
                if !isDirectory(parent) {
                    try identity.check(base)
                    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                }
            }
            prepared[folder] = parent.path == base.path ? identity : try ExportDirectory(parent)
        }
        try identity.check(base)
        return prepared
    }

    init?(error: Error, job: ExportJob, encoding: Bool, freeWhileStaged: Int?) {
        root = job.rootFolder
        if error is ExportDirectory.Changed { reason = .folder; return }
        let folder = job.destinationURL.deletingLastPathComponent()
        var cause: NSError? = error as NSError
        for _ in 0..<5 {
            guard let e = cause else { break }
            cause = e.userInfo[NSUnderlyingErrorKey] as? NSError
            if e.domain == NSCocoaErrorDomain {
                if e.code == CocoaError.fileWriteOutOfSpace.rawValue { reason = .space; return }
                if [CocoaError.fileWriteNoPermission, .fileWriteVolumeReadOnly].contains(CocoaError.Code(rawValue: e.code)) {
                    reason = .permission; return
                }
            } else if e.domain == NSPOSIXErrorDomain {
                if e.code == Int(POSIXErrorCode.ENOSPC.rawValue) { reason = .space; return }
                if !encoding && [POSIXErrorCode.EACCES, .EPERM, .EROFS].contains(where: { Int($0.rawValue) == e.code }) {
                    reason = .permission; return
                }
            } else if e.domain == "Win32" {
                if [39, 112].contains(e.code) { reason = .space; return }
                if !encoding && [5, 19].contains(e.code) { reason = .permission; return }
                if !encoding && [3, 15, 21, 53, 1167].contains(e.code) { reason = .folder; return }
            }
        }
        // Some encoders discard the OS error. Probe the destination, not the source.
        guard Self.isDirectory(folder) else { reason = .folder; return }
        if !FileManager.default.isWritableFile(atPath: folder.path) { reason = .permission; return }
        if let freeWhileStaged, freeWhileStaged < 1_048_576 { reason = .space; return }
        return nil
    }
}

package extension LibraryStore {
    var isExportQueuePaused: Bool { isExportQueuePausedForSave || exportPause != nil }
    var exportPauseNotice: StudioMessage? { exportPause?.message(pendingExportCount) }

    func moveWaitingExports() {
        guard canWriteExportQueue, let pause = exportPause,
              let folder = platform.choose(.exportFolder(pause.root)).first?.standardizedFileURL else { return }
        guard let identity = try? ExportDirectory(folder) else { alert = .reviewExportFolder; return }
        guard acceptExportFolder(folder) else { return }
        let moving = exportJobs.indices.filter {
            exportJobs[$0].status == .queued && exportJobs[$0].rootFolder.path == pause.root.path
        }
        var targets = exportTargets(.replace)
        let ids = Set(moving.map { exportJobs[$0].id })
        targets.claimed = exportJobs.filter { !ids.contains($0.id) && !$0.status.isFinished }.map(\.destinationURL)
        var changes = [Int: ExportJob]()
        var prepared = [URL: ExportDirectory]()
        do {
            for index in moving {
                var job = exportJobs[index]
                let parent = job.destinationURL.deletingLastPathComponent().standardizedFileURL.pathComponents
                guard parent.starts(with: pause.root.pathComponents) else { throw CocoaError(.fileWriteInvalidFileName) }
                let directory = parent.dropFirst(pause.root.pathComponents.count).reduce(folder) {
                    $0.appendingPathComponent($1, isDirectory: true)
                }
                guard acceptExportFolder(directory) else { return }
                if prepared[directory] == nil {
                    prepared[directory] = try ExportPause.prepare([directory], in: folder, identity: identity)[directory]
                }
                let name = job.requestedName ?? job.destinationURL.deletingPathExtension().lastPathComponent
                guard !name.contains("/"), !name.contains("\\") else { throw CocoaError(.fileWriteInvalidFileName) }
                targets.policy = job.requestedPolicy ?? job.onSameName ?? .rename
                let (url, outcome) = targets.place(ExportRequest(photo: job.asset.id, folder: directory, baseName: name,
                                                                 pathExtension: job.recipe.fileExtension))
                job.exportRoot = folder
                job.destinationURL = url
                job.onSameName = targets.policy == .rename ? nil : targets.policy
                if case .renamed = outcome { job.onSameName = nil }
                if outcome == .skipped {
                    job.skipped = true
                    job.status = .completed
                    job.finishedAt = .now
                }
                changes[index] = job
            }
            try identity.check(folder)
        } catch is ExportDirectory.Changed {
            alert = .exportFolderChanged
            return
        } catch {
            alert = StudioMessage("studio.createFolder", "无法创建导出文件夹：%@", error.localizedDescription)
            return
        }
        for (index, job) in changes {
            exportJobs[index] = job
            exportDirectories[job.id] = prepared[job.destinationURL.deletingLastPathComponent()]
        }
        let destination = ExportDestination(folder: folder, directory: identity)
        if exportDestinationFolder?.standardizedFileURL.path == pause.root.path { exportDestination = destination }
        if previousExport?.folder.standardizedFileURL.path == pause.root.path {
            previousExport?.folder = folder
            previousExportDestination = destination
        }
        exportPause = nil
        if pendingExportCount == 0 { statusNotice = StudioMessage("studio.allSkipped", "同名文件都已存在，没有需要导出的照片") }
        saveExportQueue()
        startExportQueueIfNeeded()
    }
}
