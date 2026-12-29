import Foundation
import JNLCore

/// Photo words and the short text exchanged with catalogue applications.
package extension LibraryStore {
    var usedKeywords: [String] {
        Array(Set(allAssets.flatMap { $0.keywords ?? [] })).sorted {
            $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
    }

    nonisolated static func cleanKeyword(_ value: String) -> String? {
        let parts = value.split(separator: "/", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return String(parts.joined(separator: "/").prefix(120))
    }

    /// What somebody typed: Chinese and Western commas, semicolons and new lines all separate.
    nonisolated static func splitKeywords(_ text: String) -> [String] {
        text.split { ",，、;；".contains($0) || $0.isNewline }.compactMap { cleanKeyword(String($0)) }
    }

    nonisolated static func isSameKeyword(_ one: String, _ other: String) -> Bool {
        one.compare(other, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    nonisolated static func cleanKeywords(_ values: [String]?) -> [String]? {
        let result = (values ?? []).compactMap(cleanKeyword)
        let unique = result.reduce(into: [String]()) { output, value in
            if !output.contains(where: { isSameKeyword($0, value) }) { output.append(value) }
        }
        return unique.isEmpty ? nil : unique
    }

    /// What all these photos have in common, and where they differ.
    struct SharedWords: Equatable, Sendable {
        package var title = "", caption = "", keywords: [String] = []
        package var mixesTitles = false, mixesCaptions = false, mixesKeywords = false
    }

    func words(of ids: some Sequence<UUID>) -> SharedWords {
        let photos = ids.compactMap(asset(withID:))
        guard let first = photos.first else { return SharedWords() }
        var words = SharedWords()
        words.mixesTitles = photos.contains { ($0.title ?? "") != (first.title ?? "") }
        words.mixesCaptions = photos.contains { ($0.caption ?? "") != (first.caption ?? "") }
        words.mixesKeywords = photos.contains { ($0.keywords ?? []) != (first.keywords ?? []) }
        words.title = words.mixesTitles ? "" : first.title ?? ""
        words.caption = words.mixesCaptions ? "" : first.caption ?? ""
        words.keywords = (first.keywords ?? []).filter { keyword in
            photos.allSatisfy { photo in (photo.keywords ?? []).contains { Self.isSameKeyword($0, keyword) } }
        }
        return words
    }

    /// The field holds the keywords these photos share. Each photo keeps its others.
    func setSharedKeywords(from text: String, for ids: some Sequence<UUID>) {
        let ids = Array(ids), typed = Self.splitKeywords(text)
        guard ids.count > 1 else { return setWords(keywords: typed, for: ids) }
        let shared = words(of: ids).keywords
        setWords(addKeywords: typed.filter { one in !shared.contains { Self.isSameKeyword($0, one) } },
                 removeKeywords: shared.filter { one in !typed.contains { Self.isSameKeyword($0, one) } }, for: ids)
    }

    func setWords(title: String? = nil, caption: String? = nil, keywords: [String]? = nil,
                  addKeywords: [String]? = nil, removeKeywords: [String]? = nil,
                  for ids: some Sequence<UUID>) {
        let ids = Array(ids)
        guard canEditRecords, !ids.isEmpty else { return }
        let cleanTitle = title.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }
        let cleanCaption = caption.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000)) }
        let cleanKeywords = keywords.flatMap(Self.cleanKeywords)
        let adds = Self.cleanKeywords(addKeywords) ?? []
        let removes = Self.cleanKeywords(removeKeywords) ?? []
        func isRemoved(_ keyword: String) -> Bool { removes.contains { Self.isSameKeyword($0, keyword) } }
        let changes = ids.contains { id in
            guard let asset = asset(withID: id) else { return false }
            if let cleanTitle, (cleanTitle.isEmpty ? nil : cleanTitle) != asset.title { return true }
            if let cleanCaption, (cleanCaption.isEmpty ? nil : cleanCaption) != asset.caption { return true }
            if keywords != nil, cleanKeywords != asset.keywords { return true }
            if !adds.isEmpty || !removes.isEmpty {
                let current = asset.keywords ?? []
                let next = Self.cleanKeywords(current.filter { !isRemoved($0) } + adds)
                return next != asset.keywords
            }
            return false
        }
        guard changes, registerUndo(.init(.words), picture: false) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                if let cleanTitle { asset.title = cleanTitle.isEmpty ? nil : cleanTitle }
                if let cleanCaption { asset.caption = cleanCaption.isEmpty ? nil : cleanCaption }
                if keywords != nil { asset.keywords = cleanKeywords }
                if !adds.isEmpty || !removes.isEmpty {
                    asset.keywords = Self.cleanKeywords((asset.keywords ?? []).filter { !isRemoved($0) } + adds)
                }
            }
        }
        saveLibrary()
    }

    func renameKeyword(_ old: String, to new: String) {
        guard let old = Self.cleanKeyword(old), let new = Self.cleanKeyword(new), old != new else { return }
        let ids: [UUID] = allAssets.compactMap { asset in
            guard asset.keywords?.contains(where: { $0.compare(old, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame || $0.lowercased().hasPrefix(old.lowercased() + "/") }) == true else { return nil }
            return asset.id
        }
        guard !ids.isEmpty, registerUndo(.init("words.rename", fallback: "重命名关键词", subject: new), picture: false) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.keywords = Self.cleanKeywords((asset.keywords ?? []).map {
                    if $0.compare(old, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame { return new }
                    if $0.lowercased().hasPrefix(old.lowercased() + "/") { return new + String($0.dropFirst(old.count)) }
                    return $0
                })
            }
        }
        saveLibrary()
    }

    func renameKeywordWithPrompt(_ keyword: String) {
        platform.prompt(StudioPrompt(kind: .renameKeyword,
                                     title: StudioMessage("words.rename", "重命名关键词"),
                                     accept: StudioMessage("studio.rename", "重命名"),
                                     initialText: .literal(keyword)), reply: { [weak self] value in
            guard let self, let value, !value.isEmpty else { return }
            self.renameKeyword(keyword, to: value)
        })
    }

    func deleteKeyword(_ keyword: String) {
        guard let keyword = Self.cleanKeyword(keyword) else { return }
        let ids: [UUID] = allAssets.compactMap { asset in
            guard asset.keywords?.contains(where: { $0.compare(keyword, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame || $0.lowercased().hasPrefix(keyword.lowercased() + "/") }) == true else { return nil }
            return asset.id
        }
        guard !ids.isEmpty, registerUndo(.init(.deleteKeyword, subject: keyword), picture: false) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.keywords = Self.cleanKeywords((asset.keywords ?? []).filter {
                    $0.compare(keyword, options: [.caseInsensitive, .widthInsensitive]) != .orderedSame && !$0.lowercased().hasPrefix(keyword.lowercased() + "/")
                })
            }
        }
        saveLibrary()
    }

    func readWordsFromSidecars(for ids: some Sequence<UUID>) {
        guard canEditRecords else { return }
        let ids = Array(ids)
        let sources = ids.compactMap { id -> (UUID, URL)? in asset(withID: id).map { (id, $0.url) } }
        Task.detached(priority: .userInitiated) { [weak self] in
            let results = sources.map { ($0.0, XMPMetadata.read(for: $0.1)) }
            await self?.applySidecarWords(results)
        }
    }

    private func applySidecarWords(_ results: [(UUID, SidecarMetadata?)]) {
        let sidecars = results.compactMap { id, value in value.map { (id, $0) } }
        let changed = sidecars.filter { !$0.1.isEmpty }
        let missing = results.count - sidecars.count
        guard !changed.isEmpty else {
            statusNotice = StudioMessage("words.sidecarNone", "没有附属 XMP（%@ 张）", results.count)
            return
        }
        guard registerUndo(.init(.readSidecar), picture: false) else { return }
        for (id, sidecar) in changed {
            mutateAsset(id) { asset in
                if let rating = sidecar.rating { asset.rating = rating }
                if let label = sidecar.label { asset.colorLabel = Self.sidecarLabel(label) }
                if !sidecar.keywords.isEmpty { asset.keywords = Self.cleanKeywords(sidecar.keywords) }
                if let title = sidecar.title { asset.title = title }
                if let caption = sidecar.caption { asset.caption = caption }
                if let place = sidecar.place {
                    var record = asset.record ?? FrameRecord()
                    record.trackPlace = nil
                    record.place = place
                    asset.record = record
                }
            }
        }
        saveLibrary()
        statusNotice = StudioMessage("words.sidecarRead", "已读取附属 XMP：%@ 张，%@ 张没有附属文件", changed.count, missing)
    }

    private nonisolated static func sidecarLabel(_ value: String) -> Int {
        switch value.lowercased() {
        case "red", "红色": 1
        case "orange", "橙色": 2
        case "yellow", "黄色": 3
        case "green", "绿色": 4
        case "blue", "蓝色": 5
        case "purple", "紫色": 6
        default: 0
        }
    }
}
