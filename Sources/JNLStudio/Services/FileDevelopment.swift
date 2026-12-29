import Foundation
import JNLCore

/// Read-only inputs. No store, defaults, queue or library writer is created.
package struct FileDevelopment: Sendable {
    package struct Failure: LocalizedError {
        package let message: String
        package init(_ message: String) { self.message = message }
        package var errorDescription: String? { message }
    }

    package struct Photo: Encodable, Sendable {
        package let input: String
        package let output: String?
        package let error: String?
        package let ok: Bool
    }

    package struct Preset: Sendable {
        let adjustments: FilmAdjustments
        let look: ColorLook?
        let source: URL?
    }

    let storage: LibraryStorageLocations
    let extensions: Set<String>
    let translations: [String: String]

    package init(storage: LibraryStorageLocations = .init(), extensions: Set<String> = StudioGeometry.supportedExtensions,
                 translations: [String: String] = [:]) {
        self.storage = storage
        self.extensions = extensions
        self.translations = translations
    }

    package func text(_ key: String, _ fallback: String) -> String {
        translations[key] ?? L10n.catalogueTitle(key, fallback: fallback)
    }

    package func diagnostic(_ error: Error) -> String {
        if let notice = (error as? StudioMessageError)?.notice, notice.parts.count == 1,
           let part = notice.parts.first, let format = translations["windows." + part.key] {
            return InterfaceText.fill(format, with: part.arguments)
        }
        if let failure = error as? ExportReplaceError {
            return text("windows.export.\(failure)", error.localizedDescription)
        }
        return error.localizedDescription
    }

    private func isLibrary(_ url: URL) -> Bool {
        url.resolvingSymlinksInPath().path.caseInsensitiveCompare(storage.library.resolvingSymlinksInPath().path) == .orderedSame
    }

    private func read(_ url: URL) throws -> [DevelopmentPreset] {
        guard !isLibrary(url) else { throw Failure(text("cli.invalid", "Invalid argument") + " --preset") }
        let file = try JSONDecoder().decode(DevelopmentPresetDocument.self, from: Data(contentsOf: url))
        guard file.schemaVersion <= DevelopmentPresetDocument.currentSchemaVersion else {
            throw DevelopmentPresetStoreError.unsupportedSchema(file.schemaVersion)
        }
        return file.presets.compactMap { source in
            var preset = source
            preset.name = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
            preset.isBuiltIn = false
            return preset.name.isEmpty ? nil : preset
        }
    }

    package func presets() throws -> [DevelopmentPreset] {
        let url = storage.developmentPresets
        let custom = FileManager.default.fileExists(atPath: url.path) ? try read(url) : []
        return StudioOptions.builtInPresets + custom.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    package func name(_ preset: DevelopmentPreset) -> String {
        guard preset.isBuiltIn, let key = StudioOptions.presetKeys[preset.id] else { return preset.name }
        return text("windows." + key, preset.name)
    }

    package func preset(_ argument: String?, allowFile: Bool = true) throws -> Preset? {
        guard let argument else { return nil }
        let file = URL(fileURLWithPath: argument)
        var isDirectory: ObjCBool = false
        let fromFile = allowFile && FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) && !isDirectory.boolValue
        let matches = fromFile ? try read(file) : try presets().filter { item in
            [name(item), item.name].contains { $0.caseInsensitiveCompare(argument) == .orderedSame }
        }
        guard matches.count == 1, let preset = matches.first else {
            throw Failure(text("cli.preset", "Specify one preset by name or a file containing one preset.") + " " + argument)
        }
        let adjustments = preset.adjustments.reusablePresetAdjustments
        var look: ColorLook?
        if let id = adjustments.colorLookID {
            guard !isLibrary(storage.colorLooks),
                  let document = try? JSONDecoder().decode(ColorLookDocument.self, from: Data(contentsOf: storage.colorLooks)),
                  document.schemaVersion <= ColorLookDocument.currentSchemaVersion,
                  let match = document.looks.first(where: { $0.id == id }) else {
                throw Failure(text("windows.preset.missing", "LUT unavailable"))
            }
            look = match
        }
        return Preset(adjustments: adjustments, look: look, source: fromFile ? file : nil)
    }

    /// Expand everything before writing, even when the output is inside a source folder.
    /// An empty or inaccessible folder produces its own failure.
    func files(_ inputs: [URL], protectCompanion: (URL) -> Void = { _ in }) -> [URL] {
        var photos = [URL]()
        for url in inputs {
            guard !Task.isCancelled else { return [] }
            #if os(Windows)
            guard let entries = WindowsFile.commandInputs(url) else {
                photos.append(url)
                continue
            }
            #else
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
                photos.append(url)
                continue
            }
            let entries = LibraryStore.expandURL(URL(fileURLWithPath: url.path, isDirectory: true))
            #endif
            guard !Task.isCancelled else { return [] }
            let found = entries
                .filter { !$0.hasDirectoryPath && extensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            // Of a RAW + JPEG pair only the RAW counts, as in tethered capture.
            // Its companion is still an original, even with --suffix= --overwrite.
            guard !Task.isCancelled else { return [] }
            if found.isEmpty { photos.append(url) }
            let listed = found.map { WatchedFile(url: $0, size: 0, modified: .distantPast) }
            let raws = Set(listed.lazy.filter { StudioGeometry.isRAW($0.url) }.map(\.stem))
            for file in listed {
                guard !Task.isCancelled else { return [] }
                if file.isCompanion && raws.contains(file.stem) { protectCompanion(file.url) }
                else { photos.append(file.url) }
            }
        }
        return photos
    }

    private func measure(_ file: URL, engine: any StudioImageEngine) async throws -> FilmAsset {
        let unreadable = Failure(text("cli.input", "No readable photo found."))
        guard extensions.contains(file.pathExtension.lowercased()), !isLibrary(file),
              OriginalIdentity.isRegularFile(file) else { throw unreadable }
        // A new roll applies the camera's RAW orientation before analysis.
        var roll = FilmRoll(name: "")
        roll.appendImportedSources(await engine.importSources([file]))
        guard var asset = roll.assets.first else { throw unreadable }
        asset.isConverted = true
        asset.isEdited = true
        asset.adjustments.negativeConversionMethod = .densityV1
        let frame = try await engine.thumbnailFrame(for: asset, colorLook: nil, flatFieldProfile: nil,
                                                    rollDensityReference: nil, maxDimension: 240)
        if let step = frame.missingStep { throw ImagePipelineError.missingRenderStep(step) }
        asset.filmAnalysis = frame.analysisToSave
        return asset
    }

    /// A fresh roll uses the same reference per scan session as the app. Measure
    /// the entire roll before exporting its first frame, including where an
    /// existing destination will keep a frame from being written.
    @MainActor static func finish(_ measured: [FilmAsset]) -> [(FilmAsset, RollDensityReference?)] {
        let roll = FilmRoll(name: "", assets: measured)
        var references: [RollDensityKey: RollDensityReference?] = [:]
        func reference(_ asset: FilmAsset) -> RollDensityReference? {
            let key = RollDensityKey(kind: asset.rollBaseKind, rollID: roll.id, session: asset.filmAnalysis?.densityStatistics?.scanSession,
                                     rawDecodeRevision: asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights)
            if let cached = references[key] { return cached }
            let result = LibraryStore.makeRollDensityReference(in: roll, revision: nil, session: key.session,
                                                               rawDecodeRevision: key.rawDecodeRevision, kind: key.kind)
            references[key] = result
            return result
        }
        var developed = roll
        LibraryStore.finishDevelopment(&developed, reference: reference)
        return developed.assets.map { ($0, LibraryStore.renderedReference(reference($0), for: $0)) }
    }

    package func develop(
        _ inputs: [URL], to folder: URL, engine: any StudioImageEngine, preset: Preset? = nil,
        recipe: ExportRecipe = .standardJPEG, roll: Bool = false, overwrite: Bool = false,
        progress: @Sendable (Int, Int) -> Void = { _, _ in },
        report: @Sendable (Photo) throws -> Void = { _ in }
    ) async throws -> [Photo] {
        var protected = [storage.developmentPresets, storage.colorLooks, preset?.source].compactMap { $0 }
        let files = files(inputs) { protected.append($0) }
        try Task.checkCancellation()
        guard !files.isEmpty else { throw Failure(text("cli.input", "No readable photo found.")) }
        protected += files
        var paths = Set<String>(), originals = Set<OriginalIdentity>()
        for file in protected {
            try Task.checkCancellation()
            paths.insert(file.standardizedFileURL.path)
            if !isLibrary(file), let identity = try? OriginalIdentity(file.resolvingSymlinksInPath()) {
                originals.insert(identity)
            }
        }
        var published = Set<String>(), results = [Photo]()
        func record(_ input: URL, output: URL? = nil, error: Error? = nil) throws {
            let result = Photo(input: input.path, output: output?.path, error: error.map(diagnostic), ok: error == nil)
            results.append(result)
            try report(result)
        }
        for group in roll ? [files] : files.map({ [$0] }) {
            var measured: [FilmAsset] = []
            for file in group {
                try Task.checkCancellation()
                progress(results.count + measured.count, files.count)
                try Task.checkCancellation()
                do {
                    measured.append(try await measure(file, engine: engine))
                } catch {
                    try Task.checkCancellation()
                    try record(file, error: error)
                }
            }
            for (photo, base) in await Self.finish(measured) {
                try Task.checkCancellation()
                var asset = photo
                if let preset { asset.takeLook(asset.adjustments.applyingPreset(preset.adjustments)) }
                let filename = asset.filenameStem + recipe.filenameSuffix + "." + recipe.fileExtension
                let destination = folder.appendingPathComponent(filename)
                do {
                    let original = Failure(text("cli.original", "The output would replace an input file."))
                    guard !isLibrary(destination), !isLibrary(folder),
                          !paths.contains(destination.standardizedFileURL.path) else { throw original }
                    #if os(Windows)
                    let exists = WindowsFile.attributes(destination) != nil
                    #else
                    let exists = FileManager.default.fileExists(atPath: destination.path)
                    #endif
                    let old = exists ? try OriginalIdentity(destination) : nil
                    guard old.map(originals.contains) != true else { throw original }
                    // All exports share one directory. Standardizing its path
                    // can change the prefix after the first export creates it.
                    let key = filename.lowercased()
                    let collision = Failure(text("cli.exists", "Output file already exists.") + " " + destination.path)
                    guard !published.contains(key), !exists || overwrite else { throw collision }
                    if exists { try ExportFile.checkReplaceable(destination) }
                    let job = ExportJob(asset: asset, colorLook: preset?.look, rollDensityReference: base,
                                        destinationURL: destination, recipe: recipe)
                    #if os(Windows)
                    try WindowsFile.createFolders(folder)
                    #else
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    #endif
                    var output = try ExportFile(for: job)
                    defer { output.discardIfNeeded() }
                    _ = try await engine.export(asset: asset, colorLook: job.colorLook, flatFieldProfile: nil,
                                                rollDensityReference: base, to: output.temporaryURL,
                                                recipe: job.recipe, metadata: nil)
                    guard try output.commit(to: destination, replacing: old) else { throw collision }
                    published.insert(key)
                } catch {
                    try Task.checkCancellation()
                    try record(asset.url, error: error)
                    continue
                }
                try record(asset.url, output: destination)
            }
        }
        return results
    }
}
