import Foundation
import JNLCore

/// What a photo is when it is dragged into another program.
package enum DragOutFormat: String, CaseIterable, Codable, Identifiable, Sendable {
    case share, recipe

    package var id: String { rawValue }

    package var title: String {
        self == .share ? L10n.catalogueTitle("windows.dragOut.share", fallback: "分享尺寸（JPEG，2048 px）")
            : L10n.catalogueTitle("windows.dragOut.recipe", fallback: "默认导出配方")
    }
}

/// How the drag that the platform ran ended.
package enum DragOutcome: Sendable, Equatable {
    case dropped, cancelled
    /// The button was up again before the files were ready.
    case released
    case failed(String)
}

package extension LibraryStore {
    static let dragOutDefaultsKey = "JNLDragOutFormat"

    /// Dragged photos keep the names and the signature of an export.
    internal var dragOutRecipe: ExportRecipe {
        guard dragOutFormat == .share else { return exportRecipe.normalized }
        var recipe = exportRecipe.adoptingEncoding(of: ExportRecipe(
            jpegQuality: 0.9, filenameSuffix: exportRecipe.filenameSuffix, maxLongEdge: Self.shareEdge
        ))
        recipe.frame = nil
        recipe.sharpening = nil
        return recipe.normalized
    }

    /// A selected photo takes the whole selection along. nil after telling
    /// why nothing can go.
    func photosToDrag(from id: UUID) -> [FilmAsset]? {
        guard selectedSection != .trash, let asset = asset(withID: id) else { return nil }
        guard let (photos, left) = shareable(selectedAssetIDs.contains(id) ? selectedAssets : [asset]) else { return nil }
        dragOutLeft = left
        guard dragOutRecipe.isNegativeMaster else { return photos }
        let negatives = photos.filter(\.canExportMaster)
        guard !negatives.isEmpty else {
            statusNotice = .skippedMasters(photos.count, includesDNG: dragOutRecipe.isLinearDNG)
            return nil
        }
        if negatives.count < photos.count {
            dragOutLeft += .literal(" · ") + .skippedMasters(photos.count - negatives.count, includesDNG: dragOutRecipe.isLinearDNG)
        }
        return negatives
    }

    func dragOutNames(_ photos: [FilmAsset]) -> [String] { sharedNames(photos, recipe: dragOutRecipe) }

    /// The files, if none of them has to be made first.
    func readyDragFiles(_ photos: [FilmAsset]) -> [URL]? {
        let recipe = dragOutRecipe, now = Date.now
        let files = zip(photos, sharedNames(photos, recipe: recipe, date: now)).compactMap {
            readyFile(for: $0, name: $1, recipe: recipe, withMetadata: true, date: now)
        }
        return files.count == photos.count ? files : nil
    }

    /// Makes the files, with progress and a way to cancel as for the
    /// clipboard. nil if that failed, which has been said by then.
    func dragOutFiles(_ photos: [FilmAsset]) async -> [URL]? {
        await withCheckedContinuation { waiting in
            prepareShare(photos, recipe: dragOutRecipe, withMetadata: true, failed: { waiting.resume(returning: nil) }) {
                waiting.resume(returning: $0)
            }
        }
    }

    /// For a platform that can only drag finished files: prepares them and
    /// starts the drag as soon as they are there, if the button is still down.
    func dragOut(_ id: UUID) {
        guard let photos = photosToDrag(from: id) else { return }
        isDragHeld = true
        prepareShare(photos, recipe: dragOutRecipe, withMetadata: true, failed: { [weak self] in self?.isDragHeld = false }) { [weak self] files in
            guard let self else { return }
            guard isDragHeld else { return endDragOut(.released, count: files.count) }
            noteDragOut(files)
            platform.dragOut(files) { [weak self] in self?.endDragOut($0, count: files.count) }
        }
    }

    /// The same, but only once the pointer is over another program. Until
    /// then the drag may end on a roll or an album.
    func dragOutWhenOutside(_ id: UUID) {
        if !isDragHeld, platform.isPointerOutside { dragOut(id) }
    }

    /// The pointer came back before the files were there.
    func returnDragOut() {
        guard isDragHeld else { return }
        guard !platform.isPointerOutside else { return releaseDragOut() }
        isDragHeld = false
        shareTask?.cancel()
        shareTask = nil
        shareNumber += 1
        sharePreparation = nil
        statusNotice = .empty
    }

    /// Why nothing of a drag could go to another program, without telling yet.
    func dragOutRefusal(from id: UUID) -> StudioMessage? {
        let before = statusNotice
        defer { statusNotice = before }
        return photosToDrag(from: id) == nil ? statusNotice : nil
    }

    /// The button went up. The files are still made, for the next try.
    func releaseDragOut() { isDragHeld = false }

    /// These are JNL's own photos, should they come back.
    func noteDragOut(_ files: [URL]) {
        draggedOut = Set(files.map(\.standardizedFileURL))
        draggedOutAt = nil
        isDraggingOut = true
    }

    /// The drag is over, but its files are still being made.
    func pauseDragOut() {
        isDraggingOut = false
        draggedOutAt = .now
    }

    func endDragOut(_ outcome: DragOutcome, count: Int) {
        isDragHeld = false
        draggedOutAt = .now
        isDraggingOut = false
        switch outcome {
        case .dropped: statusNotice = StudioMessage("studio.draggedOut", "已拖出 %@ 张照片", count) + dragOutLeft
        case .cancelled: statusNotice = .empty
        case .released: statusNotice = StudioMessage("studio.dragOutReady", "照片已准备好，再拖一次即可") + dragOutLeft
        case .failed(let reason): statusNotice = StudioMessage("studio.dragOutFailed", "没能拖出照片：%@", reason)
        }
    }

    /// A photo that was dragged out and let go over JNL is no new photo. The
    /// drop may arrive a little after the drag has ended.
    internal func isOwnDrag(_ url: URL) -> Bool {
        let url = url.standardizedFileURL
        if url.path.hasPrefix(platform.sharedFilesFolder.standardizedFileURL.path + "/") { return true }
        return draggedOut.contains(url) && (draggedOutAt.map { Date.now.timeIntervalSince($0) < 10 } ?? true)
    }
}
