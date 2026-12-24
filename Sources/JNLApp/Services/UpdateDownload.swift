import Foundation
import JNLStudio

/// Fetches a package into a `.part` file. A broken connection or a quit
/// leaves the file behind, and the next attempt asks only for the rest.
///
/// The folder must outlive the staging folder, which every launch clears.
/// Nothing here is trusted: the controller checks length and signature.
struct UpdateDownload: Sendable {
    let folder: URL
    let session: URLSession

    /// One attempt. Returns a finished file, which then belongs to the caller.
    func fetch(_ url: URL, length: Int64, timeout: TimeInterval,
               progress: @Sendable (Int64) -> Void) async throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(url.lastPathComponent + ".part")
        // Only the newest package is worth finishing.
        for file in try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        where file.lastPathComponent != part.lastPathComponent {
            try? files.removeItem(at: file)
        }
        if !files.fileExists(atPath: part.path) { try Data().write(to: part) }
        let handle = try FileHandle(forUpdating: part)
        defer { try? handle.close() }
        var received = Int64(try handle.seekToEnd())
        func startOver() throws {
            try handle.truncate(atOffset: 0)
            received = 0
        }
        if received > length { try startOver() }

        if received < length {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
            // Offsets are those of the file itself.
            request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
            if received > 0 { request.setValue("bytes=\(received)-", forHTTPHeaderField: "Range") }
            let (bytes, response) = try await session.bytes(for: request)
            let http = response as? HTTPURLResponse
            switch http?.statusCode {
            case 200:
                try startOver()
            case 206 where http?.value(forHTTPHeaderField: "Content-Range")?.hasPrefix("bytes \(received)-") == true:
                break
            case let status:
                bytes.task.cancel()
                // The server's file does not go with what is on hand.
                if status == 206 || status == 416 { try startOver() }
                throw URLError(.badServerResponse)
            }
            progress(received)

            var buffer = Data()
            func flush() throws {
                guard received + Int64(buffer.count) <= length else {
                    bytes.task.cancel()
                    try startOver()
                    throw StudioUpdateError.invalidArchive
                }
                try handle.write(contentsOf: buffer)
                received += Int64(buffer.count)
                buffer.removeAll(keepingCapacity: true)
                progress(received)
            }
            do {
                for try await byte in bytes {
                    buffer.append(byte)
                    if buffer.count == 16_384 { try flush() }
                }
            } catch let error as URLError {
                try flush()
                throw error
            }
            try flush()
            guard received == length else { throw URLError(.networkConnectionLost) }
        }
        let complete = folder.appendingPathComponent(UUID().uuidString)
        try files.moveItem(at: part, to: complete)
        return complete
    }
}
