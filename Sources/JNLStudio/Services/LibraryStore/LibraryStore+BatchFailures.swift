import Foundation
import JNLCore

package enum BatchFailureWork: String, Codable, Sendable {
    case conversion, framing, splitting
}

/// The photos the last batch left as they were, and why. Lives until the next
/// batch or restart.
package struct BatchFailures: Equatable, Sendable {
    /// The answers that lead to the list.
    static let notices: Set<String> = [
        "studio.batchFailures", "studio.cancelledFailures", "studio.fitNone", "studio.fittedSome",
        "studio.batchAutoPartial", "studio.batchAutoFailed",
    ]

    package typealias Work = BatchFailureWork

    package struct Photo: Identifiable, Equatable, Sendable {
        package let id: UUID
        package let filename: String
        package let reason: StudioMessage

        package init(_ asset: FilmAsset, _ reason: StudioMessage) {
            id = asset.id
            filename = asset.filename
            self.reason = reason
        }
    }

    package let work: Work
    package let photos: [Photo]

    package init?(_ work: Work, _ photos: [Photo]) {
        guard !photos.isEmpty else { return nil }
        self.work = work
        self.photos = photos
    }
}

package extension LibraryStore {
    /// Still in the library and still not done.
    var openBatchFailures: [BatchFailures.Photo] {
        guard let failures = batchFailures else { return [] }
        return failures.photos.filter { photo in
            guard let asset = asset(withID: photo.id), asset.trashedAt == nil else { return false }
            return failures.work != .conversion || !asset.isDeveloped
        }
    }

    var batchFailuresTitle: String {
        L10n.catalogueTitle("windows.failures.title", fallback: "%@ 张没有完成")
            .replacingOccurrences(of: "%@", with: "\(openBatchFailures.count)")
    }

    var batchRetryTitle: String {
        batchFailures?.work == .splitting ? L10n.catalogueTitle("windows.failures.split", fallback: "手动分割…")
            : L10n.catalogueTitle("windows.failures.retry", fallback: "重试")
    }

    var canRetryBatch: Bool { !isBatchRunning && !openBatchFailures.isEmpty }

    /// Selects the photos and lists them with their reasons.
    func showBatchFailures() {
        let photos = openBatchFailures.compactMap { asset(withID: $0.id) }
        guard !photos.isEmpty else { return }
        isShowingBatchFailures = true
        select(photos)
    }

    func retryBatch() {
        guard canRetryBatch, let work = batchFailures?.work else { return }
        let photos = openBatchFailures.compactMap { asset(withID: $0.id) }
        isShowingBatchFailures = false
        select(photos)
        switch work {
        case .conversion: convert(photos.map(\.id))
        case .framing: fitFrame()
        case .splitting: perform(.split)
        }
    }

    /// Exactly these photos, also when another collection or a filter hides
    /// some of them.
    private func select(_ photos: [FilmAsset]) {
        let ids = Set(photos.map(\.id))
        if !ids.isSubset(of: Set(filteredAssets.map(\.id))) {
            let homes = Set(photos.compactMap { location(of: $0.id).map { rolls[$0.roll].id } })
            searchText = ""
            libraryFilter = LibraryFilter()
            selectedSection = homes.count == 1 ? .roll : .allPhotos
            if homes.count == 1 { selectedRollID = homes.first }
        }
        guard selectedAssetIDs != ids || selectedAssetID.map(ids.contains) != true else { return }
        let primary = selectedAssetID.flatMap { ids.contains($0) ? $0 : nil } ?? photos[0].id
        selectAssetWithoutWaiting(primary)
        selectedAssetIDs = ids
        Task { [weak self] in await self?.loadThumbnails() }
    }
}
