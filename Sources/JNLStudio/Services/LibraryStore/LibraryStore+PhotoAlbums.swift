import Foundation
import JNLCore

private enum PhotoAlbumStoreError: StudioMessageError {
    case unsupportedSchema(Int)

    var notice: StudioMessage {
        switch self {
        case .unsupportedSchema(let version):
            StudioMessage("studio.photoAlbumVersion", "相簿版本 %@ 新于当前 JNL，请先升级软件。", version)
        }
    }

    var errorDescription: String? { notice.text }
}

// MARK: - Albums filled by hand

package extension LibraryStore {
    /// The one that is open.
    var selectedPhotoAlbum: PhotoAlbum? {
        selectedSection == .smartAlbum ? photoAlbums.first { $0.id == selectedAlbumID } : nil
    }

    /// Whether an album of either kind is still there.
    func hasAlbum(_ id: UUID?) -> Bool {
        id.map { id in smartAlbums.contains { $0.id == id } || photoAlbums.contains { $0.id == id } } == true
    }

    /// In the order of the album, without what is gone or in the trash.
    func photos(in album: PhotoAlbum) -> [FilmAsset] {
        album.photos.compactMap(asset(withID:)).filter { $0.trashedAt == nil }
    }

    func selectPhotoAlbum(_ id: UUID) async {
        guard photoAlbums.contains(where: { $0.id == id }) else { return }
        rememberPlace()
        selectedAlbumID = id
        usesAlbumOrder = true
        await openSection(.smartAlbum)
    }

    var canEditPhotoAlbums: Bool { !isLibraryWriteProtected && protectedSideFiles[storage.photoAlbums] == nil }

    /// The photos a command is for: those selected, in the order of the grid.
    private var photosForAlbum: [UUID] {
        selectedSection == .trash ? [] : selectedAssets.map(\.id)
    }

    /// Every selected photo is in it.
    func albumHoldsSelection(_ album: PhotoAlbum) -> Bool {
        let ids = photosForAlbum
        return !ids.isEmpty && Set(ids).isSubset(of: album.photos)
    }

    /// The photos that a drag from this one takes along.
    func photosDragged(from id: UUID) -> [UUID] {
        guard selectedSection != .trash, asset(withID: id) != nil else { return [] }
        return selectedAssetIDs.contains(id) ? photosForAlbum : [id]
    }

    // MARK: Editing

    /// One undoable step. Albums never touch a picture, so a running batch or
    /// a locked photo is no reason to wait.
    @discardableResult
    private func changePhotoAlbums(_ action: EditAction, coalescing key: String? = nil, _ change: (inout [PhotoAlbum]) -> Void) -> Bool {
        guard canEditSideFile(.photoAlbums) else { return false }
        var staged = photoAlbums
        change(&staged)
        guard staged != photoAlbums, registerUndo(action, coalescing: key, keepsPreset: true, changing: [], picture: false) else { return false }
        photoAlbums = staged
        savePhotoAlbums()
        return true
    }

    /// Albums are part of the undo history. What could not be written now is
    /// written with the next save.
    func savePhotoAlbums() {
        unwrittenSideFiles.insert(.photoAlbums)
        saveSideFile(PhotoAlbumDocument(albums: photoAlbums), as: .photoAlbums)
    }

    /// Asks for the name. `collecting` takes the selected photos along.
    func newPhotoAlbum(collecting: Bool, stem: String? = nil) {
        guard canEditSideFile(.photoAlbums) else { return }
        guard photoAlbums.count < SmartAlbum.countLimit else {
            alert = StudioMessage("studio.photoAlbumLimit", "最多可以建立 %@ 个相簿。", SmartAlbum.countLimit)
            return
        }
        let photos = collecting ? photosForAlbum : []
        let suggestion = freeAlbumName(stem: stem)
        platform.prompt(.init(
            kind: .newAlbum,
            title: collecting ? StudioMessage("studio.collectAlbum", "用所选 %@ 张照片新建相簿", photos.count) : StudioMessage("studio.newPhotoAlbum", "新建相簿"),
            message: StudioMessage("studio.newPhotoAlbumText", "照片仍留在各自的胶卷里，一张照片可以放进多个相簿。"),
            accept: StudioMessage("studio.create", "新建"),
            initialText: suggestion
        )) { [weak self] input in
            guard let self, let input else { return }
            Task { await self.createPhotoAlbum(named: input, photos: photos, stem: stem) }
        }
    }

    private func freeAlbumName(stem: String? = nil) -> StudioMessage {
        let names = Set(photoAlbums.map(\.name))
        let title = StudioMessage(native: stem ?? L10n.catalogueTitle("studio.photoAlbumName", fallback: "相簿"), key: "studio.photoAlbumName")
        let number = (1...).first { !names.contains("\(title.text) \($0)") }!
        return title + .literal(" \(number)")
    }

    private func albumName(_ text: String) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(SmartAlbum.nameLimit))
        return name.isEmpty ? nil : name
    }

    /// Opens the new album: an empty one says how to fill it.
    func createPhotoAlbum(named text: String, photos: [UUID] = [], stem: String? = nil) async {
        var album = PhotoAlbum(name: albumName(text) ?? freeAlbumName(stem: stem).text)
        album.add(photos)
        guard changePhotoAlbums(.init("studio.newPhotoAlbum", fallback: "新建相簿", subject: album.name), { $0.append(album) }) else { return }
        let notice = photos.isEmpty ? StudioMessage("studio.photoAlbumCreated", "已新建相簿“%@”", album.name)
            : StudioMessage("studio.photoAlbumFilled", "已新建相簿“%@”，放入 %@ 张照片", album.name, album.photos.count)
        await selectPhotoAlbum(album.id)
        answer(notice)
    }

    func renamePhotoAlbumWithPrompt(_ id: UUID) {
        guard canEditSideFile(.photoAlbums), let album = photoAlbums.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .renameAlbum,
            title: StudioMessage("studio.renamePhotoAlbum", "重命名相簿"),
            accept: StudioMessage("studio.rename", "重命名"),
            initialText: .literal(album.name)
        )) { [weak self] input in
            guard let self, let input, let name = albumName(input) else { return }
            guard changePhotoAlbums(.init("studio.renamePhotoAlbum", fallback: "重命名相簿", subject: name), { albums in
                if let index = albums.firstIndex(where: { $0.id == id }) { albums[index].name = name }
            }) else { return }
            statusNotice = StudioMessage("studio.photoAlbumRenamed", "相簿已重命名为“%@”", name)
        }
    }

    func deletePhotoAlbumWithConfirmation(_ id: UUID) {
        guard canEditSideFile(.photoAlbums), let album = photoAlbums.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .deleteAlbum,
            title: StudioMessage("studio.removePhotoAlbum", "删除相簿“%@”？", album.name),
            message: StudioMessage("studio.removePhotoAlbumText", "其中的照片仍留在各自的胶卷里。这一步可以撤销。"),
            accept: StudioMessage("studio.deleteAlbum", "删除相簿"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }
            Task { await self.deletePhotoAlbum(id) }
        }
    }

    func deletePhotoAlbum(_ id: UUID) async {
        guard let album = photoAlbums.first(where: { $0.id == id }) else { return }
        let isOpen = selectedPhotoAlbum?.id == id
        guard changePhotoAlbums(.init("studio.deleteAlbum", fallback: "删除相簿", subject: album.name), { $0.removeAll { $0.id == id } }) else { return }
        if isOpen { await selectSection(.allPhotos) }
        answer(StudioMessage("studio.photoAlbumDeleted", "已删除相簿“%@”", album.name))
    }

    /// New photos go to the end; what is in the album already stays in place.
    func addPhotos(_ ids: [UUID], toAlbum id: UUID) {
        guard !ids.isEmpty, let album = photoAlbums.first(where: { $0.id == id }) else { return }
        var changed = album
        changed.add(ids)
        let count = changed.photos.count - album.photos.count
        guard count > 0 else {
            statusNotice = StudioMessage("studio.inAlbumAlready", "照片已经在相簿“%@”里", album.name)
            return
        }
        guard changePhotoAlbums(.init("studio.addToAlbum", fallback: "加入相簿", subject: album.name), { albums in
            if let index = albums.firstIndex(where: { $0.id == id }) { albums[index] = changed }
        }) else { return }
        statusNotice = StudioMessage("studio.addedToAlbum", "已把 %@ 张照片加入相簿“%@”", count, album.name)
        if selectedPhotoAlbum?.id == id { Task { await loadThumbnails() } }
    }

    /// The menu shows a check mark where every selected photo is in the album,
    /// and takes them out again.
    func toggleAlbum(_ id: UUID) {
        guard let album = photoAlbums.first(where: { $0.id == id }) else { return }
        if albumHoldsSelection(album) { removePhotos(photosForAlbum, fromAlbum: id) } else { addPhotos(photosForAlbum, toAlbum: id) }
    }

    /// From the open album.
    func removeSelectionFromAlbum() {
        guard let album = selectedPhotoAlbum else { return }
        removePhotos(photosForAlbum, fromAlbum: album.id)
    }

    private func removePhotos(_ photos: [UUID], fromAlbum id: UUID) {
        guard let album = photoAlbums.first(where: { $0.id == id }) else { return }
        let ids = Set(photos).intersection(album.photos)
        let next = neighbour(ofRemoved: ids), isOpen = selectedPhotoAlbum?.id == id
        guard !ids.isEmpty, changePhotoAlbums(.init("studio.removeFromAlbum", fallback: "移出相簿", subject: album.name), { albums in
            if let index = albums.firstIndex(where: { $0.id == id }) { albums[index].photos.removeAll(where: ids.contains) }
        }) else { return }
        let notice = StudioMessage("studio.removedFromAlbum", "已把 %@ 张照片移出相簿“%@”", ids.count, album.name)
        if isOpen { refreshCollectionSelection(completionMessage: notice, selecting: next) } else { statusNotice = notice }
    }

    /// Versions of photos in the open album, made from it, follow their
    /// original. Part of the step that made them.
    func joinOpenAlbum(_ created: [(source: UUID, photo: UUID)]) {
        guard let album = selectedPhotoAlbum, canEditPhotoAlbums,
              let index = photoAlbums.firstIndex(where: { $0.id == album.id }) else { return }
        var photos = album.photos
        for (source, photo) in created {
            guard let place = photos.firstIndex(of: source), !photos.contains(photo) else { continue }
            photos.insert(photo, at: place + 1)
        }
        guard photos != album.photos else { return }
        photoAlbums[index].photos = photos
        savePhotoAlbums()
    }

    // MARK: The order

    /// The grid shows the open album in its own order.
    var showsAlbumOrder: Bool { selectedPhotoAlbum != nil && usesAlbumOrder }

    /// nil is the order of the album itself, which only an album has.
    func sort(by order: AssetSortOrder?) {
        if let order {
            if selectedPhotoAlbum != nil { usesAlbumOrder = false }
            sortOrder = order
        } else if selectedPhotoAlbum != nil {
            usesAlbumOrder = true
        }
    }

    /// Why the selected photos cannot be arranged. nil when they can.
    var arrangeRefusal: StudioMessage? {
        orderRefusal ?? (photosForAlbum.isEmpty ? StudioMessage("studio.selectFirst", "先选择一张照片") : nil)
    }

    private var orderRefusal: StudioMessage? {
        if selectedPhotoAlbum == nil { return StudioMessage("studio.arrangeInAlbum", "打开自建的相簿后才能排列照片") }
        if !usesAlbumOrder { return StudioMessage("studio.arrangeOrder", "先把照片排序改为“自定顺序”") }
        return canEditPhotoAlbums ? nil : libraryWriter.lockNotice ?? protectedSideFiles[storage.photoAlbums] ?? StudioMessage("studio.locked", "图库只读")
    }

    /// Past the next photo that is on screen: a filter hides photos, not the
    /// steps between those that are left.
    func arrange(_ step: AlbumStep) {
        guard arrangeRefusal == nil, let album = selectedPhotoAlbum else { return }
        let ids = Set(photosForAlbum), visible = filteredAssets.map(\.id)
        let chosen = visible.indices.filter { ids.contains(visible[$0]) }
        guard let first = chosen.first, let last = chosen.last else { return }
        let target: UUID?, after: Bool
        switch step {
        case .earlier: (target, after) = (visible[..<first].last ?? visible[first], false)
        case .later: (target, after) = (visible[(last + 1)...].first ?? visible[last], true)
        case .first: (target, after) = (album.photos.first, false)
        case .last: (target, after) = (nil, true)
        }
        // Several presses in a row are one step back.
        guard !place(ids, in: album, at: target, after: after, coalescing: "albumArrange") else { return }
        statusNotice = step == .earlier || step == .first ? StudioMessage("studio.arrangeFirst", "已经排在最前")
            : StudioMessage("studio.arrangeLast", "已经排在最后")
    }

    /// Dropped before or after a photo of the grid.
    func arrange(_ photos: [UUID], at target: UUID?, after: Bool) {
        guard let album = selectedPhotoAlbum, !photos.isEmpty else { return }
        if let orderRefusal {
            statusNotice = orderRefusal
            return
        }
        place(Set(photos), in: album, at: target, after: after)
    }

    @discardableResult
    private func place(_ ids: Set<UUID>, in album: PhotoAlbum, at target: UUID?, after: Bool, coalescing key: String? = nil) -> Bool {
        changePhotoAlbums(.init("studio.arrangeAlbum", fallback: "排列相簿", subject: album.name), coalescing: key) { albums in
            if let index = albums.firstIndex(where: { $0.id == album.id }) { albums[index].place(ids, at: target, after: after) }
        }
    }

    // MARK: Dropped on a roll

    /// The same as the command that moves photos. It asks only if something
    /// would look different, or if more photos have to come along.
    func movePhotos(_ ids: [UUID], toRoll id: UUID) async {
        guard selectedSection != .trash, let roll = activeRoll(id) else { return }
        if isBatchRunning {
            statusNotice = StudioMessage("studio.waitForBatch", "批量去色罩完成后再试")
            return
        }
        guard !isLibraryWriteProtected else {
            statusNotice = libraryWriter.lockNotice ?? StudioMessage("studio.locked", "图库只读")
            return
        }
        let photos = ids.compactMap(asset(withID:)).filter { $0.trashedAt == nil }
        guard !photos.isEmpty, moveDraft == nil else { return }
        let there = Set(roll.assets.map(\.id))
        guard !photos.allSatisfy({ there.contains($0.id) }) else {
            statusNotice = StudioMessage("studio.inRollAlready", "照片已经在“%@”里", roll.name)
            return
        }
        beginMove(photos)
        updateMove(to: id)
        guard let draft = moveDraft, draft.rollID == id, draft.warnings.isEmpty, draft.companions == 0 else { return }
        await applyMove()
    }

    // MARK: Storage

    func loadPhotoAlbums() {
        let url = storage.photoAlbums
        guard FileManager.default.fileExists(atPath: url.path) else {
            photoAlbums = []
            return
        }
        do {
            let document = try JSONDecoder().decode(PhotoAlbumDocument.self, from: Data(contentsOf: url))
            guard document.schemaVersion <= PhotoAlbumDocument.currentSchemaVersion else {
                throw PhotoAlbumStoreError.unsupportedSchema(document.schemaVersion)
            }
            photoAlbums = document.usable
        } catch {
            photoAlbums = []
            reportUnreadableSideFile(url, StudioMessage("studio.readPhotoAlbums", "相簿读取失败：") + .failure(error))
        }
    }
}
