import Foundation
import JNLCore
import Testing
@testable import JNLStudio

/// White balance and headroom chosen while developing.
@MainActor
@Suite("Automatic balance", .serialized)
struct AutoBalanceTests {
    /// Middle tones too blue in every frame, by a different amount in each
    /// scene. `shadow` is how far the darkest tone is above clear film.
    private static func scan(_ index: Int, blue: Double = 0.1, shadow: Double = 0, range: Double = 1.2) -> DensityStatistics {
        func light(_ red: Double, _ green: Double, _ blue: Double) -> RGBValue {
            RGBValue(red: 0.5 * pow(10, -red), green: 0.3 * pow(10, -green), blue: 0.2 * pow(10, -blue))
        }
        let own = blue + Double(index) * 0.035
        return DensityStatistics(
            filmBaseLinear: light(0, 0, 0), maximumDensityLinear: light(range, range, range), apertureSampleCount: 1_000,
            filmBaseSampleCount: 200, filmBaseSource: .filmBorder, apertureHighlightLinear: light(0.2, 0.2, 0.2),
            shadowLinear: light(shadow * range, shadow * range, shadow * range),
            middleLinear: light(0.45 * range, 0.5 * range, (0.5 + own) * range))
    }

    private func library(converted: Bool = false, statistics: @escaping (Int) -> DensityStatistics = { scan($0, shadow: $0 == 5 ? 0.25 : 0) },
                         edit: (inout [FilmAsset]) -> Void = { _ in }) async throws -> DarkroomLibrary {
        let library = try await DarkroomLibrary((1...8).map { "F\($0).png" }) { assets in
            for index in assets.indices {
                assets[index].isConverted = converted
                guard converted else { continue }
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = statistics(index)
                assets[index].filmAnalysis = analysis
                assets[index].adjustments.negativeConversionMethod = .densityV1
            }
            edit(&assets)
        }
        for index in 0..<8 { await library.engine.record(developed: statistics(index), forFile: "F\(index + 1).png") }
        return library
    }

    private func develop(_ store: LibraryStore) async throws {
        store.startBatchConversion()
        for _ in 0..<2000 where store.isBatchRunning || store.rolls[0].assets.contains(where: { !$0.isConverted }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!store.isBatchRunning)
    }

    private func select(_ ids: [UUID], in store: LibraryStore) async {
        await store.selectAsset(ids[0])
        store.selectedAssetIDs = Set(ids)
    }

    private func balances(_ store: LibraryStore) -> [NeutralWhiteBalance?] { store.rolls[0].assets.map(\.adjustments.neutralWhiteBalance) }
    private func headrooms(_ store: LibraryStore) -> [Double?] { store.rolls[0].assets.map { $0.adjustments.densityCalibration?.whiteHeadroom } }

    @Test func aBatchCorrectsTheCastInOneStep() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await develop(store)
        #expect(balances(store).allSatisfy { ($0?.gains.blue ?? 1) < 0.97 && $0?.isAutomatic == true })
        #expect(headrooms(store).enumerated().allSatisfy { ($1 != nil) == ($0 == 5) })
        #expect(store.rolls[0].assets[5].adjustments.densityCalibration?.isHeadroomAutomatic == true)
        library.history.undo()
        #expect(store.rolls[0].assets.allSatisfy { !$0.isConverted && $0.adjustments.neutralWhiteBalance == nil && $0.adjustments.densityCalibration == nil })
    }

    @Test func bothPartsCanBeSwitchedOff() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        #expect(store.balancesColour && store.keepsQuietScenes)
        store.balancesColour = false
        store.keepsQuietScenes = false
        try await develop(store)
        #expect(balances(store).allSatisfy { $0 == nil } && headrooms(store).allSatisfy { $0 == nil })
    }

    @Test func earlierPhotosKeepTheirLookUntilAsked() async throws {
        let library = try await library(converted: true)
        defer { library.close() }
        let store = library.store
        #expect(balances(store).allSatisfy { $0 == nil } && headrooms(store).allSatisfy { $0 == nil })
        await select([store.rolls[0].assets[0].id, store.rolls[0].assets[1].id], in: store)
        #expect(store.perform(.autoBalance))
        #expect(balances(store).map { $0 != nil } == [true, true] + Array(repeating: false, count: 6))
        #expect(headrooms(store).allSatisfy { $0 == nil })
        #expect(store.statusNotice.text.contains("2 张"))
        library.history.undo()
        #expect(balances(store).allSatisfy { $0 == nil })
    }

    @Test func aGreyPickedByHandStays() async throws {
        let picked = try #require(NeutralWhiteBalanceSampler.correction(at: .center, sampledColor: RGBValue(red: 0.5, green: 0.6, blue: 0.5)))
        let library = try await library(edit: { assets in
            assets[2].adjustments.neutralWhiteBalance = picked
            assets[5].adjustments.densityCalibration = DensityCalibration(whiteHeadroom: 2)
        })
        defer { library.close() }
        let store = library.store
        try await develop(store)
        #expect(balances(store)[2] == picked && balances(store)[3]?.isAutomatic == true)
        #expect(headrooms(store)[5] == 2)
        // Unless asked for.
        await select([store.rolls[0].assets[2].id], in: store)
        #expect(store.perform(.autoBalance) && balances(store)[2]?.isAutomatic == true)
    }

    @Test func itsStrengthAndRemovalAreOrdinaryEdits() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await develop(store)
        await store.selectAsset(store.rolls[0].assets[0].id)
        store.control(.neutralStrength).set(0.4, in: store)
        #expect(balances(store)[0]?.strength == 0.4 && balances(store)[0]?.isAutomatic == true)
        store.clearNeutralWhiteBalance()
        #expect(balances(store)[0] == nil && balances(store)[1] != nil)
        library.history.undo()
        library.history.undo()
        #expect(balances(store)[0]?.strength == 0.75)
    }

    @Test func itStaysWithItsFrame() async throws {
        let library = try await library()
        defer { library.close() }
        let store = library.store
        try await develop(store)
        await store.selectAsset(store.rolls[0].assets[5].id)
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[0].id)
        store.pasteAdjustments()
        #expect(headrooms(store)[0] == nil)
        store.copyAdjustments()
        await store.selectAsset(store.rolls[0].assets[5].id)
        store.pasteAdjustments()
        #expect(headrooms(store)[5] != nil)
    }

    @Test func oneSubjectSaysNothingAboutTheFilm() async throws {
        let library = try await library(converted: true, statistics: { _ in Self.scan(0) })
        defer { library.close() }
        #expect(library.store.perform(.autoBalance))
        #expect(balances(library.store).allSatisfy { $0 == nil } && library.store.statusNotice.text.contains("没有找到"))
    }

    @Test func photosFromBeforeAreMeasuredFirst() async throws {
        let library = try await library(converted: true, statistics: { index in
            var statistics = Self.scan(index)
            statistics.middleLinear = nil
            statistics.shadowLinear = nil
            return statistics
        })
        defer { library.close() }
        #expect(library.store.perform(.autoBalance) && library.store.statusNotice.text.contains("重新分析"))
    }

    @Test func headroomIsOneStepAndFollowsLinkedPhotos() async throws {
        let library = try await library(converted: true)
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        await select([ids[0], ids[1]], in: store)
        let control = store.control(.whiteHeadroom)
        #expect(control.isEnabled(in: store) && control.format.display(1.25) == "1.25×")
        for value in [1.1, 1.3, 1.5] { control.set(value, in: store) }
        #expect(headrooms(store)[0] == 1.5 && headrooms(store)[1] == nil)
        library.history.undo()
        #expect(headrooms(store)[0] == nil)
        store.linkDevelopment = true
        control.set(1.4, in: store)
        #expect(headrooms(store)[0] == 1.4 && headrooms(store)[1] == 1.4 && headrooms(store)[2] == nil)
        control.reset(in: store)
        #expect(store.rolls[0].assets[0].adjustments.densityCalibration == nil)
    }

    @Test func headroomFromTheRollIsSolvedForEachPhoto() async throws {
        let library = try await library(converted: true, statistics: { Self.scan($0, range: [0.6, 0.8][safe: $0] ?? 1.2) })
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        await select(Array(ids[0...2]), in: store)
        #expect(store.perform(.rollHeadroom))
        #expect(headrooms(store).prefix(3).elementsEqual([2, 1.5, nil]))
        library.history.undo()
        #expect(headrooms(store).allSatisfy { $0 == nil })
    }

    @Test func headroomNeedsThreeFramesAndANegative() async throws {
        let library = try await library(converted: true, edit: { assets in
            for index in 2..<8 { assets[index].isConverted = false }
        })
        defer { library.close() }
        let store = library.store
        #expect(store.perform(.rollHeadroom) && store.statusNotice.text.contains("不足 3 张"))
        store.treatSelection(asSlide: true)
        #expect(!store.canPerform(.rollHeadroom) && !store.canPerform(.autoBalance) && !store.control(.whiteHeadroom).isEnabled(in: store))
        #expect(store.refusal(of: .autoBalance)?.text.contains("反转片") == true)
    }

    @Test func aFileWithoutTheNewFieldsReadsAsBefore() throws {
        let data = Data(#"{"point":{"x":0.5,"y":0.5},"sampledColor":{"red":0.5,"green":0.5,"blue":0.5},"gains":{"red":1,"green":1,"blue":1},"strength":1,"sampleRadius":0.012}"#.utf8)
        let balance = try JSONDecoder().decode(NeutralWhiteBalance.self, from: data)
        #expect(balance.isAutomatic == nil)
        let written = String(decoding: try JSONEncoder().encode(DensityCalibration()), as: UTF8.self)
        #expect(!written.contains("eadroom"))
        #expect(!String(decoding: try JSONEncoder().encode(balance), as: UTF8.self).contains("isAutomatic"))
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
