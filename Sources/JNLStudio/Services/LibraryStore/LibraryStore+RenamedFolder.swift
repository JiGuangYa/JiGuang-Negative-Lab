import Foundation

extension LibraryStore {
    /// Re-run the nearby-folder search after the current offline photo has
    /// remained selected for a short debounce interval. The task is retained
    /// so every newer selection cancels the older wait, including selections
    /// within one roll.
    func scheduleRenamedFolderSearchAfterSelection() {
        renamedFolderSelectionTask?.cancel()
        renamedFolderSelectionTask = nil
        guard let asset = selectedAsset, asset.trashedAt == nil else { return }
        let selectedID = selectedAssetID
        let delay = renamedFolderSelectionDelay
        renamedFolderSelectionTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled, let self,
                  self.selectedAssetID == selectedID,
                  let current = self.selectedAsset,
                  current.trashedAt == nil,
                  self.sourceAvailability[current.url] == false else { return }
            self.renamedFolderSearchTask?.cancel()
            self.renamedFolderSearchTask = nil
            self.renamedFolderOffer = nil
            self.renamedFolderSearchAttempted.removeAll()
            self.scheduleRenamedFolderSearch()
            self.renamedFolderSelectionTask = nil
        }
    }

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
        renamedFolderSelectionTask?.cancel()
        renamedFolderSelectionTask = nil
        renamedFolderSearchTask?.cancel()
        renamedFolderSearchTask = nil
        renamedFolderOffer = nil
    }
}
