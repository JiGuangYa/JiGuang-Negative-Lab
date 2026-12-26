import Foundation
import JNLCore

package struct ArchiveStatus: Codable, Sendable {
    package var folder: String?
    package var last: Date?
    package var sameVolume = false
    package var overdue = false
    package var busy = false
    package var pending = false
}

struct ArchiveLocation: Codable, Sendable {
    let folder: URL
    let owner: UUID
    var last: Date
    let sameVolume: Bool

    // A drive letter or mount point can be reused for a different disk.
    var marker: URL { folder.appendingPathComponent(".jnl-backup-\(owner.uuidString)") }
    var connected: Bool { (try? Data(contentsOf: marker)) == Data(owner.uuidString.utf8) }

    func due(_ now: Date) -> Bool { !Calendar.current.isDate(last, inSameDayAs: now) }
    func overdue(_ now: Date) -> Bool { now.timeIntervalSince(last) >= 7 * 86400 }
}

package extension LibraryStore {
    private var archiveKey: String {
        "JNLBackup." + LibraryJournal.checksum(Data(storage.library.path.utf8))
    }

    internal func startArchiveSchedule() {
        if let data = platform.defaults.data(forKey: archiveKey),
           let saved = try? JSONDecoder().decode(ArchiveLocation.self, from: data) {
            archiveLocation = saved
            archive = ArchiveStatus(folder: saved.folder.path, last: saved.last, sameVolume: saved.sameVolume)
            backupIfDue()
            scheduleNextCheck()
        }
    }

    private func scheduleNextCheck() {
        archiveTimer?.cancel()
        archiveTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3600)) } catch { break }
                guard let self else { break }
                backupIfDue()
            }
        }
    }

    internal func backupIfDue(now: Date = .now) {
        guard let location = archiveLocation, location.due(now),
              archiveRetry.map({ $0 <= now }) ?? true, canPerform(.backupNow) else { return }
        writeArchive(to: location.folder, automatic: true, now: now)
    }

    func stopDailyBackup() {
        guard !archive.busy else { return }
        archiveTimer?.cancel()
        archiveLocation = nil
        archiveRetry = nil
        archive = ArchiveStatus(pending: archive.pending)
        platform.defaults.removeObject(forKey: archiveKey)
    }

    func chooseBackupFolder() {
        guard canPerform(.backupNow),
              let folder = platform.choose(.safetyFolder(safetyText("archive.choose", "选择备份文件夹…"), archiveLocation?.folder)).first else { return }
        writeArchive(to: folder, choosing: true)
    }

    internal func backUpNow() {
        if let folder = archiveLocation?.folder { writeArchive(to: folder) }
        else { chooseBackupFolder() }
    }

    private func writeArchive(to folder: URL, automatic: Bool = false, choosing: Bool = false, now: Date = .now) {
        guard canPerform(.backupNow), libraryWriter.canWrite() else { return }
        let prior = archiveLocation
        let current = prior?.folder.standardizedFileURL == folder.standardizedFileURL ? prior : nil
        var queue = ExportQueueDocument(lastRecipe: exportRecipe, jobs: exportJobs)
        queue.pause = exportPause
        queue.previous = previousExport
        let snapshot = ArchiveSnapshot(rolls: rolls, presets: customDevelopmentPresets, templates: customFilmStripTemplates,
                                       looks: customColorLooks, albums: smartAlbums, photoAlbums: photoAlbums,
                                       rigs: scanRigs, queue: queue)
        let local = libraryFolderURL
        archive.busy = true
        if !automatic { statusNotice = StudioMessage("archive.busy", safetyText("archive.busy", "正在核对备份…")) }
        archiveTask = Task { [weak self, libraryWriter] in
            let work = Task.detached(priority: .utility) { () throws -> ArchiveLocation in
                try Task.checkCancellation()
                var location: ArchiveLocation
                if let current, current.connected {
                    location = current
                } else {
                    guard choosing else { throw CocoaError(.fileNoSuchFile) }
                    location = ArchiveLocation(folder: folder, owner: UUID(), last: now,
                                               sameVolume: try VerifiedStorage.volume(folder) == VerifiedStorage.volume(local))
                    try VerifiedStorage.write(Data(location.owner.uuidString.utf8), to: location.marker, replace: false)
                }
                let copy = try LibraryArchive(snapshot: snapshot, owner: location.owner, date: now)
                try copy.save(in: folder, allowed: { libraryWriter.holdsLock() && location.connected && !Task.isCancelled })
                location.last = now
                return location
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self else { return }
            archive.busy = false
            archiveTask = nil
            switch result {
            case .success(let saved):
                archiveLocation = saved
                archive = ArchiveStatus(folder: saved.folder.path, last: now, sameVolume: saved.sameVolume)
                platform.defaults.set(try? JSONEncoder().encode(saved), forKey: archiveKey)
                archiveRetry = nil
                if choosing { scheduleNextCheck() }
                if !automatic { statusNotice = StudioMessage("archive.saved", safetyText("archive.saved", "已核对并保存图库备份。")) }
            case .failure:
                archiveRetry = now.addingTimeInterval(60)
                if !automatic { archiveFailure() }
                else if prior?.overdue(now) == true && !archive.overdue {
                    archive.overdue = true
                    statusNotice = StudioMessage("archive.overdue", safetyText("archive.overdue", "已一周未能备份，请连接备份硬盘并检查剩余空间。"))
                }
            }
        }
    }

    private func archiveFailure() {
        if Task.isCancelled {
            statusNotice = StudioMessage("archive.cancelled", safetyText("archive.cancelled", "已取消备份操作。"))
        } else {
            let reason = StudioMessage("archive.failed", safetyText("archive.failed", "无法写入或核对备份。请检查备份文件夹、磁盘空间和权限。"))
            alert = reason
            statusNotice = reason
        }
    }

    internal func chooseRestoreArchive() {
        guard canPerform(.restoreArchive),
              let url = platform.choose(.safetyFolder(safetyText("archive.pick", "选择带日期的 JNL 备份文件夹"), archiveLocation?.folder)).first else { return }
        let prompt = StudioPrompt(kind: .restoreArchive,
            title: StudioMessage("archive.confirm", safetyText("archive.confirm", "从“%@”恢复图库？"), url.lastPathComponent),
            message: StudioMessage("archive.detail", safetyText("archive.detail", "下次打开 JNL 时，先保留当前图库的副本，再替换图库、预设、分帧模板、LUT、相簿、翻拍台设置和导出队列。未完成的导出会取消。原片不受影响。")),
            accept: StudioMessage("archive.accept", safetyText("archive.accept", "下次打开时恢复")), warning: true)
        platform.prompt(prompt) { [weak self] answer in
            if answer != nil { self?.prepareArchive(from: url) }
        }
    }

    private func prepareArchive(from url: URL?) {
        guard !archive.busy, libraryWriter.canWrite(), url == nil ? archive.pending : canPerform(.restoreArchive) else { return }
        archive.busy = true
        statusNotice = StudioMessage("archive.busy", safetyText("archive.busy", "正在核对备份…"))
        archiveTask = Task { [weak self, libraryWriter, storage] in
            let work = Task.detached {
                if let url {
                    try LibraryArchive(reading: url).stage(at: storage, allowed: libraryWriter.holdsLock)
                } else {
                    guard libraryWriter.holdsLock() else { throw CocoaError(.fileWriteNoPermission) }
                    try LibraryArchive.discardPending(at: storage)
                }
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            guard let self else { return }
            archiveTask = nil
            archive.busy = false
            switch result {
            case .success:
                archive.pending = url != nil
                statusNotice = url != nil
                    ? StudioMessage("archive.pending", safetyText("archive.pending", "备份已核对。请退出并重新打开 JNL 以恢复图库。"))
                    : StudioMessage("archive.discarded", safetyText("archive.discarded", "已取消恢复图库。"))
            case .failure: archiveFailure()
            }
        }
    }

    func cancelArchive() {
        if archive.busy { archiveTask?.cancel() }
        else if archive.pending { prepareArchive(from: nil) }
    }
}
