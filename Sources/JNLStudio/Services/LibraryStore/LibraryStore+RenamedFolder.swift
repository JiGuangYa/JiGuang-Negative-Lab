import Foundation

extension LibraryStore {
    /// Starts after the normal source probe has marked originals missing. The
    /// search runs in the background and leaves the missing state untouched
    /// until the user explicitly accepts a candidate.
    package func scheduleRenamedFolderSearch() {
        guard renamedFolderOffer == nil, renamedFolderSearchTask == nil else { return }
        let rolls = activeRolls
        let availability = sourceAvailability
        let missing = Set(rolls.flatMap(\.assets).compactMap { $0.trashedAt == nil && availability[$0.url] == false ? $0.url : nil })
        guard !missing.isEmpty, missing != renamedFolderSearchAttempted else { return }
        renamedFolderSearchAttempted = missing
        let engine = pipeline
        renamedFolderSearchTask = Task { [weak self] in
            let offer = await engine.renamedFolderOffer(for: rolls, availability: availability)
            guard !Task.isCancelled, let self else { return }
            self.renamedFolderSearchTask = nil
            self.renamedFolderOffer = offer
        }
    }

    package func cancelRenamedFolderSearch() {
        renamedFolderSearchTask?.cancel()
        renamedFolderSearchTask = nil
        renamedFolderOffer = nil
    }
}
