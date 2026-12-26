import Foundation
import JNLCore

package enum YearbookKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case stock, camera, lens, aperture, shutter, rating

    package var id: String { rawValue }

    package var title: String {
        let fallback = switch self {
        case .stock: L10n.text("胶片型号")
        case .camera: L10n.text("机身")
        case .lens: L10n.text("镜头")
        case .aperture: L10n.text("光圈")
        case .shutter: L10n.text("快门")
        case .rating: L10n.text("评分")
        }
        return L10n.catalogueTitle("yearbook." + rawValue, fallback: fallback)
    }

    /// Bars that open their photos. An album has no rule for the others.
    package var albumField: SmartAlbumField? {
        switch self {
        case .stock: .stock
        case .camera: .camera
        case .lens: .lens
        case .rating: .rating
        case .aperture, .shutter: nil
        }
    }
}

package struct YearbookBar: Codable, Equatable, Identifiable, Sendable {
    /// A year or month, a name, a stop, a speed or a rating.
    package var label: String
    package var photos: Int
    package var rolls: Int
    package var keepers: Int
    /// Everything that did not get a bar of its own.
    package var isRest: Bool

    package var id: String { isRest ? "rest" : "=" + label }
}

package struct YearbookSection: Codable, Equatable, Identifiable, Sendable {
    package var kind: YearbookKind
    package var bars: [YearbookBar]
    /// Photos without this note. They are named, not drawn: a tall bar of
    /// blanks would flatten the ones that say something.
    package var unknown: Int

    package var id: String { kind.rawValue }
}

package struct Yearbook: Codable, Equatable, Sendable {
    /// Nil covers all years.
    package var year: Int?
    package var years: [Int]
    package var rolls: Int
    package var photos: Int
    package var keepers: Int
    package var favorites: Int
    /// Photos counted under the day they were imported.
    package var undated: Int
    package var isMonthly: Bool
    package var timeline: [YearbookBar]
    package var sections: [YearbookSection]

    /// Four stars and more are worth a print.
    package static let keeperRating = 4
    package static let barLimit = 8
}

private struct YearbookExposure {
    let roll: Int
    let asset: FilmAsset
    let year: Int
    let month: Int
    let isDated: Bool

    var isKeeper: Bool { asset.rating >= Yearbook.keeperRating || asset.isFavorite }
}

package extension LibraryStore {
    var canShowYearbook: Bool { rolls.contains { $0.assets.contains { $0.trashedAt == nil } } }

    func showYearbook(year: Int? = nil) {
        guard canShowYearbook else { return }
        let all = yearbookExposures()
        let years = Set(all.map(\.year)).sorted()
        let chosen = year.flatMap { years.contains($0) ? $0 : nil }
        let shown = chosen == nil ? all : all.filter { $0.year == chosen }
        // One year alone is more telling month by month.
        let isMonthly = chosen != nil || years.count == 1
        yearbook = Yearbook(
            year: chosen, years: years.reversed(), rolls: Set(shown.map(\.roll)).count, photos: shown.count,
            keepers: shown.count(where: \.isKeeper), favorites: shown.count(where: \.asset.isFavorite),
            undated: shown.count { !$0.isDated }, isMonthly: isMonthly,
            timeline: timeline(shown, isMonthly: isMonthly, years: years),
            sections: YearbookKind.allCases.compactMap { section($0, shown) }
        )
    }

    /// Turns a bar into a smart album, ready to be named or refined.
    func newAlbum(from kind: YearbookKind, label: String) {
        guard let book = yearbook, let field = kind.albumField, canEditSideFile(.albums) else { return }
        let photos = yearbookExposures().filter {
            (book.year == nil || $0.year == book.year) && matches(value(kind, $0), label)
        }
        guard !photos.isEmpty else { return }
        var rules = [SmartAlbumRule(field, .equals, label)]
        // An album reads the day of each photo, not the one of its roll.
        if let year = book.year, photos.allSatisfy({ $0.asset.record?.exposedAt != nil }) {
            rules.append(SmartAlbumRule(.date, .equals, String(year)))
        }
        yearbook = nil
        newAlbum(rules: rules)
    }

    // MARK: Counting

    /// Every exposure once. A virtual copy is no other photo.
    private func yearbookExposures() -> [YearbookExposure] {
        var result = [YearbookExposure]()
        for (index, roll) in rolls.enumerated() {
            let assets = roll.assets.filter { $0.trashedAt == nil }
            // A roll is usually finished within days: one date speaks for the rest.
            let known = assets.compactMap { $0.record?.exposedAt }.min()
            var seen = Set<UUID>()
            for asset in assets where seen.insert(asset.familyID).inserted {
                let written = asset.record?.exposedAt ?? known
                let day = written ?? SmartAlbumRule.day(of: asset.importedAt)
                let parts = day.prefix(10).split(separator: "-").compactMap { Int($0) }
                guard parts.count >= 2 else { continue }
                result.append(YearbookExposure(roll: index, asset: asset, year: parts[0], month: parts[1], isDated: written != nil))
            }
        }
        return result
    }

    private func bar(_ label: String, _ photos: [YearbookExposure], isRest: Bool = false) -> YearbookBar {
        YearbookBar(label: label, photos: photos.count, rolls: Set(photos.map(\.roll)).count,
                    keepers: photos.count(where: \.isKeeper), isRest: isRest)
    }

    private func timeline(_ photos: [YearbookExposure], isMonthly: Bool, years: [Int]) -> [YearbookBar] {
        if isMonthly {
            let months = Dictionary(grouping: photos, by: \.month)
            return (1...12).map { bar(String($0), months[$0] ?? []) }
        }
        guard let first = years.first, let last = years.last else { return [] }
        let found = Dictionary(grouping: photos, by: \.year)
        // Empty years stay, so that a pause is visible. Decades of them do not.
        let range = last - first < 40 ? Array(first...last) : years
        return range.map { bar(String($0), found[$0] ?? []) }
    }

    private func value(_ kind: YearbookKind, _ exposure: YearbookExposure) -> String {
        let roll = rolls[exposure.roll], record = exposure.asset.record
        let found: String? = switch kind {
        case .stock: roll.filmStock
        case .camera: roll.filmCamera
        case .lens: record?.lens ?? roll.filmLens
        case .aperture: record?.text(.aperture)
        case .shutter: record?.text(.shutter)
        case .rating: exposure.asset.rating > 0 ? String(exposure.asset.rating) : nil
        }
        return found?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func matches(_ found: String, _ label: String) -> Bool {
        found.compare(label, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    private func section(_ kind: YearbookKind, _ photos: [YearbookExposure]) -> YearbookSection? {
        var groups = [String: [YearbookExposure]]()
        var names = [String: String]()
        var unknown = 0
        for photo in photos {
            let name = value(kind, photo)
            guard !name.isEmpty else {
                unknown += 1
                continue
            }
            // "portra 400" and "Portra 400" are one film.
            let key = name.lowercased()
            groups[key, default: []].append(photo)
            if names[key] == nil { names[key] = name }
        }
        guard !groups.isEmpty else { return nil }
        let ranked = groups.keys.sorted { first, second in
            let counts = (groups[first]!.count, groups[second]!.count)
            return counts.0 == counts.1 ? first < second : counts.0 > counts.1
        }
        // One name more than fits gets its own bar instead of a rest of one.
        let shown = ranked.count <= Yearbook.barLimit + 1 ? ranked : Array(ranked.prefix(Yearbook.barLimit))
        let rest = ranked.dropFirst(shown.count).flatMap { groups[$0]! }
        var bars = sorted(shown, as: kind, photos: groups).map { bar(names[$0]!, groups[$0]!) }
        if !rest.isEmpty { bars.append(bar("", rest, isRest: true)) }
        return YearbookSection(kind: kind, bars: bars, unknown: unknown)
    }

    /// Stops, speeds and stars have an order of their own.
    private func sorted(_ keys: [String], as kind: YearbookKind, photos: [String: [YearbookExposure]]) -> [String] {
        func order(_ key: String) -> Double {
            guard let record = photos[key]?.first?.asset.record else { return .infinity }
            return (kind == .aperture ? record.aperture : record.seconds) ?? .infinity
        }
        switch kind {
        case .aperture, .shutter: return keys.sorted { order($0) < order($1) }
        case .rating: return keys.sorted(by: >)
        case .stock, .camera, .lens: return keys
        }
    }
}
