import Foundation

/// All access to the generation and result is confined to the serial queue.
/// The main actor orders submissions but never has to run a completion to unblock a flush.
final class LibraryWriter: @unchecked Sendable {
    struct Snapshot: Sendable {
        let generation: UInt64
        let rolls: [FilmRoll]
        let allowsBackup: Bool
    }

    private let queue = DispatchQueue(label: "com.jiguang.negative-lab.library-writer", qos: .utility)
    private let url: URL
    let backupURL: URL
    private var writtenGeneration: UInt64 = 0
    private var lastResult: Result<Void, Error> = .success(())

    init(url: URL) {
        self.url = url
        backupURL = url.deletingLastPathComponent().appendingPathComponent("library.backup.json")
    }

    @MainActor
    func submit(
        _ snapshot: Snapshot,
        completion: (@MainActor @Sendable (Result<Void, Error>) -> Void)? = nil
    ) {
        queue.async { [self] in
            let result = Result { try commit(snapshot) }
            lastResult = result
            if let completion {
                Task { @MainActor in completion(result) }
            }
        }
    }

    @MainActor
    func writeAndWait(_ snapshot: Snapshot) -> Result<Void, Error> {
        // Dispatch sync can execute on the caller. Only read the result there.
        submit(snapshot)
        return queue.sync { lastResult }
    }

    @MainActor
    func waitForPendingWrites() {
        queue.sync {}
    }

    private func commit(_ snapshot: Snapshot) throws {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard snapshot.generation > writtenGeneration else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(snapshot.rolls)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        writtenGeneration = snapshot.generation
        // After a load failure the backup may be the only good copy left.
        if snapshot.allowsBackup { backUpIfNeeded(data) }
    }

    /// Preserve the bytes as read, before any migration can be saved.
    func backUpOriginal(_ data: Data) {
        queue.async { [self] in backUpIfNeeded(data) }
    }

    private func backUpIfNeeded(_ data: Data) {
        let attributes = try? FileManager.default.attributesOfItem(atPath: backupURL.path)
        if let modified = attributes?[.modificationDate] as? Date,
           Date.now.timeIntervalSince(modified) < 24 * 60 * 60 {
            return
        }
        try? data.write(to: backupURL, options: .atomic)
    }
}
