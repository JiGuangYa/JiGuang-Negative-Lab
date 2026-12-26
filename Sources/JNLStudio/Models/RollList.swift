import Foundation
import JNLCore

/// How the sidebar sorts the rolls into groups.
package enum RollGrouping: String, Codable, CaseIterable, Sendable {
    case none, year, stock
}

/// Rolls that belong together, in the order in which they were imported.
package struct RollGroup: Codable, Equatable, Identifiable, Sendable {
    package var id: String
    /// The year or the film. Empty without groups and for rolls without a film.
    package var title: String
    /// All rolls of the group that answer the filter.
    package var count: Int
    /// The rolls to show: all of them, or of a folded group only the open one.
    package var rolls: [UUID]
    package var isFolded: Bool
}

/// The rolls as the sidebar of both platforms shows them.
package struct RollList: Codable, Equatable, Sendable {
    package var filter: String
    package var grouping: RollGrouping
    package var groups: [RollGroup]
    /// The open roll when it does not answer the filter. It stays in view and
    /// says so.
    package var other: UUID?

    package static let filterLimit = 200

    /// The first roll that answers the filter.
    package var first: UUID? { groups.lazy.compactMap(\.rolls.first).first }

    package init(_ rolls: [FilmRoll], filter: String = "", grouping: RollGrouping = .none,
                 folded: Set<String> = [], open: UUID? = nil) {
        self.filter = filter
        self.grouping = grouping
        let words = Self.fold(filter).split(whereSeparator: \.isWhitespace).map(String.init)
        let found = words.isEmpty ? rolls : rolls.filter { Self.answers(words, $0) }
        other = open.flatMap { id in !found.contains { $0.id == id } && rolls.contains { $0.id == id } ? id : nil }

        var order = [String](), titles = [String: String](), members = [String: [UUID]]()
        for roll in found {
            let title = switch grouping {
            case .none: ""
            case .year: Self.year(of: roll)
            case .stock: roll.filmStock.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let id = grouping.rawValue + "." + Self.fold(title)
            if members[id] == nil {
                order.append(id)
                titles[id] = title
            }
            members[id, default: []].append(roll.id)
        }
        order.sort { first, second in
            let a = titles[first] ?? "", b = titles[second] ?? ""
            // The newest year first; rolls without a film last.
            if grouping == .year { return a > b }
            if a.isEmpty != b.isEmpty { return b.isEmpty }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
        groups = order.map { id in
            let all = members[id] ?? []
            // What was found is never behind a folded heading.
            let isFolded = grouping != .none && words.isEmpty && folded.contains(id)
            return RollGroup(id: id, title: titles[id] ?? "", count: all.count,
                             rolls: isFolded ? all.filter { $0 == open } : all, isFolded: isFolded)
        }
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Every word is written somewhere on the roll: "portra 2024".
    private static func answers(_ words: [String], _ roll: FilmRoll) -> Bool {
        let fields = [roll.name, roll.filmStock, roll.filmCamera, roll.filmLens, roll.rollNotes, roll.processing?.sleeve,
                      roll.processing?.developer, roll.processing?.lab, day(of: roll)].compactMap { $0.map(fold) }
        return words.allSatisfy { word in fields.contains { $0.contains(word) } }
    }

    /// When the roll was shot, developed or imported, whichever is known.
    package static func day(of roll: FilmRoll) -> String {
        let shot = roll.assets.lazy.filter { $0.trashedAt == nil }.compactMap { $0.record?.exposedAt }.min()
        return String((shot ?? roll.processing?.date ?? SmartAlbumRule.day(of: roll.createdAt)).prefix(10))
    }

    private static func year(of roll: FilmRoll) -> String { String(day(of: roll).prefix(4)) }
}

package extension RollGrouping {
    var title: String {
        switch self {
        case .none: L10n.catalogueTitle("command.groupRolls.none", fallback: "胶卷不分组")
        case .year: L10n.catalogueTitle("command.groupRolls.year", fallback: "胶卷按年份分组")
        case .stock: L10n.catalogueTitle("command.groupRolls.stock", fallback: "胶卷按胶片型号分组")
        }
    }
}

package extension RollGroup {
    var heading: String { title.isEmpty ? L10n.catalogueTitle("windows.rolls.noStock", fallback: "未注明胶片") : title }
}

// MARK: - The sidebar

package extension LibraryStore {
    static let rollGroupingDefaultsKey = "JNLRollGrouping", foldedRollGroupsDefaultsKey = "JNLFoldedRollGroups"

    /// One roll needs neither a filter nor groups.
    var canArrangeRolls: Bool { activeRolls.count > 1 }

    var rollList: RollList {
        let rolls = activeRolls
        guard rolls.count > 1 else { return RollList(rolls) }
        return RollList(rolls, filter: rollFilter, grouping: rollGrouping, folded: foldedRollGroups,
                        open: selectedSection == .roll ? selectedRollID : nil)
    }

    func filterRolls(_ text: String) { rollFilter = String(text.prefix(RollList.filterLimit)) }

    func toggleRollGroup(_ id: String) {
        // The names of films come from the owner; old ones do not pile up.
        let known = Set(RollList(activeRolls, grouping: rollGrouping).groups.map(\.id))
        guard known.contains(id) else { return }
        let others = foldedRollGroups.filter { known.contains($0) || !$0.hasPrefix(rollGrouping.rawValue + ".") }
        foldedRollGroups = others.symmetricDifference([id])
    }

    func openFirstRollFound() {
        guard let id = rollList.first, selectedSection != .roll || selectedRollID != id else { return }
        Task { await selectRoll(id) }
    }
}
