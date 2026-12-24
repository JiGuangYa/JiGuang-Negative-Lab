import Foundation
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct ImportDuplicateTests {
    @Test func samePathAndCopiesAskOnceBeforeImport() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store
        let original = store.rolls[0].assets[0].url
        let copy = library.root.appendingPathComponent("Copy.png")
        let other = library.root.appendingPathComponent("B.png")
        try FileManager.default.copyItem(at: original, to: copy)
        try Data("fixture B.png".utf8).write(to: other)
        await store.importURLs([original, copy, other])
        #expect(library.platform.prompts == [.duplicateImport])
        #expect(store.rolls.last?.assets.map(\.url) == [other])
        #expect(store.statusNotice.parts.last?.arguments == ["2"])
        await store.importURLs([original, copy])
        #expect(store.rolls.count == 2)
        library.platform.answers = [""]
        await store.importURLs([copy], into: store.rolls[0].id)
        #expect(store.rolls[0].assets.map(\.url) == [original, copy])
        #expect(store.statusNotice.parts.last?.key == "studio.includingDuplicates")
    }

    @Test func oneThousandFilesWithMatchingSizes() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = (0..<1000).map { root.appendingPathComponent("\($0).png") }
        for (index, url) in files.enumerated() {
            try Data(String(1000 + index).utf8).write(to: url)
        }
        let copy = root.appendingPathComponent("copy.png")
        try FileManager.default.copyItem(at: files[999], to: copy)
        #expect(ImportDuplicates.find(in: files, originals: [copy]) == [files[999]])
    }

    @Test func equalHeadersAndBordersDoNotHideDifferentFrames() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("frame1.tif")
        let other = root.appendingPathComponent("frame2.tif")
        let copy = root.appendingPathComponent("copy.tif")
        var pixels = Data(repeating: 0, count: 4 * 1024 * 1024)
        try pixels.write(to: original)
        try pixels.write(to: copy)
        pixels.replaceSubrange(1_000_000..<3_000_000, with: Data(repeating: 128, count: 2_000_000))
        try pixels.write(to: other)
        #expect(ImportDuplicates.find(in: [copy, other], originals: [original]) == [copy])
    }

    @Test func smallFilesAreComparedInFull() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let files = (0..<5).map { root.appendingPathComponent("\($0).png") }
        for (index, url) in files.enumerated() {
            var data = Data(repeating: 0, count: 200_000)
            if index == 1 { data[0] = 1 }
            if index == 2 { data[199_999] = 1 }
            if index == 3 { data[100_000] = 1 }
            if index == 4 { data.append(0) }
            try data.write(to: url)
        }
        #expect(ImportDuplicates.find(in: files, originals: [files[0]]) == [files[0]])
    }
}
