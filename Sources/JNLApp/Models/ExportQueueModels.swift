import Foundation
import JNLCore

enum ExportJobStatus: String, Codable, Hashable, Sendable {
    case queued
    case running
    case completed
    case failed
    case cancelled

    var isFinished: Bool {
        self == .completed || self == .failed || self == .cancelled
    }
}

/// Catalog facts written into an exported file as XMP so other apps (Photos,
/// Lightroom, Bridge, Finder) see the rating, label, title and film.
struct ExportMetadata: Codable, Hashable, Sendable {
    var title: String
    var rating: Int
    var colorLabel: Int
    var filmStock: String?
    var rollName: String?

    /// Lightroom label names (Orange has no Lightroom default and shows as
    /// a custom label there); Finder and Photos read them as text.
    var colorLabelName: String? {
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

    var keywords: [String] {
        var values = ["胶片扫描", "film scan"]
        if let filmStock, !filmStock.isEmpty { values.append(filmStock) }
        if let rollName, !rollName.isEmpty { values.append(rollName) }
        return values
    }

    var summary: String {
        [filmStock, rollName].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }
}

struct ExportJob: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var asset: FilmAsset
    var colorLook: ColorLook?
    /// Immutable roll-level calibration snapshot captured when the job enters
    /// the queue, so later profile replacement cannot change the export.
    var flatFieldProfile: FlatFieldProfile?
    /// Automatic roll film base at enqueue time. Optional so queue documents
    /// written before it existed decode unchanged.
    var rollDensityReference: RollDensityReference?
    var destinationURL: URL
    var recipe: ExportRecipe
    /// Optional so queue documents written before 0.17 decode unchanged.
    var metadata: ExportMetadata?
    var status: ExportJobStatus
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var failureMessage: String?
    var cancellationRequested: Bool

    init(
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

    var filename: String { destinationURL.lastPathComponent }

    mutating func prepareForRetry(destinationURL: URL? = nil) {
        if let destinationURL { self.destinationURL = destinationURL }
        status = .queued
        startedAt = nil
        finishedAt = nil
        failureMessage = nil
        cancellationRequested = false
    }
}

struct ExportQueueDocument: Codable, Hashable, Sendable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var lastRecipe: ExportRecipe
    var jobs: [ExportJob]

    init(
        schemaVersion: Int = currentSchemaVersion,
        lastRecipe: ExportRecipe = .standardJPEG,
        jobs: [ExportJob] = []
    ) {
        self.schemaVersion = schemaVersion
        self.lastRecipe = lastRecipe.normalized
        self.jobs = jobs
    }

    /// A render interrupted by an app quit is safe to resume from its immutable
    /// asset/look snapshot. A partially written destination is replaced first.
    /// A job the user had already cancelled when the app quit stays
    /// cancelled instead of exporting after all.
    mutating func recoverInterruptedJobs(now: Date = .now) {
        for index in jobs.indices where jobs[index].status == .running {
            if jobs[index].cancellationRequested {
                jobs[index].status = .cancelled
                jobs[index].finishedAt = now
                jobs[index].cancellationRequested = false
            } else {
                jobs[index].prepareForRetry()
            }
        }
    }
}
