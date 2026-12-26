import Foundation
import JNLCore

// MARK: - Order of the matches

/// How well a name answers what was typed. Lower is better. The web interface
/// ranks its commands the same way in `palette.ts`.
package enum PaletteSearch {
    package static let start = 0, word = 1, inside = 2, details = 3, letters = 4

    package static func folded(_ text: String) -> [Character] {
        Array(text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil))
    }

    /// Nil when the name has nothing to do with the text.
    package static func rank(_ text: String, in name: String, details: [String] = []) -> Int? {
        let typed = folded(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return rank(typed, in: folded(name), details: details)
    }

    static func rank(_ typed: [Character], in name: [Character], details: [String]) -> Int? {
        guard !typed.isEmpty else { return start }
        var found: Int?
        if name.count >= typed.count {
            for index in 0...(name.count - typed.count) where name[index] == typed[0] {
                guard name[index..<(index + typed.count)].elementsEqual(typed) else { continue }
                if index == 0 { return start }
                if startsWord(name, index) { found = word; break }
                found = found ?? inside
            }
        }
        if let found { return found }
        // "portra 2024": every word is written somewhere.
        let words = typed.split(separator: " ")
        let fields = [name] + details.map(folded)
        if words.allSatisfy({ word in fields.contains { contains($0, word) } }) { return self.details }
        return inOrder(typed, name) ? letters : nil
    }

    private static func contains(_ field: [Character], _ word: ArraySlice<Character>) -> Bool {
        guard field.count >= word.count else { return false }
        return (0...(field.count - word.count)).contains { field[$0..<($0 + word.count)].elementsEqual(word) }
    }

    /// "ecs" finds "Export Contact Sheet". The first letter begins a word, so
    /// a few letters do not find everything.
    private static func inOrder(_ typed: [Character], _ name: [Character]) -> Bool {
        let letters = typed.filter { $0 != " " }
        guard letters.count > 1 else { return false }
        return name.indices.contains { first in
            guard name[first] == letters[0], startsWord(name, first) || isIdeograph(name[first]) else { return false }
            var next = 1
            for index in (first + 1)..<max(first + 1, name.count) where next < letters.count && name[index] == letters[next] { next += 1 }
            return next == letters.count
        }
    }

    private static func startsWord(_ name: [Character], _ index: Int) -> Bool {
        guard index > 0 else { return true }
        let before = name[index - 1]
        return !(before.isLetter || before.isNumber) || isIdeograph(before) != isIdeograph(name[index])
    }

    private static func isIdeograph(_ character: Character) -> Bool {
        character.unicodeScalars.first.map { $0.value >= 0x2E80 } == true
    }
}

// MARK: - Rows

package enum PaletteGroup: String, Codable, CaseIterable, Sendable {
    case recentPlaces, recentCommands, commands, rolls, albums, presets, stocks, keywords

    package var title: String {
        let fallback = switch self {
        case .recentPlaces: "最近打开"
        case .recentCommands: "最近使用"
        case .commands: "命令"
        case .rolls: "胶卷"
        case .albums: "智能相簿"
        case .presets: "显影预设"
        case .stocks: "胶片型号"
        case .keywords: "关键词"
        }
        return L10n.catalogueTitle("windows.palette." + rawValue, fallback: fallback)
    }
}

/// What a row opens or applies.
package enum PaletteTarget: String, Codable, Sendable {
    case roll, album, preset, stock, keyword
}

/// A roll, an album, a preset or a film, as the palette of both platforms
/// lists it.
package struct PalettePlace: Codable, Equatable, Sendable {
    package let group: PaletteGroup
    package let target: PaletteTarget
    /// The identifier; a film goes by its name.
    package let id: String
    package let title: String
    package let detail: String
    package let rank: Int
    /// Why it cannot be chosen now.
    package let refusal: [StudioPhrase]?
}

package struct PaletteRow: Identifiable {
    package enum Content {
        case command(MenuAction)
        case place(PalettePlace)
    }

    package let group: PaletteGroup
    package let content: Content

    package var id: String {
        switch content {
        case .command(let action): group.rawValue + " " + action.recentID
        case .place(let place): group.rawValue + " " + place.target.rawValue + " " + place.id
        }
    }
}

package extension MenuAction {
    /// Commands of a roll and of the selection can share a name.
    var recentID: String {
        if case .roll = source { "roll " + command.id } else { command.id }
    }
}

package extension LibraryStore {
    static let recentCommandsDefaultsKey = "JNLRecentCommands"
    internal static let recentCommandLimit = 20, recentRowLimit = 5
    internal static let palettePlaceLimit = 20

    // MARK: What was used last

    /// Newest first. Only names, kept in the preferences.
    var recentCommands: [String] { platform.defaults.stringArray(forKey: Self.recentCommandsDefaultsKey) ?? [] }

    func rememberCommand(_ id: String) {
        guard !id.isEmpty, id.count <= 120 else { return }
        let recent = [id] + recentCommands.filter { $0 != id }
        platform.defaults.set(Array(recent.prefix(Self.recentCommandLimit)), forKey: Self.recentCommandsDefaultsKey)
    }

    // MARK: Rows

    /// Everything the palette shows, group by group. The group with the best
    /// match comes first.
    func paletteRows(matching query: String, updatesEnabled: Bool = false,
                     inspector: Bool? = nil, filmstrip: Bool? = nil) -> [PaletteRow] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let actions = menuActions(matching: "", updatesEnabled: updatesEnabled, inspector: inspector, filmstrip: filmstrip)
        let places = palettePlaces(matching: text).map { PaletteRow(group: $0.group, content: .place($0)) }
        guard !text.isEmpty else {
            let recent = recentCommands.lazy.compactMap { id in actions.first { $0.recentID == id && !$0.command.isDestructive } }
            return places + recent.prefix(Self.recentRowLimit).map { PaletteRow(group: .recentCommands, content: .command($0)) }
                + actions.map { PaletteRow(group: .commands, content: .command($0)) }
        }
        let typed = PaletteSearch.folded(text)
        var ranked = [(rank: Int, row: PaletteRow)]()
        for action in actions {
            // They have a group of their own.
            if case .applyPreset = action.command { continue }
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(action.title), details: [action.path]) else { continue }
            ranked.append((rank, PaletteRow(group: .commands, content: .command(action))))
        }
        ranked += places.compactMap { row in
            if case .place(let place) = row.content { (place.rank, row) } else { nil }
        }
        let groups = Dictionary(grouping: ranked, by: \.row.group)
        return PaletteGroup.allCases.compactMap { groups[$0] }
            .enumerated()
            .map { group in
                // A film is written on the roll, so it never comes before what only opens.
                let best = group.element[0].row.group == .stocks ? Int.max : group.element.map(\.rank).min() ?? 0
                return (order: group.offset, best: best, rows: group.element)
            }
            .sorted { ($0.best, $0.order) < ($1.best, $1.order) }
            .flatMap { group in
                group.rows.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }.map(\.element.row)
            }
    }

    /// The rolls, albums, presets and films that answer the text. Without one,
    /// what was open last.
    func palettePlaces(matching query: String) -> [PalettePlace] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return recentPlaces() }
        let typed = PaletteSearch.folded(text)

        func best(_ found: [(rank: Int, place: () -> PalettePlace)]) -> [PalettePlace] {
            found.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
                .prefix(Self.palettePlaceLimit).map { $0.element.place() }
        }
        let rolls = activeRolls.compactMap { roll -> (rank: Int, place: () -> PalettePlace)? in
            let day = RollList.day(of: roll)
            let details = [roll.filmStock, roll.processing?.sleeve ?? "", day, roll.processing?.date ?? ""]
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(roll.name), details: details) else { return nil }
            return (rank, { Self.place(roll, in: .rolls, rank: rank) })
        }
        let albums = smartAlbums.compactMap { album -> (rank: Int, place: () -> PalettePlace)? in
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(album.name), details: []) else { return nil }
            return (rank, { self.place(album.id, album.name, in: .albums, rank: rank) })
        }
        let ownAlbums = photoAlbums.compactMap { album -> (rank: Int, place: () -> PalettePlace)? in
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(album.name), details: []) else { return nil }
            return (rank, { self.place(album.id, album.name, in: .albums, rank: rank) })
        }
        let presetRefusal = refusal(of: .preset)
        let presets = allDevelopmentPresets.compactMap { preset -> (rank: Int, place: () -> PalettePlace)? in
            let title = preset.isBuiltIn ? StudioOptions.presetKeys[preset.id].map {
                L10n.catalogueTitle("windows." + $0, fallback: preset.name)
            } ?? preset.name : preset.name
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(title), details: [preset.name]) else { return nil }
            return (rank, { PalettePlace(group: .presets, target: .preset, id: preset.id.uuidString, title: title, detail: "", rank: rank,
                                         refusal: presetRefusal?.parts) })
        }
        let stockRefusal = refusal(of: .stock), rollName = rollInView.map {
            String(format: L10n.catalogueTitle("windows.palette.stockFor", fallback: "用于“%@”"), $0.name)
        } ?? ""
        let stocks = filmStockChoices.compactMap { film -> (rank: Int, place: () -> PalettePlace)? in
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(film.name), details: []) else { return nil }
            return (rank, { PalettePlace(group: .stocks, target: .stock, id: film.name, title: film.name, detail: rollName, rank: rank,
                                         refusal: stockRefusal?.parts) })
        }
        let keywords = usedKeywords.compactMap { keyword -> (rank: Int, place: () -> PalettePlace)? in
            guard let rank = PaletteSearch.rank(typed, in: PaletteSearch.folded(keyword), details: []) else { return nil }
            let count = allAssets.count { $0.keywords?.contains(where: { $0.compare(keyword, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) == true }
            return (rank, { PalettePlace(group: .keywords, target: .keyword, id: keyword, title: keyword,
                                         detail: Self.photoCount(count), rank: rank, refusal: nil) })
        }
        return best(rolls) + best(ownAlbums + albums) + best(presets) + best(stocks) + best(keywords)
    }

    private func recentPlaces() -> [PalettePlace] {
        let here = collectionKey
        return places.reversed().lazy.filter { $0.collection != here }.compactMap { place -> PalettePlace? in
            let parts = place.collection.split(separator: " ")
            guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
            if parts[0] == "album" {
                let name = self.photoAlbums.first { $0.id == id }?.name ?? self.smartAlbums.first { $0.id == id }?.name
                return name.map { self.place(id, $0, in: .recentPlaces, rank: 0) }
            }
            return self.activeRoll(id).map { Self.place($0, in: .recentPlaces, rank: 0) }
        }.prefix(Self.recentRowLimit).map { $0 }
    }

    private static func place(_ roll: FilmRoll, in group: PaletteGroup, rank: Int) -> PalettePlace {
        let count = roll.assets.count { $0.trashedAt == nil }
        let details = [roll.filmStock, RollList.day(of: roll), photoCount(count)].filter { !$0.isEmpty }
        return PalettePlace(group: group, target: .roll, id: roll.id.uuidString, title: roll.name,
                            detail: details.joined(separator: " · "), rank: rank, refusal: nil)
    }

    private func place(_ album: UUID, _ name: String, in group: PaletteGroup, rank: Int) -> PalettePlace {
        PalettePlace(group: group, target: .album, id: album.uuidString, title: name,
                     detail: Self.photoCount(photoCount(ofAlbum: album)), rank: rank, refusal: nil)
    }

    private static func photoCount(_ count: Int) -> String {
        String(format: L10n.catalogueTitle("windows.frames", fallback: "%@ 张"), String(count))
    }

    // MARK: Choosing

    /// Why a kind of row cannot be chosen now.
    func refusal(of target: PaletteTarget) -> StudioMessage? {
        guard target == .preset || target == .stock else { return nil }
        if target == .stock, isBatchRunning { return StudioMessage("studio.waitForBatch", "批量去色罩完成后再试") }
        if target == .preset, let hold = selectionHold() { return hold }
        if target == .stock {
            guard let roll = rollInView, roll.removedAt == nil, !isLibraryWriteProtected else {
                return StudioMessage("studio.openRollFirst", "先打开一卷胶卷")
            }
            return nil
        }
        if selectedAsset == nil { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if selectedSection == .trash { return StudioMessage("studio.restoreFirst", "先把这张照片恢复到图库") }
        return canDevelopSelection ? nil : StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片")
    }

    /// Opens a roll or album on its last photo; a preset and a film are applied
    /// as from their menus. What was deleted meanwhile does nothing.
    func openPlace(_ target: PaletteTarget, id: String) async {
        if let refusal = refusal(of: target) {
            statusNotice = refusal
            return
        }
        switch target {
        case .roll: if let id = UUID(uuidString: id) { await selectRoll(id) }
        case .album: if let id = UUID(uuidString: id) { photoAlbums.contains { $0.id == id } ? await selectPhotoAlbum(id) : await selectAlbum(id) }
        case .preset: if let id = UUID(uuidString: id) { perform(.applyPreset(id)) }
        case .stock:
            if let roll = rollInView, filmStockChoices.contains(where: { $0.name == id }) { setFilmStock(id, for: roll.id) }
        case .keyword:
            searchText = "关键词:\"\(id)\""
            selectedSection = .allPhotos
        }
    }
}
