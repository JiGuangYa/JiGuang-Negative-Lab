import Foundation
import JNLCore

/// What surrounds the photo while the workspace is hidden.
package enum LightboxBackdrop: String, Codable, CaseIterable, Identifiable, Sendable {
    case black
    /// Middle grey, so shadows and highlights are judged against neither.
    case gray

    package var id: String { rawValue }

    package var title: String {
        switch self {
        case .black: L10n.catalogueTitle("windows.lightbox.black", fallback: "纯黑")
        case .gray: L10n.catalogueTitle("windows.lightbox.gray", fallback: "中性灰")
        }
    }
}

package struct LightboxSettings: Codable, Equatable, Sendable {
    /// Seconds every photo stays.
    package static let intervals: [Double] = [2, 3, 5, 8, 15, 30]
    /// Screen pixels per picture pixel under the loupe.
    package static let loupeScales = [1, 2, 4]

    package var backdrop: LightboxBackdrop = .black
    package var showsDetails = true
    package var interval: Double = 5
    package var loops = true
    package var loupeScale = 1

    package init() {}

    /// A small scan already fills the screen beyond 100%, where the chosen
    /// scale would show less than the eye sees without the loupe.
    package static func magnification(_ scale: Int, fitted: Double) -> Int {
        max(scale, Int((fitted * 1.2).rounded(.up)))
    }

    /// Settings of a newer version may hold values this one does not offer.
    var normalized: Self {
        var result = self
        if !Self.intervals.contains(interval) { result.interval = 5 }
        if !Self.loupeScales.contains(loupeScale) { result.loupeScale = 1 }
        return result
    }
}

/// What marking a photo left on it, shown for a moment. With auto-advance the
/// next photo is already on screen by then.
package struct LightboxMark: Codable, Equatable, Sendable {
    /// Counts up, so the same mark twice is seen twice.
    package let number: Int
    package let filename: String
    package let rating: Int
    package let colorLabel: Int
    package let isFavorite: Bool
}

/// One photo at a time with everything else out of the way. Never saved.
package struct LightboxSession: Equatable, Sendable {
    /// The order is fixed when the lightbox opens: marking a photo must not
    /// move or hide the next one under a filter or a sort by rating.
    package fileprivate(set) var photos: [UUID]
    /// Several selected photos are looked through alone, and are selected
    /// again afterwards.
    fileprivate var selection: Set<UUID>?
    package fileprivate(set) var isSurvey = false
    package fileprivate(set) var isPlaying = false
    /// The negative in the place of the developed photo, until the next one.
    package internal(set) var showsOriginal = false
    package fileprivate(set) var mark: LightboxMark?
}

/// A neighbour rendered ahead, at the size of the preview.
struct LightboxPage {
    let render: ComparisonRender
    let image: StudioImage
}

extension StudioCommand {
    /// Commands for looking and marking. Every other one belongs to the
    /// workspace and brings it back first.
    var staysInLightbox: Bool {
        switch self {
        case .lightbox, .slideshow, .lightboxBackdrop, .lightboxDetails, .loupeScale,
             .previous, .next, .first, .last, .rate, .label, .favorite, .trash,
             .compare, .clipping, .convert, .copy, .paste, .reuse, .rotateLeft, .rotateRight, .flip,
             .cancelBatch, .cancelImport, .undo, .redo: true
        default: false
        }
    }
}

package extension LibraryStore {
    static let lightboxDefaultsKey = "JNLLightbox"

    internal static func storedLightboxSettings(_ defaults: UserDefaults) -> LightboxSettings {
        defaults.data(forKey: lightboxDefaultsKey)
            .flatMap { try? JSONDecoder().decode(LightboxSettings.self, from: $0).normalized } ?? LightboxSettings()
    }

    internal func lightboxSettingsDidChange(from old: LightboxSettings) {
        guard old != lightboxSettings else { return }
        platform.defaults.set(try? JSONEncoder().encode(lightboxSettings), forKey: Self.lightboxDefaultsKey)
        if old.interval != lightboxSettings.interval { runSlideshow() }
    }

    var canOpenLightbox: Bool {
        !filteredAssets.isEmpty && filmStripSplitDraft == nil && contactSheet == nil && recipe == nil && printMap == nil
            && !isShowingExportSetup && !isShowingExportQueue && !isShowingBatchFailures && !isShowingSelectivePaste
    }

    func toggleLightbox() {
        if lightbox == nil { openLightbox() } else { closeLightbox() }
    }

    var canSurvey: Bool {
        lightbox == nil && canOpenLightbox && selectedSection != .trash && (2...9).contains(selectedAssetCount)
    }

    func selectSurveyPhoto(_ id: UUID) {
        guard lightbox?.isSurvey == true, lightboxPhotos.contains(id) else { return }
        selectAssetWithoutWaiting(id)
    }

    func removeSurveyPhoto(_ id: UUID) {
        guard lightbox?.isSurvey == true, let index = lightboxPhotos.firstIndex(of: id) else { return }
        lightbox?.photos.removeAll { $0 == id }
        lightbox?.selection?.remove(id)
        let remaining = lightboxPhotos
        if selectedAssetID == id, !remaining.isEmpty { selectAssetWithoutWaiting(remaining[min(index, remaining.count - 1)]) }
        if remaining.count < 2 { closeLightbox() }
    }

    func openLightbox(playing: Bool = false, survey: Bool = false) {
        if survey && !canSurvey { return }
        guard lightbox == nil, canOpenLightbox else { return }
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        endComparison()
        endCastView()
        if isShowingOriginal { toggleOriginalPreview() }
        let visible = filteredAssets.map(\.id)
        let several = selectedAssetCount > 1 ? selectedAssetIDs : nil
        let photos = several.map { chosen in visible.filter(chosen.contains) } ?? visible
        guard let start = selectedAssetID.flatMap({ photos.contains($0) ? $0 : nil }) ?? photos.first else { return }
        lightbox = LightboxSession(photos: photos, selection: several, isSurvey: survey, isPlaying: !survey && playing && photos.count > 1)
        // Marks are for the photo on screen, not for the others selected.
        if selectedAssetID != start || several != nil { selectAssetWithoutWaiting(start) }
        lightboxDidShowPhoto()
    }

    func closeLightbox() {
        guard let session = lightbox else { return }
        slideshowTask?.cancel()
        slideshowTask = nil
        lightboxTask?.cancel()
        lightboxTask = nil
        lightbox = nil
        lightboxPages.removeAll()
        if let selection = session.selection, let id = selectedAssetID, selection.contains(id) {
            let visible = Set(filteredAssets.map(\.id))
            selectedAssetIDs = selection.intersection(visible).union([id])
        }
        // A mark in the lightbox may have hidden the photo from the grid.
        let visible = Set(filteredAssets.map(\.id))
        if let id = selectedAssetID, !visible.contains(id), let place = session.photos.firstIndex(of: id),
           let next = session.photos[place...].first(where: visible.contains) ?? session.photos[..<place].last(where: visible.contains) {
            selectAssetWithoutWaiting(next)
        }
    }

    // MARK: Going through the photos

    /// The photos to look through that still exist.
    var lightboxPhotos: [UUID] {
        (lightbox?.photos ?? []).filter { id in
            asset(withID: id).map { ($0.trashedAt != nil) == (selectedSection == .trash) } ?? false
        }
    }

    /// Counted from one.
    var lightboxPosition: Int? {
        selectedAssetID.flatMap { lightboxPhotos.firstIndex(of: $0) }.map { $0 + 1 }
    }

    private func lightboxNeighbour(_ offset: Int) -> UUID? {
        let photos = lightboxPhotos
        guard let index = selectedAssetID.flatMap({ photos.firstIndex(of: $0) }) else { return nil }
        if photos.indices.contains(index + offset) { return photos[index + offset] }
        // A slideshow that starts over needs the first photo after the last.
        guard lightbox?.isPlaying == true, lightboxSettings.loops, offset == 1, photos.count > 1 else { return nil }
        return photos.first
    }

    internal var hasLightboxPrevious: Bool { lightboxPosition.map { $0 > 1 } ?? false }
    internal var hasLightboxNext: Bool { lightboxPosition.map { $0 < lightboxPhotos.count } ?? false }

    internal func stepLightbox(_ offset: Int) {
        let photos = lightboxPhotos
        guard let index = lightboxPosition.map({ $0 - 1 }), photos.indices.contains(index + offset) else { return }
        selectAssetWithoutWaiting(photos[index + offset])
    }

    internal func showLightboxBoundary(last: Bool) {
        let photos = lightboxPhotos
        guard let id = last ? photos.last : photos.first, id != selectedAssetID else { return }
        selectAssetWithoutWaiting(id)
    }

    /// The photo after the one that goes, or the one before the last.
    internal func trashInLightbox() {
        let survey = lightbox?.isSurvey == true
        let next = hasLightboxNext ? lightboxNeighbour(1) : lightboxNeighbour(-1)
        moveSelectionToTrash()
        if let next { selectAssetWithoutWaiting(next) } else { closeLightbox() }
        if survey && lightboxPhotos.count < 2 { closeLightbox() }
    }

    /// Several facts about the frame, the film first.
    func lightboxDetails(for asset: FilmAsset) -> [String] {
        let facts = exportMetadata(for: asset)
        let film = facts.filmStock.map { stock in facts.ratedISO.map { "\(stock) @ \($0)" } ?? stock }
            ?? facts.ratedISO.map { "ISO \($0)" }
        return [facts.rollName, film, facts.filmCamera, facts.filmLens].compactMap { $0 }.filter { !$0.isEmpty }
    }

    // MARK: Marking

    /// The photo to continue with after a mark, found before the mark changes
    /// what is visible and in which order.
    private var photoAfterMarking: UUID? {
        guard platform.defaults.bool(forKey: AutoAdvance.defaultsKey), selectedAssetCount == 1 else { return nil }
        return lightbox == nil ? nextVisibleAssetID : hasLightboxNext ? lightboxNeighbour(1) : nil
    }

    /// Rates, labels or favours the selection and goes on if that is wanted.
    @discardableResult
    func mark(with commands: [StudioCommand], advancing: Bool = true) -> Bool {
        guard commands.contains(where: { canPerform($0, source: .keyboard) }) else { return false }
        let next = advancing ? photoAfterMarking : nil
        for command in commands { perform(command, source: .keyboard) }
        if let session = lightbox, let asset = selectedAsset {
            lightbox?.mark = LightboxMark(number: (session.mark?.number ?? 0) + 1, filename: asset.filename,
                                          rating: asset.rating, colorLabel: asset.colorLabel, isFavorite: asset.isFavorite)
        }
        if let next, lightbox != nil || filteredAssets.contains(where: { $0.id == next }) {
            selectAssetWithoutWaiting(next)
        }
        return true
    }

    // MARK: Slideshow

    func toggleSlideshow() {
        guard let session = lightbox else { return openLightbox(playing: true) }
        guard session.isPlaying || lightboxPhotos.count > 1 else { return }
        lightbox?.isPlaying.toggle()
        // Pressing play on the last photo starts over.
        if lightbox?.isPlaying == true, !lightboxSettings.loops, !hasLightboxNext {
            showLightboxBoundary(last: false)
        }
        runSlideshow()
    }

    /// Every photo gets its full time from the moment it is on screen, also
    /// if somebody browses in between.
    internal func runSlideshow() {
        slideshowTask?.cancel()
        slideshowTask = nil
        guard lightbox?.isPlaying == true else { return }
        let interval = lightboxSettings.interval
        slideshowTask = Task { [weak self] in
            await self?.lightboxPhotoIsShown()
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, let self, lightbox?.isPlaying == true else { return }
            if let next = lightboxNeighbour(1) { selectAssetWithoutWaiting(next) } else { lightbox?.isPlaying = false }
        }
    }

    // MARK: Pictures

    /// What is on screen. The original keeps the framing of the photo, so
    /// both change places without a jump.
    var lightboxRender: ComparisonRender? {
        selectedAsset.flatMap { comparisonRender(lightbox?.showsOriginal == true ? .original : nil, for: $0) }
    }

    /// The best picture of the developed photo that is ready.
    var lightboxImage: StudioImage? {
        guard let asset = selectedAsset, !isSourceMissing(asset) else { return nil }
        if previewAssetID == asset.id, let previewImage { return previewImage }
        return lightboxPage(for: asset)
    }

    /// The picture rendered ahead, unless the photo was changed since.
    func lightboxPage(for asset: FilmAsset) -> StudioImage? {
        guard let page = lightboxPages[asset.id], page.render == comparisonRender(nil, for: asset) else { return nil }
        return page.image
    }

    /// Going back shows the picture that was just there.
    internal func lightboxWillLeavePhoto(_ id: UUID?) {
        guard lightbox != nil, let id, let asset = asset(withID: id), previewIsCurrent(for: asset),
              !renderedPreviewGeometry.isOriginal, let previewImage, let render = comparisonRender(nil, for: asset)
        else { return }
        lightboxPages[id] = LightboxPage(render: render, image: previewImage)
    }

    internal func lightboxDidShowPhoto() {
        guard let session = lightbox else { return }
        if session.showsOriginal { lightbox?.showsOriginal = false }
        if let id = selectedAssetID {
            if session.isSurvey && !session.photos.contains(id) {
                Task { [weak self] in
                    guard let self, lightbox?.isSurvey == true, selectedAssetID == id else { return }
                    closeLightbox()
                }
                return
            }
            if !session.photos.contains(id) {
                // An import or an undo opened something else.
                let visible = filteredAssets.map(\.id)
                lightbox?.photos = visible.contains(id) ? visible : [id]
                lightbox?.selection = nil
            }
        } else {
            // Moving to the trash is between two photos at this point.
            Task { [weak self] in
                guard let self, lightbox != nil, selectedAssetID == nil else { return }
                closeLightbox()
            }
            return
        }
        runSlideshow()
        if !session.isSurvey { renderLightboxNeighbours() }
    }

    /// The selection schedules its preview on the next turn and may wait for
    /// thumbnails first, so there is not always a task to wait for.
    private func lightboxPhotoIsShown() async {
        repeat {
            try? await Task.sleep(for: .milliseconds(20))
            await awaitPreview()
            guard let asset = selectedAsset, !isSourceMissing(asset), reportedPreviewFailure == nil else { return }
        } while !Task.isCancelled && (!previewShowsSelectedPhoto || isRendering)
    }

    /// Browsing shows the next photo at once if it is rendered already. The
    /// one on screen comes first.
    private func renderLightboxNeighbours() {
        lightboxTask?.cancel()
        let wanted = [1, -1, 2].compactMap(lightboxNeighbour)
        lightboxPages = lightboxPages.filter { wanted.contains($0.key) || $0.key == selectedAssetID }
        lightboxTask = Task { [weak self] in
            await self?.lightboxPhotoIsShown()
            for id in wanted {
                guard !Task.isCancelled, let self, lightbox != nil else { return }
                guard let asset = asset(withID: id), !isSourceMissing(asset), lightboxPage(for: asset) == nil,
                      let render = comparisonRender(nil, for: asset) else { continue }
                let edge = PreviewQuality.current(in: platform.defaults).maxDimension
                guard let image = try? await comparisonImage(render, maxDimension: edge) else { continue }
                guard !Task.isCancelled, lightbox != nil else { return }
                lightboxPages[id] = LightboxPage(render: render, image: image)
            }
        }
    }
}
