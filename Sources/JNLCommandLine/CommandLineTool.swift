import Foundation
import JNLCore
import JNLStudio
#if os(Windows)
import JNLStudioBridge
import JNLWindowsCodecs
import JNLWindowsImage
import Synchronization
import WinSDK

// Win32 calls this on a console thread. A C callback cannot capture the
// enclosing type or the task that started it.
private let activeDevelopment = Mutex<Task<Bool, Error>?>(nil)
private func installInterruptHandler() {
    SetConsoleCtrlHandler({ event in
        guard event == CTRL_C_EVENT || event == CTRL_BREAK_EVENT else { return false }
        activeDevelopment.withLock { $0 }?.cancel()
        return true
    }, true)
    // Launchers can pass down their ignore-Ctrl-C flag. Installing a
    // handler alone still leaves Ctrl-Break as the only working interrupt.
    SetConsoleCtrlHandler(nil, false)
}
#else
import Darwin
import Dispatch
#endif

@main
enum CommandLineTool {
    static let version = String(decoding: PackageResources.VERSION, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)

    static func service() -> FileDevelopment {
        let tables = try? JSONDecoder().decode([String: [String: String]].self, from: Data(PackageResources.command_json))
        let language = Bundle.preferredLocalizations(from: ["en", "zh-Hans", "zh-Hant", "ja"]).first ?? "en"
        #if os(Windows)
        var environment = ProcessInfo.processInfo.environment
        // WindowsStudio uses FOLDERID_LocalAppData (jnl_path(3)).
        if environment["JNL_LIBRARY_PATH"] == nil, let root = environment["LOCALAPPDATA"] {
            environment["JNL_LIBRARY_PATH"] = URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent("JiGuang Negative Lab/library.json").path
        }
        return FileDevelopment(storage: LibraryStorageLocations(environment: environment),
                               extensions: WindowsImageDecoder.builtInExtensions.union(WindowsImageDecoder.extensionCodecCandidates),
                               translations: tables?[language] ?? [:])
        #else
        return FileDevelopment(translations: tables?[language] ?? [:])
        #endif
    }

    static func help(_ service: FileDevelopment) -> String {
        """
        jnl develop INPUT… --out FOLDER [--preset NAME|FILE] [--format jpeg|tiff]
          [--depth 8|16] [--color-space sRGB|displayP3|adobeRGB1998]
          [--long-edge 256…30000] [--quality 10…100] [--suffix TEXT]
          [--roll] [--overwrite] [--json]
        jnl presets [--json]
        jnl --help | jnl develop --help | jnl --version

        \(service.text("cli.develop", "Develop files or folders without opening the library. JPEG uses 8 bits. Only JPEG accepts --quality."))
        --roll       \(service.text("cli.roll", "Share the film base and white point across one roll."))
        --overwrite  \(service.text("cli.overwrite", "Replace existing exports. Originals are always protected."))
        --json       \(service.text("cli.json", "Write one JSON object per photo and a final summary."))
        """
    }

    static func message(_ value: String) {
        let line = value.split(whereSeparator: \.isNewline).joined(separator: " ")
        try? FileHandle.standardError.write(contentsOf: Data((line + "\n").utf8))
    }

    /// An early reader close is an operational failure. Stop the batch
    /// before publishing another image that the caller cannot learn about.
    private struct Output: Sendable {
        let service: FileDevelopment

        private func write(_ data: Data) throws {
            do { try FileHandle.standardOutput.write(contentsOf: data + Data([10])) }
            catch { throw FileDevelopment.Failure(service.text("cli.output", "Could not write to standard output.")) }
        }

        func line(_ value: String) throws { try write(Data(value.utf8)) }

        func json(_ record: some Encodable) throws {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try write(encoder.encode(record))
        }
    }

    struct Listed: Encodable {
        let name: String
        let builtIn: Bool
    }

    static func main() async {
        #if !os(Windows)
        // Report EPIPE through the same write error path as on Windows.
        signal(SIGPIPE, SIG_IGN)
        #endif
        let args = Array(CommandLine.arguments.dropFirst())
        let service = service()
        let output = Output(service: service)
        do {
            if args == ["--help"] || args == ["develop", "--help"] { try output.line(help(service)); return }
            if args == ["--version"] { try output.line(version); return }
            if args == ["presets"] || args == ["presets", "--json"] {
                let items = try service.presets().map { Listed(name: service.name($0), builtIn: $0.isBuiltIn) }
                if args.count == 2 { try output.json(items) } else { for item in items { try output.line(item.name) } }
                return
            }
        } catch { message(service.diagnostic(error)); exit(1) }
        guard args.first == "develop" else {
            message(service.text("cli.invalid", "Invalid argument") + " " + args.joined(separator: " ") + " (jnl --help)")
            exit(2)
        }
        let options: DevelopArguments
        do { options = try DevelopArguments(args.dropFirst(), using: service) }
        catch { message(service.diagnostic(error)); exit(2) }

        // A signal requests cooperative cancellation. Leave the encoder and
        // unwind ExportFile's defer before terminating the process.
        let task = Task { try await develop(options, output: output) }
        #if os(Windows)
        activeDevelopment.withLock { $0 = task }
        installInterruptHandler()
        #else
        signal(SIGINT, SIG_IGN)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .global())
        interrupt.setEventHandler { @Sendable in task.cancel() }
        interrupt.resume()
        defer { interrupt.cancel() }
        #endif
        do { if try await !task.value { exit(1) } }
        catch is CancellationError { exit(130) }
        catch { message(service.diagnostic(error)); exit(1) }
    }

    private static func develop(_ options: DevelopArguments, output: Output) async throws -> Bool {
        #if os(Windows)
        let engine = PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: version),
                                    text: WindowsTextRasterizer())
        #else
        let engine = CoreImageStudioEngine()
        #endif
        let results = try await output.service.develop(
            options.inputs, to: options.output, engine: engine, preset: options.preset, recipe: options.recipe,
            roll: options.roll, overwrite: options.overwrite,
            progress: { done, total in
                if !options.json { message("[\(done + 1)/\(total)]") }
            },
            report: { result in
                if options.json { try output.json(result) }
                if let error = result.error { message(result.input + " — " + error) }
                else if !options.json, let path = result.output { try output.line(path) }
            }
        )
        let failed = results.count { !$0.ok }
        if options.json { try output.json(["total": results.count, "succeeded": results.count - failed, "failed": failed]) }
        return failed == 0
    }
}
