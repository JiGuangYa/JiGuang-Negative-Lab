import Foundation
import JNLCore

/// A problem shared by the waiting jobs. Kept separately from a single failed photo.
struct ExportPause: Codable, Hashable, Sendable {
    enum Reason: String, Codable { case space, folder, permission }
    let root: URL
    let reason: Reason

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

    init?(error: Error, job: ExportJob, encoding: Bool, freeWhileStaged: Int?) {
        root = job.rootFolder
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
        guard acceptExportFolder(folder) else { return }
        let moving = exportJobs.indices.filter {
            exportJobs[$0].status == .queued && exportJobs[$0].rootFolder.path == pause.root.path
        }
        var targets = exportTargets(.replace)
        let ids = Set(moving.map { exportJobs[$0].id })
        targets.claimed = exportJobs.filter { !ids.contains($0.id) && !$0.status.isFinished }.map(\.destinationURL)
        var changes = [Int: ExportJob]()
        do {
            for index in moving {
                var job = exportJobs[index]
                let parent = job.destinationURL.deletingLastPathComponent().standardizedFileURL.pathComponents
                guard parent.starts(with: pause.root.pathComponents) else { throw CocoaError(.fileWriteInvalidFileName) }
                let directory = parent.dropFirst(pause.root.pathComponents.count).reduce(folder) {
                    $0.appendingPathComponent($1, isDirectory: true)
                }
                guard acceptExportFolder(directory) else { return }
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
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
        } catch {
            alert = StudioMessage("studio.createFolder", "无法创建导出文件夹：%@", error.localizedDescription)
            return
        }
        for (index, job) in changes { exportJobs[index] = job }
        if exportDestinationFolder?.standardizedFileURL.path == pause.root.path { exportDestinationFolder = folder }
        if previousExport?.folder.standardizedFileURL.path == pause.root.path { previousExport?.folder = folder }
        exportPause = nil
        if pendingExportCount == 0 { statusNotice = StudioMessage("studio.allSkipped", "同名文件都已存在，没有需要导出的照片") }
        saveExportQueue()
        startExportQueueIfNeeded()
    }
}
