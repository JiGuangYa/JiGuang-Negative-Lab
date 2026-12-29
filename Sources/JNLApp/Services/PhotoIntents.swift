import AppIntents
import Foundation
import JNLStudio
import UniformTypeIdentifiers

private struct PresetNames: DynamicOptionsProvider {
    func results() async throws -> [String] {
        let service = FileDevelopment()
        return try service.presets().map(service.name)
    }
}

/// Hold the file grants through the last read or rename. A photo supplied
/// by another action can have bytes but no URL. A folder must be a real URL.
private struct IntentFiles {
    private var scoped = [URL]()
    private var temporary: URL?

    private mutating func access(_ url: URL) {
        if url.startAccessingSecurityScopedResource() { scoped.append(url) }
    }

    mutating func directory(_ file: IntentFile) throws -> URL {
        let failure = FileDevelopment.Failure(L10n.catalogueTitle("shortcuts.folderRequired", fallback: "Choose an accessible folder."))
        guard let url = file.fileURL, url.isFileURL else { throw failure }
        access(url)
        guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { throw failure }
        return URL(fileURLWithPath: url.path, isDirectory: true)
    }

    mutating func photo(_ file: IntentFile) throws -> URL {
        let failure = FileDevelopment.Failure(L10n.catalogueTitle("cli.input", fallback: "No readable photo found."))
        if let url = file.fileURL {
            access(url)
            guard url.isFileURL, (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw failure
            }
            return url
        }
        let name = (file.filename as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != "..", name != "/" else { throw failure }
        let root = temporary ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        temporary = root
        let folder = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try file.data.write(to: url, options: .withoutOverwriting)
        return url
    }

    func close() {
        for url in scoped { url.stopAccessingSecurityScopedResource() }
        if let temporary { try? FileManager.default.removeItem(at: temporary) }
    }
}

// jnl-feature: automation.shortcuts-export
struct DevelopAndExportIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "shortcuts.develop"
    @Parameter(title: "yearbook.photos", supportedContentTypes: [.image]) var files: [IntentFile]
    @Parameter(title: "shortcuts.destination", supportedContentTypes: [.folder]) var folder: IntentFile
    @Parameter(title: "inspector.preset", optionsProvider: PresetNames()) var preset: String?

    private let storage: LibraryStorageLocations
    init() { self.init(storage: .init()) }
    init(storage: LibraryStorageLocations) { self.storage = storage }

    func perform() async throws -> some IntentResult & ReturnsValue<[IntentFile]> {
        var access = IntentFiles()
        defer { access.close() }
        let output = try access.directory(folder)
        let service = FileDevelopment(storage: storage)
        let choice = try service.preset(preset, allowFile: false)
        let inputs = try files.map { file in
            try Task.checkCancellation()
            return try access.photo(file)
        }
        let progress = progress
        progress.totalUnitCount = Int64(inputs.count)
        let results = try await service.develop(inputs, to: output, engine: CoreImageStudioEngine(), preset: choice,
                                               report: { _ in progress.completedUnitCount += 1 })
        let outputs = try results.map { photo -> IntentFile in
            guard let path = photo.output, photo.ok else {
                let name = (photo.input as NSString).lastPathComponent
                throw FileDevelopment.Failure(name + " — " + (photo.error ?? L10n.catalogueTitle("cli.input", fallback: "No readable photo found.")))
            }
            return IntentFile(fileURL: URL(fileURLWithPath: path), type: .jpeg)
        }
        return .result(value: outputs)
    }
}

// jnl-feature: automation.shortcuts-import
struct ImportFolderIntent: AppIntent, ProgressReportingIntent {
    static let title: LocalizedStringResource = "shortcuts.import"
    @Parameter(title: "webPackaging.folder", supportedContentTypes: [.folder]) var folder: IntentFile
    @Dependency private var store: LibraryStore

    init() {}
    // A direct perform() call runs outside the system's dependency resolver.
    init(store: LibraryStore) { self.store = store }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<Int> {
        var access = IntentFiles()
        defer { access.close() }
        let input = try access.directory(folder)
        let progress = progress
        let count = try await store.importFolderAsRoll(input) { completed, total in
            progress.totalUnitCount = Int64(total)
            progress.completedUnitCount = Int64(completed)
        }
        return .result(value: count)
    }
}
