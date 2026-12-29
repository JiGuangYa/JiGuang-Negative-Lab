import Foundation
import Testing
import JNLCore
@testable import JNLStudio

struct FileDevelopmentSafetyTests {
    @Test func aSkippedCameraJPEGIsStillAnOriginal() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let raw = root.appendingPathComponent("frame.nef"), companion = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: raw)
        try Data([2]).write(to: companion)
        var recipe = ExportRecipe.standardJPEG
        recipe.filenameSuffix = ""
        let service = FileDevelopment(storage: .init(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library").path]))
        let photos = try await service.develop([root], to: root, engine: TestEngine(), recipe: recipe, overwrite: true)
        #expect(photos.count == 1 && photos.first?.ok == false)
        #expect(try Data(contentsOf: raw) == Data([1]))
        #expect(try Data(contentsOf: companion) == Data([2]))
    }

    @Test func cancelledExpansionStopsBeforeTheNextInput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let frame = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: frame)
        let service = FileDevelopment(storage: .init(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library").path]))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return service.files([root, frame])
        }
        #expect(await task.value.isEmpty)
    }

    @Test func cancellationAtProgressStopsBeforeReadingTheNextPhoto() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let frame = root.appendingPathComponent("frame.jpg")
        try Data([1]).write(to: frame)
        let engine = TestEngine()
        let service = FileDevelopment(storage: .init(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library").path]))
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
}
