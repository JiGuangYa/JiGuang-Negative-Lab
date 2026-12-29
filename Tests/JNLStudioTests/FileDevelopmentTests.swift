import Foundation
import JNLCore
import Testing
@testable import JNLStudio

struct FileDevelopmentTests {
    @Test func protectsTheLibraryAndUsesTheHostsDiagnostics() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("broken.tif")
        let library = root.appendingPathComponent("library.json")
        let storage = LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": library.path])
        let service = FileDevelopment(storage: storage, translations: ["windows.studio.unsupported": "Unreadable %@"])
        let preset = DevelopmentPreset(name: "Sample", adjustments: FilmAdjustments())
        try JSONEncoder().encode(DevelopmentPresetDocument(presets: [preset])).write(to: library)
        #expect(throws: FileDevelopment.Failure.self) { try service.preset(library.path) }
        try Data([1]).write(to: source)
        let engine = TestEngine()
        await engine.refuse([source.lastPathComponent])
        let result = try await service.develop([source], to: root, engine: engine)
        #expect(result.first?.error == "Unreadable broken.tif")
    }

    @Test func aFolderTakesTheRAWOfAPairAndEverythingNamedOutright() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let more = root.appendingPathComponent("more", isDirectory: true)
        try FileManager.default.createDirectory(at: more, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // The JPEG in the subfolder only shares a name with the RAW above it.
        for url in [root.appendingPathComponent("A.JPG"), root.appendingPathComponent("A.nef"), root.appendingPathComponent("B.jpg"),
                    more.appendingPathComponent("A.jpg")] { try Data([1]).write(to: url) }
        let service = FileDevelopment()
        #expect(Set(service.files([root]).map(\.lastPathComponent)) == ["A.nef", "B.jpg", "A.jpg"])
        #expect(service.files([root]).count == 3)
        let jpeg = root.appendingPathComponent("A.JPG")
        #expect(service.files([jpeg]) == [jpeg])
    }

    @Test func interruptDuringEncodingDiscardsOnlyTheStagedFile() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("input.tif")
        let destination = root.appendingPathComponent("input-JNL.jpg")
        try Data([1]).write(to: source)
        try Data([2]).write(to: destination)
        let storage = LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library.json").path])
        let worker = Task {
            try await TestEngine.$beforeExport.withValue({
                let staged = (try? FileManager.default.contentsOfDirectory(atPath: root.path))?.filter { $0.hasPrefix(".jnl-export-") }
                #expect(staged?.count == 1)
                withUnsafeCurrentTask { $0?.cancel() }
            }) {
                try await FileDevelopment(storage: storage).develop([source], to: root, engine: TestEngine(), overwrite: true)
            }
        }
        await #expect(throws: CancellationError.self) { try await worker.value }
        #expect(try fm.contentsOfDirectory(atPath: root.path).sorted() == ["input-JNL.jpg", "input.tif"])
        #expect(try Data(contentsOf: destination) == Data([2]))
        #expect(try Data(contentsOf: source) == Data([1]))
    }

    @Test func rawUsesTheCameraOrientationOnImport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("camera.nef")
        try Data([1]).write(to: source)
        let storage = LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": root.appendingPathComponent("library.json").path])
        let engine = TestEngine()
        await engine.record(ImageMetadata(pixelWidth: 960, pixelHeight: 640, sourceOrientation: 6), for: source)
        let photos = try await TestEngine.$beforeThumbnail.withValue({ asset in
            #expect(asset.rawSourceOrientation == .sensor)
            #expect(FrameOrientation(asset.adjustments) == FrameOrientation(exif: 6))
        }) {
            try await FileDevelopment(storage: storage).develop([source], to: root, engine: engine)
        }
        #expect(photos.first?.ok == true)
    }
}
