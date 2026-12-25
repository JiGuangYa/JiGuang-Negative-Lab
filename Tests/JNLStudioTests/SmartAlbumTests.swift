import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct SmartAlbumTests {
    private func finds(_ rule: SmartAlbumRule, _ asset: FilmAsset, _ roll: FilmRoll, missing: Bool = false) -> Bool {
        SmartAlbum(rules: [rule]).matcher(in: roll, isMissing: { _ in missing })(asset)
    }

    private var photo: FilmAsset {
        var asset = FilmAsset(url: URL(fileURLWithPath: "/tmp/Kyoto_012.tif"), isConverted: true)
        asset.rating = 4
        asset.colorLabel = FilmColorLabel.green.rawValue
        asset.isFavorite = true
        var record = FrameRecord()
        record.set(.date, "2026-10-03 14:20")
        record.set(.place, "京都 鸭川")
        record.set(.lens, "Nokton 40")
        asset.record = record
        return asset
    }

    private var roll: FilmRoll {
        FilmRoll(name: "秋日", filmStock: "Kodak Portra 400", filmCamera: "Leica M6", filmLens: "Summicron 35", ratedISO: 200, rollNotes: "推冲一档")
    }

    @Test func searchByValue() {
        func matches(_ query: String) -> Bool {
            LibrarySearch(query).matcher(in: roll, isMissing: { _ in false })(photo)
        }
        #expect(matches(#"rating:>3 iso:>=200 camera:leica label:green is:favorite date:2026-10 -stock:gold "kodak portra""#))
        #expect(matches(#"评分：4 感光度:<400 相机:"Leica M6" 色标:绿 是:收藏 日期:2026 -胶片:gold 鸭川"#))
        #expect(!matches("rating:>4") && !matches("iso:<200") && !matches("-stock:portra"))
        #expect(!matches("label:red") && !matches("is:offline") && !matches("date:2026-09"))
        for token in ["odd:token", "rating:>", "date:2026-", "iso:", "is:fa", "label:r", "camera:\"foo"] {
            #expect(LibrarySearch(token).phrases == [token])
        }
        #expect(LibrarySearch.suggestions("Kyoto -cam") == ["Kyoto -camera:"])
        #expect(LibrarySearch.suggestions("评") == ["评分:"])
    }

    @Test func rulesReadThePhotoItsNotesAndItsRoll() {
        let yes: [SmartAlbumRule] = [
            .init(.rating, .atLeast, "4"), .init(.rating, .atMost, "4"), .init(.rating, .equals, "4"),
            .init(.colorLabel, .equals, "4"), .init(.colorLabel, .differs, "1"), .init(.favorite, .equals),
            .init(.state, .equals, "converted"), .init(.state, .differs, "offline"), .init(.state, .differs, "monochrome"),
            .init(.stock, .contains, "portra"), .init(.stock, .differs, "Portra"), .init(.stock, .excludes, "Ektar"),
            .init(.camera, .equals, "leica m6"), .init(.camera, .isFilled), .init(.iso, .atMost, "200"),
            .init(.roll, .contains, "秋"), .init(.place, .contains, "鸭川"), .init(.note, .contains, "推冲"),
            .init(.filename, .contains, "kyoto"), .init(.imported, .within, "1"),
        ]
        for rule in yes { #expect(finds(rule, photo, roll), "\(rule)") }
        let no: [SmartAlbumRule] = [
            .init(.rating, .atLeast, "5"), .init(.colorLabel, .equals, "1"), .init(.favorite, .differs),
            .init(.state, .equals, "offline"), .init(.stock, .excludes, "portra"), .init(.camera, .isEmpty),
            .init(.iso, .atLeast, "400"), .init(.place, .contains, "Tokyo"), .init(.filename, .excludes, "012"),
            .init(.imported, .until, "2001"),
        ]
        for rule in no { #expect(!finds(rule, photo, roll), "\(rule)") }
        #expect(finds(.init(.state, .equals, "offline"), photo, roll, missing: true))
    }

    /// The lens written down for a frame replaces the one of the roll.
    @Test func aFrameKnowsItsOwnLens() {
        var plain = photo
        plain.record = nil
        #expect(finds(.init(.lens, .contains, "Nokton"), photo, roll) && !finds(.init(.lens, .contains, "Summicron"), photo, roll))
        #expect(finds(.init(.lens, .contains, "Summicron"), plain, roll))
    }

    @Test func datesMayBeAYearAMonthOrADay() {
        for value in ["2026", "2026-10", "2026/10/3", "2026年10月3日", "2026.10"] {
            #expect(finds(.init(.date, .equals, value), photo, roll), "\(value)")
            #expect(finds(.init(.date, .since, value), photo, roll), "\(value)")
            // The last month still belongs to it.
            #expect(finds(.init(.date, .until, value), photo, roll), "\(value)")
        }
        #expect(!finds(.init(.date, .equals, "2025"), photo, roll) && !finds(.init(.date, .since, "2026-11"), photo, roll))
        #expect(!finds(.init(.date, .until, "2026-09"), photo, roll) && finds(.init(.date, .isFilled), photo, roll))
        var undated = photo
        undated.record = nil
        #expect(finds(.init(.date, .isEmpty), undated, roll) && !finds(.init(.date, .since, "1990"), undated, roll))
        for value in ["", "soon", "20", "2026-13"] { #expect(!SmartAlbumRule(.date, .equals, value).isComplete, "\(value)") }
    }

    @Test func allOrAnyRuleHasToHold() {
        let rules: [SmartAlbumRule] = [.init(.stock, .contains, "Portra"), .init(.rating, .atLeast, "5"), .init(.place, .contains, "")]
        // The unfinished rule takes no part.
        var album = SmartAlbum(rules: rules)
        #expect(!album.matcher(in: roll, isMissing: { _ in false })(photo))
        album.matchesAll = false
        #expect(album.matcher(in: roll, isMissing: { _ in false })(photo))
        album.rules = [.init(.place, .contains, "")]
        #expect(!album.matcher(in: roll, isMissing: { _ in false })(photo))
        #expect(SmartAlbum(rules: rules).suggestedName == "Portra · ≥ ★★★★★")
    }

    @Test func anotherFieldStartsWithAValueThatFits() {
        var rule = SmartAlbumRule(.stock, .contains, "Gold")
        let stock = rule
        rule.field = .camera
        #expect(rule.adapted(from: stock).value == "Gold")
        rule.field = .rating
        #expect(rule.adapted(from: stock).value == "4" && rule.adapted(from: stock).comparison == .atLeast)
        let recent = SmartAlbumRule(.imported)
        var since = recent
        since.comparison = .since
        #expect(recent.value == "30" && since.adapted(from: recent).value.count == 4)
    }

    @Test func anAlbumFollowsTheLibraryAndSurvivesARestart() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        store.libraryFilter.minimumRating = 3
        #expect(store.perform(.newAlbum))
        #expect(store.albumDraft?.album.rules.map(\.value) == ["3"] && store.photos(in: store.albumDraft!.album).isEmpty)
        store.libraryFilter = LibraryFilter()
        #expect(await store.saveAlbumDraft())
        let album = try #require(store.smartAlbums.first)
        #expect(album.name == "≥ ★★★" && store.selectedAlbum == album && store.filteredAssets.isEmpty)
        #expect(store.collectionTitle == album.name && store.albumDraft == nil)

        await store.selectSection(.allPhotos)
        await store.selectAsset(ids[1])
        store.perform(.rate(5))
        #expect(store.photoCount(ofAlbum: album.id) == 1)
        await store.selectAlbum(album.id)
        #expect(store.filteredAssets.map(\.id) == [ids[1]] && store.selectedAssetID == ids[1])

        // Undo returns to the album the photo was seen in.
        store.perform(.rotateRight)
        await store.selectSection(.allPhotos)
        library.undo()
        #expect(store.selectedAlbum == album)

        store.editAlbum(album.id)
        var changed = try #require(store.albumDraft?.album)
        changed.name = "  精选  "
        changed.rules.append(SmartAlbumRule(.place))
        store.updateAlbumDraft(changed)
        #expect(await store.saveAlbumDraft())
        #expect(store.smartAlbums.map(\.name) == ["精选"] && store.smartAlbums[0].rules.count == 1)

        let reopened = try await DarkroomLibrary(root: library.root)
        #expect(reopened.store.smartAlbums == store.smartAlbums)
    }

    /// Two rolls whose notes and names overlap.
    private func archive() async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary(["Kyoto_1.png", "Kyoto_2.png", "Walk_3.png", "Walk_4.png"])
        let store = library.store
        var rolls = [store.rolls[0], FilmRoll(name: "Osaka", filmStock: "Ilford HP5 Plus", filmCamera: "Nikon FM2")]
        rolls[1].assets = Array(rolls[0].assets.suffix(2))
        rolls[0].assets = Array(rolls[0].assets.prefix(2))
        rolls[0].name = "Kyoto spring"
        rolls[0].filmStock = "Kodak Portra 400"
        rolls[0].filmCamera = "Leica M6"
        rolls[0].ratedISO = 400
        rolls[0].assets[0].rating = 5
        rolls[0].assets[1].rating = 2
        rolls[1].assets[0].rating = 4
        rolls[1].assets[0].colorLabel = FilmColorLabel.red.rawValue
        rolls[1].assets[0].isFavorite = true
        rolls[1].assets[1].record = FrameRecord()
        rolls[1].assets[1].record?.set(.place, "Dotonbori")
        rolls[1].assets[1].record?.set(.date, "2026-10-03")
        store.rolls = rolls
        return library
    }

    @Test(arguments: [
        "stock:portra rating:>3 -is:exported", "rating:>=2 -rating:>=5", "-rating:<3", "-rating:5", "-rating:0", "-stock:portra",
        "-label:red", "-is:favorite", "is:favorite rating:4", "iso:>=200", "camera:leica -filename:1", "date:2026-10",
        "Dotonbori", "Osaka", "Kodak Portra 400", "leica", "ISO 400", "kyoto_1", "\"walk\" rating:4", "nothing like this",
    ])
    func aSearchBecomesTheAlbumThatFindsTheSame(query: String) async throws {
        let library = try await archive()
        defer { library.close() }
        let store = library.store
        await store.selectSection(.allPhotos)
        store.searchText = query
        store.newAlbum()
        let draft = try #require(store.albumDraft)
        #expect(draft.leftOut.isEmpty && draft.album.matchesAll)
        #expect(Set(store.photos(in: draft.album).map(\.id)) == Set(store.filteredAssets.map(\.id)), "\(draft.album.rules)")
    }

    @Test func whatAnAlbumCannotHoldIsNamed() async throws {
        let library = try await archive()
        defer { library.close() }
        let store = library.store
        await store.selectSection(.allPhotos)
        // Neither "not four stars" nor a word found in two fields is a rule,
        // and a roll without a speed answers to neither side of a number.
        for (query, left, count) in [("-rating:4 stock:portra", "-rating:4", 1), ("-iso:>=400", "-iso:>=400", 1)] {
            store.searchText = query
            store.newAlbum()
            #expect(store.albumDraft?.leftOut == [left] && store.albumDraft?.album.rules.count == count)
        }
        store.rolls[1].rollNotes = "after Kyoto"
        store.searchText = "kyoto"
        store.newAlbum()
        #expect(store.albumDraft?.leftOut == ["kyoto"])
        #expect(store.albumDraft?.album.rules.map(\.field) == [.filename])
        // It stays named while the rules are changed.
        var album = try #require(store.albumDraft?.album)
        album.name = "Kyoto"
        store.updateAlbumDraft(album)
        #expect(store.albumDraft?.leftOut == ["kyoto"])
    }

    @Test func theFilterAndTheRollComeAlong() async throws {
        let library = try await archive()
        defer { library.close() }
        let store = library.store
        await store.selectRoll(store.rolls[0].id)
        store.searchText = "rating:>=2 camera:leica"
        store.libraryFilter.minimumRating = 2
        store.newAlbum()
        let album = try #require(store.albumDraft?.album)
        #expect(album.rules.map(\.field) == [.roll, .rating, .camera])
        #expect(Set(store.photos(in: album).map(\.id)) == Set(store.filteredAssets.map(\.id)))
        store.searchText = (1...14).map { "filename:a\($0)" }.joined(separator: " ")
        store.newAlbum()
        #expect(store.albumDraft?.album.rules.count == SmartAlbum.ruleLimit)
        #expect(store.albumDraft?.leftOut.count == 4)
        // Without a search nothing changes.
        store.searchText = ""
        store.libraryFilter = LibraryFilter()
        store.newAlbum()
        #expect(store.albumDraft?.album.rules.map(\.field) == [.rating] && store.albumDraft?.leftOut == [])
    }

    @Test func deletingAnAlbumKeepsItsPhotos() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.newAlbum()
        var album = try #require(store.albumDraft?.album)
        album.rules = [SmartAlbumRule(.filename, .contains, "A")]
        store.updateAlbumDraft(album)
        #expect(await store.saveAlbumDraft())
        store.perform(.rotateRight)
        // Cancelled.
        store.perform(.deleteAlbum)
        #expect(store.smartAlbums.count == 1 && library.platform.prompts == [.deleteAlbum])
        await store.deleteAlbum(album.id)
        #expect(store.smartAlbums.isEmpty && store.selectedSection == .allPhotos && store.filteredAssets.count == 2)
        // Going back must not open an album that is gone.
        library.undo()
        #expect(store.selectedSection == .allPhotos && !store.filteredAssets.isEmpty)
        #expect(!store.canPerform(.editAlbum) && !store.canPerform(.deleteAlbum))
    }

    @Test func aDamagedFileIsKeptAside() async throws {
        let root = try temporaryFolder(), photo = root.appendingPathComponent("A.png")
        try Data("fixture".utf8).write(to: photo)
        try JSONEncoder().encode([FilmRoll(name: "测试", assets: [FilmAsset(url: photo, isConverted: true)])])
            .write(to: root.appendingPathComponent("library.json"))
        try Data("{".utf8).write(to: root.appendingPathComponent("albums.json"))
        let library = try await DarkroomLibrary(root: root)
        defer { library.close() }
        let store = library.store
        #expect(store.smartAlbums.isEmpty && store.alert?.text.contains("智能相簿") == true)
        store.newAlbum()
        #expect(await store.saveAlbumDraft())
        let files = try FileManager.default.contentsOfDirectory(atPath: library.root.path).filter { $0.hasPrefix("albums") }
        #expect(files.count == 2)
    }
}
