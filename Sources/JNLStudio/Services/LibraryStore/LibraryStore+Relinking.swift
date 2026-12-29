import Foundation
import JNLCore

/// Only replace complete components. A drive letter is a component too.
struct SourceMove: Equatable, Sendable {
    private let old: [String]
    private let new: [String]
    private let windows: Bool

    private static func parts(_ path: String) -> [String] {
        path.replacingOccurrences(of: "\\", with: "/").components(separatedBy: "/")
    }

    init?(from: String, to: String) {
        var left = Self.parts(from), right = Self.parts(to)
        let windows = left.contains { $0.hasSuffix(":") } || from.hasPrefix("\\\\")
        func equal(_ a: String, _ b: String) -> Bool { windows ? a.lowercased() == b.lowercased() : a == b }
        guard let a = left.last, let b = right.last, equal(a, b) else { return nil }
        while left.count > 1, right.count > 1, equal(left.last!, right.last!) {
            left.removeLast()
            right.removeLast()
        }
        guard left != right, left != [""] else { return nil }
        self.windows = windows
        old = left
        new = right
    }

    func map(_ path: String) -> String? {
        let parts = Self.parts(path)
        guard parts.count >= old.count,
              zip(old, parts).allSatisfy({ windows ? $0.lowercased() == $1.lowercased() : $0 == $1 }) else { return nil }
        return (new + parts.dropFirst(old.count)).joined(separator: "/")
    }

    func folder(_ url: URL) -> URL? {
        var target = map(url.path)
        #if os(macOS)
        // A panel can return /var while the directory enumerator returned
        // /private/var. The now-missing folder cannot resolve its symlinks.
        if target == nil, url.path.hasPrefix("/var/") { target = map("/private" + url.path) }
        #endif
        return target.map { URL(fileURLWithPath: $0, isDirectory: true) }
    }
}

private extension SourceRelinking {
    mutating func add(_ other: Self) {
        matches.merge(other.matches) { first, _ in first }
        ambiguous += other.ambiguous
        mismatched += other.mismatched
        incompatibleFlatField += other.incompatibleFlatField
        unverifiable += other.unverifiable
        missing += other.missing
    }
}

private extension StudioSourceReader {
    /// Look only as far as the first safe anchor, comparing like names
    /// across rolls together. A duplicate name alone never decides a move.
    func firstMove(_ offline: [FilmAsset], files: [URL], progress: @escaping @MainActor @Sendable (String) -> Void) async -> SourceMove? {
        let originals = Dictionary(grouping: offline) { $0.url.lastPathComponent.lowercased() }
        let candidates = Dictionary(grouping: files) { $0.lastPathComponent.lowercased() }
        for name in originals.keys.sorted() {
            if Task.isCancelled { break }
            guard let assets = originals[name], let urls = candidates[name] else { continue }
            let sizes = Set(assets.compactMap { $0.originalFileInfo?.byteCount })
            let possible = urls.filter { url in
                guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
                return sizes.contains(size)
            }
            let ranked = await relinkedSources(for: assets, among: possible, progress: progress)
            for asset in assets {
                guard let match = ranked.matches[asset.id], let size = asset.originalFileInfo?.byteCount,
                      size == match.info.byteCount, let rule = SourceMove(from: asset.url.path, to: match.url.path),
                      !FileManager.default.fileExists(atPath: asset.url.path) else { continue }
                return rule
            }
        }
        return nil
    }

    /// A guess across rolls requires the saved length as well as the existing
    /// tag checks. For files without a capture date require the timestamp too.
    func movedOriginals(_ assets: [FilmAsset], rule: SourceMove, profile: FlatFieldProfile?,
                        progress: @MainActor @Sendable (String) -> Void) async -> SourceRelinking {
        var result = SourceRelinking()
        for (url, group) in Dictionary(grouping: assets, by: \.url) {
            if Task.isCancelled { break }
            guard let path = rule.map(url.path), !FileManager.default.fileExists(atPath: url.path) else { continue }
            await progress(url.lastPathComponent)
            let target = URL(fileURLWithPath: path, isDirectory: false)
            guard let info = try? target.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]),
                  info.isRegularFile == true else { result.missing += group.count; continue }
            guard let old = group.compactMap(\.originalFileInfo).first, let length = old.byteCount,
                  length == info.fileSize else { result.mismatched += group.count; continue }
            if let modified = old.modifiedAt, let date = info.contentModificationDate,
               abs(modified.timeIntervalSince(date)) < 2 {
                // FAT records times to two-second precision.
            } else {
                guard let time = group.compactMap(\.capturedAt).first,
                      let found = await metadata(for: target).capturedAt, abs(found.timeIntervalSince(time)) < 1
                else { result.unverifiable += group.count; continue }
            }
            result.add(await relinkedSources(for: group, among: [target], flatFieldProfile: profile))
        }
        return result
    }
}

extension LibraryStore {
    func chooseOriginals() {
        guard let folder = platform.choose(.relink(title(for: .findOriginals))).first else { return }
        Task { await findOriginals(in: folder) }
    }

    func findOriginals(in folder: URL, rollID: UUID? = nil) async {
        guard !refuseDuringBatch("重新定位原片"), !refuseDuringImport() else { return }
        await withImportProgress { [self] id in
            importState?.activity = "studio.locating"
            let before = activeRolls
            let search = Task.detached {
                Self.expandURL(folder).filter { StudioGeometry.supportedExtensions.contains($0.pathExtension.lowercased()) }
            }
            let files = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled else { return }
            let progress: @MainActor @Sendable (String) -> Void = { [weak self] name in
                self?.importState?.filename = name
            }
            let primary = rollID.flatMap(activeRoll)
            var result = SourceRelinking()
            var move: SourceMove?
            if let primary {
                result = await pipeline.relinkedSources(for: primary.assets.filter { $0.trashedAt == nil }, among: files,
                    flatFieldProfile: primary.flatFieldProfile, progress: progress)
                for asset in primary.assets {
                    guard let match = result.matches[asset.id] else { continue }
                    if let rule = SourceMove(from: asset.url.path, to: match.url.path) { move = rule; break }
                }
            } else if rollID == nil {
                // Rank all offline originals together so duplicate names on
                // different rolls cannot claim the same file.
                let offline = before.flatMap(\.assets).filter { $0.trashedAt == nil && isSourceMissing($0) }
                move = await pipeline.firstMove(offline, files: files, progress: progress)
                result.missing = move == nil ? offline.count : 0
            } else { return }
            var affected = Set<UUID>()
            if !result.matches.isEmpty, let rollID { affected.insert(rollID) }
            if let move {
                var others = SourceRelinking(), ids = Set<UUID>()
                for roll in before where roll.id != rollID {
                    guard !Task.isCancelled else { return }
                    let found = await pipeline.movedOriginals(roll.assets.filter { $0.trashedAt == nil }, rule: move, profile: roll.flatFieldProfile, progress: progress)
                    if !found.matches.isEmpty { ids.insert(roll.id) }
                    others.add(found)
                }
                guard !Task.isCancelled else { return }
                var include = true
                if !ids.isEmpty {
                    let prompt = StudioPrompt(kind: .relinkOthers,
                        title: StudioMessage("studio.located", safetyText("studio.located", "在新位置找到 %@ 卷、%@ 张原片"), ids.count, others.matches.count),
                        message: StudioMessage("studio.locationsOnly", safetyText("studio.locationsOnly", "只更新图库中的位置，不移动文件。")),
                        accept: StudioMessage("studio.linkTogether", safetyText("studio.linkTogether", "一起找回")),
                        alternative: primary == nil ? nil : StudioMessage("studio.linkOne", safetyText("studio.linkOne", "只找回这一卷")))
                    guard let answer = await askDuringImport(prompt) else { return }
                    include = answer != StudioPrompt.alternativeAnswer
                }
                if include { result.add(others); affected.formUnion(ids) }
            }
            await awaitBatch()
            guard !Task.isCancelled else { return }
            guard !result.matches.isEmpty else { statusNotice = result.notice; alert = result.notice; return }
            let prior = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in affected {
                guard let old = prior[id], let roll = activeRoll(id), old.flatFieldProfile == roll.flatFieldProfile,
                      old.assets.elementsEqual(roll.assets, by: { $0.id == $1.id && $0.url == $1.url }) else {
                    alert = StudioMessage("studio.relinkChanged", "核对期间胶卷内容已更改，请重新定位原片。")
                    return
                }
            }
            guard registerUndo(.init(.findOriginals)) else { return }
            var updated = rolls
            for index in updated.indices where affected.contains(updated[index].id) {
                var roll = updated[index], count = 0
                for i in roll.assets.indices {
                    guard let match = result.matches[roll.assets[i].id] else { continue }
                    roll.assets[i].relink(to: match.url, info: match.info, changed: match.changed)
                    thumbnails.removeValue(forKey: roll.assets[i].id)
                    count += 1
                }
                let guests = count * 2 < roll.assets.count &&
                    roll.sourceFolder.map { FileManager.default.fileExists(atPath: $0.path) } == true
                if !guests {
                    let movedFolder = roll.sourceFolder.flatMap { move?.folder($0) }
                    if let movedFolder, FileManager.default.fileExists(atPath: movedFolder.path) {
                        roll.sourceFolder = movedFolder
                    } else if roll.id == rollID {
                        roll.sourceFolder = folder
                    }
                }
                updated[index] = roll
            }
            rolls = updated
            endImport(id)
            await finishRelink(result)
        }
    }

    /// Apply an already verified roll-to-folder map as one user action. This
    /// deliberately does not infer a shared SourceMove because several rolls
    /// may have been renamed independently.
    package func relinkRolls(to folders: [UUID: URL]) async {
        let paths = folders.values.map { $0.standardizedFileURL.path.lowercased() }
        guard !folders.isEmpty else { return }
        guard Set(paths).count == paths.count else {
            let notice = StudioMessage(
                "studio.relinkSharedFolder",
                L10n.catalogueTitle("windows.studio.relinkSharedFolder", fallback: "每卷必须使用不同的文件夹，未关联任何原片。")
            )
            statusNotice = notice
            alert = notice
            return
        }
        guard !refuseDuringBatch("重新定位原片"), !refuseDuringImport() else { return }
        await withImportProgress { [self] id in
            let before = activeRolls
            var aggregate = SourceRelinking(), affected = Set<UUID>()
            for roll in before where folders[roll.id] != nil {
                guard !Task.isCancelled, let folder = folders[roll.id] else { return }
                let search = Task.detached {
                    Self.expandURL(folder).filter { StudioGeometry.supportedExtensions.contains($0.pathExtension.lowercased()) }
                }
                let files = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
                guard !Task.isCancelled else { return }
                let progress: @MainActor @Sendable (String) -> Void = { [weak self] name in
                    self?.importState?.filename = name
                }
                let found = await pipeline.relinkedSources(for: roll.assets.filter { $0.trashedAt == nil }, among: files,
                                                            flatFieldProfile: roll.flatFieldProfile, progress: progress)
                aggregate.add(found)
                if found.matches.count == roll.assets.filter({ $0.trashedAt == nil }).count { affected.insert(roll.id) }
            }
            guard !Task.isCancelled, !affected.isEmpty else {
                statusNotice = aggregate.notice
                alert = aggregate.notice
                return
            }
            await awaitBatch()
            guard !Task.isCancelled else { return }
            for id in affected {
                guard let old = before.first(where: { $0.id == id }), let current = activeRoll(id),
                      old.assets.elementsEqual(current.assets, by: { $0.id == $1.id && $0.url == $1.url }) else {
                    alert = StudioMessage("studio.relinkChanged", "核对期间胶卷内容已更改，请重新定位原片。")
                    return
                }
            }
            guard registerUndo(.init(.findOriginals)) else { return }
            var updated = rolls
            for index in updated.indices where affected.contains(updated[index].id) {
                var roll = updated[index]
                for i in roll.assets.indices where roll.assets[i].trashedAt == nil {
                    guard let match = aggregate.matches[roll.assets[i].id] else { continue }
                    roll.assets[i].relink(to: match.url, info: match.info, changed: match.changed)
                    thumbnails.removeValue(forKey: roll.assets[i].id)
                }
                if let folder = folders[roll.id] { roll.sourceFolder = folder }
                updated[index] = roll
            }
            rolls = updated
            endImport(id)
            await finishRelink(aggregate)
        }
    }
}
