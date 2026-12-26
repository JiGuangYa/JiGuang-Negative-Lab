import Foundation

/// The photos of one import by the folder they lie in, one roll for each.
struct ImportGroup: Equatable {
    let folder: URL
    var name: String
    var files: [URL]

    /// Keeps the order of the files inside a folder and sorts the folders the
    /// way a file manager lists them.
    static func groups(of files: [URL]) -> [ImportGroup] {
        var order: [String] = [], found: [String: ImportGroup] = [:]
        for file in files {
            let folder = file.deletingLastPathComponent().standardizedFileURL
            if found[folder.path] == nil {
                order.append(folder.path)
                found[folder.path] = ImportGroup(folder: folder, name: "", files: [])
            }
            found[folder.path]?.files.append(file)
        }
        var groups = order.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.compactMap { found[$0] }
        for (index, name) in names(of: groups.map(\.folder)).enumerated() { groups[index].name = name }
        return groups
    }

    /// Folders that only say what kind of file they hold.
    private static let types: Set<String> = {
        var names = StudioGeometry.supportedExtensions
        names.formUnion(["raw", "raws", "jpgs", "jpegs", "tiffs"])
        return names
    }()

    /// The folder's own name, or its parent's for a “RAW” or “JPG” folder.
    /// Equal names are told apart by the type, then by the folders above.
    static func names(of folders: [URL]) -> [String] {
        let paths = folders.map { folder -> (roll: [String], type: String?) in
            // A drive or the root of the disk is no name: "/", "E:", "E:\".
            var parts = folder.pathComponents.filter { !["/", "\\"].contains($0) && !$0.contains(":") }
            guard parts.count > 1, let last = parts.last, types.contains(last.lowercased()) else { return (parts, nil) }
            parts.removeLast()
            return (parts, last)
        }
        var names = paths.map { $0.roll.last ?? "" }
        func clashes() -> [[Int]] {
            Dictionary(grouping: names.indices) { names[$0].lowercased() }.values.filter { $0.count > 1 }
        }
        // “Roll 01/RAW” and “Roll 01/JPG” lie in the same folder.
        for same in clashes() {
            for twins in Dictionary(grouping: same, by: { paths[$0].roll }).values where twins.count > 1 {
                for index in twins { if let type = paths[index].type { names[index] += " / " + type } }
            }
        }
        var depth = 1
        while let deepest = clashes().joined().map({ paths[$0].roll.count }).max(), depth < deepest {
            for index in clashes().joined() where paths[index].roll.count > depth {
                names[index] = paths[index].roll[paths[index].roll.count - depth - 1] + " / " + names[index]
            }
            depth += 1
        }
        for same in clashes() {
            for (number, index) in same.sorted().enumerated().dropFirst() { names[index] += " \(number + 1)" }
        }
        return names.map { $0.isEmpty ? L10n.text("新胶卷") : $0 }
    }
}
