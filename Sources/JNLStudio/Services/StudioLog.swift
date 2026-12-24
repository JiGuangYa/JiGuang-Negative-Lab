import Foundation

/// Timestamps, fixed event names, message keys, versions and recognized
/// extensions. Never a name, a path or the text of a message.
struct StudioLog {
    enum Event: String { case started, version, imported, exported, converted, failure, renamed, tethered, revealed }
    static let limit = 1_000_000
    let url: URL

    func append(_ event: Event, source: URL? = nil, detail: String? = nil) throws {
        let suffix = source?.pathExtension.lowercased() ?? ""
        let ext = StudioGeometry.supportedExtensions.contains(suffix) ? " ." + suffix : ""
        let line = Data("\(Date.now.ISO8601Format()) \(event.rawValue)\(ext)\(detail.map { " " + $0 } ?? "")\n".utf8)
        let files = FileManager.default
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: url.path) {
            try line.write(to: url, options: .atomic)
            return
        }
        let attributes = try files.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileWriteNoPermission) }
        let handle = try FileHandle(forUpdating: url)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        if size + UInt64(line.count) > Self.limit {
            // Rotate in one file. Keep the recent half, starting at a whole line.
            try handle.seek(toOffset: size - UInt64(Self.limit / 2))
            let recent = try handle.readToEnd() ?? Data()
            try handle.close()
            let start = recent.firstIndex(of: 10).map { $0 + 1 } ?? recent.endIndex
            try (recent[start...] + line).write(to: url, options: .atomic)
        } else {
            try handle.write(contentsOf: line)
        }
    }
}

package struct ReleaseNotes: Codable, Equatable {
    package let version: String
    package let lines: [String]

    init?(version: String, changelog: String) {
        let sections = changelog.components(separatedBy: "## ").dropFirst()
        guard let section = sections.first(where: { $0.split(whereSeparator: \.isWhitespace).first == Substring(version) }) else { return nil }
        let items = section.split(whereSeparator: \.isNewline).dropFirst()
        guard !items.isEmpty else { return nil }
        self.version = version
        lines = items.map { $0.replacingOccurrences(of: "\u{60}", with: "") }
    }
}

package extension LibraryStore {
    internal var studioLog: StudioLog { StudioLog(url: storage.library.appendingPathExtension("log")) }

    internal func recordEvent(_ event: StudioLog.Event, source: URL? = nil, detail: String? = nil) {
        guard libraryWriter.canWrite() else { return }
        try? studioLog.append(event, source: source, detail: detail)
    }

    /// Which message it was, without the names it may contain.
    internal func recordFailure(_ message: StudioMessage) {
        let key = message.parts.first?.key ?? ""
        let known = key.hasPrefix("studio.") && key.dropFirst(7).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        recordEvent(.failure, detail: known ? key : nil)
    }

    func revealLog() {
        recordEvent(.revealed)
        if FileManager.default.fileExists(atPath: studioLog.url.path) { platform.reveal(studioLog.url) }
        else { alert = StudioMessage("studio.noLog", "无法打开诊断日志。") }
    }

    func configureRelease(_ version: String, changelog: URL?) {
        guard let changelog, let text = try? String(contentsOf: changelog, encoding: .utf8),
              let notes = ReleaseNotes(version: version, changelog: text) else { return }
        currentRelease = notes
        recordEvent(.version, detail: notes.version)
        let key = "JNLLastRelease"
        let previous = platform.defaults.string(forKey: key)
        let updated = previous.map { $0.compare(version, options: .numeric) == .orderedAscending }
            ?? FileManager.default.fileExists(atPath: storage.library.path)
        platform.defaults.set(version, forKey: key)
        if updated && !isLibraryWriteProtected { releaseNotes = notes }
    }
}
