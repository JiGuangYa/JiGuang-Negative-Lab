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
}

#if !os(macOS) && !os(Windows)
private struct NoDecoder: ScanDecoder {
    func decode(_ url: URL, orientation: RAWSourceOrientation?, maxDimension: Int?) throws -> DecodedScan {
        throw CocoaError(.fileReadUnsupportedScheme)
    }
}
#endif
