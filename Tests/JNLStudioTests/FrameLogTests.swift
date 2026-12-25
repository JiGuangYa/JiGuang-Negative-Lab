import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct FrameLogTests {
    private func ids(_ library: DarkroomLibrary) -> [UUID] { library.store.rolls[0].assets.map(\.id) }

    private func numbers(_ store: LibraryStore) -> [String] { store.frameLogRows.map { $0.values[0] } }

    private func table(_ text: String, _ library: DarkroomLibrary) throws -> URL {
        let url = library.root.appendingPathComponent("log.csv")
        try Data(text.utf8).write(to: url)
        return url
    }

    @Test func fillOnlyMissingDatesAndFreezeInFilmOrder() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, frames = ids(library)
        store.showFrameLog()
        store.numberFrames(FrameNumbering(start: 3, isDescending: true))
        store.setRecord(.date, "1996-02-28 08:03", for: [frames[1]])
        store.fillMissingDates("1995-02-29")
        #expect(store.frameLog?.isWarning == true)
        store.fillMissingDates("1996-02-29")
        #expect(store.frameLogRows.map { $0.values[1] } == ["1996-02-29", "1996-02-28 08:03", "1996-02-29"])
        store.endFrameLog()
        library.undo()
        #expect(store.rolls[0].assets.map { $0.record?.exposedAt } == [nil, "1996-02-28 08:03", nil])
        store.showFrameLog()
        store.fillMissingDates("1996-02-29")
        store.endFrameLog()
        store.selectAllVisible()
        store.exportSelection()
        #expect(store.exportDateNotice.parts.first?.key == "export.manyDates")
        store.enqueueExportDraft()
        store.setRecord(.date, "2001-07-01", for: [frames[0]])
        await store.exportQueueTask?.value
        let times = frames.map { id in store.exportJobs.first { $0.asset.id == id }?.metadata?.originalTime }
        #expect(times == ["1996:02:29 12:00:02", "1996:02:28 08:03:00", "1996:02:29 12:00:00"])
        #expect(store.asset(withID: frames[2])?.record?.exposedAt == "1996-02-29")
    }

    @Test func notesBelongToTheExposureAndItsCopies() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store, first = ids(library)[0]
        await store.selectAsset(first)
        store.setSelectedRecord(.aperture, "2.8")
        store.setSelectedRecord(.shutter, "125")
        store.createVirtualCopies()
        let copy = try #require(store.selectedAsset)
        #expect(copy.isVirtualCopy && copy.record?.exposure == "f/2.8 · 1/125")
        store.setSelectedRecord(.place, "Kamo River")
        #expect(store.asset(withID: first)?.record?.place == "Kamo River")
        #expect(store.frameLabel(of: copy) == "1")
        store.setSelectedRecord(.number, "12a")
        #expect(store.frameLabel(of: store.asset(withID: first)!) == "12A")

        // One step back for both.
        library.undo()
        #expect(store.asset(withID: first)?.record?.number == nil && store.asset(withID: copy.id)?.record?.number == nil)
        store.searchText = "kamo"
        #expect(Set(store.filteredAssets.map(\.id)) == [first, copy.id])
    }

    @Test func theSelectionSharesEverythingButTheNumber() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(ids(library)[0])
        await store.selectAsset(ids(library)[1], mode: .toggle)
        store.setSelectedRecord(.lens, "Summicron 35")
        store.setSelectedRecord(.number, "7")
        let records = ids(library).prefix(2).map { store.asset(withID: $0)?.record }
        #expect(records.map { $0?.lens } == ["Summicron 35", "Summicron 35"])
        #expect(records.compactMap { $0?.number } == ["7"])
        let before = store.rolls
        #expect(!store.setRecord(.aperture, "bright", for: [ids(library)[0]]))
        #expect(store.rolls == before && store.statusNotice.text.contains("bright"))
        // Nothing to undo when nothing changes.
        store.setSelectedRecord(.lens, "Summicron 35")
        #expect(store.rolls == before)
    }

    @Test func aRollIsNumberedFromEitherEnd() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(ids(library)[0])
        #expect(store.canPerform(.frameLog))
        store.perform(.frameLog)
        let count = store.frameLogRows.count
        #expect(count == ids(library).count && store.frameLogRows.map(\.position) == Array(1...count))
        store.numberFrames(FrameNumbering(start: 36, isDescending: true))
        let descending: [String] = (0..<count).map { offset in String(36 - offset) }
        #expect(numbers(store) == descending)
        store.sortOrder = .frameNumber
        #expect(store.filteredAssets.map(\.id) == ids(library).reversed())

        // Typing one number and filling continues it.
        store.numberFrames(FrameNumbering(start: 36))
        store.setRecord(.number, "2", for: [store.frameLogRows[1].id])
        store.fillRecords(.number, from: store.frameLogRows[1].id)
        let continued: [String] = (2...count).map { number in String(number) }
        #expect(numbers(store) == ["36"] + continued)
        store.setRecord(.date, "2026/10/3", for: [store.frameLogRows[0].id])
        store.fillRecords(.date, from: store.frameLogRows[0].id)
        #expect(store.frameLogRows.allSatisfy { $0.values[1] == "2026-10-03" })
        // The panel proposes to go on the way the roll is numbered.
        store.numberFrames(FrameNumbering(start: 5, isDescending: true))
        store.endFrameLog()
        store.perform(.frameLog)
        #expect(store.frameLog?.numbering == FrameNumbering(start: 5, isDescending: true))
    }

    @Test func aTableFindsItsFramesByNumber() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(ids(library)[0])
        store.perform(.frameLog)
        store.setRecord(.note, "keep me", for: [ids(library)[1]])
        store.numberFrames(FrameNumbering(start: 11))
        store.importFrameLog(from: try table("Frame,Aperture,Shutter,Notes\n12,8,250,\n40,4,60,elsewhere\n11,bright,125,first\n", library))
        let rows = store.frameLogRows
        #expect(rows[0].values[3] == "1/125" && rows[0].values[6] == "first" && rows[0].values[2].isEmpty)
        #expect(rows[1].values[2] == "f/8" && rows[1].values[6] == "keep me")
        let session = try #require(store.frameLog)
        #expect(session.isWarning && session.notice?.parts.map(\.key) == ["record.imported", "record.unmatched", "record.skipped"])

        // A single step undoes the whole table.
        library.undo()
        #expect(store.frameLogRows[0].values[3].isEmpty && store.frameLogRows[1].values[6] == "keep me")

        store.importFrameLog(from: try table("a,b\n1,2\n", library))
        #expect(store.frameLog?.notice?.parts.map(\.key) == ["record.noColumns"])
    }

    @Test func theTableGoesToASpreadsheetAndBack() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(ids(library)[0])
        store.perform(.frameLog)
        store.setRecord(.place, "Kyoto, \"Gion\"", for: [ids(library)[1]])
        store.setRecord(.shutter, "2s", for: [ids(library)[1]])
        let url = library.root.appendingPathComponent("out.csv")
        library.platform.urls = [url]
        store.exportFrameLog()
        let data = try Data(contentsOf: url), text = String(decoding: data, as: UTF8.self)
        #expect(data.starts(with: [0xef, 0xbb, 0xbf]) && text.contains(store.asset(withID: ids(library)[1])!.filename))
        let before = store.frameLogRows.map(\.values)
        library.undo()
        library.undo()
        #expect(store.frameLogRows.allSatisfy { $0.values.allSatisfy(\.isEmpty) })
        store.importFrameLog()
        #expect(store.frameLogRows.map { Array($0.values.dropFirst()) } == before.map { Array($0.dropFirst()) })
    }

    @Test func exportsTellHowTheFrameWasExposed() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store, id = ids(library)[0]
        await store.selectAsset(id)
        store.updateRollArchive(for: try #require(store.selectedRollID), filmLens: "Roll lens", ratedISO: 400)
        #expect(store.selectedExposureValue == nil)
        for (field, text) in [(FrameRecordField.number, "12A"), (.date, "2026-10-03 14:20"), (.aperture, "16"), (.shutter, "500"),
                              (.lens, "Elmar <50>"), (.place, "Kyoto & Nara")] {
            store.setSelectedRecord(field, text)
        }
        #expect(store.selectedExposureValue == "EV 15")
        let asset = try #require(store.selectedAsset)
        let values = store.exportTemplateValues(for: asset, sequence: 1, date: .now)
        #expect(values["frame"] == "12A" && values["shot"] == "20261003")
        let metadata = store.exportMetadata(for: asset)
        #expect(metadata.keywords.contains("Elmar <50>") && !metadata.keywords.contains("Roll lens"))
        #expect(metadata.summary.contains("f/16 · 1/500 · 2026-10-03 14:20 · Kyoto & Nara · № 12A"))
        let packet = metadata.xmpPacket(version: "1")
        #expect(packet.contains("photoshop:DateCreated=\"2026-10-03T14:20:00\""))
        #expect(packet.contains("Iptc4xmpCore:Location=\"Kyoto &amp; Nara\"") && packet.contains("Elmar &lt;50&gt;"))
        var recipe = ExportRecipe()
        recipe.frame = ExportFrame(caption: FrameCaptionField.allCases)
        #expect(recipe.captionLines(metadata).last?.text == "Elmar <50>   ·   f/16 · 1/500   ·   2026-10-03   ·   № 12A")

        // Photos without notes write the packet they always wrote.
        let plain = store.exportMetadata(for: store.asset(withID: ids(library)[1])!).xmpPacket(version: nil)
        #expect(!plain.contains("photoshop") && !plain.contains("Iptc4xmpCore"))
    }

    @Test func aLockedLibraryKeepsItsNotes() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png", "D.png"])
        defer { library.close() }
        let store = library.store
        await store.selectAsset(ids(library)[0])
        store.selectedSection = .trash
        #expect(!store.canPerform(.frameLog) && !store.canEditRecords)
        store.setRecord(.note, "x", for: [ids(library)[0]])
        #expect(store.asset(withID: ids(library)[0])?.record == nil)
    }
}
