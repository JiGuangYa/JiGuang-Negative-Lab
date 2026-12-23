import Foundation
import JNLCore

/// The densitometer over the preview. Nothing it measures changes a photo, so
/// it is neither saved nor part of the undo history.
package struct DensitometerSession: Equatable, Sendable {
    /// Under the pointer, relative to the picture on screen (top left).
    package fileprivate(set) var pointer: NormalizedPoint?
    /// The zone that is tinted in the picture.
    package fileprivate(set) var zone: Int?
    /// The share of the picture in each zone; empty until it is measured.
    package fileprivate(set) var zones: [Double] = []
}

/// A spot kept while editing, fixed to the scan like a dust spot, so it stays
/// on its subject when the photo is cropped, turned or levelled.
struct DensitometerMark: Identifiable, Equatable, Sendable {
    let id: UUID
    var point: NormalizedPoint
}

package struct DensitometerSpot: Identifiable, Hashable, Sendable {
    package let id: UUID
    /// Counted from one, in the order the spots were set.
    package let number: Int
    /// Relative to the picture on screen (top left). Outside 0...1 while the
    /// spot is cropped away.
    package let point: NormalizedPoint
    package let reading: DensityReading?
}

/// How far apart the thinnest and the densest spot are.
package struct DensitometerRange: Codable, Hashable, Sendable {
    package let zones: Int
    package let density: Double?
}

package struct DensitometerOverlayID: Hashable, Sendable {
    let zone: Int
    let picture: ObjectIdentifier
}

/// The pixels behind the readings, measured once for each render.
struct DensitometerPicture {
    let asset: UUID
    let image: StudioImage
    let raster: PrintRaster
}

struct DensitometerScan {
    struct Source: Equatable {
        let photo: PreviewSourceIdentity
        let flatField: UUID?
    }

    let source: Source
    let map: ScanMap?
}

package extension LibraryStore {
    static var maximumDensitometerSpots: Int { 8 }

    /// The readings describe the picture on screen, so they rest while a tool
    /// shows something else.
    var isDensitometerReady: Bool {
        showsDensitometer && !isSpatialEditing && !isEditingFilmAperture && !isComparing && lightbox == nil
            && previewShowsSelectedPhoto && densitometerPicture?.asset == selectedAssetID
    }

    func toggleDensitometer() {
        if showsDensitometer { return endDensitometer() }
        showsDensitometer = true
        refreshDensitometer()
        statusNotice = StudioMessage("studio.densitometerOn",
                                     L10n.catalogueTitle("studio.densitometerOn", fallback: "密度计已开启：指向画面读数，点按留下取样点"))
    }

    func endDensitometer() {
        guard showsDensitometer else { return }
        densitometerTask?.cancel()
        densitometerScanTask?.cancel()
        showsDensitometer = false
        densitometer = DensitometerSession()
        densitometerPicture = nil
        densitometerScan = nil
        statusNotice = StudioMessage("studio.densitometerOff", L10n.catalogueTitle("studio.densitometerOff", fallback: "密度计已关闭"))
    }

    /// `point` is relative to the picture on screen; nil when the pointer left.
    func moveDensitometer(to point: NormalizedPoint?) {
        guard showsDensitometer else { return }
        let inside = point.flatMap { (0...1).contains($0.x) && (0...1).contains($0.y) ? $0 : nil }
        if inside != densitometer.pointer { densitometer.pointer = inside }
    }

    var densitometerReading: DensityReading? {
        densitometer.pointer.flatMap { densityReading(at: $0) }
    }

    func densityReading(at display: NormalizedPoint) -> DensityReading? {
        guard isDensitometerReady, let picture = densitometerPicture?.raster,
              (0...1).contains(display.x), (0...1).contains(display.y) else { return nil }
        var density: RGBValue?
        if let base = densitometerBase?.light, let map = densitometerScan?.map,
           let light = map.light(at: previewCoordinateMapper.sourcePoint(forDisplayPoint: display)) {
            density = DensityReading.density(base: base, light: light)
        }
        return DensityReading(color: DensityReading.color(of: picture, at: display), density: density)
    }

    /// Zero of the density scale, and whether it is the film's own base.
    var densitometerBase: (light: RGBValue, origin: DensityFilmBaseOrigin)? {
        guard selectedAsset?.isConverted == true, let profile = activeDensityProfile else { return nil }
        return (profile.baseLinear, profile.filmBaseOrigin)
    }

    var densitometerSpots: [DensitometerSpot] {
        guard showsDensitometer, let selectedAssetID, let marks = densitometerMarks[selectedAssetID] else { return [] }
        let mapper = previewCoordinateMapper
        return marks.enumerated().map { index, mark in
            let point = mapper.displayPoint(forSourcePoint: mark.point)
            return DensitometerSpot(id: mark.id, number: index + 1, point: point, reading: densityReading(at: point))
        }
    }

    /// Between the readings of the spots on this photo.
    var densitometerRange: DensitometerRange? {
        let readings = densitometerSpots.compactMap(\.reading)
        guard readings.count > 1 else { return nil }
        let zones = readings.map(\.zone), densities = readings.compactMap(\.meanDensity)
        let density = densities.count > 1 ? densities.max()! - densities.min()! : nil
        return DensitometerRange(zones: zones.max()! - zones.min()!, density: density)
    }

    @discardableResult
    func addDensitometerSpot(at display: NormalizedPoint) -> UUID? {
        guard isDensitometerReady, let selectedAssetID,
              (0...1).contains(display.x), (0...1).contains(display.y) else { return nil }
        var marks = densitometerMarks[selectedAssetID] ?? []
        guard marks.count < Self.maximumDensitometerSpots else {
            statusNotice = StudioMessage("studio.densitometerFull",
                                         L10n.catalogueTitle("studio.densitometerFull", fallback: "每张照片最多 8 个取样点，请先移除一个"))
            return nil
        }
        let mark = DensitometerMark(id: UUID(), point: previewCoordinateMapper.sourcePoint(forDisplayPoint: display).clamped())
        marks.append(mark)
        densitometerMarks[selectedAssetID] = marks
        return mark.id
    }

    func moveDensitometerSpot(_ id: UUID, to display: NormalizedPoint) {
        guard isDensitometerReady, let selectedAssetID,
              let index = densitometerMarks[selectedAssetID]?.firstIndex(where: { $0.id == id }) else { return }
        let inside = NormalizedPoint(x: min(1, max(0, display.x)), y: min(1, max(0, display.y)))
        let point = previewCoordinateMapper.sourcePoint(forDisplayPoint: inside).clamped()
        densitometerMarks[selectedAssetID]?[index].point = point
    }

    func removeDensitometerSpot(_ id: UUID) {
        guard let selectedAssetID else { return }
        densitometerMarks[selectedAssetID]?.removeAll { $0.id == id }
    }

    func clearDensitometerSpots() {
        guard let selectedAssetID else { return }
        densitometerMarks[selectedAssetID] = nil
    }

    /// Shows where a zone lies in the picture. The same zone again hides it.
    func highlightDensitometerZone(_ zone: Int?) {
        guard showsDensitometer else { return }
        let shown = densitometer.zone
        densitometer.zone = zone.flatMap { (0..<ToneZone.count).contains($0) && $0 != shown ? $0 : nil }
    }

    /// The tinted areas as a picture of their own, for hosts that cannot
    /// paint them from the pixels they hold.
    func densitometerOverlay() async -> StudioImage? {
        guard isDensitometerReady, let zone = densitometer.zone, let raster = densitometerPicture?.raster else { return nil }
        let pixels = await Task.detached(priority: .userInitiated) { ToneZone.overlay(zone, of: raster) }.value
        return StudioImage(width: raster.width, height: raster.height, storage: pixels)
    }

    /// Changes when `densitometerOverlay()` would return something else.
    var densitometerOverlayID: DensitometerOverlayID? {
        guard isDensitometerReady, let zone = densitometer.zone, let picture = densitometerPicture else { return nil }
        return DensitometerOverlayID(zone: zone, picture: ObjectIdentifier(picture.image))
    }
}

extension LibraryStore {
    /// Runs after a new preview is on screen and when the instrument is
    /// switched on. The state of the store is complete by the time it reads.
    func refreshDensitometer() {
        guard showsDensitometer else { return }
        densitometerTask?.cancel()
        densitometerTask = Task { [weak self] in await self?.measureDensitometer() }
    }

    private func measureDensitometer() async {
        guard !Task.isCancelled, showsDensitometer, previewShowsSelectedPhoto,
              let image = previewImage, let asset = selectedAsset else { return }
        readScanForDensitometer(asset)
        guard densitometerPicture?.image !== image else { return }
        let engine = pipeline
        let result = await Task.detached(priority: .userInitiated) { () -> (raster: PrintRaster, zones: [Double])? in
            guard let raster = try? engine.raster(image) else { return nil }
            return (raster, ToneZone.shares(of: raster))
        }.value
        guard !Task.isCancelled, showsDensitometer, previewImage === image, let result else { return }
        densitometerPicture = DensitometerPicture(asset: asset.id, image: image, raster: result.raster)
        densitometer.zones = result.zones
    }

    /// The scan does not change with the adjustments, so one copy serves a
    /// whole editing session.
    private func readScanForDensitometer(_ asset: FilmAsset) {
        guard asset.isConverted, let photo = PreviewSourceIdentity(asset) else {
            densitometerScanTask?.cancel()
            densitometerScan = nil
            return
        }
        let flat = flatFieldProfile(for: asset)
        let source = DensitometerScan.Source(photo: photo, flatField: flat?.effectiveRenderRevision)
        guard densitometerScan?.source != source else { return }
        densitometerScanTask?.cancel()
        densitometerScan = DensitometerScan(source: source, map: nil)
        let engine = pipeline
        densitometerScanTask = Task { [weak self] in
            let map = try? await engine.scanMap(for: asset, flatFieldProfile: flat, longEdge: ScanMap.longEdge)
            guard !Task.isCancelled, let self, showsDensitometer, densitometerScan?.source == source else { return }
            densitometerScan = DensitometerScan(source: source, map: map)
        }
    }
}
