#if os(Windows)
import CJNLWindowsUpdate
import Foundation
import JNLStudio

struct WindowsServiceError: LocalizedError {
    let code: UInt32
    var errorDescription: String? { "Windows error \(code)" }

    static func check(_ code: UInt32) throws {
        if code != 0 { throw Self(code: code) }
    }
}

package struct WindowsUpdateTransport: Sendable {
    package typealias Progress = @Sendable (_ received: Int64, _ expected: Int64) -> Void
    let cache: URL
    let progress: Progress

    package init(cache: URL, progress: @escaping Progress) {
        self.cache = cache
        self.progress = progress
    }

    private func get(
        _ url: URL, timeout: TimeInterval, offset: Int64, total: Int64,
        started: (Int) throws -> Void, consume: (Data) throws -> Void
    ) throws {
        guard url.user == nil, url.password == nil, url.fragment == nil, url.query == nil,
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost", "::1"].contains(url.host))
        else { throw StudioUpdateError.invalidManifest }
        var connection: OpaquePointer?
        defer { jnl_http_close(connection) }
        var status: UInt32 = 0
        try WindowsServiceError.check(url.absoluteString.withCString(encodedAs: UTF16.self) {
            jnl_http_open($0, Int32(min(120, max(1, timeout))*1000), UInt32(offset), UInt32(total), &connection, &status)
        })
        guard status == 200 || (offset != 0 && status == 206) else { throw URLError(.badServerResponse) }
        try started(Int(status))
        var buffer = Data(count: 65536)
        var received = status == 206 ? offset : 0
        while true {
            try Task.checkCancellation()
            var n: UInt32 = 0
            try WindowsServiceError.check(buffer.withUnsafeMutableBytes {
                jnl_http_read(connection, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count), &n)
            })
            guard n != 0 else { break }
            received += Int64(n)
            guard received <= total else { throw StudioUpdateError.invalidArchive }
            try consume(buffer.prefix(Int(n)))
        }
    }

    func feed(at url: URL, timeout: TimeInterval) async throws -> WindowsFeed {
        try await Task.detached(priority: .utility) {
            var data = Data()
            try get(url, timeout: timeout, offset: 0, total: 1 << 20, started: { _ in }) { data.append($0) }
            do { return try WindowsFeed(data: data, url: url) }
            catch { throw StudioUpdateError.invalidManifest }
        }.value
    }

    func download(_ feed: WindowsFeed, timeout: TimeInterval) async throws -> URL {
        let worker = Task.detached(priority: .utility) { try transfer(feed, timeout: timeout) }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }

    // This cache is deliberately a sibling of the ephemeral staging folder.
    // Reopening the app can resume a partial response after controller.start().
    private func transfer(_ feed: WindowsFeed, timeout: TimeInterval) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let file = cache.appendingPathComponent(feed.manifest.archive + ".part")
        if !fm.fileExists(atPath: file.path) { try Data().write(to: file, options: .withoutOverwriting) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let total = feed.manifest.length
        var received = Int64(try handle.seekToEnd())
        if received > total { try handle.truncate(atOffset: 0); received = 0 }
        for attempt in 0..<3 where received < total {
            try Task.checkCancellation()
            do {
                try get(feed.installer, timeout: timeout, offset: received, total: total) { status in
                    if status == 200 {
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                        received = 0
                    }
                    progress(received, total)
                } consume: { bytes in
                    try handle.write(contentsOf: bytes)
                    received += Int64(bytes.count)
                    progress(received, total)
                }
            } catch let error as WindowsServiceError where attempt < 2 {
                if error.code == 13 { throw error } // malformed Content-Range
                continue
            }
        }
        guard received == total else { throw URLError(.networkConnectionLost) }
        try handle.close()
        do {
            try Self.checkDigest(Data(contentsOf: file, options: .mappedIfSafe), feed.manifest)
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
        let complete = cache.appendingPathComponent(UUID().uuidString)
        try fm.moveItem(at: file, to: complete)
        return complete
    }

    static func checkDigest(_ data: Data, _ manifest: UpdateManifest) throws {
        guard data.count == manifest.length, data.count <= 536_870_912 else { throw StudioUpdateError.invalidArchive }
        var digest = [UInt8](repeating: 0, count: 32)
        let ok = data.withUnsafeBytes {
            jnl_sha256($0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count), &digest)
        }
        guard ok != 0, digest.map({ String(format: "%02x", $0) }).joined() + ".zip" == manifest.archive else {
            throw StudioUpdateError.invalidArchive
        }
    }
}
#endif
