import Foundation

/// Converts a bridge file URL to a path accepted by the Windows shell.
/// Foundation keeps a drive-letter URL's leading slash, while Shell APIs
/// expect `C:\\...`; UNC URLs need their host restored as well.
public enum WindowsPath {
    public static func revealPath(from value: String) -> String? {
        guard !value.isEmpty, !value.utf16.contains(0) else { return nil }
        guard value.lowercased().hasPrefix("file:") else { return value }
        guard let url = URL(string: value), url.isFileURL else { return nil }
        var path = url.path
        if let host = url.host, !host.isEmpty {
            path = "\\\\" + host + path
        } else if path.count >= 3, path.first == "/" {
            let drive = path.index(path.startIndex, offsetBy: 2)
            if path[drive] == ":" { path.removeFirst() }
        }
        guard !path.isEmpty else { return nil }
        return path.replacingOccurrences(of: "/", with: "\\")
    }
}
