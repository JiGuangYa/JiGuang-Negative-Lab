import Dispatch
import Foundation
import JNLCore
import Observation
import Synchronization
#if canImport(Darwin)
import Darwin
#elseif os(Windows)
import WinSDK
import struct Foundation.UUID

package enum WindowsFile {
    static func isLocalDrive(_ url: URL) -> Bool {
        let path = url.path.drop(while: { $0 == "/" })
        guard path.first?.isLetter == true, path.dropFirst().first == ":" else { return false }
        let root = String(path.prefix(2)) + "\\"
        let drive = root.withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        return drive == DWORD(DRIVE_FIXED) || drive == DWORD(DRIVE_REMOVABLE) || drive == DWORD(DRIVE_RAMDISK)
    }

    /// Only file operations see the extended namespace. Retain the caller's
    /// original URL for library records, CLI arguments and JSON output.
    package static func accessPath(_ url: URL) -> String {
        let path = url.path
        // Creating directories can hit the limit twelve characters earlier.
        return path.utf16.count >= Int(MAX_PATH) - 12 || path.hasPrefix("//?/") ? nativePath(path) : path
    }

    package static func withCodecPath<T>(_ url: URL, _ body: (LPCWSTR) -> T) -> T {
        accessPath(url).withCString(encodedAs: UTF16.self, body)
    }

    static func withPath<T>(_ path: String, _ body: (LPCWSTR) -> T) -> T {
        nativePath(path).withCString(encodedAs: UTF16.self, body)
    }

    private static func nativePath(_ path: String) -> String {
        var native = path.replacingOccurrences(of: "/", with: "\\")
        if native.hasPrefix("\\"), native.dropFirst(2).first == ":" { native.removeFirst() }
        // An attempt plus an XMP sidecar can exceed MAX_PATH even when the
        // final export name is short. Use the extended Win32 namespace for
        // absolute paths without depending on the host's longPathAware flag.
        if native.hasPrefix("\\\\") {
            if !native.hasPrefix("\\\\?\\") && !native.hasPrefix("\\\\.\\") {
                native = "\\\\?\\UNC\\" + native.dropFirst(2)
            }
        } else if native.dropFirst().hasPrefix(":\\") {
            native = "\\\\?\\" + native
        }
        return native
    }

    /// A new CLI output directory can have several missing ancestors.
    /// Create them without depending on long-path policy or a shell API.
    static func createFolders(_ folder: URL) throws {
        var current = folder.standardizedFileURL
        var missing = [URL]()
        while true {
            let (flags, code) = withPath(current.path) { (GetFileAttributesW($0), GetLastError()) }
            if flags != INVALID_FILE_ATTRIBUTES {
                guard flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else { throw CocoaError(.fileWriteFileExists) }
                break
            }
            let parent = current.deletingLastPathComponent()
            guard (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND),
                  parent.path.utf16.count < current.path.utf16.count else { throw error(code) }
            missing.append(current)
            current = parent
        }
        for directory in missing.reversed() {
            try Task.checkCancellation()
            let code = withPath(directory.path) { CreateDirectoryW($0, nil) ? DWORD(0) : GetLastError() }
            if code == ERROR_ALREADY_EXISTS, (try? ExportDirectory(directory)) != nil { continue }
            guard code == 0 else { throw error(code) }
        }
    }

    static func attributes(_ url: URL) -> DWORD? {
        let flags = withPath(url.path) { GetFileAttributesW($0) }
        return flags == INVALID_FILE_ATTRIBUTES ? nil : flags
    }

    /// Keep the user's path spelling even when a nested scan is much deeper
    /// than the input folder. Never follow a directory junction.
    static func commandInputs(_ root: URL) -> [URL]? {
        guard let flags = attributes(root), flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 else { return nil }
        var result = [URL](), stack = [root]
        while let directory = stack.popLast() {
            if Task.isCancelled { return [] }
            var entry = WIN32_FIND_DATAW()
            let search = withPath(directory.path + "/*") { FindFirstFileW($0, &entry) }
            guard let search, search != INVALID_HANDLE_VALUE else { continue }
            defer { FindClose(search) }
            repeat {
                if Task.isCancelled { return [] }
                let name = withUnsafeBytes(of: entry.cFileName) {
                    String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
                }
                let flags = entry.dwFileAttributes
                if name.hasPrefix(".") || flags & DWORD(FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_REPARSE_POINT) != 0 { continue }
                let folder = flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
                let url = directory.appendingPathComponent(name, isDirectory: folder)
                if folder { stack.append(url) } else { result.append(url) }
            } while FindNextFileW(search, &entry)
        }
        return result
    }

    static func error(_ code: DWORD = GetLastError()) -> NSError {
        NSError(domain: "Win32", code: Int(code))
    }

    static func open(_ path: String, access: DWORD = UInt32(GENERIC_READ),
                     disposition: DWORD = DWORD(OPEN_EXISTING), noFollow: Bool = false,
                     directory: Bool = false, exclusive: Bool = false) throws -> HANDLE {
        // Allow renames, so losing the path is detectable even while we own the lock.
        let share = exclusive ? 0 : DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE)
        var flags = directory ? DWORD(FILE_FLAG_BACKUP_SEMANTICS) : DWORD(FILE_ATTRIBUTE_NORMAL)
        if noFollow { flags |= DWORD(FILE_FLAG_OPEN_REPARSE_POINT) }
        return try withPath(path) { name -> Result<HANDLE, NSError> in
            guard let file = CreateFileW(name, access, share, nil, disposition, flags, nil),
                  file != INVALID_HANDLE_VALUE else { return .failure(error()) }
            return .success(file)
        }.get()
    }

    static func hasNamedStreams(_ path: String) -> Bool {
        var root = [WCHAR](repeating: 0, count: 32_768)
        var flags: DWORD = 0
        guard withPath(path, { GetVolumePathNameW($0, &root, 32_768) }),
              GetVolumeInformationW(root, nil, 0, nil, nil, &flags, nil, 0) else { return false }
        return flags & DWORD(FILE_NAMED_STREAMS) != 0
    }
}

private struct FileIdentity: Codable, Hashable {
    let volume: DWORD
    let index: UInt64

    init(path: String, directory: Bool) throws {
        let file = try WindowsFile.open(path, access: DWORD(FILE_READ_ATTRIBUTES),
                                        noFollow: !directory, directory: directory)
        defer { CloseHandle(file) }
        try self.init(file, rejectReparsePoint: !directory, requireDirectory: directory)
    }

    init(_ file: HANDLE, rejectReparsePoint: Bool = false, requireDirectory: Bool = false) throws {
        var info = BY_HANDLE_FILE_INFORMATION()
        guard GetFileInformationByHandle(file, &info) else { throw WindowsFile.error() }
        if requireDirectory && info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0 {
            throw CocoaError(.fileReadUnknown)
        }
        if rejectReparsePoint && info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0 {
            throw CocoaError(.fileWriteNoPermission)
        }
        volume = info.dwVolumeSerialNumber
        index = UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow)
    }
}
#else
import Glibc
#endif

extension FolderWatch {
    /// Resolve the existing directory, including NTFS junctions and the
    /// short spelling of a Windows path. Compare components, never prefixes.
    static func resolvedDirectory(_ folder: URL) -> [String] {
        #if os(Windows)
        if let file = try? WindowsFile.open(folder.path, access: 0, directory: true) {
            defer { CloseHandle(file) }
            var path = [WCHAR](repeating: 0, count: 32_768)
            let length = Int(GetFinalPathNameByHandleW(file, &path, 32_768, 0))
            if length > 0 && length < path.count {
                return String(decoding: path.prefix(length), as: UTF16.self)
                    .split(separator: "\\").map(String.init)
            }
        }
        #endif
        return folder.resolvingSymlinksInPath().standardizedFileURL.pathComponents
    }

    static func isLink(_ url: URL, values: URLResourceValues) -> Bool {
        if values.isSymbolicLink == true { return true }
        #if os(Windows)
        // Junctions are not always reported as symbolic links.
        if values.isDirectory == true {
            let flags = WindowsFile.withPath(url.path) { GetFileAttributesW($0) }
            return flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) != 0
        }
        #endif
        return false
    }
}

/// Re-read from the path, without Foundation's URL resource cache. Both
/// timestamps matter when an editor preserves the last modification date.
struct SourceFileRevision: Codable, Hashable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
    let modified: SIMD2<Int>
    let changed: SIMD2<Int>

    init?(_ url: URL) {
        #if os(Windows)
        guard let fd = try? WindowsFile.open(url.path, access: DWORD(FILE_READ_ATTRIBUTES)) else { return nil }
        defer { CloseHandle(fd) }
        guard let identity = try? FileIdentity(fd) else { return nil }
        var sizeOnDisk = LARGE_INTEGER()
        var basic = FILE_BASIC_INFO()
        guard GetFileInformationByHandleEx(fd, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size)),
              basic.FileAttributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) == 0,
              GetFileSizeEx(fd, &sizeOnDisk) else { return nil }
        device = UInt64(identity.volume)
        inode = identity.index
        size = sizeOnDisk.QuadPart
        modified = SIMD2(Int(basic.LastWriteTime.QuadPart), 0)
        changed = SIMD2(Int(basic.ChangeTime.QuadPart), 0)
        #else
        var info = stat()
        guard stat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
        device = UInt64(truncatingIfNeeded: info.st_dev)
        inode = UInt64(info.st_ino)
        size = Int64(info.st_size)
        #if canImport(Darwin)
        modified = SIMD2(info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
        changed = SIMD2(info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec)
        #else
        modified = SIMD2(info.st_mtim.tv_sec, info.st_mtim.tv_nsec)
        changed = SIMD2(info.st_ctim.tv_sec, info.st_ctim.tv_nsec)
        #endif
        #endif
    }
}

/// A file can be replaced without changing the library asset or its URL.
package struct PreviewSourceIdentity: Equatable, Sendable {
    package let id: UUID
    package let url: URL
    package let device: UInt64
    package let inode: UInt64
    package let size: Int64
    package let modified: SIMD2<Int>
    package let changed: SIMD2<Int>
    package let orientation: RAWSourceOrientation?
    package let crop: NormalizedRect?
    package let rawDecodeRevision: RawDecodeRevision
    package let legacyDNGPreview: Bool

    package init?(_ asset: FilmAsset) {
        id = asset.id
        url = asset.url
        guard let file = SourceFileRevision(url) else { return nil }
        device = file.device
        inode = file.inode
        size = file.size
        modified = file.modified
        changed = file.changed
        orientation = asset.rawSourceOrientation
        crop = asset.sourceCrop
        rawDecodeRevision = asset.filmAnalysis?.effectiveRawDecodeRevision ?? .extendedHighlights
        // The decoder checks the file type. Relinking must never opt an old
        // asset into a different preview window just by changing its suffix.
        legacyDNGPreview = (asset.dngPreviewRevision ?? 0) < 1
    }
}

/// Lock a stable sibling: atomic catalog writes replace the catalog inode.
/// Never unlink it on close, or a new writer could lock a different inode.
final class LibraryWriteLock: @unchecked Sendable {
    @MainActor @Observable
    final class Status {
        var notice: StudioMessage?
        var message: String? { notice?.text }
        @ObservationIgnored var onLoss: (() -> Void)?

        func lost() {
            guard message == nil else { return }
            notice = StudioMessage("studio.lost", "图库文件夹已被移动、替换，或锁文件被删除。本窗口的修改不会再保存，请退出后重新打开 JNL。")
            onLoss?()
        }
    }

    #if os(Windows)
    private var handle: HANDLE?
    private var identity: FileIdentity?
    private var folderIdentity: FileIdentity?
    #else
    private struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private var folderIdentity: Identity?
    private var descriptor: Int32 = -1
    private var identity: Identity?
    #endif
    let status: Status
    private let path: String
    private let folder: String
    #if canImport(Darwin)
    private var watchers: [DispatchSourceFileSystemObject] = []
    #else
    private var watcher: DispatchSourceTimer?
    #endif
    // Only this latch changes after initialization. Both the writer queue
    // and the main actor must refuse writes even if the old path reappears.
    private static let conflict = StudioMessage("studio.conflict", "图库正被另一个 JNL 窗口或进程使用。本窗口的修改不会保存，导出队列不会启动。")
    private let mutex = NSLock()
    private var invalid = false

    @MainActor
    init(library: URL) {
        status = Status()
        path = library.appendingPathExtension("lock").path
        folder = library.deletingLastPathComponent().path
        do {
            try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(Windows)
            let fd = try WindowsFile.open(path, access: UInt32(GENERIC_READ) | UInt32(GENERIC_WRITE),
                                          disposition: UInt32(OPEN_ALWAYS), noFollow: true)
            handle = fd
            var overlap = OVERLAPPED()
            let flags = DWORD(LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY)
            guard LockFileEx(fd, flags, 0, 1, 0, &overlap) else {
                let code = GetLastError()
                if code == ERROR_LOCK_VIOLATION {
                    invalid = true
                    status.notice = Self.conflict
                    return
                }
                throw WindowsFile.error(code)
            }
            // Compare the held object with the current path on every commit.
            identity = try FileIdentity(fd, rejectReparsePoint: true)
            folderIdentity = try FileIdentity(path: folder, directory: true)
            watch()
            _ = checkAccess()
            #else
            let fd = open(path, O_CREAT | O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0o644)
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
            guard let code = Self.lockError(fd) else {
                descriptor = fd
                var info = stat()
                guard fstat(fd, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                identity = Identity(info)
                // Moving the same lock inode into a replacement folder must
                // not authorize a snapshot loaded from the original folder.
                guard stat(folder, &info) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                folderIdentity = Identity(info)
                #if canImport(Darwin)
                watch(path)
                watch(folder)
                #else
                watch()
                #endif
                _ = checkAccess()
                return
            }
            close(fd)
            // Some network volumes offer no advisory locks.
            if code == ENOTSUP || code == EOPNOTSUPP { return }
            if code == EWOULDBLOCK {
                invalid = true
                status.notice = Self.conflict
                return
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
            #endif
        } catch {
            invalid = true
            status.notice = StudioMessage("studio.lockFailed", "无法锁定图库（%@）。本窗口的修改不会保存，导出队列不会启动。", error.localizedDescription)
        }
    }

    #if canImport(Darwin)
    // Show a loss even while idle. A separate event descriptor lets deinit
    // release flock immediately, without waiting for dispatch cancellation.
    @MainActor
    private func watch(_ path: String) {
        let fd = open(path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd, eventMask: [.delete, .rename, .revoke], queue: .main
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { _ = self?.checkAccess() }
        }
        source.setCancelHandler { close(fd) }
        watchers.append(source)
        source.resume()
    }

    #else
    // Dispatch file system sources are Darwin-only. Poll for idle UI updates,
    // independently of the mandatory synchronous validation before writes.
    private func watch() {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: .seconds(1))
        timer.setEventHandler { [weak self] in _ = self?.isValid() }
        watcher = timer
        timer.resume()
    }
    #endif

    @MainActor
    func checkAccess() -> Bool {
        if isValid() { return true }
        status.lost()
        return false
    }

    /// A volume may allow catalog saves without supporting advisory locks.
    /// An interrupted writer and a concurrent one are indistinguishable there.
    var hasExclusiveAccess: Bool { identity != nil && isValid() }

    func isValid() -> Bool {
        mutex.withLock {
            guard !invalid else { return false }
            guard let identity else { return true } // No flock support.
            #if os(Windows)
            let intact = identity == (try? FileIdentity(path: path, directory: false))
                && folderIdentity == (try? FileIdentity(path: folder, directory: true))
            #else
            var info = stat()
            let intact = lstat(path, &info) == 0 && identity == Identity(info)
                && stat(folder, &info) == 0 && folderIdentity == Identity(info)
            #endif
            guard !intact else { return true }
            invalid = true
            DispatchQueue.main.async { [status] in status.lost() }
            return false
        }
    }

    #if !os(Windows)
    private static func lockError(_ fd: Int32) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = LibraryWriter.simulatedLockError { return code }
        #endif
        return flock(fd, LOCK_EX | LOCK_NB) == 0 ? nil : errno
    }

    #endif

    deinit {
        #if canImport(Darwin)
        for source in watchers { source.cancel() }
        #else
        watcher?.cancel()
        #endif
        #if os(Windows)
        if let handle {
            var overlap = OVERLAPPED()
            _ = UnlockFileEx(handle, 0, 1, 0, &overlap)
            CloseHandle(handle)
        }
        #else
        if descriptor >= 0 { close(descriptor) }
        #endif
    }
}

/// A mount point can still be a directory after the selected disk goes away.
/// Compare the actual folder, following junctions and links on both platforms.
struct ExportDirectory: Hashable, Sendable {
    struct Changed: Error {}
    #if os(Windows)
    private let identity: FileIdentity
    #else
    private let device: dev_t
    private let inode: ino_t
    #endif

    init(_ folder: URL) throws {
        #if os(Windows)
        identity = try FileIdentity(path: folder.path, directory: true)
        #else
        var info = stat()
        guard stat(folder.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (info.st_mode & S_IFMT) == S_IFDIR else { throw Changed() }
        device = info.st_dev
        inode = info.st_ino
        #endif
    }

    func check(_ folder: URL) throws {
        guard try Self(folder) == self else { throw Changed() }
    }
}

/// Even a destination selected a moment ago may already belong to another process.
struct ExportFile: Sendable {
    private static let ownerAttribute = "com.jiguang.negative-lab.export-job"
    private static let prefix = ".jnl-export-"
    #if JNL_STORE_DIAGNOSTICS
    @TaskLocal static var markerWriteError: Int32?
    @TaskLocal static var exclusiveRenameError: Int32?
    @TaskLocal static var hardLinkError: Int32?
    @TaskLocal static var beforeFallbackRename: (@Sendable (URL) throws -> Void)?
    #endif
    private let jobID: UUID
    private let directory: ExportDirectory
    let temporaryURL: URL
    private var claim: StagingClaim?

    // ImageIO may replace the staging inode. Track the job across that change
    // so a second worker cannot mistake an active export for a crashed one.
    private final class StagingClaim: Sendable {
        static let active = Mutex(Set<UUID>())
        let id: UUID

        init(_ id: UUID) throws {
            guard Self.active.withLock({ $0.insert(id).inserted }) else { throw POSIXError(.EEXIST) }
            self.id = id
        }

        deinit {
            _ = Self.active.withLock { $0.remove(id) }
        }
    }

    init(for job: ExportJob, attemptID: UUID = UUID(), directory expected: ExportDirectory? = nil) throws {
        let folder = job.destinationURL.deletingLastPathComponent()
        // Only callers that explicitly create their output folder (CLI) do
        // so. A queue job must never create a missing mount point here.
        directory = try ExportDirectory(folder)
        if let expected, expected != directory { throw ExportDirectory.Changed() }
        jobID = job.id
        // A new writer may recover this job while the old encoder is still running.
        let stem = "\(Self.prefix)\(job.id.uuidString)-"
        let image = "image.\(job.recipe.fileExtension)"
        temporaryURL = folder.appendingPathComponent("\(stem)\(attemptID.uuidString)-\(image)")
        claim = try StagingClaim(jobID)
        // Startup may have missed the pre-attempt layout on an offline volume.
        let legacy = folder.appendingPathComponent(stem + image).path
        if !job.recipe.isLinearDNG, Self.regularFileDate(legacy) != nil { Self.removeFile(legacy) }
        #if os(Windows)
        let handle = try WindowsFile.open(temporaryURL.path, access: UInt32(GENERIC_WRITE), disposition: UInt32(CREATE_NEW))
        CloseHandle(handle)
        #else
        let descriptor = open(temporaryURL.path, O_WRONLY | O_CREAT | O_EXCL, 0o666)
        guard descriptor >= 0 else { throw Self.error(errno) }
        close(descriptor)
        #endif
    }

    private static func removeFile(_ path: String) {
        #if os(Windows)
        _ = WindowsFile.withPath(path) { DeleteFileW($0) }
        #else
        unlink(path)
        #endif
    }

    private static func regularFileDate(_ path: String) -> Date? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular else { return nil }
        return attributes[.modificationDate] as? Date
    }

    func discardIfNeeded() {
        if claim != nil, (try? directory.check(temporaryURL.deletingLastPathComponent())) != nil {
            Self.removeFile(temporaryURL.path)
        }
    }

    /// False means the caller must reserve and persist another destination.
    /// With `replacing`, exactly that file gives way, in one step and only
    /// after the new one is complete on disk.
    mutating func commit(
        to destination: URL, replacing: OriginalIdentity? = nil, canPublish: () -> Bool = { true }
    ) throws -> Bool {
        try Self.checkPublication(canPublish)
        try directory.check(temporaryURL.deletingLastPathComponent())
        // Embedding XMP may replace the staging inode, so mark it afterwards.
        // A missing marker only costs crash recovery. Storage errors still
        // put the integrity of the image itself in doubt.
        #if os(Windows)
        if WindowsFile.hasNamedStreams(temporaryURL.path) {
            let path = temporaryURL.path + ":" + Self.ownerAttribute
            let stream = try WindowsFile.open(path, access: UInt32(GENERIC_WRITE), disposition: UInt32(CREATE_ALWAYS))
            defer { CloseHandle(stream) }
            let bytes = Array(jobID.uuidString.utf8)
            var count: DWORD = 0
            guard WriteFile(stream, bytes, DWORD(bytes.count), &count, nil), count == bytes.count else {
                throw WindowsFile.error()
            }
        }
        try Self.checkPublication(canPublish)
        if let replacing { return try replace(replacing, at: destination, canPublish: canPublish) }
        // Same-directory staging. Never allow a cross-volume copy or replacement.
        let result = WindowsFile.withPath(temporaryURL.path) { from in
            WindowsFile.withPath(destination.path) { to in
                MoveFileExW(from, to, 0) ? DWORD(0) : GetLastError()
            }
        }
        if result == ERROR_ALREADY_EXISTS || result == ERROR_FILE_EXISTS { return false }
        guard result == 0 else { throw WindowsFile.error(result) }
        #elseif canImport(Darwin)
        if let code = writeOwnerMarker(), [ENOSPC, EDQUOT, EIO, EROFS, ENXIO, ENODEV, ESTALE].contains(code) {
            throw Self.error(code)
        }
        try Self.checkPublication(canPublish)
        if let replacing { return try replace(replacing, at: destination, canPublish: canPublish) }
        if let code = renameExclusively(to: destination) {
            if code == EEXIST { return false }
            guard Self.unsupported(code) else { throw Self.error(code) }
            guard try publishWithoutExclusiveRename(to: destination, canPublish: canPublish) else { return false }
        }
        #else
        if let replacing { return try replace(replacing, at: destination, canPublish: canPublish) }
        // A hard link publishes the complete inode in a single exclusive step.
        guard link(temporaryURL.path, destination.path) == 0 else {
            if errno == EEXIST { return false }
            throw Self.error(errno)
        }
        unlink(temporaryURL.path)
        #endif
        claim = nil
        return true
    }

    /// Fails before rendering when the file could not be replaced afterwards.
    static func checkReplaceable(_ url: URL) throws {
        #if os(Windows)
        guard let flags = WindowsFile.attributes(url), flags & DWORD(FILE_ATTRIBUTE_READONLY) == 0,
              FileManager.default.isWritableFile(atPath: WindowsFile.accessPath(url))
        else { throw ExportReplaceError.readOnly }
        do {
            CloseHandle(try WindowsFile.open(url.path, access: UInt32(DELETE), noFollow: true))
        } catch let error as NSError {
            throw replaceError(DWORD(truncatingIfNeeded: error.code))
        }
        #else
        guard FileManager.default.isWritableFile(atPath: url.path) else { throw ExportReplaceError.readOnly }
        #endif
    }

    #if os(Windows)
    private static func replaceError(_ code: DWORD) -> Error {
        // Windows also answers "access denied" for a file that is mapped or
        // opened by a program that does not share it.
        let inUse = [ERROR_ACCESS_DENIED, ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION, ERROR_USER_MAPPED_FILE]
        return inUse.contains { DWORD($0) == code } ? ExportReplaceError.inUse : WindowsFile.error(code)
    }

    func flushEncodedImage() throws {
        try directory.check(temporaryURL.deletingLastPathComponent())
        let file = try WindowsFile.open(temporaryURL.path, access: UInt32(GENERIC_WRITE), noFollow: true)
        var size = LARGE_INTEGER()
        let measured = GetFileSizeEx(file, &size), flushed = FlushFileBuffers(file)
        let code = GetLastError()
        CloseHandle(file)
        guard measured, size.QuadPart > 0 else { throw ExportReplaceError.empty }
        guard flushed else { throw WindowsFile.error(code) }
    }

    private mutating func replace(_ old: OriginalIdentity, at destination: URL, canPublish: () -> Bool) throws -> Bool {
        try flushEncodedImage()
        try Self.checkPublication(canPublish)
        guard (try? OriginalIdentity(destination)) == old else { return false }
        let result = WindowsFile.withPath(temporaryURL.path) { from in
            WindowsFile.withPath(destination.path) { to in
                MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING) | DWORD(MOVEFILE_WRITE_THROUGH)) ? DWORD(0) : GetLastError()
            }
        }
        guard result == 0 else { throw Self.replaceError(result) }
        claim = nil
        return true
    }
    #else
    #if DEBUG
    /// Tests change the file between the last look and the swap.
    @TaskLocal static var beforeSwap: (@Sendable (URL) throws -> Void)?
    @TaskLocal static var swapError: Int32?
    #endif

    private static func replaceError(_ code: Int32) -> Error {
        switch code {
        case EPERM, EACCES: ExportReplaceError.readOnly
        case EBUSY, ETXTBSY: ExportReplaceError.inUse
        default: error(code)
        }
    }

    func flushEncodedImage() throws {
        try directory.check(temporaryURL.deletingLastPathComponent())
        let descriptor = open(temporaryURL.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else { throw Self.error(errno) }
        var info = stat()
        let measured = fstat(descriptor, &info), synced = fsync(descriptor), code = errno
        close(descriptor)
        guard measured == 0, info.st_size > 0 else { throw ExportReplaceError.empty }
        guard synced == 0 || [EINVAL, ENOTSUP].contains(code) else { throw Self.error(code) }
    }

    private mutating func replace(_ old: OriginalIdentity, at destination: URL, canPublish: () -> Bool) throws -> Bool {
        try flushEncodedImage()
        let new = try OriginalIdentity(temporaryURL)
        try Self.checkPublication(canPublish)
        guard (try? OriginalIdentity(destination)) == old else { return false }
        #if DEBUG
        try Self.beforeSwap?(destination)
        #endif
        #if canImport(Darwin)
        // Exchanging the two shows afterwards which file was taken out, so
        // one that slipped in at the last moment goes back instead of away.
        switch swap(with: destination) {
        case nil:
            if (try? OriginalIdentity(temporaryURL)) == old {
                // The new file is in place even if the old one has to wait.
                unlink(temporaryURL.path)
                claim = nil
                return true
            }
            if swap(with: destination) == nil, (try? OriginalIdentity(temporaryURL)) == new { return false }
            keepStranger(of: destination)
            claim = nil
            return true
        case ENOENT?: return false
        case let code? where Self.unsupported(code): break
        case let code?: throw Self.replaceError(code)
        }
        guard (try? OriginalIdentity(destination)) == old else { return false }
        #endif
        guard rename(temporaryURL.path, destination.path) == 0 else { throw Self.replaceError(errno) }
        claim = nil
        return true
    }

    #if canImport(Darwin)
    private func swap(with destination: URL) -> Int32? {
        #if DEBUG
        if let code = Self.swapError { return code }
        #endif
        return renamex_np(temporaryURL.path, destination.path, UInt32(RENAME_SWAP)) == 0 ? nil : errno
    }

    /// The staging name now holds a file that is not ours. It gets a name
    /// that can be seen, next to where it was.
    private func keepStranger(of destination: URL) {
        let stem = destination.deletingPathExtension().lastPathComponent, folder = destination.deletingLastPathComponent()
        for number in 2...10_000 {
            let url = folder.appendingPathComponent("\(stem)-\(number)").appendingPathExtension(destination.pathExtension)
            if renamex_np(temporaryURL.path, url.path, UInt32(RENAME_EXCL)) == 0 || errno != EEXIST { return }
        }
    }
    #endif
    #endif

    // File-system notifications can be queued behind this synchronous commit.
    private static func checkPublication(_ canPublish: () -> Bool) throws {
        try Task.checkCancellation()
        guard canPublish() else { throw CancellationError() }
    }

    #if canImport(Darwin)
    private func writeOwnerMarker() -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.markerWriteError { return code }
        #endif
        // FAT emulates xattrs with AppleDouble files visible on other systems.
        var volume = statfs()
        if statfs(temporaryURL.path, &volume) == 0 {
            let type = withUnsafeBytes(of: volume.f_fstypename) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
            if type == "exfat" || type == "msdos" { return nil }
        }
        let owner = jobID.uuidString
        return owner.withCString {
            setxattr(temporaryURL.path, Self.ownerAttribute, $0, owner.utf8.count, 0, XATTR_NOFOLLOW) == 0 ? nil : errno
        }
    }

    private func renameExclusively(to destination: URL) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.exclusiveRenameError { return code }
        #endif
        return renamex_np(temporaryURL.path, destination.path, UInt32(RENAME_EXCL)) == 0 ? nil : errno
    }

    private func linkError(to destination: URL) -> Int32? {
        #if JNL_STORE_DIAGNOSTICS
        if let code = Self.hardLinkError { return code }
        #endif
        return link(temporaryURL.path, destination.path) == 0 ? nil : errno
    }

    private func publishWithoutExclusiveRename(to destination: URL, canPublish: () -> Bool) throws -> Bool {
        try Self.checkPublication(canPublish)
        guard let code = linkError(to: destination) else {
            // The destination is complete even if orphan cleanup has to wait.
            unlink(temporaryURL.path)
            return true
        }
        if code == EEXIST { return false }
        guard Self.unsupported(code) || code == EPERM || code == EACCES else { throw Self.error(code) }

        // Reserve the name against exclusive creators without copying the image
        // over the network again. A non-exclusive writer can still overwrite
        // the placeholder or replace it between the identity check and rename.
        try Self.checkPublication(canPublish)
        let path = destination.path
        let descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else {
            if errno == EEXIST { return false }
            throw Self.error(errno)
        }
        var published = false
        defer {
            if !published, (try? Self.matches(descriptor, at: path)) == true { unlink(path) }
            close(descriptor)
        }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        try handle.write(contentsOf: Self.placeholder(for: jobID))
        guard fsync(descriptor) == 0 else { throw Self.error(errno) }
        #if JNL_STORE_DIAGNOSTICS
        try Self.beforeFallbackRename?(destination)
        #endif
        try Self.checkPublication(canPublish)
        guard try Self.matches(descriptor, at: path) else { return false }
        guard rename(temporaryURL.path, path) == 0 else {
            if errno == EEXIST { return false }
            throw Self.error(errno)
        }
        published = true
        return true
    }

    private static func unsupported(_ code: Int32) -> Bool {
        [ENOTSUP, EOPNOTSUPP, ENOSYS, EINVAL].contains(code)
    }

    #endif

    #if !os(Windows)
    private static func matches(_ descriptor: Int32, at path: String) throws -> Bool {
        var held = stat(), current = stat()
        guard fstat(descriptor, &held) == 0 else { throw error(errno) }
        guard lstat(path, &current) == 0 else {
            if errno == ENOENT { return false }
            throw error(errno)
        }
        return held.st_dev == current.st_dev && held.st_ino == current.st_ino
    }

    #endif

    private static func placeholder(for jobID: UUID) -> Data {
        Data("JNL export placeholder \(jobID.uuidString)\n".utf8)
    }

    private static func removeInterruptedPlaceholder(for job: ExportJob) {
        let path = job.destinationURL.path
        let marker = placeholder(for: job.id)
        #if os(Windows)
        // A library can travel from a Mac using a volume without exclusive
        // rename. Refuse reparse points and deny writers until the exact
        // marker has been read and marked for deletion on the same handle.
        guard let file = try? WindowsFile.open(
            path, access: UInt32(GENERIC_READ) | UInt32(DELETE), noFollow: true, exclusive: true
        ) else { return }
        defer { CloseHandle(file) }
        var bytes = [UInt8](repeating: 0, count: marker.count + 1)
        var count: DWORD = 0
        guard (try? FileIdentity(file, rejectReparsePoint: true)) != nil,
              ReadFile(file, &bytes, DWORD(marker.count + 1), &count, nil),
              count == marker.count, bytes.prefix(marker.count).elementsEqual(marker) else { return }
        var disposition = FILE_DISPOSITION_INFO(DeleteFileA: 1)
        _ = SetFileInformationByHandle(file, FileDispositionInfo, &disposition, DWORD(MemoryLayout<FILE_DISPOSITION_INFO>.size))
        #else
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size == marker.count else { return }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        // Read one extra byte so a file with only a matching prefix survives.
        var bytes = [UInt8](repeating: 0, count: marker.count + 1)
        guard read(descriptor, &bytes, marker.count + 1) == marker.count,
              bytes.prefix(marker.count).elementsEqual(marker),
              (try? matches(descriptor, at: path)) == true else { return }
        unlink(path)
        #endif
    }

    #if !os(Windows)
    private static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    #endif

    static func wasCommitted(_ job: ExportJob) -> Bool {
        owner(of: job.destinationURL) == job.id.uuidString
    }

    /// Whether JNL wrote this file, in any session.
    static func isExport(_ url: URL) -> Bool {
        owner(of: url).flatMap(UUID.init(uuidString:)) != nil
    }

    private static func owner(of url: URL) -> String? {
        var bytes = [UInt8](repeating: 0, count: 36)
        #if os(Windows)
        guard let stream = try? WindowsFile.open(url.path + ":" + ownerAttribute) else { return nil }
        defer { CloseHandle(stream) }
        var count: DWORD = 0
        let capacity = DWORD(bytes.count)
        guard GetFileSize(stream, nil) == capacity, ReadFile(stream, &bytes, capacity, &count, nil), count == capacity else { return nil }
        return String(decoding: bytes, as: UTF8.self)
        #elseif canImport(Darwin)
        guard getxattr(url.path, ownerAttribute, &bytes, bytes.count, 0, XATTR_NOFOLLOW) == bytes.count else { return nil }
        return String(decoding: bytes, as: UTF8.self)
        #else
        return nil
        #endif
    }

    /// A different queue may still be rendering into this shared folder.
    static func removeStaleFiles(for jobs: [ExportJob], now: Date = .now) {
        let active = StagingClaim.active.withLock { $0 }
        let known = Set(jobs.map(\.id))
        let cutoff = now.addingTimeInterval(-24 * 3600)
        let folders = Dictionary(grouping: jobs) { $0.destinationURL.deletingLastPathComponent() }
        for (folder, jobs) in folders {
            let destinations = Set(jobs.map(\.filename))
            let interrupted = jobs.filter { $0.status == .running && !active.contains($0.id) }
            for job in interrupted { removeInterruptedPlaceholder(for: job) }
            let legacyTargets = Set(interrupted.map(\.filename))
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { continue }
            for name in names where name.hasPrefix(".jnl-") && !destinations.contains(name) {
                // The outer XMP UUID is random. Older queues embedded XMP
                // directly into the destination, before staging was added.
                let target = parts(of: name, after: ".jnl-metadata-")?.suffix
                let owner = parts(of: target ?? name, after: prefix)
                // DNG can itself be a camera original. No legacy DNG staging
                // or XMP pass exists. Recognize only our precise attempt name.
                if !isStagedOutput(target ?? name) {
                    guard target == nil, let owner,
                          parts(of: owner.suffix, after: "")?.suffix == "image.dng",
                          jobs.contains(where: { $0.id == owner.id && $0.recipe.isLinearDNG }) else { continue }
                }
                let path = folder.appendingPathComponent(name).path
                guard let modified = regularFileDate(path) else { continue }
                if let owner {
                    // Only a legacy name belongs to the job alone. Another
                    // process may still be writing its own attempt or XMP.
                    let legacy = parts(of: owner.suffix, after: "") == nil
                    guard !active.contains(owner.id),
                          (legacy && known.contains(owner.id)) || modified < cutoff else { continue }
                } else {
                    guard let target, legacyTargets.contains(target) else { continue }
                }
                removeFile(path)
            }
        }
    }

    private static func isStagedOutput(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return ExportFileFormat.allCases.contains { lowered.hasSuffix("." + $0.fileExtension) }
    }

    private static func parts(of name: String, after prefix: String) -> (id: UUID, suffix: String)? {
        guard name.hasPrefix(prefix) else { return nil }
        let tail = name.dropFirst(prefix.count)
        guard let id = UUID(uuidString: String(tail.prefix(36))),
              tail.dropFirst(36).first == "-", !tail.dropFirst(37).isEmpty else { return nil }
        return (id, String(tail.dropFirst(37)))
    }
}

/// Rename a regular file within its folder. A late collision must never
/// replace somebody else's original, even on the rollback path.
struct OriginalIdentity: Codable, Hashable {
    #if os(Windows)
    private let file: FileIdentity
    #else
    private let device: dev_t
    private let inode: ino_t
    #endif

    static func isRegularFile(_ url: URL) -> Bool {
        #if os(Windows)
        guard let flags = WindowsFile.attributes(url) else { return false }
        return flags & DWORD(FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DEVICE) == 0
        #else
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        #endif
    }

    init(_ url: URL) throws {
        #if os(Windows)
        file = try FileIdentity(path: url.path, directory: false)
        guard Self.isRegularFile(url) else {
            throw CocoaError(.fileReadNoPermission)
        }
        #else
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
            throw CocoaError(.fileReadNoPermission)
        }
        device = info.st_dev
        inode = info.st_ino
        #endif
    }

    /// If the directory became read-only, an existing request may still
    /// permit an in-place cancellation. Check the open file, never follow a
    /// link and never mark an inode with other names.
    func retireRequest(at url: URL) throws {
        #if os(Windows)
        let handle = try WindowsFile.open(url.path, access: DWORD(GENERIC_WRITE) | DWORD(FILE_READ_ATTRIBUTES),
                                          noFollow: true, exclusive: true)
        defer { CloseHandle(handle) }
        var info = BY_HANDLE_FILE_INFORMATION()
        guard try FileIdentity(handle, rejectReparsePoint: true) == file,
              GetFileInformationByHandle(handle, &info), info.nNumberOfLinks == 1 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        var byte: UInt8 = 0, written: DWORD = 0
        guard WriteFile(handle, &byte, 1, &written, nil), written == 1, FlushFileBuffers(handle) else {
            throw WindowsFile.error()
        }
        #else
        let fd = open(url.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        var info = stat()
        var byte: UInt8 = 0
        guard fstat(fd, &info) == 0, info.st_dev == device, info.st_ino == inode, info.st_nlink == 1,
              write(fd, &byte, 1) == 1, fsync(fd) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        #endif
    }

    func move(_ from: URL, to: URL) throws {
        guard from.deletingLastPathComponent().path == to.deletingLastPathComponent().path,
              try Self(from) == self else { throw CocoaError(.fileReadNoPermission) }
        #if os(Windows)
        let code = WindowsFile.withPath(from.path) { source in
            WindowsFile.withPath(to.path) { target in
                MoveFileExW(source, target, 0) ? DWORD(0) : GetLastError()
            }
        }
        if code != 0 { throw WindowsFile.error(code) }
        #elseif canImport(Darwin)
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        #else
        try FileManager.default.moveItem(at: from, to: to)
        #endif
    }
}

/// Both paths must be siblings. Never fall back to a copy over the live file.
enum VerifiedStorage {
    /// Unlike FileManager.removeItem, this can never descend into a directory
    /// substituted for a file between validation and cleanup.
    static func removeFile(_ url: URL) throws {
        #if os(Windows)
        guard WindowsFile.withPath(url.path, { DeleteFileW($0) }) else { throw WindowsFile.error() }
        #else
        guard unlink(url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #endif
    }
    static func cardVolume(_ folder: URL) -> URL? {
        #if os(Windows)
        var buffer = [WCHAR](repeating: 0, count: 32_768)
        guard WindowsFile.withPath(folder.path, { GetVolumePathNameW($0, &buffer, 32_768) }) else { return nil }
        let removable = GetDriveTypeW(buffer) == DWORD(DRIVE_REMOVABLE)
        let root = URL(fileURLWithPath: String(decoding: buffer.prefix { $0 != 0 }, as: UTF16.self), isDirectory: true)
        #elseif canImport(Darwin)
        guard let info = try? folder.resourceValues(forKeys: [.volumeURLKey, .volumeIsRemovableKey]),
              let root = info.volume else { return nil }
        let removable = info.volumeIsRemovable == true
        #else
        return nil
        #endif
        #if os(Windows) || canImport(Darwin)
        let dcim = root.appendingPathComponent("DCIM", isDirectory: true)
        let kind = try? FileManager.default.attributesOfItem(atPath: dcim.path)[.type] as? FileAttributeType
        return removable || kind == .typeDirectory ? root : nil
        #endif
    }

    static func volume(_ folder: URL) throws -> UInt64 {
        #if os(Windows)
        return UInt64(try FileIdentity(path: folder.path, directory: true).volume)
        #else
        var info = stat()
        guard stat(folder.path, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return UInt64(truncatingIfNeeded: info.st_dev)
        #endif
    }

    static func publish(_ stage: URL, to url: URL, replace: Bool) throws {
        guard stage.deletingLastPathComponent().standardizedFileURL == url.deletingLastPathComponent().standardizedFileURL
        else { throw CocoaError(.fileWriteInvalidFileName) }
        #if os(Windows)
        let flags = DWORD(MOVEFILE_WRITE_THROUGH) | (replace ? DWORD(MOVEFILE_REPLACE_EXISTING) : 0)
        let result = WindowsFile.withPath(stage.path) { from in
            WindowsFile.withPath(url.path) { to in
                MoveFileExW(from, to, flags) ? DWORD(0) : GetLastError()
            }
        }
        guard result == 0 else { throw WindowsFile.error(result) }
        #else
        if replace {
            guard rename(stage.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            #if canImport(Darwin)
            guard renamex_np(stage.path, url.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            #else
            try FileManager.default.moveItem(at: stage, to: url)
            #endif
        }
        #endif
    }

    /// A failed write, flush, readback or lock check leaves the previous file in place.
    static func write(_ data: Data, to url: URL, replace: Bool = true,
                      beforeVerify: (URL) throws -> Void = { _ in }, allowed: () -> Bool = { true }) throws {
        let stage = url.deletingLastPathComponent().appendingPathComponent(".jnl-\(UUID().uuidString).part")
        defer { try? FileManager.default.removeItem(at: stage) }
        try data.write(to: stage, options: .withoutOverwriting)
        let file = try FileHandle(forWritingTo: stage)
        do { try file.synchronize(); try file.close() } catch { try? file.close(); throw error }
        try beforeVerify(stage)
        guard try Data(contentsOf: stage) == data else { throw CocoaError(.fileReadCorruptFile) }
        guard allowed() else { throw CocoaError(.fileWriteNoPermission) }
        try publish(stage, to: url, replace: replace)
    }
}

/// A check only visits local, directly named files. Check each ancestor
/// before asking about its children. A missing *parent* is not evidence
/// that any particular negative went missing.
enum CheckPath {
    enum Kind { case file, directory, missing, unavailable }

    static func kind(_ url: URL) -> Kind {
        #if os(Windows)
        let path = url.path.replacingOccurrences(of: "\\", with: "/")
        #else
        let path = url.path
        #endif
        guard url.isFileURL, url.baseURL == nil, (url.host ?? "").isEmpty,
              !path.hasPrefix("//"), !path.utf8.contains(0), !path.contains("\\"),
              !path.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) else { return .unavailable }
        var parts = path.split(separator: "/").map(String.init)
        #if os(Windows)
        guard let drive = parts.first, drive.count == 2, drive.last == ":",
              let letter = drive.first, letter.isASCII, letter.isLetter else { return .unavailable }
        let type = (drive + "\\").withCString(encodedAs: UTF16.self) { GetDriveTypeW($0) }
        guard type == DRIVE_FIXED || type == DRIVE_REMOVABLE || type == DRIVE_RAMDISK else { return .unavailable }
        var current = parts.removeFirst()
        #else
        guard path.hasPrefix("/"), parts.first != "net", parts.first != "Network" else { return .unavailable }
        var current = ""
        #if canImport(Darwin)
        // The system's own spellings for temporary and user cache roots.
        if parts.first == "tmp" || parts.first == "var" { current = "/private" }
        #endif
        #endif
        for (i, name) in parts.enumerated() {
            current += "/" + name
            let last = i == parts.count - 1
            #if os(Windows)
            guard !name.contains(":") else { return .unavailable }
            let (flags, code) = WindowsFile.withPath(current) { (GetFileAttributesW($0), GetLastError()) }
            guard flags != INVALID_FILE_ATTRIBUTES else {
                return last && code == ERROR_FILE_NOT_FOUND ? .missing : .unavailable
            }
            guard flags & DWORD(FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_OFFLINE | FILE_ATTRIBUTE_DEVICE) == 0
            else { return .unavailable }
            let directory = flags & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0
            #else
            var info = stat()
            guard lstat(current, &info) == 0 else { return last && errno == ENOENT ? .missing : .unavailable }
            let directory = info.st_mode & S_IFMT == S_IFDIR
            guard directory || info.st_mode & S_IFMT == S_IFREG else { return .unavailable }
            #if canImport(Darwin)
            var volume = statfs()
            guard statfs(current, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  info.st_flags & UInt32(SF_DATALESS) == 0 else { return .unavailable }
            if !directory {
                let file = URL(fileURLWithPath: current, isDirectory: false)
                guard (try? file.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile) == false else { return .unavailable }
            }
            #endif
            #endif
            if last { return directory ? .directory : .file }
            if !directory { return .unavailable }
        }
        return .unavailable
    }

    /// Check readability even in quick mode. In full mode hash every byte
    /// through a bounded buffer, including the final short read.
    static func read(_ url: URL, full: Bool, size: Int64) throws -> String? {
        var sha = SHA256Digest(), total: Int64 = 0
        let count = full ? 256 * 1024 : 1
        #if os(Windows)
        let file = try WindowsFile.open(url.path, noFollow: true)
        defer { CloseHandle(file) }
        _ = try FileIdentity(file, rejectReparsePoint: true)
        var buffer = [UInt8](repeating: 0, count: count)
        #else
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        #endif
        repeat {
            try Task.checkCancellation()
            #if os(Windows)
            var length: DWORD = 0
            guard ReadFile(file, &buffer, DWORD(count), &length, nil) else { throw WindowsFile.error() }
            let chunk = Data(buffer.prefix(Int(length)))
            #else
            let chunk = try file.read(upToCount: count) ?? Data()
            #endif
            if chunk.isEmpty { break }
            total += Int64(chunk.count)
            guard total <= size else { throw CocoaError(.fileReadCorruptFile) }
            if full { sha.update(chunk) }
        } while full
        guard total > 0, !full || total == size else { throw CocoaError(.fileReadCorruptFile) }
        return full ? sha.hex() : nil
    }
}
