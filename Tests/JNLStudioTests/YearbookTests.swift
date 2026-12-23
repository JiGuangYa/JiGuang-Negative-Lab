import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct YearbookTests {
    private func roll(_ stock: String, camera: String? = nil, dates: [String?], imported: String = "2026-05-01T08:00:00Z") throws -> FilmRoll {
        let day = try Date(imported, strategy: .iso8601)
        let assets = dates.enumerated().map { index, date in
            var asset = FilmAsset(url: URL(fileURLWithPath: "/tmp/\(UUID().uuidString).tif"), importedAt: day)
            var record = FrameRecord()
            if let date { record.set(.date, date) }
            if index == 0 { record.set(.aperture, "8") }
            asset.record = record.isEmpty ? nil : record
            return asset
        }
        return FilmRoll(name: "Roll", filmStock: stock, filmCamera: camera, assets: assets)
    }

    private func store(_ rolls: [FilmRoll]) async throws -> DarkroomLibrary {
        let root = try temporaryFolder()
        var rolls = rolls
        for i in rolls.indices {
            for j in rolls[i].assets.indices {
                let url = root.appendingPathComponent(rolls[i].assets[j].url.lastPathComponent)
                try Data("fixture".utf8).write(to: url)
                rolls[i].assets[j].url = url
            }
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        return try await DarkroomLibrary(root: root)
    }

    private func bars(_ kind: YearbookKind, in store: LibraryStore) -> [String: Int] {
        let bars = store.yearbook?.sections.first { $0.kind == kind }?.bars ?? []
        return Dictionary(uniqueKeysWithValues: bars.map { ($0.label, $0.photos) })
    }

    @Test func yearsMonthsAndNotesAreCounted() async throws {
        var first = try roll("Portra 400", camera: "Leica M6", dates: ["2024-03-02", nil, nil])
        // Another version of a photo is no other photo.
        first.assets.append(first.assets[0].virtualCopy(index: 1, filename: "copy.tif"))
        first.assets[1].rating = 4
        first.assets[2].isFavorite = true
        var second = try roll("portra 400", dates: ["2026-07-01", "2026-08-02"])
        second.assets[0].rating = 3
        let third = try roll("", dates: [nil])
        let library = try await store([first, second, third])
        defer { library.close() }
        let store = library.store

        #expect(store.perform(.yearbook))
        var book = try #require(store.yearbook)
        #expect(book.year == nil && book.years == [2026, 2024] && !book.isMonthly)
        #expect(book.rolls == 3 && book.photos == 6 && book.keepers == 2 && book.favorites == 1)
        // The first frame dates its roll. Only the third roll says nothing.
        #expect(book.undated == 1)
        #expect(book.timeline.map(\.label) == ["2024", "2025", "2026"] && book.timeline.map(\.photos) == [3, 0, 3])
        #expect(bars(.stock, in: store) == ["Portra 400": 5] && bars(.camera, in: store) == ["Leica M6": 3])
        #expect(book.sections.first { $0.kind == .camera }?.unknown == 3)
        #expect(bars(.rating, in: store) == ["4": 1, "3": 1] && bars(.aperture, in: store).values.reduce(0, +) == 3)
        #expect(!book.sections.contains { $0.kind == .lens })

        store.showYearbook(year: 2026)
        book = try #require(store.yearbook)
        #expect(book.isMonthly && book.timeline.count == 12 && book.photos == 3 && book.rolls == 2)
        #expect(book.timeline.filter { $0.photos > 0 }.map(\.label) == ["5", "7", "8"])
        store.showYearbook(year: 1990)
        #expect(store.yearbook?.year == nil && store.yearbook?.photos == 6)
    }

    @Test func rareNamesShareTheLastBar() async throws {
        let rolls = try (0..<11).map { try roll("Film \($0)", dates: Array(repeating: "2026-01-01", count: 12 - $0)) }
        let library = try await store(rolls)
        defer { library.close() }
        library.store.showYearbook()
        let films = try #require(library.store.yearbook?.sections.first { $0.kind == .stock }?.bars)
        #expect(films.count == 9 && films.first?.label == "Film 0" && films.last?.isRest == true)
        #expect(films.last?.photos == 4 + 3 + 2 && films.last?.rolls == 3)
    }

    @Test func aBarBecomesAnAlbumOfTheSamePhotos() async throws {
        let library = try await store([
            try roll("Portra 400", dates: ["2024-03-02", "2024-03-03"]), try roll("Portra 400", dates: ["2026-03-02", "2026-03-03", "2026-03-04"]),
            try roll("HP5", dates: ["2026-01-02", nil]),
        ])
        defer { library.close() }
        let store = library.store
        store.newAlbum(from: .stock, label: "Portra 400")
        #expect(store.albumDraft == nil)
        store.showYearbook(year: 2026)
        store.newAlbum(from: .aperture, label: "f/8")
        #expect(store.albumDraft == nil && store.yearbook != nil)
        store.newAlbum(from: .stock, label: "Portra 400")
        var draft = try #require(store.albumDraft)
        #expect(store.yearbook == nil && draft.isNew && draft.album.rules.map(\.field) == [.stock, .date])
        #expect(store.photos(in: draft.album).count == 3)

        // A frame without a day of its own would drop out of the album.
        store.albumDraft = nil
        store.showYearbook(year: 2026)
        store.newAlbum(from: .stock, label: "HP5")
        draft = try #require(store.albumDraft)
        #expect(draft.album.rules.map(\.field) == [.stock] && store.photos(in: draft.album).count == 2)
    }

    @Test func aLibraryInTheTrashHasNoYearbook() async throws {
        let library = try await store([try roll("HP5", dates: ["2026-01-02"])])
        defer { library.close() }
        #expect(library.store.canPerform(.yearbook))
        library.store.perform(.trash)
        #expect(!library.store.canPerform(.yearbook))
        library.store.showYearbook()
        #expect(library.store.yearbook == nil)
    }
}
