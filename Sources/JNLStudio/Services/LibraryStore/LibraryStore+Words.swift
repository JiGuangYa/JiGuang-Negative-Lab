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

    nonisolated static func cleanKeywords(_ values: [String]?) -> [String]? {
        let result = (values ?? []).compactMap(cleanKeyword)
        let unique = result.reduce(into: [String]()) { output, value in
            if !output.contains(where: { $0.compare(value, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) {
                output.append(value)
            }
        }
        return unique.isEmpty ? nil : unique
    }

    func setWords(title: String?, caption: String?, keywords: [String]?, for ids: some Sequence<UUID>) {
        let ids = Array(ids)
        guard !ids.isEmpty else { return }
        guard registerUndo("编辑标题、说明和关键词", picture: false) else { return }
        let cleanTitle = title.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160)) }
        let cleanCaption = caption.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2_000)) }
        let cleanKeywords = Self.cleanKeywords(keywords)
        for id in ids {
            mutateAsset(id) { asset in
                asset.title = cleanTitle?.isEmpty == false ? cleanTitle : nil
                asset.caption = cleanCaption?.isEmpty == false ? cleanCaption : nil
                asset.keywords = cleanKeywords
            }
        }
        saveLibrary()
    }

    func renameKeyword(_ old: String, to new: String) {
        guard let old = Self.cleanKeyword(old), let new = Self.cleanKeyword(new), old != new else { return }
        let ids: [UUID] = allAssets.compactMap { asset in
            guard asset.keywords?.contains(where: { $0.compare(old, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) == true else { return nil }
            return asset.id
        }
        guard !ids.isEmpty, registerUndo("重命名关键词", picture: false) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.keywords = Self.cleanKeywords((asset.keywords ?? []).map {
                    $0.compare(old, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame ? new : $0
                })
            }
        }
        saveLibrary()
    }

    func deleteKeyword(_ keyword: String) {
        guard let keyword = Self.cleanKeyword(keyword) else { return }
        let ids: [UUID] = allAssets.compactMap { asset in
            guard asset.keywords?.contains(where: { $0.compare(keyword, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) == true else { return nil }
            return asset.id
        }
        guard !ids.isEmpty, registerUndo("删除关键词", picture: false) else { return }
        for id in ids {
            mutateAsset(id) { asset in
                asset.keywords = Self.cleanKeywords((asset.keywords ?? []).filter {
                    $0.compare(keyword, options: [.caseInsensitive, .widthInsensitive]) != .orderedSame
                })
            }
        }
        saveLibrary()
    }

    func readWordsFromSidecars(for ids: some Sequence<UUID>) {
        let ids = Array(ids)
        var found = [(UUID, SidecarMetadata)]()
        for id in ids {
            guard let asset = asset(withID: id), let sidecar = XMPMetadata.read(for: asset.url) else { continue }
            found.append((id, sidecar))
        }
        guard !found.isEmpty, registerUndo("读取附属 XMP", picture: false) else { return }
        for (id, sidecar) in found {
            mutateAsset(id) { asset in
                asset.rating = sidecar.rating ?? asset.rating
                if let label = sidecar.label { asset.colorLabel = Self.sidecarLabel(label) }
                if !sidecar.keywords.isEmpty { asset.keywords = Self.cleanKeywords(sidecar.keywords) }
                if let title = sidecar.title { asset.title = title }
                if let caption = sidecar.caption { asset.caption = caption }
                if let place = sidecar.place {
                    var record = asset.record ?? FrameRecord()
                    record.place = place
                    asset.record = record
                }
            }
        }
        saveLibrary()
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
