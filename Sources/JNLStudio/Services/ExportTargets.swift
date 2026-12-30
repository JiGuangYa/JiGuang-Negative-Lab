import Foundation
#if os(Windows)
import WinSDK
import struct Foundation.UUID
#endif

/// One file an export wants to write.
struct ExportRequest: Sendable {
    let photo: UUID
    let folder: URL
    let baseName: String
    let pathExtension: String
    /// nil when the size of the photo is not known.
    var estimatedBytes: Double?
    /// nil for ordinary exports, false for requested gray that needs RGB.
    var grayscale: Bool?
    var mainOutput = false
    var pictureSize: (width: Double, height: Double)?
}

/// Decides under which name an export may write, and which existing files it
/// may take the place of. Works on plain values, so that the panel can ask
/// away from the main actor and the queue gets the same answer.
struct ExportTargets: Sendable {
    enum Outcome: Equatable {
        case new, renamed(protected: Bool), skipped, replaced(bytes: Int)
    }

    enum Existing: Equatable {
        case nothing, file(bytes: Int, links: Int?)
        /// A folder, a link or something that cannot be looked at.
        case other
    }

    var policy = SameNamePolicy.rename
    /// Files of the library and of waiting jobs. They are never replaced.
    var originals: [URL] = []
    /// What JNL wrote for which photo.
    var exports: [(url: URL, photo: UUID)] = []
    /// Names that belong to other jobs.
    var claimed: [URL] = []

    private var folders: [URL: String] = [:]
    private var index: Index?
    private var used: Set<String>?

    private struct Index {
        var originals = Set<String>()
        var names: [String: [URL]] = [:]
        var folders = Set<String>()
        var exports: [String: Set<UUID>] = [:]
    }

    init(policy: SameNamePolicy = .rename, originals: [URL] = [], exports: [(url: URL, photo: UUID)] = [], claimed: [URL] = []) {
        self.policy = policy
        self.originals = originals
        self.exports = exports
        self.claimed = claimed
    }

    static func existing(at url: URL) -> Existing {
        do {
            // Does not follow a link.
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { return .other }
            return .file(bytes: (attributes[.size] as? NSNumber)?.intValue ?? 0,
                         links: (attributes[.referenceCount] as? NSNumber)?.intValue)
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            return .nothing
        } catch {
            return .other
        }
    }

    /// Names that differ only in case or in how an accent is stored are one
    /// file on most disks, and are treated as one on the others.
    private static func folded(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private mutating func folderKey(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent()
        if let known = folders[folder] { return known }
        let key = Self.folded(folder.resolvingSymlinksInPath().standardizedFileURL.path)
        folders[folder] = key
        return key
    }

    /// Also the same for a folder that is reached through a link.
    mutating func key(_ url: URL) -> String {
        folderKey(url) + "/" + Self.folded(url.lastPathComponent)
    }

    private mutating func indexed() -> Index {
        if let index { return index }
        var value = Index()
        for url in originals {
            value.originals.insert(key(url))
            value.folders.insert(folderKey(url))
            value.names[Self.folded(url.lastPathComponent), default: []].append(url)
        }
        for export in exports { value.exports[key(export.url), default: []].insert(export.photo) }
        index = value
        return value
    }

    /// Whether the file at `url` may give way to an export. `identities`
    /// holds those of originals that were looked at before; without it only
    /// originals of the same name are compared, which needs no disk access
    /// for a large library.
    mutating func mayReplace(_ url: URL, identities: inout [URL: OriginalIdentity?]) -> Bool {
        mayReplace(url, thoroughly: true, identities: &identities)
    }

    mutating func mayReplace(_ url: URL) -> Bool {
        var identities = [URL: OriginalIdentity?]()
        return mayReplace(url, thoroughly: false, identities: &identities)
    }

    private mutating func mayReplace(_ url: URL, thoroughly: Bool, identities: inout [URL: OriginalIdentity?]) -> Bool {
        guard case .file(_, let links) = Self.existing(at: url), let identity = try? OriginalIdentity(url) else { return false }
        let known = indexed(), target = key(url)
        guard !known.originals.contains(target), !claimed.contains(where: { key($0) == target }) else { return false }
        // The same file under another path: a second name for it, a volume
        // that is mounted twice, or an original that is a link to it.
        let candidates = thoroughly || links != 1 ? originals : known.names[Self.folded(url.lastPathComponent)] ?? []
        for original in candidates {
            let found: OriginalIdentity?
            if let seen = identities[original] { found = seen } else {
                found = try? OriginalIdentity(original.resolvingSymlinksInPath())
                identities[original] = .some(found)
            }
            if found == identity { return false }
        }
        // Next to originals there may be scans that were never imported.
        if known.folders.contains(folderKey(url)) {
            return known.exports[target] != nil || ExportFile.isExport(url)
        }
        return true
    }

    /// The name for one more file of this run.
    mutating func place(_ request: ExportRequest) -> (url: URL, outcome: Outcome) {
        if used == nil { used = Set(claimed.map { key($0) }) }
        var number = 1, isProtected = false
        while true {
            let name = number == 1 ? request.baseName : "\(request.baseName)-\(number)"
            let url = request.folder.appendingPathComponent(name).appendingPathExtension(request.pathExtension)
            let isFirst = number == 1
            number += 1
            let key = key(url)
            guard !used!.contains(key) else { continue }
            let existing = Self.existing(at: url)
            if existing == .nothing {
                used!.insert(key)
                return (url, isFirst ? .new : .renamed(protected: isProtected))
            }
            // A numbered file is only touched when it is this photo's own.
            guard policy != .rename, isFirst || indexed().exports[key]?.contains(request.photo) == true else { continue }
            if policy == .skip {
                used!.insert(key)
                return (url, .skipped)
            }
            if mayReplace(url), case .file(let bytes, _) = existing {
                used!.insert(key)
                return (url, .replaced(bytes: bytes))
            }
            isProtected = true
        }
    }

    /// What all of these come to.
    mutating func preflight(_ requests: [ExportRequest], freeBytes: Int?) -> ExportPreflight {
        preflight(requests, freeBytes: freeBytes) { _ in }
    }

    /// The panel can count the outputs in the same placement pass. The
    /// callback cannot change a placement decision or the space check.
    mutating func preflight(_ requests: [ExportRequest], freeBytes: Int?,
                            writing: (ExportRequest) -> Void) -> ExportPreflight {
        var result = ExportPreflight(), bytes: Double? = 0
        for request in requests {
            if Task.isCancelled { break }
            let outcome = place(request).outcome
            if outcome == .skipped {
                result.skipped += 1
                continue
            }
            writing(request)
            result.files += 1
            if let gray = request.grayscale { result.grayFiles = (result.grayFiles ?? 0) + (gray ? 1 : 0) }
            bytes = bytes.flatMap { sum in request.estimatedBytes.map { sum + $0 } }
            switch outcome {
            case .renamed(let isProtected):
                result.renamed += 1
                if isProtected { result.protected += 1 }
            case .replaced(let old):
                result.replaced += 1
                bytes = bytes.map { $0 - Double(old) }
            case .new, .skipped: break
            }
        }
        result.estimatedBytes = bytes.map { Int(max(0, $0).rounded()) }
        result.freeBytes = freeBytes
        return result
    }

    /// Space on the disk of a folder that may not exist yet.
    static func freeBytes(at folder: URL) -> Int? {
        var place = folder.standardizedFileURL
        while !FileManager.default.fileExists(atPath: place.path) {
            let parent = place.deletingLastPathComponent()
            guard parent.path != place.path, parent.path.count < place.path.count else { return nil }
            place = parent
        }
        #if os(Windows)
        var available = ULARGE_INTEGER()
        let native = place.path.replacingOccurrences(of: "/", with: "\\")
        guard native.withCString(encodedAs: UTF16.self, { GetDiskFreeSpaceExW($0, &available, nil, nil) }) else { return nil }
        return Int(clamping: available.QuadPart)
        #elseif canImport(Darwin)
        let values = try? place.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        // The first counts what the system would clear, and is 0 on other file systems.
        let space = max(Int(clamping: values?.volumeAvailableCapacityForImportantUsage ?? 0), values?.volumeAvailableCapacity ?? 0)
        return space > 0 ? space : nil
        #else
        return (try? FileManager.default.attributesOfFileSystem(forPath: place.path))?[.systemFreeSize] as? Int
        #endif
    }
}

/// Why an existing file was left alone although it should have been replaced.
enum ExportReplaceError: LocalizedError {
    case readOnly, inUse, empty

    var errorDescription: String? {
        switch self {
        case .readOnly: L10n.catalogueTitle("windows.export.readOnly", fallback: "同名文件被锁定或只读，没有替换。解除后可重试")
        case .inUse: L10n.catalogueTitle("windows.export.inUse", fallback: "同名文件正被其他程序使用，没有替换。关闭后可重试")
        case .empty: L10n.catalogueTitle("windows.export.empty", fallback: "导出的文件不完整，没有替换原有文件")
        }
    }
}
