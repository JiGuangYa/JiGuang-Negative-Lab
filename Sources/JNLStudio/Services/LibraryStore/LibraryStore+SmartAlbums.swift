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

    var albumEditRefusal: StudioMessage? {
        if isLibraryWriteProtected { return libraryWriter.lockNotice ?? StudioMessage("studio.locked", "图库只读") }
        return protectedSideFiles[storage.smartAlbums]
    }

    var canEditAlbums: Bool { albumEditRefusal == nil }

    /// The search and the filter in use are the best guess at what the album
    /// should hold.
    func newAlbum(rules given: [SmartAlbumRule] = []) {
        guard canEditSideFile(.albums), canEditAlbums else { return }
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
        if libraryFilter.lockedOnly == true { rules.append(.init(.state, .equals, SmartAlbumState.locked.rawValue)) }
        if libraryFilter.developmentState != .any {
            rules.append(.init(.state, libraryFilter.developmentState == .converted ? .equals : .differs, SmartAlbumState.converted.rawValue))
        }
        if let state = libraryFilter.exportState {
            rules.append(.init(.state, .equals, (state == .never ? SmartAlbumState.unexported : state == .current ? .exported : .outdated).rawValue))
        }
        let search = searchRules()
        rules = search.rules + rules
        var seen = Set<[String]>(), leftOut = search.leftOut
        rules = rules.filter { seen.insert([$0.field.rawValue, $0.comparison.rawValue, $0.value]).inserted }
        leftOut += rules.dropFirst(SmartAlbum.ruleLimit).map(\.summary)
        rules = Array(rules.prefix(SmartAlbum.ruleLimit))
        if rules.isEmpty { rules = [.init(.rating)] }
        albumDraft = SmartAlbumDraft(album: SmartAlbum(rules: rules), isNew: true, leftOut: leftOut)
    }

    /// The search as rules, together with the collection it looked through.
    /// A search reads some words more generously than a rule does, so every
    /// doubtful rule is tried on the library first.
    private func searchRules() -> (rules: [SmartAlbumRule], leftOut: [String]) {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, selectedSection != .trash else { return ([], []) }
        let search = LibrarySearch(query)
        var rules = [SmartAlbumRule](), leftOut = [String]()
        switch selectedSection {
        case .roll: if let roll = selectedRoll { rules.append(.init(.roll, .equals, roll.name)) }
        case .favorites: rules.append(.init(.favorite, .equals))
        case .unconverted: rules.append(.init(.state, .differs, SmartAlbumState.converted.rawValue))
        case .recentlyEdited: rules.append(.init(.state, .equals, SmartAlbumState.edited.rawValue))
        case .missingOriginals: rules.append(.init(.state, .equals, SmartAlbumState.offline.rawValue))
        case .recentImports: rules.append(.init(.imported, .within, "7"))
        case .smartAlbum:
            if let album = selectedAlbum {
                if album.matchesAll || album.rules.count == 1 { rules += album.rules.filter(\.isComplete) } else { leftOut.append(album.name) }
            } else if let album = selectedPhotoAlbum {
                // No rule can name what was put there by hand.
                leftOut.append(album.name)
            }
        case .allPhotos, .trash: break
        }
        // A new album has rules of its own.
        rules = rules.map { .init($0.field, $0.comparison, $0.value) }

        let scope = selectedSection == .roll ? selectedRoll.map { [$0] } ?? [] : activeRolls
        func found(_ search: LibrarySearch) -> Set<UUID> {
            Set(scope.flatMap { roll in
                let matches = search.matcher(in: roll, isMissing: isSourceMissing, exportState: exportState)
                return roll.assets.lazy.filter { $0.trashedAt == nil && matches($0) }.map(\.id)
            })
        }
        func found(_ rule: SmartAlbumRule) -> Set<UUID> {
            Set(scope.flatMap { roll in
                let matches = SmartAlbum(rules: [rule]).matcher(in: roll, isMissing: isSourceMissing, exportState: exportState)
                return roll.assets.lazy.filter { $0.trashedAt == nil && matches($0) }.map(\.id)
            })
        }
        for (rule, excluded, text) in search.rules {
            guard excluded else {
                rules.append(rule)
                continue
            }
            let all = Set(scope.flatMap(\.assets).filter { $0.trashedAt == nil }.map(\.id))
            let opposite = rule.opposite
            if let opposite { rules.append(opposite) }
            if opposite.map({ found($0) != all.subtracting(found(rule)) }) ?? true { leftOut.append(text) }
        }
        for phrase in search.phrases {
            func names(_ field: KeyPath<FilmRoll, String>) -> Bool {
                activeRolls.contains { $0[keyPath: field].compare(phrase, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }
            }
            let named: SmartAlbumField = names(\.name) ? .roll : names(\.filmStock) ? .stock : .filename
            let wanted = found(LibrarySearch(phrase: phrase))
            var candidates = [named, .filename, .roll, .stock, .camera, .lens, .place, .note, .sleeve, .developer, .lab]
                .map { SmartAlbumRule($0, .contains, phrase) }
            candidates.append(.init(.date, .equals, phrase))
            if let number = phrase.split(separator: " ").last { candidates.append(.init(.iso, .equals, String(number))) }
            candidates = candidates.filter { $0.isComplete && $0.value.count <= SmartAlbumRule.valueLimit }
            let exact = wanted.isEmpty ? candidates.first : candidates.first { found($0) == wanted }
            if exact == nil { leftOut.append(phrase) }
            // Part of the photos is a better start than all of them.
            if let rule = exact ?? candidates.first(where: { !found($0).isEmpty }) { rules.append(rule) }
        }
        return (rules, leftOut)
    }

    func editAlbum(_ id: UUID) {
        guard canEditSideFile(.albums), canEditAlbums, let album = smartAlbums.first(where: { $0.id == id }) else { return }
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

    var canSaveAlbumDraft: Bool { canEditAlbums && albumDraft?.album.rules.contains(where: \.isComplete) == true }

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
        case .place: photos.map { $0.record?.place ?? $0.record?.trackPlace }
        default: []
        }
        return Set(found.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Opens the album, so that the result of the rules is on screen.
    @discardableResult
    func saveAlbumDraft(name suggested: String? = nil) async -> Bool {
        guard let draft = albumDraft, canSaveAlbumDraft, canEditSideFile(.albums) else { return false }
        var album = draft.album
        album.rules.removeAll { !$0.isComplete }
        album.name = album.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if album.name.isEmpty { album.name = String((suggested ?? album.suggestedName).prefix(SmartAlbum.nameLimit)) }
        let previous = smartAlbums.first { $0.id == album.id }
        guard draft.isNew == (previous == nil) else { return false }
        if previous != album {
            let action: EditAction
            if let previous {
                action = previous.rules == album.rules && previous.matchesAll == album.matchesAll
                    ? .init("history.renameSmartAlbum", fallback: "重命名智能相簿", subject: album.name)
                    : .init("history.editSmartAlbum", fallback: "编辑智能相簿", subject: album.name)
            } else {
                guard smartAlbums.count < SmartAlbum.countLimit else { return false }
                action = .init("history.newSmartAlbum", fallback: "新建智能相簿", subject: album.name)
            }
            guard changeAlbum(album.id, to: album, action: action) else { return false }
        }
        albumDraft = nil
        let message = StudioMessage("studio.albumSaved", "已保存智能相簿“%@”", album.name)
        statusNotice = message
        await selectAlbum(album.id)
        repeatAnswer(message)
        return true
    }

    func deleteAlbumWithConfirmation(_ id: UUID) {
        guard canEditSideFile(.albums), canEditAlbums, let album = smartAlbums.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .deleteAlbum,
            title: StudioMessage("studio.removeAlbum", "删除智能相簿“%@”？", album.name),
            message: StudioMessage("studio.removeAlbumText", "只删除相簿的条件，其中的照片仍留在各自的胶卷里。"),
            accept: StudioMessage("studio.deleteAlbum", "删除相簿"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil, smartAlbums.first(where: { $0.id == id }) == album else { return }
            removeAlbum(album)
        }
    }

    func deleteAlbum(_ id: UUID) async {
        guard let album = smartAlbums.first(where: { $0.id == id }) else { return }
        removeAlbum(album)
    }

    private func removeAlbum(_ album: SmartAlbum) {
        let id = album.id, open = selectedAlbum?.id == album.id
        let action = EditAction("history.deleteSmartAlbum", fallback: "删除智能相簿", subject: album.name)
        guard changeAlbum(id, to: nil, action: action) else { return }
        if albumDraft?.album.id == id { albumDraft = nil }
        let message = StudioMessage("studio.albumDeleted", "已删除智能相簿“%@”", album.name)
        if open {
            // Keep the current filter and selection when the collection goes away.
            restoreSelection(undoSelection)
            answer(message)
        } else {
            if selectedAlbumID == id { selectedAlbumID = nil }
            statusNotice = message
        }
    }

    // MARK: Storage

    private func replacingAlbum(_ id: UUID, with album: SmartAlbum?) -> [SmartAlbum] {
        var staged = smartAlbums
        if let index = staged.firstIndex(where: { $0.id == id }) {
            if let album { staged[index] = album }
            else { staged.remove(at: index) }
        } else if let album { staged.append(album) }
        return staged.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The initial write is transactional. Failure leaves the draft, history
    /// (including redo), selection and the last committed catalog untouched.
    private func changeAlbum(_ id: UUID, to album: SmartAlbum?, action: EditAction) -> Bool {
        let staged = replacingAlbum(id, with: album)
        guard canEditAlbums, saveSideFile(SmartAlbumDocument(albums: staged), as: .albums) else { return false }
        recordAlbumChange(id, action: action, deleting: album == nil)
        smartAlbums = staged
        return true
    }

    /// Only this album and the selection belong to the step. In particular a
    /// batch can finish, photos can arrive and the export queue can advance.
    private func recordAlbumChange(_ id: UUID, action: EditAction, deleting: Bool, step: Int? = nil) {
        lastUndoCoalescingKey = nil
        guard let undoManager else { return }
        let before = smartAlbums.first { $0.id == id }
        var selection = undoSelection
        // Undo of removal keeps browsing All Photos, as before. The same
        // photos remain selected and the restored album is in the sidebar.
        if deleting && selection.selectedAlbumID == id {
            selection.selectedAlbumID = nil
            if selection.selectedSection == .smartAlbum { selection.selectedSection = .allPhotos }
        }
        if !deleting && undoManager.isUndoing {
            // Redo of a save opens the album again, even if a later removal
            // left the user browsing All Photos.
            selection.selectedSection = .smartAlbum
            selection.selectedAlbumID = id
        }
        let position = step ?? recordStep(action)
        undoManager.record(self, named: action) { store in
            let undoing = store.undoManager?.isUndoing == true
            store.recordAlbumChange(id, action: action, deleting: deleting, step: position)
            store.editPosition = undoing ? position - 1 : position
            if store.albumDraft?.album.id == id { store.albumDraft = nil }
            store.smartAlbums = store.replacingAlbum(id, with: before)
            store.restoreSelection(selection)
            // An inverse already belongs to the other stack. As for hand-
            // filled albums, a failed write stays dirty until the next flush.
            store.unwrittenSideFiles.insert(.albums)
            let saved = store.saveSideFile(SmartAlbumDocument(albums: store.smartAlbums), as: .albums)
            let message = saved ? StudioMessage.history(undoing, action) : store.statusNotice
            if store.isJumpingHistory { store.statusNotice = message }
            else { store.answer(message) }
        }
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
