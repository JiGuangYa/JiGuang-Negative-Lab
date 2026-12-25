import Foundation
import Testing
@testable import JNLStudio

struct CardCopyTests {
    private func card(in root: URL) throws -> URL {
        let folder = root.appendingPathComponent("Card/DCIM/100CAM", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("A.NEF")
        try Data([1, 2, 3]).write(to: file)
        try Data([4, 5, 6]).write(to: folder.appendingPathComponent("A.JPG"))
        return file
    }

    @Test func neverOverwriteOrWriteBackAndResumeOnlyVerifiedFiles() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try card(in: root)
        let source = try #require(try CardSource.inspect([raw]))
        #expect(source.bytes == 6 && source.files.count == 2)
        #expect(throws: (any Error).self) {
            try CardCopy(source: source, parent: raw.deletingLastPathComponent(), name: "Unsafe")
        }
        let copy = try CardCopy(source: source, parent: root, name: "../Roll")
        let existing = copy.folder.appendingPathComponent("A.NEF")
        try Data([1, 3, 2]).write(to: existing)
        let next = try copy.copy(raw)
        #expect(next.lastPathComponent == "A 2.NEF")
        #expect(try Data(contentsOf: next) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: existing) == Data([1, 3, 2]))
        #expect(try copy.copy(raw) { _ in throw CocoaError(.fileWriteOutOfSpace) } == next)
        #expect(try FileManager.default.contentsOfDirectory(atPath: raw.deletingLastPathComponent().path).sorted() == ["A.JPG", "A.NEF"])
        #expect(try Data(contentsOf: raw) == Data([1, 2, 3]))
    }

    @Test func changedSourceAndAliasedDestinationsAreRefused() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try card(in: root)
        let source = try #require(try CardSource.inspect([raw]))
        let volume = try VerifiedStorage.volume(root)
        let mounted = CardSource(roots: source.roots, devices: [volume], files: source.files, sizes: source.sizes, bytes: source.bytes)
        #expect(try !mounted.allows(root))
        let copy = try CardCopy(source: source, parent: root, name: "Scans")
        try Data([1]).write(to: raw)
        #expect(throws: (any Error).self) { try copy.copy(raw) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.folder.path).isEmpty)
    }

    @Test func fullDiskCorruptionUnplugCancellationAndRacingName() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = try card(in: root)
        let source = try #require(try CardSource.inspect([raw]))
        let copy = try CardCopy(source: source, parent: root, name: "Roll")
        let target = copy.folder.appendingPathComponent("A.NEF")
        #expect(throws: (any Error).self) {
            try copy.copy(raw) { _ in throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(throws: (any Error).self) { try copy.copy(raw) { try Data([1, 9, 3]).write(to: $0) } }
        #expect(throws: CancellationError.self) { try copy.copy(raw) { _ in throw CancellationError() } }
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.folder.path).isEmpty)
        #expect(throws: (any Error).self) { try copy.copy(raw) { _ in try Data([7]).write(to: target) } }
        #expect(try Data(contentsOf: target) == Data([7]))
        #expect(throws: (any Error).self) {
            try copy.copy(raw) { _ in try FileManager.default.moveItem(at: raw, to: root.appendingPathComponent("disconnected")) }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: copy.folder.path) == ["A.NEF"])
        try FileManager.default.removeItem(at: copy.folder)
        #expect(throws: (any Error).self) { try copy.copy(source.files[0]) }
        #expect(!FileManager.default.fileExists(atPath: copy.folder.path))
    }

    @MainActor @Test func copyPairReimportUndoAndReference() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let raw = try card(in: library.root)
        let store = library.store, platform = library.platform
        let before = store.rolls
        platform.urls = [library.root]
        await store.importURLs([raw])
        #expect(store.rolls == before && platform.prompts.last == .cardImport)
        platform.answers = ["", ""]
        await store.importURLs([raw])
        let copy = library.root.appendingPathComponent("100CAM", isDirectory: true)
        #expect(store.activeRolls.count == 2)
        #expect(store.selectedRoll?.assets.count == 2)
        #expect(store.selectedRoll?.sourceFolder?.resolvingSymlinksInPath().path == copy.resolvingSymlinksInPath().path)
        #expect(store.statusNotice.parts.last?.key == "card.verified")
        platform.answers = ["", "", ""]
        await store.importURLs([raw])
        #expect(store.activeRolls.count == 2)
        library.undo()
        #expect(store.rolls == before)
        #expect(store.statusNotice.parts.first?.key == "card.undo")
        #expect(try Data(contentsOf: copy.appendingPathComponent("A.NEF")) == Data([1, 2, 3]))
        platform.answers = [StudioPrompt.alternativeAnswer]
        await store.importURLs([raw])
        #expect(store.selectedRoll?.assets.map(\.url) == [raw])
    }
}
