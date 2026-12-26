import Foundation
import JNLCore
import JNLStudio
import JNLStudioBridge
import JNLRender
#if os(Windows)
import JNLWindowsImage
import JNLWindowsCodecs
#endif

@main
enum StudioCLI {
    static let help = """
    jnl develop INPUT [--preset NAME] --out FOLDER [--json]
    jnl package --library PATH --roll ID|NAME --out FILE.jnlroll [--originals]

    jnl-studio-cli --library PATH --script FILE.jsonl

    Use an existing writable library outside the default library folder.
    This edits the supplied library and may rename originals or export files.
    Use a separate folder and copies of your originals for tests. Start an
    empty library with [] in library.json. No windows or update checks.

    One JSON object per line. The result of each line is printed as JSON.
      {"method":"studio.state"}
      {"command":"rate.4"}
      {"type":"browse","values":{"searchText":"rating:>=4"}}
      {"method":"studio.command","params":{"type":"select","mode":"all"}}
      {"command":"favorite"}
      {"wait":true}

    Use a StudioCommand id (optional rollID), a bridge command payload,
    or a studio.* request (optional UUID id, v and kind). See the generated
    studio.ts contract for commands and parameters. Preview responses include
    base64 RGBA8 pixels. Calls to open URLs and reveal files do nothing.
    Supply choose as an array of paths for a picker. A prompt is cancelled
    by default (duplicates skipped). Supply answer as a string to accept.
    Use wait to finish batch, export and print jobs and flush before reading
    state. A disabled or invalid command returns ok:false. The script continues.
    The process exits nonzero for any failed line or failed final save.
    """

    @MainActor static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["--help"] { print(help); return }
        if args.first == "develop" {
            do { try runDevelop(Array(args.dropFirst())) }
            catch { printError(error); exit(2) }
            return
        }
        if args.first == "package" {
            do { try await runPackage(Array(args.dropFirst())) }
            catch { printError(error); exit(2) }
            return
        }
        guard args.count == 4, args[0] == "--library", args[2] == "--script" else {
            FileHandle.standardError.write(Data((help + "\n").utf8))
            exit(2)
        }
        do {
            let lines = try String(contentsOfFile: args[3], encoding: .utf8).split(whereSeparator: \.isNewline)
            let session = try await StudioScript(library: URL(fileURLWithPath: args[1])) {
                #if os(Windows)
                PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "script"),
                               text: WindowsTextRasterizer())
                #elseif os(macOS)
                PortableEngine(decoder: ImageIODecoder(infraredPlane: nil),
                               encoder: CompositeEncoder(jpeg: compressJPEG), text: CoreTextRasterizer())
                #else
                PortableEngine(decoder: NoDecoder(), encoder: PortableTIFF())
                #endif
            }
            var failed = false
            for line in lines where !line.allSatisfy(\.isWhitespace) {
                let result = await session.run(String(line))
                let object = try? JSONSerialization.jsonObject(with: result) as? [String: Any]
                if object?["ok"] as? Bool != true { failed = true }
                FileHandle.standardOutput.write(result + Data([10]))
            }
            guard session.close() else { throw CocoaError(.fileWriteUnknown) }
            if failed { exit(1) }
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }

    private struct CLIResult: Encodable {
        let schemaVersion = 1
        let status: String
        let input: String?
        let output: String?
        let count: Int?
        let message: String?
    }

    private static func printError(_ error: Error) {
        let result = CLIResult(status: "error", input: nil, output: nil, count: nil, message: error.localizedDescription)
        if let data = try? JSONEncoder().encode(result), let text = String(data: data, encoding: .utf8) { print(text) }
    }

    /// A small, deterministic batch entry point shared by both platform
    /// packages. PPM is always available from JNLCore, so this also works in a
    /// diagnostics checkout with no image framework loaded.
    // jnl-feature: cli.develop
    private static func runDevelop(_ args: [String]) throws {
        guard let input = args.first else { throw CocoaError(.fileReadUnknown) }
        var output: URL?
        var presetName: String?
        var index = 1
        while index < args.count {
            if args[index] == "--out", index + 1 < args.count {
                output = URL(fileURLWithPath: args[index + 1], isDirectory: true); index += 2
            } else if args[index] == "--preset", index + 1 < args.count {
                presetName = args[index + 1]; index += 2
            } else { index += 1 }
        }
        guard let output else { throw CocoaError(.fileWriteUnknown) }
        let inputURL = URL(fileURLWithPath: input)
        let manager = FileManager.default
        let files: [URL]
        if (try? inputURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            files = (try manager.contentsOfDirectory(at: inputURL, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]))
                .filter { $0.pathExtension.lowercased() == "ppm" }.sorted { $0.path < $1.path }
        } else { files = [inputURL] }
        guard !files.isEmpty else { throw CocoaError(.fileReadNoSuchFile) }
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
        let chosenPreset = presetName.flatMap { value in
            DevelopmentPresetCatalog.builtIn.first { $0.name == value || $0.id.uuidString.caseInsensitiveCompare(value) == .orderedSame }
        }
        let settings = chosenPreset.map {
            NegativeDevelopmentSettings(
                gammaScale: $0.adjustments.gamma,
                preserveSprockets: $0.adjustments.preserveSprockets,
                conversionMethod: $0.adjustments.resolvedNegativeConversionMethod
            )
        } ?? NegativeDevelopmentSettings()
        var completed = 0
        for file in files {
            let image = try PortablePixmap.decode(Data(contentsOf: file))
            let analysis = FilmFrameAnalyzer.analyze(try image.resizedToFit(maxDimension: 384), transferFunction: .sRGB)
            let developed = try NegativeDeveloper.develop(image, analysis: analysis, settings: settings)
            let destination = output.appendingPathComponent(file.deletingPathExtension().lastPathComponent + "-JNL.ppm")
            try PortablePixmap.encode(developed).write(to: destination, options: .atomic)
            completed += 1
            let result = CLIResult(status: "ok", input: file.path, output: destination.path, count: completed, message: nil)
            let data = try JSONEncoder().encode(result); FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
        }
    }

    private static func runPackage(_ args: [String]) async throws {
        var library: URL?, output: URL?, rollText: String?, includeOriginals = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--library" where i + 1 < args.count: library = URL(fileURLWithPath: args[i + 1]); i += 2
            case "--roll" where i + 1 < args.count: rollText = args[i + 1]; i += 2
            case "--out" where i + 1 < args.count: output = URL(fileURLWithPath: args[i + 1]); i += 2
            case "--originals": includeOriginals = true; i += 1
            default: i += 1
            }
        }
        guard let library, let output, let rollText else { throw CocoaError(.fileReadUnknown) }
        let libraryURL = library.lastPathComponent == "library.json" ? library : library.appendingPathComponent("library.json")
        let rolls = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: libraryURL))
        guard let roll = rolls.first(where: { $0.id.uuidString.caseInsensitiveCompare(rollText) == .orderedSame || $0.name == rollText }) else { throw CocoaError(.fileNoSuchFile) }
        try RollPackage.write(roll: roll, to: output, includeOriginals: includeOriginals)
        let result = CLIResult(status: "ok", input: libraryURL.path, output: output.path, count: roll.assets.count, message: "jnlroll")
        let data = try JSONEncoder().encode(result); FileHandle.standardOutput.write(data); FileHandle.standardOutput.write(Data([10]))
    }
}

#if !os(macOS) && !os(Windows)
private struct NoDecoder: ScanDecoder {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        throw CocoaError(.fileReadUnsupportedScheme)
    }
}
#endif
