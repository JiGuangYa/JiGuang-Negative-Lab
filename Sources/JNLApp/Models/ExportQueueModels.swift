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

struct ExportJob: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var asset: FilmAsset
    var colorLook: ColorLook?
    /// Immutable roll-level calibration snapshot captured when the job enters
    /// the queue, so later profile replacement cannot change the export.
    var flatFieldProfile: FlatFieldProfile?
    var destinationURL: URL
    var recipe: ExportRecipe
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
        destinationURL: URL,
        recipe: ExportRecipe,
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
        self.destinationURL = destinationURL
        self.recipe = recipe.normalized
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
    mutating func recoverInterruptedJobs() {
        for index in jobs.indices where jobs[index].status == .running {
            jobs[index].prepareForRetry()
        }
    }
}
