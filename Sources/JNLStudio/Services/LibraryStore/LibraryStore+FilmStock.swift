import Foundation
import JNLCore

/// A film to choose from: one the owner typed in before, or a built-in one.
package struct FilmStockChoice: Codable, Equatable, Sendable {
    package let name: String
    /// Nil for a name from an older library, whose kind nobody has told yet.
    package let family: FilmStockFamily?
    package let isBuiltIn: Bool
}

package struct FilmStockDraft: Codable, Equatable {
    package let rollID: UUID
    package let rollName: String
    package var name: String
    package var family: FilmStockFamily
}

// MARK: - Films that are not in the built-in list

package extension LibraryStore {
    static let filmKindsDefaultsKey = "JNLFilmKinds"

    /// Films of the library that are not built in, most used first.
    var ownFilmStocks: [FilmStockChoice] {
        var uses: [String: Int] = [:]
        for name in activeRolls.map(\.filmStock) where !name.isEmpty && FilmStockProfileCatalog.profile(named: name) == nil {
            uses[name, default: 0] += 1
        }
        return uses.sorted { $0.value == $1.value ? $0.key.localizedStandardCompare($1.key) == .orderedAscending : $0.value > $1.value }
            .map { FilmStockChoice(name: $0.key, family: filmFamily(named: $0.key), isBuiltIn: false) }
    }

    var filmStockChoices: [FilmStockChoice] {
        ownFilmStocks + filmStockProfiles.map { FilmStockChoice(name: $0.name, family: $0.family, isBuiltIn: true) }
    }

    func filmFamily(named name: String) -> FilmStockFamily? {
        FilmStockProfileCatalog.profile(named: name)?.family ?? filmKinds[name.lowercased()]
    }

    /// The film of the photo, or the general starting point for its kind.
    var recommendedFilmStockProfile: FilmStockProfile? {
        if let selectedFilmStockProfile { return selectedFilmStockProfile }
        guard let name = selectedAssetRoll?.filmStock, !name.isEmpty, let family = filmFamily(named: name) else { return nil }
        return FilmStockProfileCatalog.profile(id: family == .colorNegative ? "generic-color-negative" : "generic-bw-negative")
    }

    func beginFilmStock(ofRoll id: UUID?) {
        guard !refuseDuringBatch("设置胶片型号"), let roll = activeRoll(id) else { return }
        stockDraft = FilmStockDraft(
            rollID: roll.id, rollName: roll.name, name: roll.filmStock, family: filmFamily(named: roll.filmStock) ?? .colorNegative
        )
    }

    /// A film that is known brings its kind along.
    func updateFilmStock(_ name: String) {
        stockDraft?.name = name
        if let family = filmFamily(named: Self.cleanFilmStock(name)) { stockDraft?.family = family }
    }

    func applyFilmStock() {
        guard let draft = stockDraft, setFilmStock(draft.name, family: draft.family, for: draft.rollID) else { return }
        stockDraft = nil
    }

    /// The name of the film is a note. It never changes a picture.
    @discardableResult
    func setFilmStock(_ text: String, family: FilmStockFamily? = nil, for rollID: UUID) -> Bool {
        guard let index = rolls.firstIndex(where: { $0.id == rollID }), !refuseDuringBatch("设置胶片型号") else { return false }
        let typed = Self.cleanFilmStock(text)
        let builtIn = FilmStockProfileCatalog.profile(named: typed)
        let name = builtIn?.name ?? typed
        if builtIn == nil, !name.isEmpty, let family, filmKinds[name.lowercased()] != family {
            filmKinds[name.lowercased()] = family
            platform.defaults.set(filmKinds.mapValues(\.rawValue), forKey: Self.filmKindsDefaultsKey)
        }
        guard name != rolls[index].filmStock else { return true }
        guard registerUndo(name.isEmpty ? "清除胶片型号" : .init(.filmStock)) else { return false }
        rolls[index].filmStock = name
        saveLibrary()
        statusNotice = name.isEmpty ? StudioMessage("studio.unspecified", "胶片型号已设为未指定")
            : filmFamily(named: name) == .blackAndWhiteNegative && rolls[index].kind == .negative
                ? StudioMessage("studio.stockBlackAndWhite", "“%@”已标记为黑白胶片 %@", rolls[index].name, name)
            : StudioMessage("studio.stock", "“%@”已标记为 %@", rolls[index].name, name)
        lastStockRoll = rollID
        return true
    }

    private static func cleanFilmStock(_ text: String) -> String {
        FrameRecord.clean(text, limit: FilmRollArchive.equipmentLimit).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func filmKinds(in defaults: UserDefaults) -> [String: FilmStockFamily] {
        (defaults.dictionary(forKey: filmKindsDefaultsKey) as? [String: String] ?? [:]).compactMapValues(FilmStockFamily.init)
    }
}
