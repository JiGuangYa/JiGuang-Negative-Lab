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
    /// Tells exported pictures from originals, see `findNewPhotos`.
    package static let creator = "JiGuang Negative Lab"

    package var title: String
    package var rating: Int
    package var colorLabel: Int
    package var filmStock: String?
    package var rollName: String?
    package var filmCamera: String? = nil
    package var filmLens: String? = nil
    package var ratedISO: Int? = nil
    package var rollNotes: String? = nil
    package var photoKeywords: [String]? = nil
    package var photoTitle: String? = nil
    package var caption: String? = nil
    /// Position on the roll, for the caption of a gallery margin.
    package var frameNumber: Int? = nil
    /// Notes about this very frame. They win over those of the roll.
    package var record: FrameRecord? = nil
    /// Zero-based film order and scan time frozen with the exposure notes.
    package var exposureIndex: Int? = nil
    package var digitizedAt: String? = nil
    /// Who made the picture and who holds the rights, as set in Settings.
    package var creator: String? = nil
    package var rights: String? = nil
    /// Set when the file carries these two and nothing about the catalogue.
    package var isSignatureOnly: Bool? = nil

    package var isSigned: Bool { creator?.isEmpty == false || rights?.isEmpty == false }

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
        var values = photoKeywords ?? []
        values += ["胶片扫描", "film scan"]
        if let filmStock, !filmStock.isEmpty { values.append(filmStock) }
        if let rollName, !rollName.isEmpty { values.append(rollName) }
        let details = archive
        if let camera = details.filmCamera { values.append(camera) }
        if let lens = record?.lens ?? details.filmLens { values.append(lens) }
        if let iso = details.ratedISO { values.append("ISO \(iso)") }
        if let place = record?.place { values.append(place) }
        return values
    }

    package var summary: String {
        let details = archive
        let frame = [record?.exposure, record?.exposedAt, record?.place, record?.number.map { "№ " + $0 }]
        let film = [filmStock, details.filmCamera, record?.lens ?? details.filmLens, details.ratedISO.map { "ISO \($0)" }]
        return (film + frame + [rollName, record?.note, details.rollNotes])
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    /// A standard XMP packet: language-alternative title and description and
    /// a keyword bag, as Lightroom, Bridge and Photos expect.
    package func xmpPacket(version: String?) -> String {
        func escaped(_ value: String) -> String {
            String(String.UnicodeScalarView(value.unicodeScalars.filter { $0.value >= 32 || [9, 10, 13].contains($0.value) }))
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        func text(_ key: String, _ value: String) -> String {
            if value.isEmpty { return "" }
            return "<dc:\(key)><rdf:Alt><rdf:li xml:lang=\"x-default\">\(escaped(value))</rdf:li></rdf:Alt></dc:\(key)>"
        }
        // Authors are an ordered list, the notice has a language.
        let signature = (creator.map { $0.isEmpty ? "" : "<dc:creator><rdf:Seq><rdf:li>\(escaped($0))</rdf:li></rdf:Seq></dc:creator>" } ?? "")
            + text("rights", rights ?? "")
        if isSignatureOnly == true {
            return """
            <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
            <rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/">\(signature)</rdf:Description></rdf:RDF></x:xmpmeta>
            """
        }
        let name = Self.creator + (version.map { " \($0)" } ?? "")
        var spaces = "xmlns:dc=\"http://purl.org/dc/elements/1.1/\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\""
        var attributes = "xmp:Rating=\"\(min(5, max(0, rating)))\" xmp:CreatorTool=\"\(escaped(name))\""
        if let colorLabelName { attributes += " xmp:Label=\"\(colorLabelName)\"" }
        // XMP and EXIF describe the same wall clock, without a time zone.
        if let date = filmTimestamp {
            spaces += " xmlns:photoshop=\"http://ns.adobe.com/photoshop/1.0/\""
            attributes += " photoshop:DateCreated=\"\(date)\""
        }
        if let place = record?.place {
            spaces += " xmlns:Iptc4xmpCore=\"http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/\""
            attributes += " Iptc4xmpCore:Location=\"\(escaped(place))\""
        }
        let subject = keywords.map { "<rdf:li>\(escaped($0))</rdf:li>" }.joined()
        let hierarchy = keywords.map { "<rdf:li>\(escaped($0.replacingOccurrences(of: "/", with: "|")))</rdf:li>" }.joined()
        spaces += " xmlns:lr=\"http://ns.adobe.com/lightroom/1.0/\""
        let description = caption?.isEmpty == false ? caption! : summary
        return """
        <x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">\
        <rdf:Description rdf:about="" \(spaces) \(attributes)>\
        \(text("title", photoTitle?.isEmpty == false ? photoTitle! : title))\(text("description", description))\(signature)\
        <dc:subject><rdf:Bag>\(subject)</rdf:Bag></dc:subject><lr:hierarchicalSubject><rdf:Bag>\(hierarchy)</rdf:Bag></lr:hierarchicalSubject></rdf:Description></rdf:RDF></x:xmpmeta>
        """
    }
}

package extension ExportRecipe {
    /// What a file with these settings carries. The switch is about ratings,
    /// labels and film. A signature was asked for in Settings and stays.
    func embedded(_ metadata: ExportMetadata?) -> ExportMetadata? {
        guard !resolvedEmbedsMetadata else { return metadata }
        guard var metadata, metadata.isSigned else { return nil }
        metadata.isSignatureOnly = true
        return metadata
    }

    /// Caption of the gallery margin, whether or not the file carries XMP.
    func captionLines(_ metadata: ExportMetadata?) -> [FrameCaptionLine] {
        guard let frame, let metadata else { return [] }
        var values = [FrameCaptionField: String]()
        values[.stock] = metadata.filmStock
        values[.camera] = metadata.filmCamera
        values[.lens] = metadata.record?.lens ?? metadata.filmLens
        values[.exposure] = metadata.record?.exposure
        values[.date] = metadata.record?.exposedAt.map { String($0.prefix(10)) }
        values[.number] = metadata.record?.number ?? metadata.frameNumber.map(String.init)
        let words = [metadata.photoTitle, metadata.caption].compactMap { value in
            value?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
        return words.enumerated().map { FrameCaptionLine(text: $0.element, isTitle: $0.offset == 0) } + frame.lines(values)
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
    /// An empty snapshot freezes a roll that had no source. No snapshot
    /// means an older job that still resolves its edge at render time.
    struct QueuedEdge: Codable, Hashable, Sendable {
        let source: FilmEdgeSourceSnapshot?
    }
    var filmEdge: QueuedEdge?
    /// Absent on all individual photo jobs.
    var sequence: SequenceSnapshot?
    package var destinationURL: URL
    /// The requested name and folder before collision handling, for moving a waiting batch.
    var exportRoot: URL?
    var requestedName: String?
    var requestedPolicy: SameNamePolicy?
    /// A tethered photo has already been measured. Even a nil roll base is a snapshot.
    var tetherSessionID: UUID?

    var rootFolder: URL { (exportRoot ?? destinationURL.deletingLastPathComponent()).standardizedFileURL }

    package var recipe: ExportRecipe
    var negativeSource: SourceFileRevision?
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
    /// What to do when the file is already there. nil gives a new name, as
    /// queues from before this choice do.
    package var onSameName: SameNamePolicy? = nil
    /// Finished without writing, because the file was already there.
    package var skipped: Bool? = nil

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
        self.asset.lastExport = nil
        self.colorLook = colorLook
        self.flatFieldProfile = flatFieldProfile
        self.rollDensityReference = rollDensityReference
        self.destinationURL = destinationURL
        self.recipe = recipe.normalized
        self.negativeSource = recipe.isLinearDNG ? SourceFileRevision(asset.url) : nil
        self.metadata = metadata
        self.status = status
        self.createdAt = createdAt
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.failureMessage = failureMessage
        self.cancellationRequested = cancellationRequested
    }

    func checkNegativeSource() throws {
        if recipe.isLinearDNG {
            guard let negativeSource, SourceFileRevision(asset.url) == negativeSource else {
                throw ImagePipelineError.negativeChanged
            }
        }
    }

    package var filename: String { destinationURL.lastPathComponent }

    package mutating func prepareForRetry(destinationURL: URL? = nil) {
        if let destinationURL { self.destinationURL = destinationURL }
        status = .queued
        skipped = nil
        startedAt = nil
        finishedAt = nil
        failureMessage = missingColorLookWarning
        cancellationRequested = false
    }
}

/// Only a confirmed export replaces the last settings. Cancelling a draft does not.
struct PreviousExport: Codable, Hashable, Sendable {
    var recipe: ExportRecipe
    var folder: URL
    var policy: SameNamePolicy
}

package struct ExportQueueDocument: Codable, Hashable, Sendable {
    package static let currentSchemaVersion = 3

    package var schemaVersion: Int
    package var lastRecipe: ExportRecipe
    package var jobs: [ExportJob]
    var pause: ExportPause?
    var previous: PreviousExport?

    package init(
        schemaVersion: Int = currentSchemaVersion,
        lastRecipe: ExportRecipe = .standardJPEG,
        jobs: [ExportJob] = []
    ) {
        self.schemaVersion = schemaVersion
        self.lastRecipe = lastRecipe.normalizedDraft
        self.jobs = jobs
    }

    private enum CodingKeys: CodingKey {
        case schemaVersion, lastRecipe, jobs, pause, previous, colorLooks, flatFieldProfiles, filmEdges
    }

    private enum ReferenceKeys: CodingKey {
        case colorLookKey, flatFieldKey, filmEdgeKey
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encodeIfPresent(previous, forKey: .previous)
        try container.encodeIfPresent(pause, forKey: .pause)
        try container.encode(lastRecipe, forKey: .lastRecipe)
        guard schemaVersion >= 3 else {
            try container.encode(jobs, forKey: .jobs)
            return
        }

        var looks = SnapshotTable<ColorLook>()
        var profiles = SnapshotTable<FlatFieldProfile>()
        var edges = SnapshotTable<FilmEdgeSourceSnapshot>()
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
            if let edge = job.filmEdge?.source {
                try references.encode(edges.key(for: edge, id: edge.assetID), forKey: .filmEdgeKey)
                job.filmEdge = nil
            }
            try job.encode(to: entry)
        }
        try container.encode(looks.values.mapValues(StoredLook.init), forKey: .colorLooks)
        try container.encode(profiles.values, forKey: .flatFieldProfiles)
        if !edges.values.isEmpty { try container.encode(edges.values, forKey: .filmEdges) }
    }

    package init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        previous = try container.decodeIfPresent(PreviousExport.self, forKey: .previous)
        pause = try container.decodeIfPresent(ExportPause.self, forKey: .pause)
        lastRecipe = try container.decode(ExportRecipe.self, forKey: .lastRecipe)
        guard schemaVersion >= 3 else {
            jobs = try container.decode([ExportJob].self, forKey: .jobs)
            return
        }

        let looks = try container.decodeIfPresent([String: StoredLook].self, forKey: .colorLooks)?
            .compactMapValues { try? $0.unpacked() } ?? [:]
        let profiles = try container.decodeIfPresent([String: FlatFieldProfile].self, forKey: .flatFieldProfiles) ?? [:]
        let edges = try container.decodeIfPresent([String: FilmEdgeSourceSnapshot].self, forKey: .filmEdges)?
            .filter { $0.value.isValid && $0.value.isWithinStorageBudget } ?? [:]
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
                if job.flatFieldProfile == nil { missing.append(L10n.text("平场")) }
            }
            if references.contains(.filmEdgeKey) {
                let key = try? references.decode(String.self, forKey: .filmEdgeKey)
                if let edge = key.flatMap({ edges[$0] }) {
                    job.filmEdge = .init(source: edge)
                } else {
                    missing.append(L10n.catalogueTitle("filmEdge.choice", fallback: "片边"))
                }
            }
            if !missing.isEmpty {
                job.status = .failed
                job.finishedAt = .now
                job.cancellationRequested = false
                job.hasMissingSnapshot = true
                job.failureMessage = L10n.text("找不到入队时的%@快照，请重新加入导出队列。", missing.joined(separator: L10n.text("和")))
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
private struct SnapshotTable<Value: Equatable> {
    private(set) var values: [String: Value] = [:]

    mutating func key(for value: Value) -> String where Value: Identifiable, Value.ID == UUID {
        key(for: value, id: value.id)
    }

    mutating func key(for value: Value, id: UUID) -> String {
        let base = id.uuidString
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
