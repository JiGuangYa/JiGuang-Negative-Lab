import Foundation
import JNLCore

package enum ExportJobStatus: String, Codable, Hashable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    package var isFinished: Bool {
        self == .completed || self == .failed || self == .cancelled
    }
}

/// Catalog facts written into an exported file as XMP so other apps (Photos,
/// Lightroom, Bridge, Finder) see the rating, label, title and film.
package struct ExportMetadata: Codable, Hashable, Sendable {
    package var title: String
    package var rating: Int
    package var colorLabel: Int
    package var filmStock: String?
    package var rollName: String?
    package var filmCamera: String? = nil
    package var filmLens: String? = nil
    package var ratedISO: Int? = nil
    package var rollNotes: String? = nil
    /// Position on the roll, for the caption of a gallery margin.
    package var frameNumber: Int? = nil

    private var archive: FilmRollArchive {
        FilmRollArchive(filmCamera: filmCamera, filmLens: filmLens, ratedISO: ratedISO, rollNotes: rollNotes)
    }

    /// Lightroom label names (Orange has no Lightroom default and shows as
    /// a custom label there); Finder and Photos read them as text.
    package var colorLabelName: String? {
        switch colorLabel {
        case 1: "Red"
        case 2: "Orange"
        case 3: "Yellow"
        case 4: "Green"
        case 5: "Blue"
        case 6: "Purple"
        default: nil
        }
    }

    package var keywords: [String] {
        var values = ["胶片扫描", "film scan"]
        if let filmStock, !filmStock.isEmpty { values.append(filmStock) }
        if let rollName, !rollName.isEmpty { values.append(rollName) }
        let details = archive
        if let camera = details.filmCamera { values.append(camera) }
        if let lens = details.filmLens { values.append(lens) }
        if let iso = details.ratedISO { values.append("ISO \(iso)") }
        return values
    }

    package var summary: String {
        let details = archive
        return [filmStock, details.filmCamera, details.filmLens, details.ratedISO.map { "ISO \($0)" }, rollName, details.rollNotes]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

package extension ExportRecipe {
    /// Caption of the gallery margin, whether or not the file carries XMP.
    func captionLines(_ metadata: ExportMetadata?) -> [FrameCaptionLine] {
        guard let frame, let metadata else { return [] }
        var values = [FrameCaptionField: String]()
        values[.stock] = metadata.filmStock
        values[.camera] = metadata.filmCamera
        values[.lens] = metadata.filmLens
        values[.number] = metadata.frameNumber.map(String.init)
        return frame.lines(values)
    }
}

package struct ExportJob: Identifiable, Codable, Hashable, Sendable {
    package var id: UUID
    package var asset: FilmAsset
    package var colorLook: ColorLook?
    /// Immutable roll-level calibration snapshot captured when the job enters
    /// the queue, so later profile replacement cannot change the export.
    package var flatFieldProfile: FlatFieldProfile?
    /// Automatic roll film base at enqueue time. Optional so queue documents
    /// written before it existed decode unchanged.
    package var rollDensityReference: RollDensityReference?
    package var destinationURL: URL
    package var recipe: ExportRecipe
    /// Optional so queue documents written before 0.17 decode unchanged.
    package var metadata: ExportMetadata?
    package var status: ExportJobStatus
    package var createdAt: Date
    package var startedAt: Date?
    package var finishedAt: Date?
    package var failureMessage: String?
    package var cancellationRequested: Bool
    /// Persist the block across saves. Retrying without this snapshot would
    /// silently change the render.
    package var hasMissingSnapshot: Bool?

    package var canRetry: Bool {
        (status == .failed || status == .cancelled) && hasMissingSnapshot != true
    }

    package init(
        id: UUID = UUID(),
        asset: FilmAsset,
        colorLook: ColorLook? = nil,
        flatFieldProfile: FlatFieldProfile? = nil,
        rollDensityReference: RollDensityReference? = nil,
        destinationURL: URL,
        recipe: ExportRecipe,
        metadata: ExportMetadata? = nil,
        status: ExportJobStatus = .queued,
        createdAt: Date = .now,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        failureMessage: String? = nil,
        cancellationRequested: Bool = false
    ) {
        self.id = id
        self.asset = asset
        // The job already is a frozen copy of the state it renders.
        self.asset.snapshots = nil
        self.colorLook = colorLook
        self.flatFieldProfile = flatFieldProfile
        self.rollDensityReference = rollDensityReference
        self.destinationURL = destinationURL
        self.recipe = recipe.normalized
        self.metadata = metadata
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.failureMessage = failureMessage
        self.cancellationRequested = cancellationRequested
    }

    package var filename: String { destinationURL.lastPathComponent }

    package mutating func prepareForRetry(destinationURL: URL? = nil) {
        if let destinationURL { self.destinationURL = destinationURL }
        status = .queued
        startedAt = nil
        finishedAt = nil
        failureMessage = missingColorLookWarning
        cancellationRequested = false
    }
}

package struct ExportQueueDocument: Codable, Hashable, Sendable {
    package static let currentSchemaVersion = 3

    package var schemaVersion: Int
    package var lastRecipe: ExportRecipe
    package var jobs: [ExportJob]

    package init(
        schemaVersion: Int = currentSchemaVersion,
        lastRecipe: ExportRecipe = .standardJPEG,
        jobs: [ExportJob] = []
    ) {
        self.schemaVersion = schemaVersion
        self.lastRecipe = lastRecipe.normalized
        self.jobs = jobs
    }

    private enum CodingKeys: CodingKey {
        case schemaVersion, lastRecipe, jobs, colorLooks, flatFieldProfiles
    }

    private enum ReferenceKeys: CodingKey {
        case colorLookKey, flatFieldKey
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(lastRecipe, forKey: .lastRecipe)
        guard schemaVersion >= 3 else {
            try container.encode(jobs, forKey: .jobs)
            return
        }

        var looks = SnapshotTable<ColorLook>()
        var profiles = SnapshotTable<FlatFieldProfile>()
        var entries = container.nestedUnkeyedContainer(forKey: .jobs)
        for var job in jobs {
            let entry = entries.superEncoder()
            var references = entry.container(keyedBy: ReferenceKeys.self)
            if let look = job.colorLook {
                try references.encode(looks.key(for: look), forKey: .colorLookKey)
                job.colorLook = nil
            }
            if let profile = job.flatFieldProfile {
                try references.encode(profiles.key(for: profile), forKey: .flatFieldKey)
                job.flatFieldProfile = nil
            }
            try job.encode(to: entry)
        }
        try container.encode(looks.values.mapValues(StoredLook.init), forKey: .colorLooks)
        try container.encode(profiles.values, forKey: .flatFieldProfiles)
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        lastRecipe = try container.decode(ExportRecipe.self, forKey: .lastRecipe)
        guard schemaVersion >= 3 else {
            jobs = try container.decode([ExportJob].self, forKey: .jobs)
            return
        }

        let looks = try container.decodeIfPresent([String: StoredLook].self, forKey: .colorLooks)?
            .compactMapValues { try? $0.unpacked() } ?? [:]
        let profiles = try container.decodeIfPresent([String: FlatFieldProfile].self, forKey: .flatFieldProfiles) ?? [:]
        var entries = try container.nestedUnkeyedContainer(forKey: .jobs)
        jobs = []
        while !entries.isAtEnd {
            let entry = try entries.superDecoder()
            let references = try entry.container(keyedBy: ReferenceKeys.self)
            var job = try ExportJob(from: entry)
            var missing: [String] = []
            if references.contains(.colorLookKey) {
                let key = try? references.decode(String.self, forKey: .colorLookKey)
                job.colorLook = key.flatMap { looks[$0] }
                if job.colorLook == nil { missing.append("LUT") }
            }
            if references.contains(.flatFieldKey) {
                let key = try? references.decode(String.self, forKey: .flatFieldKey)
                job.flatFieldProfile = key.flatMap { profiles[$0] }
                if job.flatFieldProfile == nil { missing.append("平场") }
            }
            if !missing.isEmpty {
                job.status = .failed
                job.finishedAt = .now
                job.cancellationRequested = false
                job.hasMissingSnapshot = true
                job.failureMessage = "找不到入队时的\(missing.joined(separator: "和"))快照，请重新加入导出队列。"
            }
            jobs.append(job)
        }
    }

    /// The exclusive rename may have succeeded just before the app quit,
    /// even if the last queue write only recorded a cancellation request.
    package mutating func recoverInterruptedJobs(now: Date = .now, wasCommitted: (ExportJob) -> Bool = { _ in false }) {
        // A previous pause may have been saved without its snapshot warning.
        for index in jobs.indices where jobs[index].status == .queued && jobs[index].failureMessage == nil {
            jobs[index].failureMessage = jobs[index].missingColorLookWarning
        }
        for index in jobs.indices where jobs[index].status == .running {
            let completed = wasCommitted(jobs[index])
            if completed || jobs[index].cancellationRequested {
                jobs[index].status = completed ? .completed : .cancelled
                jobs[index].finishedAt = now
                jobs[index].cancellationRequested = false
            } else {
                jobs[index].prepareForRetry()
            }
        }
    }
}

/// Use the ID to avoid hashing the entire grid for every job. The same ID
/// can have several versions, so only a full value match shares a key.
private struct SnapshotTable<Value: Identifiable & Equatable> where Value.ID == UUID {
    private(set) var values: [String: Value] = [:]

    mutating func key(for value: Value) -> String {
        let base = value.id.uuidString
        var key = base
        var version = 1
        while let stored = values[key] {
            if stored == value { return key }
            version += 1
            key = "\(base)-\(version)"
        }
        values[key] = value
        return key
    }
}

/// Per-sample JSON objects make even a single 65³ LUT expensive to save.
/// Keep the original precision in explicit little-endian RGB triples.
private struct StoredLook: Codable {
    let id: UUID
    let name: String
    let sourceFilename: String
    let importedAt: Date
    let title: String
    let size: Int
    let domainMin: RGBValue
    let domainMax: RGBValue
    let rgb64LE: Data

    init(_ look: ColorLook) {
        id = look.id
        name = look.name
        sourceFilename = look.sourceFilename
        importedAt = look.importedAt
        title = look.cube.title
        size = look.cube.size
        domainMin = look.cube.domainMin
        domainMax = look.cube.domainMax
        var samples = [UInt64]()
        samples.reserveCapacity(look.cube.values.count * 3)
        for value in look.cube.values {
            samples.append(value.red.bitPattern.littleEndian)
            samples.append(value.green.bitPattern.littleEndian)
            samples.append(value.blue.bitPattern.littleEndian)
        }
        rgb64LE = samples.withUnsafeBytes { Data($0) }
    }

    func unpacked() throws -> ColorLook {
        guard (2...65).contains(size) else { throw CubeLUT.ParseError.invalidSize(size) }
        let count = size * size * size
        let stride = MemoryLayout<UInt64>.size
        guard rgb64LE.count == count * 3 * stride else {
            throw CubeLUT.ParseError.sampleCount(expected: count, actual: rgb64LE.count / (3 * stride))
        }
        let values = rgb64LE.withUnsafeBytes { bytes in
            func channel(_ index: Int) -> Double {
                let bits = bytes.loadUnaligned(fromByteOffset: index * stride, as: UInt64.self)
                return Double(bitPattern: UInt64(littleEndian: bits))
            }
            return (0..<count).map { index in
                RGBValue(red: channel(3 * index), green: channel(3 * index + 1), blue: channel(3 * index + 2))
            }
        }
        return ColorLook(
            id: id, name: name, sourceFilename: sourceFilename,
            cube: try CubeLUT(title: title, size: size, domainMin: domainMin, domainMax: domainMax, values: values),
            importedAt: importedAt
        )
    }
}
