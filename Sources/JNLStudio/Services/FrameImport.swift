import Foundation
import JNLCore

package struct FrameChange: Codable, Equatable, Sendable {
    package let field: FrameRecordField
    package let before: String
    package let after: String
}

package struct FrameMatch: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let number: String
    package let filename: String
    package let wallTime: String?
    package let sourceTime: String?
    package let changes: [FrameChange]
    package let selected: Bool
    package let enabled: Bool
}

package struct FrameImportPreview: Codable, Equatable, Sendable {
    /// Apply only the exact set of changes the UI last displayed.
    package let id: UUID
    package let filename: String
    package let offset: Int?
    package let offsetLimit: Int
    package let overwrite: Bool
    package var matches: [FrameMatch] = []
    package var changed = 0
    package var filled = 0
    package var replaced = 0
    package var invalid = 0
    package var missing = 0
    package var ambiguous = 0
    package var unmatched = 0
    package var locked = 0
    package var excluded = 0
    package var unchanged = 0
}

/// Keep the file and original values out of the command payload. The client
/// chooses rows and options, never the contents to write.
struct FrameImport: Sendable {
    struct Frame: Equatable, Sendable {
        let id: UUID
        let family: UUID
        let filename: String
        let url: URL
        let locked: Bool
        let record: FrameRecord
        let selected: Bool
    }

    struct File: Sendable {
        let url: URL
        let revision: SourceFileRevision
        let data: Data

        static func isLocal(_ url: URL) -> Bool {
            guard url.isFileURL, (url.host ?? "").isEmpty,
                  !url.path.replacingOccurrences(of: "\\", with: "/").hasPrefix("//") else { return false }
            #if os(Windows)
            return WindowsFile.isLocalDrive(url)
            #else
            return (try? url.resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) == true
            #endif
        }

        init(_ url: URL) throws {
            guard Self.isLocal(url), OriginalIdentity.isRegularFile(url),
                  let revision = SourceFileRevision(url) else { throw GPXTrack.Failure.invalid }
            guard revision.size <= FrameLog.maximumBytes else { throw GPXTrack.Failure.limit }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = Data()
            while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                guard data.count + chunk.count <= FrameLog.maximumBytes else { throw GPXTrack.Failure.limit }
                data.append(chunk)
            }
            guard data.count == revision.size, SourceFileRevision(url) == revision else { throw GPXTrack.Failure.invalid }
            self.url = url
            self.revision = revision
            self.data = data
        }

        var isCurrent: Bool {
            guard let latest = try? File(url) else { return false }
            return revision == latest.revision && data == latest.data
        }
    }

    let file: File
    let frames: [Frame]
    let track: GPXTrack?
    let table: FrameLog?
    var offset = 0
    var overwrite = false
    var leftOut = Set<UUID>()
    private(set) var records = [UUID: FrameRecord]()

    init(file: File, frames: [Frame], track: GPXTrack? = nil, table: FrameLog? = nil) {
        self.file = file
        self.frames = frames
        self.track = track
        self.table = table
    }

    mutating func preview() -> FrameImportPreview {
        var result = FrameImportPreview(id: UUID(), filename: file.url.lastPathComponent,
                                        offset: track == nil ? nil : offset, offsetLimit: GPXTrack.offsets.upperBound, overwrite: overwrite)
        records.removeAll()
        var seen = Set<UUID>()
        let unique = frames.filter { seen.insert($0.family).inserted }
        let families = Dictionary(grouping: frames, by: \.family)
        let times = Dictionary(grouping: unique.compactMap(\.record.exposedAt), by: { $0 })
        let numbers = unique.enumerated().map { $0.element.record.number ?? String($0.offset + 1) }
        var rows = [Int: FrameRecord]()
        if let table {
            result.invalid = table.unreadable
            let indices = Dictionary(grouping: numbers.indices, by: { numbers[$0] })
            var duplicates = Set<Int>()
            for (position, row) in zip(table.positions, table.records) {
                let index: Int
                if let number = row.number {
                    guard let targets = indices[number] else { result.unmatched += 1; continue }
                    guard targets.count == 1 else { result.ambiguous += 1; continue }
                    index = targets[0]
                } else {
                    guard unique.indices.contains(position) else { result.unmatched += 1; continue }
                    index = position
                }
                if rows[index] != nil { duplicates.insert(index) }
                rows[index] = row
            }
            for index in duplicates { rows[index] = nil }
            result.ambiguous += duplicates.count
        }
        if let track { result.invalid = track.skipped }
        for (index, frame) in unique.enumerated() {
            guard track != nil || rows[index] != nil, let members = families[frame.family] else { continue }
            guard members.contains(where: \.selected) else { result.excluded += 1; continue }
            guard !members.contains(where: \.locked) else { result.locked += 1; continue }
            guard members.allSatisfy({ $0.record == frame.record }) else { result.ambiguous += 1; continue }
            var incoming = rows[index] ?? FrameRecord()
            var sourceTime: String?
            if let track {
                guard let time = frame.record.exposedAt, time.utf8.count == 16 else { result.missing += 1; continue }
                guard times[time]?.count == 1, !track.isAmbiguous(time, offset: offset) else { result.ambiguous += 1; continue }
                guard let point = track.match(time, offset: offset) else { result.unmatched += 1; continue }
                sourceTime = point.time
                incoming.trackPlace = point.place
            }
            var next = frame.record
            let included = !leftOut.contains(frame.id)
            var changes = [FrameChange](), enabled = false
            for field in FrameRecordField.allCases {
                let before = frame.record.text(field), after = incoming.text(field)
                guard !after.isEmpty, before != after else { continue }
                changes.append(FrameChange(field: field, before: before, after: after))
                guard before.isEmpty || overwrite else { continue }
                enabled = true
                guard included else { continue }
                next.copy(field, from: incoming)
                if before.isEmpty { result.filled += 1 } else { result.replaced += 1 }
            }
            guard !changes.isEmpty else { result.unchanged += 1; continue }
            if !included { result.excluded += 1 }
            if next != frame.record { records[frame.family] = next }
            result.matches.append(FrameMatch(id: frame.id, number: numbers[index], filename: frame.filename,
                                             wallTime: frame.record.exposedAt, sourceTime: sourceTime, changes: changes,
                                             selected: included && enabled, enabled: enabled))
        }
        result.changed = records.count
        return result
    }
}
