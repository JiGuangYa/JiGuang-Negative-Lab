import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct FrameImportTests {
    /// Finish development before taking whole-library snapshots. Thumbnail
    /// analysis must not change a previously unmeasured photo during review.
    private func measuredLibrary(_ count: Int) async throws -> DarkroomLibrary {
        try await DarkroomLibrary((0..<count).map { "Test-\($0).png" }) { assets in
            for i in assets.indices {
                var analysis = FilmAnalysis.fallback
                analysis.densityStatistics = DensityStatistics(
                    filmBaseLinear: .init(red: 0.7, green: 0.4, blue: 0.2),
                    maximumDensityLinear: .init(red: 0.05, green: 0.03, blue: 0.02),
                    apertureSampleCount: 1000, filmBaseSampleCount: 200, filmBaseSource: .filmBorder
                )
                assets[i].filmAnalysis = analysis
                assets[i].adjustments.exposure = 0.25
            }
        }
    }

    private func fixture(_ library: DarkroomLibrary) throws -> URL {
        let url = library.root.appendingPathComponent("Test-試験.GPX")
        var text = "<gpx version=\"1.1\"><trk><trkseg>"
        for i in 0...4 {
            text += """
            <trkpt lat="0" lon="0.00\(i)"><time>2096-03-01T01:0\(i):03Z</time><name>Test・試験, %1$@ &amp; \(i)</name></trkpt>
            """
        }
        try Data((text + "</trkseg></trk></gpx>").utf8).write(to: url)
        return url
    }

    @Test func previewOffsetLocksSelectionPersistenceUndoAndPrivacy() async throws {
        let library = try await measuredLibrary(5)
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        for (i, id) in ids.enumerated() {
            store.setRecord(.date, "2096-03-01 06:3\(i)", for: [id])
            store.setRecord(.note, "Test & «%@»", for: [id])
            store.setRecord(.lens, "Test 13mm", for: [id])
            store.setRecord(.aperture, "4", for: [id])
            store.setRecord(.shutter, "125", for: [id])
        }
        store.setRecord(.place, "Test A", for: [ids[1]])
        store.setLocked(true, [ids[2]])
        await store.selectAsset(ids[0])
        for id in ids[1...3] { await store.selectAsset(id, mode: .toggle) }
        let before = try library.saved()
        let oldJSON = try Data(contentsOf: library.root.appendingPathComponent("library.json"))
        #expect(!String(decoding: oldJSON, as: UTF8.self).contains("trackPlace"))
        let file = try fixture(library), original = try Data(contentsOf: file)
        library.platform.urls = [file]
        store.showFrameLog()
        store.importFrameLog()
        await store.frameImportTask?.value
        #expect(store.frameLog?.preview?.changed == 0)
        store.reviewFrameImport(offset: 330)
        let review = try #require(store.frameLog?.preview)
        #expect(review.changed == 2 && review.replaced == 0 && review.filled == 2)
        #expect(review.locked == 1 && review.excluded == 1)
        #expect(review.matches.first?.sourceTime == "2096-03-01T01:00:03Z")
        #expect(review.matches.first?.changes.first?.after == "Test・試験, %1$@ & 0")
        #expect(store.rolls[0].assets == before)
        store.reviewFrameImport(overwrite: true)
        store.reviewFrameImport(toggle: ids[3])
        let updated = try #require(store.frameLog?.preview)
        #expect(updated.changed == 2 && updated.replaced == 1 && updated.filled == 1)
        store.applyFrameImport(updated.id)
        let saved = try library.saved()
        #expect(saved[0].record?.text(.place) == "Test・試験, %1$@ & 0")
        #expect(saved[1].record?.text(.place) == "Test・試験, %1$@ & 1")
        for i in 0...1 {
            var expected = before[i]
            expected.record?.place = nil
            expected.record?.trackPlace = saved[i].record?.trackPlace
            #expect(expected == saved[i])
            let metadata = store.exportMetadata(for: saved[i])
            #expect(!metadata.xmpPacket(version: "1").contains("試験"))
            #expect(!metadata.summary.contains("試験") && metadata.record?.trackPlace == nil)
        }
        #expect(saved[2...] == before[2...])
        #expect(try Data(contentsOf: file) == original)
        #expect(try String(contentsOf: saved[0].url, encoding: .utf8) == "fixture Test-0.png")
        let csv = library.root.appendingPathComponent("Test.csv")
        store.exportFrameLog(to: csv)
        #expect(try !String(contentsOf: csv, encoding: .utf8).contains("試験"))
        store.endFrameLog()
        library.undo()
        #expect(try library.saved() == before)
        store.perform(.redo)
        #expect(try library.saved() == saved)
        let copy = try temporaryFolder()
        try Data(contentsOf: library.root.appendingPathComponent("library.json")).write(to: copy.appendingPathComponent("library.json"))
        let reopened = try await DarkroomLibrary(root: copy)
        defer { reopened.close() }
        #expect(reopened.store.rolls[0].assets.map(\.record) == saved.map(\.record))
    }

    @Test func cancelStaleSourcesDuplicateAndMissingTimesNeverApply() async throws {
        let library = try await measuredLibrary(4)
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        store.setRecord(.date, "2096-03-01 01:00", for: Set(ids[0...1]))
        store.setRecord(.date, "2096-03-01", for: [ids[2]])
        store.setRecord(.date, "2096-03-01 01:03", for: [ids[3]])
        let before = store.rolls
        let file = try fixture(library)
        store.showFrameLog()
        store.importFrameLog(from: file)
        let reading = store.frameImportTask
        store.cancelFrameImport()
        await reading?.value
        #expect(store.frameLog?.preview == nil && store.rolls == before)
        await store.importURLs([file])
        await store.frameImportTask?.value
        let review = try #require(store.frameLog?.preview)
        #expect(review.missing == 1 && review.ambiguous == 2 && review.changed == 1)
        store.cancelFrameImport()
        store.applyFrameImport(review.id)
        #expect(store.rolls == before)
        store.importFrameLog(from: file)
        await store.frameImportTask?.value
        let fresh = try #require(store.frameLog?.preview)
        try Data("<gpx>".utf8).write(to: file)
        store.applyFrameImport(fresh.id)
        #expect(store.frameLog?.isWarning == true && store.rolls == before)
        store.importFrameLog(from: file)
        await store.frameImportTask?.value
        #expect(store.frameLog?.isWarning == true && store.frameLog?.preview == nil)
        store.importFrameLog(from: try fixture(library))
        await store.frameImportTask?.value
        let pending = try #require(store.frameLog?.preview)
        store.setRecord(.note, "Test later", for: [ids[3]])
        store.applyFrameImport(pending.id)
        #expect(store.frameLog?.isWarning == true && store.asset(withID: ids[3])?.record?.text(.place) == "")
        #expect(store.asset(withID: ids[3])?.record?.note == "Test later")
    }

    @Test func tablesKeepExistingTextUnlessReviewed() async throws {
        let library = try await DarkroomLibrary(["Test-0.png", "Test-1.png", "Test-2.png"])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        store.showFrameLog()
        store.setRecord(.note, "Test old", for: [ids[0]])
        store.setRecord(.place, "Test city", for: [ids[0]])
        let url = library.root.appendingPathComponent("test.tsv")
        try Data("Frame\tNotes\tPlace\tAperture\n1\tTest new\t\t8\n2\tTest B\t\t\n2\tTest C\t\t\nbad\tTest D\t\t".utf8).write(to: url)
        store.importFrameLog(from: url)
        let review = try #require(store.frameLog?.preview)
        #expect(review.changed == 1 && review.filled == 2 && review.replaced == 0)
        #expect(review.matches.first?.changes.filter { $0.before.isEmpty }.map(\.field) == [.number, .aperture])
        #expect(review.ambiguous == 1 && review.invalid == 1)
        #expect(store.frameLogRows[0].values[2] == "")
        store.applyFrameImport(review.id)
        let records = store.rolls[0].assets.map(\.record)
        #expect(records[0]?.note == "Test old" && records[0]?.place == "Test city" && records[0]?.aperture == 8)
        #expect(records[1] == nil && records[2] == nil)
        store.importFrameLog(from: url)
        store.reviewFrameImport(overwrite: true)
        let replacement = try #require(store.frameLog?.preview)
        #expect(replacement.replaced == 1 && replacement.filled == 0)
        store.applyFrameImport(replacement.id)
        #expect(store.frameLogRows[0].values[6] == "Test new")
    }

    @Test func lockedCopiesProtectTheExposureAndWebAlbumsNeverReceiveTrackCoordinates() async throws {
        let library = try await DarkroomLibrary(["Test-A.png", "Test-B.png"])
        defer { library.close() }
        let store = library.store, first = library.asset.id
        store.setSelectedRecord(.date, "2096-03-01 01:02")
        store.createVirtualCopies()
        let copy = try #require(store.selectedAssetID)
        store.setLocked(true, [copy])
        let track = library.root.appendingPathComponent("Test.gpx")
        try Data("""
        <gpx version="1.0"><wpt lat="0.001234" lon="-0.005678"><time>2096-03-01T01:02:40Z</time></wpt></gpx>
        """.utf8).write(to: track)
        store.showFrameLog()
        store.importFrameLog(from: track)
        await store.frameImportTask?.value
        #expect(store.frameLog?.preview?.locked == 1 && store.frameLog?.preview?.changed == 0)
        store.cancelFrameImport()
        store.setLocked(false, [copy])
        store.importFrameLog(from: track)
        await store.frameImportTask?.value
        let plan = try #require(store.frameLog?.preview)
        #expect(plan.changed == 1)
        let recipe = store.webAlbumRecipe
        store.applyFrameImport(plan.id)
        store.endFrameLog()
        #expect(store.webAlbumRecipe == recipe)
        // A native text field can commit its original value on losing focus.
        store.setSelectedRecord(.place, "0.001234, -0.005678")
        for id in [first, copy] {
            let photo = try #require(store.asset(withID: id))
            #expect(photo.record?.text(.place) == "0.001234, -0.005678")
            #expect(photo.record?.place == nil)
            let metadata = store.exportMetadata(for: photo)
            #expect(!metadata.keywords.contains(where: { $0.contains("0.001234") }))
            #expect(!metadata.xmpPacket(version: "1").contains("GPS"))
        }
        let output = library.root.appendingPathComponent("Test-album.html")
        store.webAlbumRecipe.packaging = .file
        store.webAlbumRecipe.captions = [.place]
        store.beginWebAlbum()
        await store.writeWebAlbum(to: output)?.value
        let html = try String(contentsOf: output, encoding: .utf8)
        #expect(!html.contains("0.001234") && !html.contains("-0.005678"))
        store.endWebAlbum()
        store.searchText = "0.001234"
        #expect(Set(store.filteredAssets.map(\.id)) == [first, copy])
    }

    @Test func fileLimitsAndMultipleInputsLeaveTheLibraryAlone() async throws {
        let library = try await measuredLibrary(1)
        defer { library.close() }
        let store = library.store, before = store.rolls
        store.showFrameLog()
        let url = try fixture(library)
        library.platform.urls = [url, url]
        store.importFrameLog()
        #expect(store.frameLog?.notice?.parts.first?.key == "record.drop")
        let oversized = library.root.appendingPathComponent("Test-large.gpx")
        try Data(repeating: 32, count: (8 << 20) + 1).write(to: oversized)
        store.importFrameLog(from: oversized)
        await store.frameImportTask?.value
        #expect(store.frameLog?.notice?.parts.first?.key == "record.limit")
        store.importFrameLog(from: try #require(URL(string: "urn:test:fixture.gpx")))
        await store.frameImportTask?.value
        #expect(store.frameLog?.notice?.parts.first?.key == "record.invalidFile")
        #expect(store.frameLog?.preview == nil && store.rolls == before)
    }
}
