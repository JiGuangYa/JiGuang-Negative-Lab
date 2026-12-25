import Foundation
import JNLCore

private enum SmartAlbumStoreError: StudioMessageError {
    case unsupportedSchema(Int)

    var notice: StudioMessage {
        switch self {
        case .unsupportedSchema(let version):
            StudioMessage("studio.albumVersion", "智能相簿版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }

    var errorDescription: String? { notice.text }
}

package extension LibraryStore {
    var selectedAlbum: SmartAlbum? {
        selectedSection == .smartAlbum ? smartAlbums.first { $0.id == selectedAlbumID } : nil
    }

    func photos(in album: SmartAlbum) -> [FilmAsset] {
        rolls.flatMap { roll in
            let matches = album.matcher(in: roll, isMissing: isSourceMissing, exportState: exportState)
            return roll.assets.filter { $0.trashedAt == nil && matches($0) }
        }
    }

    func selectAlbum(_ id: UUID) async {
        guard smartAlbums.contains(where: { $0.id == id }) else { return }
        rememberPlace()
        selectedAlbumID = id
        await openSection(.smartAlbum)
    }

    // MARK: Editing

    var canEditAlbums: Bool { !isLibraryWriteProtected && protectedSideFiles[storage.smartAlbums] == nil }

    /// The filter in use is the best guess at what the album should hold.
    func newAlbum(rules given: [SmartAlbumRule] = []) {
        guard canEditSideFile(.albums) else { return }
        guard smartAlbums.count < SmartAlbum.countLimit else {
            alert = StudioMessage("studio.albumLimit", "最多可以保存 %@ 个智能相簿。", SmartAlbum.countLimit)
            return
        }
        guard given.isEmpty else {
            albumDraft = SmartAlbumDraft(album: SmartAlbum(rules: given), isNew: true)
            return
        }
        var rules = [SmartAlbumRule]()
        if libraryFilter.minimumRating > 0 { rules.append(.init(.rating, .atLeast, String(libraryFilter.minimumRating))) }
        if let label = libraryFilter.colorLabel { rules.append(.init(.colorLabel, .equals, String(label.rawValue))) }
        if libraryFilter.favoritesOnly { rules.append(.init(.favorite)) }
        if libraryFilter.developmentState != .any {
            rules.append(.init(.state, libraryFilter.developmentState == .converted ? .equals : .differs, SmartAlbumState.converted.rawValue))
        }
        if let state = libraryFilter.exportState {
            rules.append(.init(.state, .equals, (state == .never ? SmartAlbumState.unexported : state == .current ? .exported : .outdated).rawValue))
        }
        if rules.isEmpty { rules = [.init(.rating)] }
        albumDraft = SmartAlbumDraft(album: SmartAlbum(rules: rules), isNew: true)
    }

    func editAlbum(_ id: UUID) {
        guard canEditSideFile(.albums), let album = smartAlbums.first(where: { $0.id == id }) else { return }
        albumDraft = SmartAlbumDraft(album: album, isNew: false)
    }

    func updateAlbumDraft(_ album: SmartAlbum) {
        guard var draft = albumDraft, draft.album.id == album.id else { return }
        let old = Dictionary(draft.album.rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        draft.album = album
        draft.album.name = String(album.name.prefix(SmartAlbum.nameLimit))
        draft.album.rules = album.rules.prefix(SmartAlbum.ruleLimit).map { $0.adapted(from: old[$0.id]) }
        albumDraft = draft
    }

    var canSaveAlbumDraft: Bool { albumDraft?.album.rules.contains(where: \.isComplete) == true }

    /// Texts the library already knows, so that a film or lens is not
    /// misspelled into an empty album.
    func albumSuggestions(for field: SmartAlbumField) -> [String] {
        let rolls = activeRolls, photos = rolls.lazy.flatMap(\.assets)
        let found: [String?] = switch field {
        case .stock: rolls.map(\.filmStock)
        case .camera: rolls.map(\.filmCamera)
        case .roll: rolls.map(\.name)
        case .lens: rolls.map(\.filmLens) + photos.map { $0.record?.lens }
        case .sleeve: rolls.map { $0.processing?.sleeve }
        case .developer: rolls.map { $0.processing?.developer }
        case .lab: rolls.map { $0.processing?.lab }
        case .place: photos.map { $0.record?.place }
        default: []
        }
        return Set(found.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Opens the album, so that the result of the rules is on screen.
    @discardableResult
    func saveAlbumDraft(name suggested: String? = nil) async -> Bool {
        guard let draft = albumDraft, canSaveAlbumDraft else { return false }
        var album = draft.album
        album.rules.removeAll { !$0.isComplete }
        album.name = album.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if album.name.isEmpty { album.name = String((suggested ?? album.suggestedName).prefix(SmartAlbum.nameLimit)) }
        var staged = smartAlbums
        if let index = staged.firstIndex(where: { $0.id == album.id }) { staged[index] = album } else { staged.append(album) }
        guard saveAlbums(staged) else { return false }
        albumDraft = nil
        await selectAlbum(album.id)
        statusNotice = StudioMessage("studio.albumSaved", "已保存智能相簿“%@”", album.name)
        return true
    }

    func deleteAlbumWithConfirmation(_ id: UUID) {
        guard canEditSideFile(.albums), let album = smartAlbums.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .deleteAlbum,
            title: StudioMessage("studio.removeAlbum", "删除智能相簿“%@”？", album.name),
            message: StudioMessage("studio.removeAlbumText", "只删除相簿的条件，其中的照片仍留在各自的胶卷里。"),
            accept: StudioMessage("studio.deleteAlbum", "删除相簿"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }
            Task { await self.deleteAlbum(id) }
        }
    }

    func deleteAlbum(_ id: UUID) async {
        guard let album = smartAlbums.first(where: { $0.id == id }) else { return }
        let isOpen = selectedAlbum?.id == id
        guard saveAlbums(smartAlbums.filter { $0.id != id }) else { return }
        if isOpen { await selectSection(.allPhotos) }
        statusNotice = StudioMessage("studio.albumDeleted", "已删除智能相簿“%@”", album.name)
    }

    // MARK: Storage

    private func saveAlbums(_ staged: [SmartAlbum]) -> Bool {
        let sorted = staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard saveSideFile(SmartAlbumDocument(albums: sorted), as: .albums) else { return false }
        smartAlbums = sorted
        return true
    }

    func loadSmartAlbums() {
        let url = storage.smartAlbums
        guard FileManager.default.fileExists(atPath: url.path) else {
            smartAlbums = []
            return
        }
        do {
            let document = try JSONDecoder().decode(SmartAlbumDocument.self, from: Data(contentsOf: url))
            guard document.schemaVersion <= SmartAlbumDocument.currentSchemaVersion else {
                throw SmartAlbumStoreError.unsupportedSchema(document.schemaVersion)
            }
            var seen = Set<UUID>()
            smartAlbums = document.albums.filter { !$0.rules.isEmpty && seen.insert($0.id).inserted }
        } catch {
            smartAlbums = []
            reportUnreadableSideFile(url, StudioMessage("studio.readAlbums", "智能相簿读取失败：") + .failure(error))
        }
    }
}
