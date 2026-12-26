import Foundation
import JNLCore

extension RollPackageError: StudioMessageError {
    package var notice: StudioMessage {
        switch self {
        case .damaged: StudioMessage("package.damaged", safetyText("package.damaged", "胶卷包已损坏或不完整。"))
        case .newer: StudioMessage("package.newer", safetyText("package.newer", "这个胶卷包由更新版本的 JNL 制作，请先更新 JNL。"))
        case .original(let name):
            StudioMessage("package.original", safetyText("package.original", "“%@”无法读取、在读取时有改动，或者超过 4 GB。"), name)
        case .empty: StudioMessage("package.empty", safetyText("package.empty", "这卷里没有照片。"))
        }
    }

    package var errorDescription: String? { notice.text }
}

extension LibraryStore {
    private static func size(_ bytes: Int64) -> String {
        let tenths = (Double(bytes) / 100_000).rounded() / 10
        if tenths >= 1_000 { return "\((tenths / 100).rounded() / 10) GB" }
        return "\(max(0.1, tenths)) MB"
    }

    /// Reports from the thread that works on the files.
    private func packageProgress(_ id: UUID) -> RollPackage.Progress {
        { [weak self] completed, total, name in
            Task { @MainActor in
                guard let self, self.importID == id, self.importState != nil else { return }
                self.importState?.completed = completed
                self.importState?.total = total
                self.importState?.filename = name
            }
        }
    }

    // MARK: Packaging

    func packageRoll(_ rollID: UUID) async {
        guard !refuseDuringBatch("打包胶卷"), !refuseDuringImport(), activeRoll(rollID) != nil else { return }
        finishSpatialEditing(silent: true)
        await withImportProgress { [self] id in await writePackage(rollID, id: id) }
    }

    private func writePackage(_ rollID: UUID, id: UUID) async {
        importState?.activity = "package.writing"
        guard let roll = activeRoll(rollID) else { return }
        let originals = Set(roll.assets.filter { $0.trashedAt == nil }.map(\.url))
        // Asking a network drive for its files takes a while.
        let present = await Task.detached { () -> [URL: Int64] in
            var result: [URL: Int64] = [:]
            for url in originals { result[url] = try? CardCopy.size(url.resolvingSymlinksInPath()) }
            return result
        }.value
        guard !Task.isCancelled else { return packagingCancelled() }

        let title = StudioMessage("package.askTitle", safetyText("package.askTitle", "打包“%@”？"), roll.name)
        let only = StudioMessage("package.without", safetyText("package.without", "只打包调整…"))
        var prompt = StudioPrompt(kind: .packageRoll, title: title, accept: only)
        if present.isEmpty {
            prompt.message = StudioMessage("package.askNone", safetyText("package.askNone", "文件里有照片的调整、版本、评分、备注和用到的 LUT。原片都不在线，无法一起打包。"))
        } else {
            prompt = StudioPrompt(kind: .packageRoll, title: title,
                                  accept: StudioMessage("package.withOriginals", safetyText("package.withOriginals", "连同原片…")), alternative: only)
            prompt.message = StudioMessage("package.askDetail",
                safetyText("package.askDetail", "文件里有照片的调整、版本、评分、备注和用到的 LUT。连同原片（%@ 个，%@）打包后，只靠这个文件就能接着做。"),
                present.count, Self.size(present.values.reduce(0, +)))
            if present.count < originals.count {
                prompt.message += StudioMessage("package.askOffline", safetyText("package.askOffline", "有 %@ 个原片离线，只打包它们的调整。"),
                                                originals.count - present.count)
            }
        }
        guard let answer = await askDuringImport(prompt), !Task.isCancelled else { return }
        let included = present.isEmpty || answer == StudioPrompt.alternativeAnswer ? [] : Set(present.keys)
        guard let folder = platform.choose(.exportFolder(exportDestinationFolder)).first else { return }
        // Whatever was changed while the question stood is in as well.
        guard let current = activeRoll(rollID) else { return }
        let looks = customColorLooks, progress = packageProgress(id), start = uptime()
        importState?.total = included.isEmpty ? nil : included.count
        let work = Task.detached(priority: .userInitiated) {
            try RollPackage.write(current, looks: looks, originals: included, in: folder, progress: progress)
        }
        let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
        endImport(id)
        switch result {
        case .success(let url):
            statusNotice = StudioMessage("package.saved", safetyText("package.saved", "胶卷包已保存：%@"), url.lastPathComponent)
            finished(since: start, StudioMessage("shell.package", safetyText("shell.package", "胶卷包已保存"))) { $0.platform.reveal(url) }
        case .failure(let error):
            if error is CancellationError { return packagingCancelled() }
            alert = StudioMessage("package.failed", safetyText("package.failed", "胶卷包没有保存：")) + .failure(error)
            finished(since: start, StudioMessage("shell.packagefailed", safetyText("shell.packagefailed", "胶卷包没有保存")))
        }
    }

    private func packagingCancelled() {
        statusNotice = StudioMessage("package.cancelled", safetyText("package.cancelled", "已取消打包"))
    }

    // MARK: Opening

    /// Always a roll of its own, never merged into one that is there.
    func importRollPackage(_ url: URL, id: UUID) async {
        importState?.activity = "package.reading"
        var unpacked: URL?
        do {
            guard try await openPackage(url, id: id, unpacked: &unpacked) else {
                if let unpacked { try? FileManager.default.removeItem(at: unpacked) }
                endImport(id)
                statusNotice = StudioMessage("studio.importCancelled", "已取消导入")
                return
            }
        } catch {
            // The originals of a roll that did not arrive are of no use.
            if let unpacked { try? FileManager.default.removeItem(at: unpacked) }
            endImport(id)
            if error is CancellationError {
                statusNotice = StudioMessage("studio.importCancelled", "已取消导入")
            } else {
                alert = StudioMessage("package.openFailed", safetyText("package.openFailed", "“%@”没有导入："), url.lastPathComponent) + .failure(error)
            }
        }
    }

    private func detached<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        let work = Task.detached(priority: .userInitiated, operation: operation)
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// False when the user gave up.
    private func openPackage(_ url: URL, id: UUID, unpacked: inout URL?) async throws -> Bool {
        let package = try await detached { try RollPackage(reading: url) }
        var roll = package.roll
        let beside = url.deletingLastPathComponent()
        var found: [String: URL] = [:]
        if !package.contained.isEmpty {
            let answer = await askDuringImport(StudioPrompt(kind: .unpackRoll,
                title: StudioMessage("package.unpackTitle", safetyText("package.unpackTitle", "“%@”的原片存到哪里？"), roll.name),
                message: StudioMessage("package.unpackDetail", safetyText("package.unpackDetail", "包里有 %@ 个原片（%@）。JNL 会新建一个文件夹存放，并把胶卷链接过去。"),
                                       package.contained.count, Self.size(package.bytes)),
                accept: StudioMessage("package.beside", safetyText("package.beside", "存在胶卷包旁边")),
                alternative: StudioMessage("package.choose", safetyText("package.choose", "选择文件夹…"))))
            guard let answer else { return false }
            var parent = beside
            if answer == StudioPrompt.alternativeAnswer {
                guard let chosen = platform.choose(.exportFolder(nil)).first else { return false }
                parent = chosen
            }
            try Task.checkCancellation()
            let folder = Self.newFolder(RollPackage.fileName(roll.name), in: parent), progress = packageProgress(id)
            importState?.total = package.contained.count
            found = try await detached { try package.extract(into: folder, progress: progress) }
            unpacked = folder
            roll.sourceFolder = folder
        }

        for index in roll.assets.indices {
            let path = package.files[roll.assets[index].id]!
            if let original = found[path] {
                roll.assets[index].url = original
                roll.assets[index].refreshFileInfo()
            } else {
                roll.assets[index].url = (unpacked ?? beside).appendingPathComponent(path)
            }
        }
        guard try await findOriginals(for: &roll, having: Set(found.values), beside: beside, id: id) else { return false }

        await awaitBatch()
        try Task.checkCancellation()
        guard takeLooks(package.looks, for: &roll) else { return false }
        let known = Set(rolls.map(\.id)), numbers = Dictionary(uniqueKeysWithValues: roll.assets.map { ($0.id, UUID()) })
        // Photos that were left out of the package keep one number as well.
        var others: [UUID: UUID] = [:]
        for index in roll.assets.indices {
            roll.assets[index].renumber { old in
                if let new = numbers[old] ?? others[old] { return new }
                let new = UUID()
                others[old] = new
                return new
            }
        }
        repeat { roll.id = UUID() } while known.contains(roll.id)
        guard registerUndo("导入胶卷包") else { return false }
        rolls.append(roll)
        unpacked = nil
        selectedRollID = roll.id
        importedPhotos = roll.assets.map(\.id)
        importedOneRoll = true
        endImport(id)
        selectedSection = .roll
        let firstID = filteredAssets.first?.id
        selectedAssetID = firstID
        selectedAssetIDs = Set(firstID.map { [$0] } ?? [])
        selectionAnchorID = firstID
        isShowingOriginal = false
        thumbnails.removeAll(keepingCapacity: true)
        saveLibrary()
        recordEvent(.imported, source: url)
        var notice = StudioMessage("package.imported", safetyText("package.imported", "已导入“%@”，共 %@ 张"), roll.name, roll.assets.count)
        let offline = roll.assets.count { !FileManager.default.fileExists(atPath: $0.url.path) }
        if offline > 0 { notice += StudioMessage("package.offline", safetyText("package.offline", "，其中 %@ 张没有原片"), offline) }
        statusNotice = notice
        await showOpenedCollection(firstID: firstID, emptyMessage: notice)
        repeatAnswer(notice)
        return true
    }

    /// Looks beside the package and in the library, then asks for a folder
    /// until all are there or the user leaves it at that.
    private func findOriginals(for roll: inout FilmRoll, having present: Set<URL>, beside: URL, id: UUID) async throws -> Bool {
        var missing = Set(roll.assets.filter { !present.contains($0.url) }.map(\.id))
        guard !missing.isEmpty else { return true }
        let names = Set(roll.assets.filter { missing.contains($0.id) }.map { $0.url.lastPathComponent.lowercased() })
        let library = allAssets.map(\.url).filter { names.contains($0.lastPathComponent.lowercased()) }
        let near = roll.assets.filter { missing.contains($0.id) }.flatMap { [$0.url, beside.appendingPathComponent($0.url.lastPathComponent)] }
        var files = try await detached { Array(Set(near + library)).filter { FileManager.default.fileExists(atPath: $0.path) } }
        while true {
            if !files.isEmpty {
                let waiting = roll.assets.filter { missing.contains($0.id) }
                let result = await pipeline.relinkedSources(for: waiting, among: files, flatFieldProfile: roll.flatFieldProfile) { [weak self] name in
                    self?.importState?.filename = name
                }
                try Task.checkCancellation()
                for index in roll.assets.indices {
                    guard let match = result.matches[roll.assets[index].id] else { continue }
                    roll.assets[index].adopt(match)
                    missing.remove(roll.assets[index].id)
                }
            }
            if roll.sourceFolder == nil {
                roll.sourceFolder = roll.assets.first { !missing.contains($0.id) }?.url.deletingLastPathComponent()
            }
            guard !missing.isEmpty else { return true }
            let answer = await askDuringImport(StudioPrompt(kind: .missingOriginals,
                title: StudioMessage("package.missingTitle", safetyText("package.missingTitle", "还差 %@ 张原片：“%@”"), missing.count, roll.name),
                message: StudioMessage("package.missingDetail",
                    safetyText("package.missingDetail", "%@ / %@ 张照片找到了原片。请选择其余原片所在的文件夹，或者先导入，以后再找。"),
                    roll.assets.count - missing.count, roll.assets.count),
                accept: StudioMessage("package.choose", safetyText("package.choose", "选择文件夹…")),
                alternative: StudioMessage("package.later", safetyText("package.later", "先导入，以后再找"))))
            guard let answer else { return false }
            if answer == StudioPrompt.alternativeAnswer { return true }
            try Task.checkCancellation()
            // Closing the picker leads back to the question.
            guard let folder = platform.choose(.relink(roll.name)).first else { files = []; continue }
            importState?.activity = "studio.locating"
            files = try await detached {
                Self.expandURL(URL(fileURLWithPath: folder.path, isDirectory: true)).filter { names.contains($0.lastPathComponent.lowercased()) }
            }
            importState?.activity = "package.reading"
        }
    }

    /// Adds the LUTs the library does not have. The same LUT is not added twice.
    private func takeLooks(_ looks: [ColorLook], for roll: inout FilmRoll) -> Bool {
        var staged = customColorLooks, places: [UUID: UUID] = [:]
        let used = roll.assets.reduce(into: Set<UUID>()) { $0.formUnion(RollPackage.usedLooks($1)) }
        for look in looks where used.contains(look.id) {
            if let own = staged.first(where: { $0.cube == look.cube }) {
                places[look.id] = own.id
                continue
            }
            var look = look
            let old = look.id
            if staged.contains(where: { $0.id == old }) { look.id = UUID() }
            look.name = staged.uniqueColorLookName(base: String(look.name.prefix(200)))
            look.importedAt = .now
            places[old] = look.id
            staged.append(look)
        }
        if staged.count != customColorLooks.count {
            guard canEditSideFile(.looks) else { return false }
            staged.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            guard saveSideFile(ColorLookDocument(looks: staged), as: .looks) else { return false }
            customColorLooks = staged
        }
        func place(_ adjustments: inout FilmAdjustments) { adjustments.colorLookID = adjustments.colorLookID.flatMap { places[$0] } }
        for index in roll.assets.indices {
            place(&roll.assets[index].adjustments)
            for snapshot in (roll.assets[index].snapshots ?? []).indices { place(&roll.assets[index].snapshots![snapshot].adjustments) }
            if var other = roll.assets[index].otherDevelopment {
                place(&other.adjustments)
                roll.assets[index].otherDevelopment = other
            }
        }
        return true
    }
}

private extension FilmAsset {
    /// The unpacked file is the same byte for byte; only its date may be
    /// rounded by the drive it is on now.
    mutating func refreshFileInfo() {
        originalFileInfo = originalFileInfo?.dated(as: url)
    }

    /// A copy whose length and date agree is the same scan, also when the
    /// drive keeps coarser times. Anything else is measured again.
    mutating func adopt(_ match: SourceRelinking.Match) {
        if let old = originalFileInfo, old.byteCount != nil, old.byteCount == match.info.byteCount,
           old.width == match.info.width, old.height == match.info.height,
           let before = old.modifiedAt, let now = match.info.modifiedAt, abs(before.timeIntervalSince(now)) <= 2 {
            url = match.url
            originalFileInfo = match.info
        } else {
            relink(to: match.url, info: match.info, changed: match.changed)
        }
    }
}
