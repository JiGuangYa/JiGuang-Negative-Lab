import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct FilmStockTests {
    @Test func anyFilmCanBeNamedWithoutChangingThePicture() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        let roll = store.rolls[0].id, picture = library.asset
        #expect(store.recommendedFilmStockProfile == nil && store.ownFilmStocks.isEmpty)
        #expect(store.perform(.filmStock, source: .roll(roll)))
        #expect(store.stockDraft?.family == .colorNegative && store.stockDraft?.name == "")
        store.updateFilmStock("  Kentmere\n Pan 400 ")
        store.stockDraft?.family = .blackAndWhiteNegative
        store.applyFilmStock()
        #expect(store.stockDraft == nil && store.rolls[0].filmStock == "Kentmere Pan 400")
        #expect(library.asset == picture)
        #expect(store.ownFilmStocks == [FilmStockChoice(name: "Kentmere Pan 400", family: .blackAndWhiteNegative, isBuiltIn: false)])
        // The general starting point, and it says so.
        #expect(store.recommendedFilmStockProfile?.id == "generic-bw-negative" && store.selectedFilmStockProfile == nil)
        #expect(store.filmStockSummary?.contains("通用黑白负片") == true)
        store.applySelectedFilmStockRecommendation()
        #expect(library.asset.adjustments.monochrome != nil && store.rolls[0].filmStock == "Kentmere Pan 400")
        library.undo()
        library.undo()
        #expect(store.rolls[0].filmStock.isEmpty && library.asset == picture)
        #expect(LibraryStore.filmKinds(in: library.platform.defaults) == ["kentmere pan 400": .blackAndWhiteNegative])
    }

    @Test func aFilmNobodyMeasuredSaysSo() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.setSelectedFilmStock("kodak-vision3-500t")
        #expect(store.rolls[0].filmStock == "Kodak Vision3 500T 5219" && store.selectedFilmStockProfile?.isNameOnly == true)
        #expect(store.filmStockSummary?.contains("通用彩色负片") == true)
        store.setSelectedFilmStock("kodak-gold-200")
        #expect(store.filmStockSummary == store.selectedFilmStockProfile?.summary)
    }

    @Test func aBuiltInNameBecomesTheBuiltInFilm() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.beginFilmStock(ofRoll: store.rolls[0].id)
        store.updateFilmStock("ilford hp5 PLUS")
        #expect(store.stockDraft?.family == .blackAndWhiteNegative)
        store.stockDraft?.family = .colorNegative
        store.applyFilmStock()
        #expect(store.rolls[0].filmStock == "Ilford HP5 Plus" && store.selectedFilmStockProfile?.id == "ilford-hp5-plus")
        #expect(store.ownFilmStocks.isEmpty && LibraryStore.filmKinds(in: library.platform.defaults).isEmpty)
        // An empty name is an unknown film.
        store.beginFilmStock(ofRoll: store.rolls[0].id)
        store.updateFilmStock("  ")
        store.applyFilmStock()
        #expect(store.rolls[0].filmStock.isEmpty)
    }

    @Test func filmsInUseComeFirstMostUsedAtTheTop() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.rolls += ["Lucky 200", "Harman Phoenix 200", "Harman Phoenix 200", "Kodak Gold 200"].map { FilmRoll(name: $0, filmStock: $0) }
        #expect(store.ownFilmStocks.map(\.name) == ["Harman Phoenix 200", "Lucky 200"])
        #expect(store.ownFilmStocks.allSatisfy { $0.family == nil })
        #expect(store.filmStockChoices.prefix(3).map(\.name) == ["Harman Phoenix 200", "Lucky 200", "Kodak Gold 200"])
        #expect(!store.perform(.filmStock, source: .roll(UUID())) && store.stockDraft == nil)
    }
}
