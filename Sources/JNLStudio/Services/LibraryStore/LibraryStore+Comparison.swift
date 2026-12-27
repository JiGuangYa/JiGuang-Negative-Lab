import Foundation
import JNLCore

/// What the selected photo is compared with.
package enum ComparisonReference: Hashable, Sendable {
    case original
    case snapshot(UUID)
    case preset(UUID)
    case photo(UUID)

    /// The web host names the reference in its pixel requests.
    package init?(token: String) {
        if token == "original" { self = .original; return }
        let parts = token.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "snapshot": self = .snapshot(id)
        case "preset": self = .preset(id)
        case "photo": self = .photo(id)
        default: return nil
        }
    }
}

package enum ComparisonLayout: String, Codable, CaseIterable, Sendable {
    /// One picture at a time, flipped in place.
    case flip
    /// Both pictures in the same place, divided by a draggable line.
    case wipe
    case sideBySide
}

package struct PreviewComparison: Hashable, Sendable {
    package var layout: ComparisonLayout
    package var reference: ComparisonReference
    /// Zoom and pan of the two panes move together.
    package var isLinked = true
    /// Exchanges the sides, or shows the reference while flipping.
    package var isSwapped = false

    package init(layout: ComparisonLayout, reference: ComparisonReference) {
        self.layout = layout
        self.reference = reference
    }
}

/// One picture of a comparison. Equal values render to equal pixels.
package struct ComparisonRender: Equatable {
    package let asset: FilmAsset
    package let isOriginal: Bool
    let fingerprint: ThumbnailRenderFingerprint

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.asset.id == rhs.asset.id && lhs.isOriginal == rhs.isOriginal && lhs.fingerprint == rhs.fingerprint
    }
}

package extension LibraryStore {
    /// Tools draw on the selected photo's own preview, so they suspend a
    /// comparison. It returns when the tool is finished.
    var isComparing: Bool {
        comparison != nil && !isSpatialEditing && !isEditingFilmAperture && canDevelopSelection
    }

    var canCompare: Bool { canDevelopSelection && !isPhotoWaiting }

    func toggleComparison(_ layout: ComparisonLayout) {
        if isComparing, comparison?.layout == layout { endComparison() } else { beginComparison(layout) }
    }

    func beginComparison(_ layout: ComparisonLayout, with reference: ComparisonReference? = nil) {
        guard canCompare else { return }
        endCastView()
        finishSpatialEditing(silent: true)
        isEditingFilmAperture = false
        if isShowingOriginal {
            isShowingOriginal = false
            schedulePreviewRender()
        }
        if let reference {
            comparison = PreviewComparison(layout: layout, reference: reference)
        } else if var current = comparison {
            current.layout = layout
            current.isSwapped = false
            // Two different photos have nothing to wipe between, so asking
            // for a wipe goes back to before and after.
            if layout == .wipe, !allowsOverlay(current.reference) { current.reference = .original }
            comparison = current
        } else {
            // Two frames of one scene side by side; one frame before and
            // after its development behind the wipe.
            let other = layout == .sideBySide ? defaultComparisonPhoto.map { ComparisonReference.photo($0.id) } : nil
            comparison = PreviewComparison(layout: layout, reference: other ?? .original)
        }
        if let current = comparison, !allowsOverlay(current.reference), current.layout == .wipe {
            comparison?.layout = .sideBySide
        }
    }

    func endComparison() { comparison = nil }

    func setComparisonReference(_ reference: ComparisonReference) {
        guard comparison != nil else { return }
        comparison?.reference = reference
        if comparison?.layout == .wipe, !allowsOverlay(reference) { comparison?.layout = .sideBySide }
    }

    /// The reference photo becomes the one being edited, and the photo that
    /// was being edited stays pinned beside it, in the same places.
    func activateComparisonPhoto() {
        guard isComparing, case .photo(let id)? = comparisonReference, let previous = selectedAssetID,
              filteredAssets.contains(where: { $0.id == id }) else { return }
        comparison?.reference = .photo(previous)
        comparison?.isSwapped.toggle()
        selectAssetWithoutWaiting(id)
    }

    /// The stored reference if it still exists for the selected photo.
    var comparisonReference: ComparisonReference? {
        guard let comparison, let asset = selectedAsset else { return nil }
        switch comparison.reference {
        case .original: return .original
        case .snapshot(let id): return asset.snapshots?.contains { $0.id == id } == true ? comparison.reference : .original
        case .preset(let id): return developmentPreset(withID: id) != nil ? comparison.reference : .original
        case .photo(let id):
            if id != asset.id, let other = self.asset(withID: id), other.trashedAt == nil, !isSourceMissing(other) {
                return comparison.reference
            }
            // Browsing onto the pinned photo itself pairs it with a neighbour.
            return defaultComparisonPhoto.map { .photo($0.id) } ?? .original
        }
    }

    var comparisonLayout: ComparisonLayout? {
        guard let comparison, let reference = comparisonReference else { return nil }
        return comparison.layout == .wipe && !allowsOverlay(reference) ? .sideBySide : comparison.layout
    }

    /// A wipe only makes sense for pictures of the same frame.
    func allowsOverlay(_ reference: ComparisonReference) -> Bool {
        guard case .photo(let id) = reference else { return true }
        guard let asset = selectedAsset, let other = self.asset(withID: id) else { return false }
        return other.url == asset.url && other.sourceCrop == asset.sourceCrop
    }

    /// Before and after read left to right. A second photo sits on the right
    /// of the selected one until the sides are exchanged.
    var comparisonShowsReferenceFirst: Bool {
        var first = true
        if case .photo? = comparisonReference { first = false }
        return first != (comparison?.isSwapped == true)
    }

    /// Another selected photo first, then the next or previous one.
    var defaultComparisonPhoto: FilmAsset? { comparisonPhotos.first }

    var comparisonPhotos: [FilmAsset] {
        guard let id = selectedAssetID else { return [] }
        var result = selectedAssets.filter { $0.id != id }
        if let asset = selectedAsset { result += copyFamily(of: asset).filter { $0.id != id } }
        let visible = filteredAssets
        if let index = visible.firstIndex(where: { $0.id == id }) {
            for neighbour in [index + 1, index - 1] where visible.indices.contains(neighbour) {
                result.append(visible[neighbour])
            }
        }
        if case .photo(let pinned)? = comparison?.reference, pinned != id, let asset = asset(withID: pinned) {
            result.append(asset)
        }
        var seen = Set<UUID>()
        return result.filter { seen.insert($0.id).inserted && !isSourceMissing($0) && $0.trashedAt == nil }
    }

    func title(for reference: ComparisonReference) -> String {
        switch reference {
        case .original: L10n.catalogueTitle("compare.original", fallback: "原片")
        case .snapshot(let id): selectedSnapshots.first { $0.id == id }?.name ?? ""
        case .preset(let id): developmentPreset(withID: id)?.name ?? ""
        case .photo(let id): asset(withID: id)?.filename ?? ""
        }
    }

    // MARK: Pixels

    /// Both sides show the same part of the negative: a snapshot, a preset or
    /// the original takes over the current framing, aperture and dust repairs,
    /// so the only difference left is the development.
    func comparisonRender(_ reference: ComparisonReference?, for asset: FilmAsset) -> ComparisonRender? {
        var variant = asset
        var original = false
        switch reference {
        case nil: break
        case .photo(let id):
            guard let other = self.asset(withID: id) else { return nil }
            variant = other
        case .original:
            original = true
            variant.isConverted = false
            variant.isSlide = nil
            variant.adjustments = FilmAdjustments.neutral.withFraming(of: asset.adjustments)
            variant.adjustments.healSpots = nil
        case .snapshot(let id):
            guard let snapshot = asset.snapshots?.first(where: { $0.id == id }) else { return nil }
            variant.isConverted = snapshot.isConverted
            variant.isSlide = snapshot.isSlide
            variant.adjustments = snapshot.adjustments.withFraming(of: asset.adjustments)
        case .preset(let id):
            guard let preset = developmentPreset(withID: id) else { return nil }
            variant.markDeveloped()
            variant.takeLook(asset.adjustments.applyingPreset(preset.adjustments))
        }
        variant.snapshots = nil
        if reference != nil, variant.id == asset.id {
            variant.adjustments.removeUnavailableColorLook(in: customColorLooks)
            variant.adjustments.preserveSprockets = asset.isConverted ? asset.adjustments.preserveSprockets : true
            if asset.isConverted, !variant.isConverted {
                if asset.adjustments.preserveSprockets {
                    // The developed frame keeps its film edge and only masks
                    // the picture. The negative has no mask to compare.
                    variant.adjustments.crop = nil
                } else if asset.adjustments.geometryOrder != nil {
                    variant.adjustments.showOnly(asset.framing(aspect: scanAspect(of: asset)))
                } else if let aperture = asset.filmAnalysis?.effectiveAperture.clamped(),
                          aperture.width > 0, aperture.height > 0 {
                    let frame = asset.sourceCrop?.clamped() ?? NormalizedRect(x: 0, y: 0, width: 1, height: 1)
                    variant.sourceCrop = NormalizedRect(
                        x: frame.x + aperture.x * frame.width, y: frame.y + aperture.y * frame.height,
                        width: aperture.width * frame.width, height: aperture.height * frame.height
                    )
                }
            }
        }
        return ComparisonRender(asset: variant, isOriginal: original,
                                fingerprint: thumbnailFingerprint(for: variant, original: original))
    }

    /// The photo itself, so that a comparison can be zoomed. `finished` puts it
    /// into the film edge of its roll, like the exported file.
    func comparisonImage(_ render: ComparisonRender, maxDimension: CGFloat, finished: Bool = false) async throws -> StudioImage {
        let asset = render.asset
        return try await detailPipeline.mounting(finished ? filmEdge(around: asset) : nil) {
            try await detailPipeline.thumbnail(
                for: asset, colorLook: colorLook(for: asset),
                flatFieldProfile: render.isOriginal ? nil : flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: maxDimension
            )
        }
    }

    /// `rect` is normalized to the displayed picture with a top-left origin.
    func comparisonDetail(_ render: ComparisonRender, targetLongEdge: CGFloat, rect: CGRect)
        async throws -> StudioDetailRegion<StudioImage> {
        let asset = render.asset
        return try await detailPipeline.detailRegion(
            for: asset, colorLook: colorLook(for: asset),
            flatFieldProfile: render.isOriginal ? nil : flatFieldProfile(for: asset),
            rollDensityReference: renderedRollDensityReference(for: asset),
            maxDimension: targetLongEdge, rect: rect, allowFallback: false
        )
    }

    /// The size of the finished picture at 100%.
    func comparisonPixelSize(_ render: ComparisonRender) async -> CGSize {
        let tags = await detailPipeline.metadata(for: render.asset.url).oriented(for: render.asset)
        return StudioGeometry.detailPixelSize(metadata: tags, asset: render.asset)
    }
}

private extension FilmAdjustments {
    /// Cuts an undeveloped scan, which has no film frame of its own, to the
    /// picture that a developed one shows.
    mutating func showOnly(_ framing: ScanFraming) {
        let turns = rotationQuarterTurns ?? 0, isFlipped = isHorizontallyFlipped == true
        let frame = framing.aperture.verticallyFlipped().oriented(quarterTurns: turns, horizontallyFlipped: isFlipped)
        let upright = framing.aspect(of: framing.aperture)
        let part = crop?.resolvedRect(frameAspect: turns % 2 == 0 ? upright : 1 / upright) ?? .wholeFrame
        geometryOrder = .wholeScan
        crop = FrameCrop(aspect: .free, orientation: crop?.orientation ?? .landscape, rect: NormalizedRect(
            x: frame.x + part.x * frame.width, y: frame.y + part.y * frame.height,
            width: part.width * frame.width, height: part.height * frame.height))
    }
}
