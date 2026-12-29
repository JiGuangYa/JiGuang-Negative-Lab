import Foundation
import JNLCore

struct CardIntake: Sendable {
    var files: [URL]
    var folder: URL?
    var detail: StudioMessage = .empty
    var verified: [URL: Int64] = [:]

    static var failure: StudioMessage {
        StudioMessage("card.failed", safetyText("card.failed", "拷入或核对失败，未导入照片。请检查存储卡、磁盘空间和权限，选择卡外的文件夹重试。已核对的副本会保留。"))
    }

    /// Recheck the complete set, including the second destination and any
    /// already linked files, before telling the user the card can be removed.
    func failureAfterReading(_ assets: [FilmAsset], offline: Set<URL>) -> StudioMessage? {
        for (file, size) in verified {
            if Task.isCancelled { return nil }
            guard (try? CardCopy.size(file)) == size, FileManager.default.isReadableFile(atPath: file.path) else {
                return Self.failure
            }
        }
        if folder == nil {
            for asset in assets where !offline.contains(asset.url) {
                if Task.isCancelled { return nil }
                if !FileManager.default.isReadableFile(atPath: asset.url.path) { return .importUnavailable(asset.url) }
            }
        }
        return nil
    }

    var undoNotice: StudioMessage? {
        folder.map { StudioMessage("card.undo", safetyText("card.undo", "已撤销导入。原片副本仍在 %@。"), $0.path) }
    }
}

extension LibraryStore {
    /// Returning nil abandons this import. Never fall back to referencing the
    /// card after a cancelled dialog, disconnected drive or failed readback.
    func prepareCard(_ files: [URL], roll: FilmRoll?) async -> CardIntake? {
        let inspection = Task.detached { try CardSource.inspect(files) }
        do {
            guard let source = try await withTaskCancellationHandler(operation: { try await inspection.value },
                                                                     onCancel: { inspection.cancel() }) else {
                return CardIntake(files: files)
            }
            try Task.checkCancellation()
            let count = source.files.count
            let size = ByteCountFormatter.string(fromByteCount: source.bytes, countStyle: .file)
            let question = StudioPrompt(kind: .cardImport,
                title: StudioMessage("card.title", safetyText("card.title", "从存储卡导入 %@ 个文件？"), count),
                message: StudioMessage("card.detail", safetyText("card.detail", "共 %@，包括配对的 RAW 和 JPEG。拷入时会逐一核对，不改动存储卡。直接引用的照片在拔卡后会离线。"), size),
                accept: StudioMessage("card.copy", safetyText("card.copy", "拷到硬盘再导入")),
                alternative: StudioMessage("card.reference", safetyText("card.reference", "直接引用")))
            guard let choice = await askDuringImport(question), !Task.isCancelled else { return nil }
            if choice == StudioPrompt.alternativeAnswer { return CardIntake(files: files) }

            let key = "JNLCardDestination"
            let saved = platform.defaults.string(forKey: key).map { URL(fileURLWithPath: $0, isDirectory: true) }
            let name = roll?.name ?? ImportGroup.names(of: [source.files[0].deletingLastPathComponent()])[0]
            let folderTitle = safetyText("card.choose", "选择原片存放位置")
            var chosen: URL?
            if let saved {
                let reuse = StudioPrompt(kind: .cardImport,
                    title: StudioMessage("card.reuse", safetyText("card.reuse", "继续拷到上次的位置？")),
                    message: .literal(saved.path),
                    accept: StudioMessage("card.continue", safetyText("card.continue", "继续")),
                    alternative: StudioMessage("card.change", safetyText("card.change", "换个文件夹…")))
                guard let answer = await askDuringImport(reuse), !Task.isCancelled else { return nil }
                if answer != StudioPrompt.alternativeAnswer { chosen = saved }
            }
            guard let parent = chosen ?? platform.choose(.safetyFolder(folderTitle, saved)).first else { return nil }
            let free = await Task.detached { ExportTargets.freeBytes(at: parent) }.value
            let space = free.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                ?? safetyText("card.unknown", "未知")
            let component = ExportFilenameTemplate.sanitizedComponent(name)
            let path = parent.appendingPathComponent(component.isEmpty ? "JNL" : component).path
            let confirm = StudioPrompt(kind: .cardImport,
                title: StudioMessage("card.confirm", safetyText("card.confirm", "拷入 %@，可用空间 %@"), size, space),
                message: StudioMessage("card.where", safetyText("card.where", "存入 %@。重名文件不会被覆盖。取消后保留已核对的副本，下次导入可继续。"), path),
                accept: StudioMessage("card.start", safetyText("card.start", "开始拷入")),
                alternative: StudioMessage("card.second", safetyText("card.second", "再存一份…")))
            try Task.checkCancellation()
            guard let answer = await askDuringImport(confirm), !Task.isCancelled else { return nil }
            let second: URL?
            if answer == StudioPrompt.alternativeAnswer {
                guard let other = platform.choose(.safetyFolder(safetyText("card.other", "选择第二份副本的位置"), nil)).first else { return nil }
                second = other
            } else { second = nil }
            importState = ImportProgress(total: count)
            importState?.activity = "card.verifying"
            let progress: @MainActor @Sendable (Int, String) -> Void = { [weak self] i, file in
                self?.importState?.completed = i
                self?.importState?.filename = file
            }
            let work = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                let main = try CardCopy(source: source, parent: parent, name: name)
                let extra = try second.map { try CardCopy(source: source, parent: $0, name: name) }
                if let extra, extra.folder.path.lowercased() == main.folder.path.lowercased() {
                    throw CocoaError(.fileWriteFileExists)
                }
                var copies: [URL] = [], verified: [URL: Int64] = [:]
                for (index, file) in source.files.enumerated() {
                    await progress(index, file.lastPathComponent)
                    let result = try main.copy(file)
                    if verified[result] == nil { copies.append(result) }
                    verified[result] = source.sizes[file]
                    if let extra { verified[try extra.copy(file)] = source.sizes[file] }
                }
                try main.checkFolder()
                try extra?.checkFolder()
                return CardIntake(files: copies, folder: main.folder, verified: verified)
            }
            var ready = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            platform.defaults.set(parent.path, forKey: key)
            let known = Set(allAssets.filter { $0.trashedAt == nil }.map { $0.url.standardizedFileURL })
            ready.files.removeAll { known.contains($0.standardizedFileURL) }
            ready.detail = StudioMessage("card.verified", safetyText("card.verified", "，已核对 %@ 个文件，可以取出存储卡。副本保存在 %@"), count, path)
            return ready
        } catch {
            if !Task.isCancelled {
                alert = CardIntake.failure
            }
            return nil
        }
    }
}
