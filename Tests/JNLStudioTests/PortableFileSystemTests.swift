import Foundation
import Testing
import JNLCore
@testable import JNLStudio

func temporaryFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("JNL studio 底片 \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

struct PortableFileSystemTests {
    @Test func exclusiveCreationAndPublication() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("照片.jpg")
        let job = ExportJob(asset: FilmAsset(url: target), destinationURL: target, recipe: .standardJPEG)
        let attempt = UUID()
        let original = Data("other process".utf8)
        let output = Data("our export".utf8)
        try original.write(to: target)
        var staging = try ExportFile(for: job, attemptID: attempt)
        defer { staging.discardIfNeeded() }
        try output.write(to: staging.temporaryURL)
        #expect(try !staging.commit(to: target))
        #expect(try Data(contentsOf: target) == original)
        #expect(try Data(contentsOf: staging.temporaryURL) == output)
        #expect(!ExportFile.wasCommitted(job))
        try FileManager.default.removeItem(at: target)
        #expect(try staging.commit(to: target))
        #expect(try Data(contentsOf: target) == output)
        #if os(macOS) || os(Windows)
        #expect(ExportFile.wasCommitted(job))
        #endif
        try original.write(to: staging.temporaryURL)
        #expect(throws: (any Error).self) { try ExportFile(for: job, attemptID: attempt) }
        #expect(try Data(contentsOf: staging.temporaryURL) == original)
    }

    @Test @MainActor func singleWriterAndLostFolder() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("图库", isDirectory: true)
        let library = folder.appendingPathComponent("library.json")
        var writer: LibraryWriter? = LibraryWriter(url: library)
        #expect(writer?.canWrite() == true)
        let reader = LibraryWriter(url: library)
        #expect(!reader.canWrite())
        #expect(reader.lockMessage != nil)
        writer = nil
        let replacement = LibraryWriter(url: library)
        #expect(replacement.canWrite())
        #if os(Windows)
        // NTFS rejects renaming a directory with an open child (ERROR_ACCESS_DENIED).
        // FILE_SHARE_DELETE permits moving the locked sibling itself.
        let lock = library.appendingPathExtension("lock")
        try FileManager.default.moveItem(at: lock, to: root.appendingPathComponent("old.lock"))
        try Data().write(to: lock)
        #else
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.moveItem(at: folder, to: moved)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #endif
        #expect(!replacement.canWrite())
        #expect(replacement.lockMessage != nil)
        #expect(!reader.canWrite())
    }
}
