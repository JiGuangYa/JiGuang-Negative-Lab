import Foundation
import JNLCore
import JNLStudio

struct DevelopArguments {
    let inputs: [URL]
    let output: URL
    let preset: FileDevelopment.Preset?
    var recipe = ExportRecipe.standardJPEG
    let roll: Bool
    let overwrite: Bool
    let json: Bool

    init(_ arguments: ArraySlice<String>, using service: FileDevelopment) throws {
        func invalid(_ value: String) -> FileDevelopment.Failure {
            .init(service.text("cli.invalid", "Invalid argument") + " " + value)
        }
        var rest = arguments, files = [URL](), seen = Set<String>()
        var values = [String: String]()
        while let arg = rest.popFirst() {
            guard arg.hasPrefix("-") else {
                guard !arg.isEmpty else { throw invalid("INPUT") }
                files.append(URL(fileURLWithPath: arg))
                continue
            }
            // Some Windows command launchers omit a separate empty argument.
            // An attached suffix can unambiguously request the original stem.
            if arg.hasPrefix("--suffix=") {
                guard seen.insert("--suffix").inserted else { throw invalid(arg) }
                values["--suffix"] = String(arg.dropFirst("--suffix=".count))
                continue
            }
            guard seen.insert(arg).inserted else { throw invalid(arg) }
            switch arg {
            case "--json", "--roll", "--overwrite": continue
            case "--out", "--preset", "--format", "--depth", "--color-space", "--long-edge", "--quality", "--suffix":
                guard let value = rest.popFirst(), !value.hasPrefix("--"),
                      arg == "--suffix" || (!value.hasPrefix("-") && !value.isEmpty) else {
                    throw FileDevelopment.Failure(service.text("cli.value", "Missing value for") + " " + arg)
                }
                values[arg] = value
            default: throw invalid(arg)
            }
        }
        guard !files.isEmpty, let folder = values["--out"] else { throw invalid("jnl develop INPUT… --out FOLDER") }
        inputs = files
        output = URL(fileURLWithPath: folder, isDirectory: true)
        roll = seen.contains("--roll")
        overwrite = seen.contains("--overwrite")
        json = seen.contains("--json")
        if let value = values["--format"] {
            guard let format = ExportFileFormat(rawValue: value), format == .jpeg || format == .tiff else {
                throw invalid("--format jpeg|tiff")
            }
            recipe = format == .tiff ? .archivalTIFF : .standardJPEG
        }
        if let value = values["--depth"] {
            guard let number = Int(value), let depth = ExportBitDepth(rawValue: number),
                  ExportBitDepth.allCases.contains(depth),
                  depth == .eight || recipe.format == .tiff else { throw invalid("--depth 8|16 (jpeg 8)") }
            recipe.bitDepth = depth
        }
        if let value = values["--color-space"] {
            func key(_ label: String) -> String { label.lowercased().replacingOccurrences(of: "-", with: "") }
            guard let space = StudioOptions.colorSpaces.first(where: { key($0.rawValue) == key(value) }) else {
                throw invalid("--color-space sRGB|displayP3|adobeRGB1998")
            }
            recipe.colorSpace = space
        }
        if let value = values["--long-edge"] {
            guard let edge = Int(value), ExportRecipe.longEdgeRange.contains(edge) else { throw invalid("--long-edge 256…30000") }
            recipe.maxLongEdge = edge
        }
        if let value = values["--quality"] {
            guard recipe.format == .jpeg, let quality = Int(value), (10...100).contains(quality) else {
                throw invalid("--quality 10…100 (jpeg)")
            }
            recipe.jpegQuality = Double(quality) / 100
        }
        if let value = values["--suffix"] {
            recipe.filenameSuffix = value
            guard recipe.normalized.filenameSuffix == value else { throw invalid("--suffix " + value) }
        }
        preset = try service.preset(values["--preset"])
    }
}
