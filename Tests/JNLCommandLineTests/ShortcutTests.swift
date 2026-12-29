#if os(macOS)
import AppIntents
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import JNLApp
import JNLCore
@testable import JNLStudio
import JNLStudioBridge

@Suite(.serialized) @MainActor
struct ShortcutTests {
    @Test func developsFilesAndReturnsTheExports() async throws {
        let root = try CommandLineTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("scans/frame.bmp")
        let original = try Data(contentsOf: source)
        let output = root.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let library = root.appendingPathComponent("library.json")
        let storage = LibraryStorageLocations(environment: ["JNL_LIBRARY_PATH": library.path])
        let sample = DevelopmentPreset(name: "Sample", adjustments: FilmAdjustments(exposure: -0.9))
        try JSONEncoder().encode(DevelopmentPresetDocument(presets: [sample])).write(to: storage.developmentPresets)
        let intent = DevelopAndExportIntent(storage: storage)
        intent.files = [IntentFile(fileURL: source, type: .bmp),
                        IntentFile(data: original, filename: "copy.bmp", type: .bmp)]
        intent.folder = IntentFile(fileURL: output, type: .folder)
        intent.preset = sample.name
        let returned = try await intent.perform()
        let results = try #require(returned.value)
        #expect(results.map(\.filename) == ["frame-JNL.jpg", "copy-JNL.jpg"])
        for file in results {
            let saved = output.appendingPathComponent(file.filename)
            let data = try Data(contentsOf: saved)
            #expect(file.data == data)
            let image = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            #expect(CGImageSourceCreateImageAtIndex(image, 0, nil) != nil)
        }
        let expected = root.appendingPathComponent("comparison")
        let development = FileDevelopment(storage: storage)
        _ = try await development.develop([source], to: expected, engine: CoreImageStudioEngine(),
                                          preset: development.preset(sample.name))
        #expect(try Data(contentsOf: expected.appendingPathComponent("frame-JNL.jpg")) == results.first?.data)
        await #expect(throws: FileDevelopment.Failure.self) { try await intent.perform() }
        intent.preset = "Unavailable"
        await #expect(throws: FileDevelopment.Failure.self) { try await intent.perform() }
        #expect(try Data(contentsOf: source) == original)
        #expect(!FileManager.default.fileExists(atPath: library.path))
    }

    @Test func importsOneRollAndReturnsTheSavedCount() async throws {
        let root = try CommandLineTests().fixture()
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let platform = WebPlatform(environment: [:], root: root, defaults: defaults,
                                   choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        let store = LibraryStore(platform: platform, makeEngine: CoreImageStudioEngine.init)
        let intent = ImportFolderIntent(store: store)
        let scans = root.appendingPathComponent("scans", isDirectory: true)
        let nested = scans.appendingPathComponent("more", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let second = nested.appendingPathComponent("second.bmp")
        intent.folder = IntentFile(fileURL: nested, type: .folder)
        await #expect(throws: FileDevelopment.Failure.self) { try await intent.perform() }
        try Data([1]).write(to: second)
        intent.folder = IntentFile(fileURL: scans, type: .folder)
        await #expect(throws: (any Error).self) { try await intent.perform() }
        #expect(store.rolls.isEmpty)
        try Data(contentsOf: scans.appendingPathComponent("frame.bmp")).write(to: second)
        for count in 1...2 {
            let result = try await intent.perform()
            #expect(result.value == 2)
            let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: store.storage.library))
            #expect(saved.count == count && store.rolls.count == count)
            #expect(saved.last?.id == store.selectedRollID)
            #expect(saved.last?.assets.map(\.filename) == ["frame.bmp", "second.bmp"])
        }
        intent.folder = IntentFile(fileURL: second, type: .bmp)
        await #expect(throws: FileDevelopment.Failure.self) { try await intent.perform() }
        #expect(store.rolls.count == 2)
    }
}
#endif
