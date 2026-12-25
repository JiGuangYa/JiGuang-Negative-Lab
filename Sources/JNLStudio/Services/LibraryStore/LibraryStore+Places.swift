import Foundation

/// Where the user left off: the last photo of every roll, album and section,
/// and the last one of them that was open. Kept in the preferences, so the
/// library never changes by looking at it.
package extension LibraryStore {
    static let placesDefaultsKey = "JNLLastPhotos"
    static let collectionDefaultsKey = "JNLLastCollection"
    internal static let placeLimit = 200

    /// Names what the grid shows. A view scrolls to the photo when it changes.
    var collectionKey: String {
        switch selectedSection {
        case .roll: "roll " + (selectedRollID?.uuidString ?? "")
        case .smartAlbum: "album " + (selectedAlbumID?.uuidString ?? "")
        default: selectedSection.rawValue
        }
    }

    /// The photo to begin with: the last one, if it is still there and the
    /// filter shows it, else the first.
    internal func startingPhoto() -> UUID? {
        let visible = filteredAssets
        if let last = places.last(where: { $0.collection == collectionKey })?.photo,
           visible.contains(where: { $0.id == last }) { return last }
        return visible.first?.id
    }

    /// Browsing with the arrow keys must not write the preferences each time.
    internal func placeDidChange() {
        guard placeTask == nil else { return }
        placeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.rememberPlace()
        }
    }

    /// Before another collection opens, and before JNL quits.
    internal func rememberPlace() {
        placeTask?.cancel()
        placeTask = nil
        guard let photo = selectedAssetID, filteredAssets.contains(where: { $0.id == photo }) else { return }
        let key = collectionKey
        if places.last?.collection != key || places.last?.photo != photo {
            places.removeAll { $0.collection == key }
            places.append(.init(collection: key, photo: photo))
            places.removeFirst(max(0, places.count - Self.placeLimit))
            platform.defaults.set(places.map { $0.photo.uuidString + " " + $0.collection }, forKey: Self.placesDefaultsKey)
        }
        // The trash is no place to begin the day.
        if selectedSection != .trash, platform.defaults.string(forKey: Self.collectionDefaultsKey) != key {
            platform.defaults.set(key, forKey: Self.collectionDefaultsKey)
        }
    }

    internal static func storedPlaces(_ defaults: UserDefaults) -> [LibraryPlace] {
        (defaults.stringArray(forKey: placesDefaultsKey) ?? []).suffix(placeLimit).compactMap { entry in
            guard let space = entry.firstIndex(of: " "), let photo = UUID(uuidString: String(entry[..<space])) else { return nil }
            return .init(collection: String(entry[entry.index(after: space)...]), photo: photo)
        }
    }

    // MARK: The roll of a photo

    func canGoToRoll(of photo: UUID?) -> Bool {
        guard selectedSection != .trash, let photo, let place = location(of: photo) else { return false }
        let roll = rolls[place.roll]
        return roll.removedAt == nil && roll.assets[place.asset].trashedAt == nil
            && (selectedSection != .roll || selectedRollID != roll.id)
    }

    /// Opens the roll on this photo. A filter that would hide it is cleared.
    func goToRoll(of photo: UUID?) {
        guard canGoToRoll(of: photo), let photo, let place = location(of: photo) else { return }
        let hides = libraryFilter.isActive
            && !libraryFilter.matches(rolls[place.roll].assets[place.asset], exportState: exportState)
        if hides { clearLibraryFilter() }
        let roll = rolls[place.roll].id
        Task { [weak self] in
            await self?.selectRoll(roll, showing: photo)
            if hides { self?.statusNotice = StudioMessage("studio.filterCleared", "已清除筛选，以显示这张照片") }
        }
    }

    /// Outside a roll the name of a file says little: cameras count from one
    /// again and again.
    func rollName(besides asset: FilmAsset) -> String? {
        selectedSection == .roll ? nil : location(of: asset.id).map { rolls[$0.roll].name }
    }

    /// Opens the section or album of the last session. A roll is remembered by
    /// `selectedRollDefaultsKey`, which older versions read as well.
    internal func openLastCollection() {
        selectedSection = .roll
        guard let key = platform.defaults.string(forKey: Self.collectionDefaultsKey) else { return }
        if key.hasPrefix("album "), let id = UUID(uuidString: String(key.dropFirst(6))), smartAlbums.contains(where: { $0.id == id }) {
            selectedAlbumID = id
            selectedSection = .smartAlbum
        } else if let section = LibrarySection(rawValue: key), ![.trash, .roll, .smartAlbum].contains(section) {
            selectedSection = section
        }
        // Better a roll than an empty window.
        if filteredAssets.isEmpty { selectedSection = .roll }
    }
}

struct LibraryPlace {
    var collection: String
    var photo: UUID
}
