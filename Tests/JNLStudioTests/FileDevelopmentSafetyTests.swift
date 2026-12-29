import Foundation
import Testing
import JNLCore
@testable import JNLStudio

struct FileDevelopmentSafetyTests {
    private func fixture() throws -> (URL, FileDevelopment) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let storage = LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library").path])
        return (root, FileDevelopment(storage: storage))
    }

    @Test func aSkippedCameraJPEGIsStillAnOriginal() async throws {
        let (root, service) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = root.appendingPathComponent("frame.nef"), companion = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: raw)
        try Data([2]).write(to: companion)
        var recipe = ExportRecipe.standardJPEG
        recipe.filenameSuffix = ""
        let photos = try await service.develop([root], to: root, engine: TestEngine(), recipe: recipe, overwrite: true)
        #expect(photos.count == 1 && photos.first?.ok == false)
        #expect(try Data(contentsOf: raw) == Data([1]))
        #expect(try Data(contentsOf: companion) == Data([2]))
    }

    @Test func cancelledExpansionStopsBeforeTheNextInput() async throws {
        let (root, service) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let frame = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: frame)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return service.files([root, frame])
        }
        #expect(await task.value.isEmpty)
    }

    @Test func cancellationAtProgressStopsBeforeReadingTheNextPhoto() async throws {
        let (root, service) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let frame = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: frame)
        let engine = TestEngine()
        let task = Task {
            try await TestEngine.$beforeMetadata.withValue({ _ in Issue.record("Read metadata after cancellation") }) {
                try await service.develop([frame], to: root, engine: engine, progress: { _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                })
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await engine.thumbnails.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["frame.jpg"])
    }

    @Test func cancellingAPartialReplacementKeepsTheEarlierExportAndTheOldTarget() async throws {
        let (root, service) = try fixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let a = root.appendingPathComponent("a.tif"), b = root.appendingPathComponent("b.tif")
        let exported = root.appendingPathComponent("a-JNL.jpg"), old = root.appendingPathComponent("b-JNL.jpg")
        try Data([1]).write(to: a)
        try Data([2]).write(to: b)
        try Data([3]).write(to: old)
        let task = Task {
            try await TestEngine.$beforeExport.withValue({
                let fm = FileManager.default
                guard fm.fileExists(atPath: exported.path) else { return }
                do {
                    let staged = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                        .filter { $0.lastPathComponent.hasPrefix(".jnl-export-") }
                    try #require(staged.count == 1)
                    try Data("partial".utf8).write(to: staged[0])
                } catch { Issue.record(error) }
                withUnsafeCurrentTask { $0?.cancel() }
            }) {
                try await service.develop([a, b], to: root, engine: TestEngine(), overwrite: true)
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(try Data(contentsOf: exported) == Data([1]))
        #expect(try Data(contentsOf: old) == Data([3]))
        #expect(try Data(contentsOf: a) == Data([1]))
        #expect(try Data(contentsOf: b) == Data([2]))
        #expect(try fm.contentsOfDirectory(atPath: root.path).sorted() == ["a-JNL.jpg", "a.tif", "b-JNL.jpg", "b.tif"])
    }
}
