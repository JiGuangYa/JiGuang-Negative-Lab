import Foundation
import Testing
@testable import JNLStudio

struct ImportContentTests {
    @Test func oneByteBetweenSampleBlocksIsNotADuplicate() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let original = root.appendingPathComponent("scan.tif")
        let renamed = root.appendingPathComponent("copy.tif")
        let different = root.appendingPathComponent("next.tif")
        // With 31 blocks, the old 16 reads start at blocks 0, 2, …, 30.
        let block = 64 * 1024
        var data = Data(repeating: 0, count: 31 * block)
        try data.write(to: original)
        try data.write(to: renamed)
        data[block] = 1
        try data.write(to: different)
        #expect(ImportDuplicates.find(in: [renamed, different], originals: [original]) == [renamed])
    }
}

extension ImportContentTests {
    @Test func replacementAfterFirstBlockAndCancellationCannotConfirmACopy() async throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let left = root.appendingPathComponent("a.tif"), right = root.appendingPathComponent("b.tif")
        let data = Data(repeating: 3, count: 3 * 1024 * 1024)
        try data.write(to: left)
        try data.write(to: right)
        var read = 0
        let matched = try CardCopy.identical(left, right, bytes: Int64(data.count)) {
            read += 1
            if read == 1 {
                var replacement = data
                replacement[0] = 4
                try replacement.write(to: right, options: .atomic)
            }
        }
        #expect(!matched)
        try data.write(to: right)
        let blocks = try await Task.detached {
            var read = 0
            do {
                _ = try CardCopy.identical(left, right, bytes: Int64(data.count)) {
                    read += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                }
                Issue.record("Read continued after cancellation")
            } catch is CancellationError {}
            return read
        }.value
        #expect(blocks == 1)
        try FileManager.default.removeItem(at: left)
        #expect(ImportDuplicates.matches(in: [right], originals: [left]).isEmpty)
        // Same-path handling is independent of whether the volume is online.
        #expect(ImportDuplicates.matches(in: [left], originals: [left])[left] == left.standardizedFileURL)
    }

    @MainActor @Test func selectionMultiplicityAndSidecarsSurviveReview() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let raw = library.root.appendingPathComponent("New.NEF")
        let jpg = library.root.appendingPathComponent("New.JPG")
        let other = library.root.appendingPathComponent("Another.JPG")
        for url in [raw, jpg, other] { try Data([8, 9]).write(to: url) }
        let xml = #"<rdf:Description xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#" xmlns:xmp="http://ns.adobe.com/xap/1.0/" xmp:Rating="4"/>"#
        try Data(xml.utf8).write(to: raw.appendingPathExtension("xmp"))
        await library.store.importURLs([raw, jpg, other, other])
        let assets = try #require(library.store.rolls.last?.assets)
        #expect(assets.count == 4 && library.platform.prompts.isEmpty)
        #expect(assets.filter { $0.url == other }.count == 2)
        #expect(assets.first { $0.url == raw }?.rating == 4)
        #expect(assets.first { $0.url == jpg }?.rating == 0)
    }
}

extension ImportContentTests {
    @MainActor @Test func explicitCancelInReviewAlsoRejectsFreshPhotos() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let fresh = library.root.appendingPathComponent("New.tif")
        try Data([7, 8]).write(to: fresh)
        let before = library.store.rolls
        library.platform.answers = [StudioPrompt.cancelImportAnswer]
        await library.store.importURLs([library.asset.url, fresh])
        #expect(library.store.rolls == before && !library.history.canUndo)
        #expect(library.store.statusNotice.parts.first?.key == "studio.importCancelled")
        #expect(!FileManager.default.fileExists(atPath: library.store.storage.importRequest.path))
    }
}
