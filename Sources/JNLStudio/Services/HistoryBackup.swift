import Foundation

/// Only prune our own dated files, and only after publishing a readable
/// replacement. The three newest copies are exempt from the space limit.
struct BackupGeneration: Sendable {
    let url: URL
    let date: Date
    let bytes: Int

    static func expired(_ items: [Self], now: Date, monthly: Bool = false,
                        budget: Int = 500 * 1024 * 1024, calendar: Calendar = .current) -> [URL] {
        let today = calendar.startOfDay(for: now)
        var seen = Set<Date>(), used = 0, expired: [URL] = []
        for (index, item) in items.sorted(by: { $0.date > $1.date }).enumerated() {
            let age = calendar.dateComponents([.day], from: calendar.startOfDay(for: item.date), to: today).day ?? 0
            let unit: Calendar.Component = age < 7 ? .day : monthly ? .month : .weekOfYear
            let bucket = calendar.dateInterval(of: unit, for: item.date)?.start ?? item.date
            let recent = monthly ? item.date >= (calendar.date(byAdding: .year, value: -1, to: now) ?? now) : age < 63
            let unique = seen.insert(bucket).inserted
            if index < 3 || (recent && unique && item.bytes <= budget - used) {
                used += item.bytes
            } else { expired.append(item.url) }
        }
        return expired
    }
}

struct HistoryBackup: Sendable {
    struct Contents: Codable, Sendable {
        let rolls: [FilmRoll]
        let looks: [String: String]
    }

    let folder: URL
    init(library: URL) {
        let name = library.lastPathComponent == "library.json" ? "Backups" : library.lastPathComponent + ".Backups"
        folder = library.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
    }

    func entries() -> [BackupGeneration] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { url -> BackupGeneration? in
            let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
            guard url.pathExtension == "json", parts.count == 3, parts[0] == "JNL",
                  let millis = Int64(parts[1]), parts[2].count == 16, UInt64(parts[2], radix: 16) != nil,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = (attributes[.size] as? NSNumber)?.intValue else { return nil }
            return BackupGeneration(url: url, date: Date(timeIntervalSince1970: Double(millis) / 1000), bytes: size)
        }.sorted { $0.date > $1.date }
    }

    static func read(_ url: URL) throws -> Contents {
        let data = try Data(contentsOf: url)
        guard url.lastPathComponent.hasSuffix("-\(LibraryJournal.checksum(data)).json") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode(Contents.self, from: data)
    }

    func save(_ contents: Contents, now: Date = .now, beforeVerify: (URL) throws -> Void = { _ in },
              allowed: () -> Bool = { true }) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(contents)
        let target = folder.appendingPathComponent("JNL-\(Int64(now.timeIntervalSince1970 * 1000))-\(LibraryJournal.checksum(data)).json")
        try VerifiedStorage.write(data, to: target, replace: false, beforeVerify: { stage in
            try beforeVerify(stage)
            _ = try JSONDecoder().decode(Contents.self, from: Data(contentsOf: stage))
        }, allowed: allowed)
        for url in BackupGeneration.expired(entries(), now: now) where url != target && allowed() {
            guard let old = try? Data(contentsOf: url),
                  url.lastPathComponent.hasSuffix("-\(LibraryJournal.checksum(old)).json") else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }
}
