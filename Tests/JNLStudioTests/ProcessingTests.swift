import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct ProcessingTests {
    private func record(_ entries: [ProcessingField: String]) -> ProcessingRecord {
        var record = ProcessingRecord()
        for (field, text) in entries { record.set(field, text) }
        return record
    }

    @Test func entriesAreSavedUndoneAndExplained() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        let id = store.rolls[0].id
        let encoded = try String(decoding: JSONEncoder().encode(store.rolls[0]), as: UTF8.self)
        #expect(!encoded.contains("processing"))

        #expect(store.setProcessing(.time, "9.5", for: id) && store.rolls[0].processing?.time == "9:30")
        #expect(!store.setProcessing(.time, "a while", for: id) && store.rolls[0].processing?.time == "9:30")
        #expect(store.statusNotice.parts.first?.key == "processing.unreadable.time" && store.statusNotice.parts.first?.arguments == ["a while"])
        #expect(store.setProcessing(.sleeve, "2026-014", for: id))
        let copy = try JSONDecoder().decode(FilmRoll.self, from: JSONEncoder().encode(store.rolls[0]))
        #expect(copy.processing == store.rolls[0].processing)
        library.undo()
        #expect(store.rolls[0].processing == record([.time: "9:30"]))
        library.undo()
        #expect(store.rolls[0].processing == nil)
        store.perform(.redo)
        #expect(store.setProcessing(.time, "", for: id) && store.rolls[0].processing == nil)
    }

    @Test func thePreviousRollFillsOnlyWhatIsEmpty() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        let start = store.rolls[0].createdAt
        store.rolls[0].processing = record([.sleeve: "13", .developer: "XTOL 1+1", .time: "9:30"])
        store.rolls.append(FilmRoll(name: "Sleeve only", createdAt: start + 1, processing: record([.sleeve: "14"])))
        store.rolls.append(FilmRoll(name: "New", createdAt: start + 2, processing: record([.time: "8"])))
        let first = store.rolls[0].id, last = store.rolls[2].id
        #expect(store.processingSource(for: first) == nil && store.processingSource(for: last)?.id == first)
        store.repeatProcessing(for: last)
        #expect(store.rolls[2].processing == record([.developer: "XTOL 1+1", .time: "8"]))
        #expect(store.processingSource(for: last) == nil)
        #expect(store.processingEntries(.developer) == ["XTOL 1+1"] && Set(store.processingEntries(.process)) == ["C-41", "ECN-2", "E-6", "黑白"] && store.processingEntries(.time).isEmpty)
        library.undo()
        #expect(store.rolls[2].processing == record([.time: "8"]))
    }

    @Test func theSleeveHeadsContactSheetsAndNamesFilesButStaysOutOfWhatIsShared() async throws {
        let library = try await DarkroomLibrary(["A.png"])
        defer { library.close() }
        let store = library.store
        store.rolls[0].name = "Autumn"
        store.rolls[0].processing = record([.sleeve: "2026-014", .developer: "Rodinal 1+50", .push: "+1 2/3", .lab: "City Lab"])
        let photo = store.rolls[0].assets[0]
        let values = store.exportTemplateValues(for: photo, sequence: 1, date: .now)
        #expect(ExportFilenameTemplate.render("{sleeve}_{developer}_{push}", values: values) == "2026-014_Rodinal 1+50_+1.7")
        #expect(store.contactSheetLabel(for: [photo], withSleeves: true).title == "2026-014 · Autumn")
        // Web albums and the metadata of exported files.
        let shared = store.contactSheetLabel(for: [photo])
        let metadata = String(describing: store.exportMetadata(for: photo))
        for text in ["2026-014", "Rodinal", "City Lab"] {
            #expect(!shared.title.contains(text) && !shared.details.contains(text) && !metadata.contains(text))
        }
        store.rolls[0].name = "2026-014 Autumn"
        #expect(store.contactSheetLabel(for: [photo], withSleeves: true).title == "2026-014 Autumn")
    }

    private var roll: FilmRoll {
        FilmRoll(name: "R", processing: record([.sleeve: "2026-014", .date: "2026-10-03", .developer: "XTOL 1+1", .push: "+1", .lab: "City Lab"]))
    }

    @Test func searchAndAlbumsFindTheRecord() {
        let photo = FilmAsset(url: URL(fileURLWithPath: "/tmp/a.tif"))
        func finds(_ query: String, in roll: FilmRoll) -> Bool {
            LibrarySearch(query).matcher(in: roll, isMissing: { _ in false })(photo)
        }
        for query in ["sleeve:2026-014", "底片编号：014", "developed:2026-10", "developer:xtol", "push:+1", "push:>=2/3", "迫冲:<1.3",
                      #"lab:"city lab""#, "2026-014", "city lab", "-push:0"] { #expect(finds(query, in: roll), "\(query)") }
        for query in ["sleeve:15", "push:>1", "push:0", "push:lots", "developed:2025"] { #expect(!finds(query, in: roll), "\(query)") }
        let empty = FilmRoll(name: "R")
        for query in ["push:>=-3", "sleeve:1", "developed:2026"] { #expect(!finds(query, in: empty), "\(query)") }
        #expect(finds("-sleeve:1", in: empty))
        func holds(_ rule: SmartAlbumRule) -> Bool { SmartAlbum(rules: [rule]).matcher(in: roll, isMissing: { _ in false })(photo) }
        #expect(holds(.init(.push, .atLeast, "+2/3")) && !holds(.init(.push, .atMost, "0")) && holds(.init(.push)))
        #expect(holds(.init(.developed, .since, "2026")) && holds(.init(.lab, .isFilled)) && !holds(.init(.sleeve, .isEmpty)))
    }

    /// What versions before 0.31 know.
    private struct OldDocument: Codable {
        enum Field: String, Codable {
            case rating, colorLabel, favorite, state, stock, camera, lens, iso, roll, date, place, note, filename, imported
        }
        struct Rule: Codable {
            var id: UUID
            var field: Field
            var comparison: SmartAlbumComparison
            var value: String
        }
        struct Album: Codable {
            var id: UUID
            var name: String
            var matchesAll: Bool
            var rules: [Rule]
        }
        var schemaVersion: Int
        var albums: [Album]
    }

    @Test func olderVersionsStillReadTheAlbums() throws {
        let fields: [SmartAlbumField] = [.sleeve, .developed, .developer, .push, .lab]
        let rules = fields.flatMap { field in field.comparisons.map { SmartAlbumRule(field, $0, "+1") } } + [SmartAlbumRule(.stock, .contains, "Gold")]
        let albums = [SmartAlbum(name: "Pushed", matchesAll: false, rules: rules)]
        let data = try JSONEncoder().encode(SmartAlbumDocument(albums: albums))
        #expect(try JSONDecoder().decode(SmartAlbumDocument.self, from: data).albums == albums)
        let old = try JSONDecoder().decode(OldDocument.self, from: data)
        for rule in old.albums[0].rules.dropLast() {
            let seen = try SmartAlbumRule(#require(SmartAlbumField(rawValue: rule.field.rawValue)), rule.comparison, rule.value)
            #expect(!seen.isComplete)
        }
        let plain = try JSONEncoder().encode(OldDocument(schemaVersion: 1, albums: [.init(id: UUID(), name: "Old", matchesAll: true, rules: [
            .init(id: UUID(), field: .stock, comparison: .contains, value: "Gold")
        ])]))
        #expect(try JSONDecoder().decode(SmartAlbumDocument.self, from: plain).albums[0].rules[0].field == .stock)
    }
}
