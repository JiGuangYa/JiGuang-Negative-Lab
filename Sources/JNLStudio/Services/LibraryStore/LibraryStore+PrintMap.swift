import Foundation
import JNLCore

/// The page of dodging and burning being prepared. Never saved.
package struct PrintMapSession: Equatable, Sendable {
    package let assetID: UUID
    package internal(set) var lines: [PrintMapLine]
    package internal(set) var isBusy = false
    /// The saved page.
    package internal(set) var file: URL?
    /// Changes whenever the page does.
    package internal(set) var revision = 0
}

/// One area of the page, for the table and the panel.
package struct PrintMapLine: Equatable, Sendable {
    package let name: String
    package let action: StudioMessage
    /// Its time, or why no hand can do it.
    package let time: StudioMessage
    package let softness: StudioMessage
    package let contrast: String
    package let isByHand: Bool
}

package extension LibraryStore {
    static let printMapDefaultsKey = "JNLPrintMap"

    internal static func storedPrintMapSettings(_ defaults: UserDefaults) -> PrintMapSettings {
        defaults.data(forKey: printMapDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PrintMapSettings.self, from: $0).normalized } ?? PrintMapSettings()
    }

    // MARK: Edges

    /// The photos of the selection that can take one more mask.
    private var edgeTargets: [FilmAsset] {
        selectedAssets.filter {
            $0.isDeveloped && !isSourceMissing($0) && !isHeld($0.id) && $0.adjustments.resolvedLocalAdjustments.count < RadialLocalAdjustment.maximumCount
        }
    }

    var canBurnEdges: Bool { canDevelopSelection && !isAwaitingRelinkPreview && !isSelectionHeld() && !edgeTargets.isEmpty }

    var burnEdgesRefusal: StudioMessage? {
        if let refusal = developmentRefusal { return refusal }
        if selectedAsset?.isDeveloped != true { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        return StudioMessage("studio.maskLimit", L10n.catalogueTitle("windows.studio.maskLimit", fallback: "每张最多 %@ 个蒙版"),
                             RadialLocalAdjustment.maximumCount)
    }

    /// An ordinary mask: everything outside an ellipse that fits the crop.
    /// `id` is that of the photo in view.
    func burnEdges(id: UUID = UUID()) {
        guard canBurnEdges else { return }
        let targets = edgeTargets, title = L10n.catalogueTitle("command.burnEdges", fallback: "压四边")
        isEditingFilmAperture = false
        finishSpatialEditing(silent: true)
        guard registerUndo(.init("command.burnEdges", fallback: title), changing: targets.map(\.id)) else { return }
        isShowingOriginal = false
        for asset in targets {
            let mapper = finished(asset).displayMapper(aspect: scanAspect(of: asset))
            let center = mapper.sourcePoint(forDisplayPoint: .center)
            // Through the corners, so that they get all of it.
            let radii = mapper.sourceRadii(forDisplayRadii: NormalizedPoint(x: 0.5 * 2.0.squareRoot(), y: 0.5 * 2.0.squareRoot()), at: center)
            let mask = RadialLocalAdjustment(
                id: asset.id == selectedAssetID ? id : UUID(), name: title,
                mask: RadialMask(center: center, radiusX: radii.x, radiusY: radii.y, feather: 0.7),
                tone: LocalToneAdjustment(exposure: -0.3), inverted: true
            )
            mutateAsset(asset.id) {
                $0.adjustments.localAdjustments = $0.adjustments.resolvedLocalAdjustments + [mask]
                $0.isEdited = true
            }
            if asset.id == selectedAssetID { selectedLocalAdjustmentID = mask.id }
        }
        syncActiveDevelopmentPreset()
        saveLibrary()
        schedulePreviewRender()
        let message = StudioMessage("studio.edgesBurned", L10n.catalogueTitle("windows.studio.edgesBurned", fallback: "已压暗四边 −0.3 EV，可以在局部蒙版里调整"))
        statusNotice = (targets.count > 1 ? message + StudioMessage("studio.count", "（%@ 张）", targets.count) : message) + leftAlone(of: effectiveSelectionIDs)
    }

    // MARK: Areas

    /// The photo as it is printed: without the film around it.
    private func finished(_ asset: FilmAsset) -> FilmAsset {
        var asset = asset
        if asset.isConverted {
            asset.adjustments.setFilmEdgeChoice(.none)
            if asset.id == selectedAssetID, let filmAnalysis { asset.filmAnalysis = filmAnalysis }
        }
        return asset
    }

    /// What a mask asks of the paper, without its colours.
    private static func paperChange(_ entry: RadialLocalAdjustment) -> (sixths: Int, contrast: Double)? {
        guard entry.isEnabled else { return nil }
        let entry = entry.clamped, amount = entry.amount ?? 1
        // Before 0.22 exposure multiplied the encoded values, which is about
        // 2.2 times as much light.
        let stops = entry.tone.exposure * amount * (entry.tone.resolvedExposureModel == .linearV1 ? 1 : 2.2)
        let change = (PrintMap.sixths(exposure: stops), entry.tone.contrast * amount)
        return change.0 == 0 && abs(change.1) < 0.005 ? nil : change
    }

    var canPrintMap: Bool {
        canDevelopSelection && printMapRefusal == nil
    }

    var printMapRefusal: StudioMessage? {
        if let refusal = developmentRefusal { return refusal }
        if selectedAsset?.isSlide == true { return StudioMessage("studio.notForSlides", "反转片不去色罩，这一步只用于负片") }
        if selectedAsset?.isDeveloped != true { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        guard selectedAsset?.adjustments.resolvedLocalAdjustments.contains(where: { Self.paperChange($0) != nil }) != true else { return nil }
        return StudioMessage("studio.printMapNothing", L10n.catalogueTitle(
            "windows.studio.printMapNothing", fallback: "先添加一个局部蒙版并改变它的曝光，再画加减光示意图"))
    }

    /// The masks that change the print, with their lines of the table. One
    /// that misses the picture, perhaps after a crop, is left out.
    internal func printMapAreas(for asset: FilmAsset) -> [(area: PrintMapArea, line: PrintMapLine)] {
        let asset = finished(asset), aspect = scanAspect(of: asset)
        let framing = asset.framing(aspect: aspect), canvas = framing.canvas, ratio = canvas?.aspect ?? aspect
        let inverse = asset.displayMapper(aspect: aspect).matrices.toScan
        let base = printMapSettings.normalized.seconds
        return zip(asset.adjustments.resolvedLocalAdjustments, asset.adjustments.localAdjustments(on: canvas)).compactMap { stored, moved in
            guard let change = Self.paperChange(stored) else { return nil }
            // The outline is at half of the strength, whatever that is.
            var full = moved.clamped
            full.amount = nil
            let shape = full
            let isByHand = !stored.parts.contains { $0.kind == .luminance || $0.kind == .color }
            let weight: @Sendable (Double, Double) -> Double = { u, v in
                let w = inverse[6] * u + inverse[7] * v + inverse[8]
                let scan = NormalizedPoint(x: (inverse[0] * u + inverse[1] * v + inverse[2]) / w,
                                           y: (inverse[3] * u + inverse[4] * v + inverse[5]) / w)
                return shape.weight(at: canvas?.point(forScanPoint: scan) ?? scan, color: RGBValue(red: 0, green: 0, blue: 0), aspect: ratio)
            }
            if isByHand, !PrintMap.reaches(weight) { return nil }
            let line = Self.printMapLine(stored, change, isByHand: isByHand, base: base)
            let label = change.sixths == 0 ? line.contrast : line.action.text
            return (PrintMapArea(sixths: change.sixths, label: label, weight: isByHand ? weight : nil), line)
        }
    }

    private static func printMapLine(_ entry: RadialLocalAdjustment, _ change: (sixths: Int, contrast: Double), isByHand: Bool, base: Double) -> PrintMapLine {
        func say(_ key: String, _ fallback: String, _ values: String...) -> StudioMessage {
            let format = L10n.catalogueTitle("windows.printmap." + key, fallback: fallback)
            return values.first.map { StudioMessage("printmap." + key, format, $0) } ?? StudioMessage("printmap." + key, format)
        }
        let stops = PrintMap.label(sixths: change.sixths), several = abs(change.sixths) > 6
        let seconds = String(format: "%.1f", PrintMap.seconds(sixths: change.sixths, base: base))
        let action = change.sixths > 0 ? say(several ? "burns" : "burn", "加光 %@ 档", stops)
            : change.sixths < 0 ? say(several ? "dodges" : "dodge", "减光 %@ 档", stops) : say("unchanged", "曝光不变")
        let time = !isByHand ? say("impossible", "暗房中无法直接做到")
            : change.sixths > 0 ? say("longer", "加 %@ 秒", seconds) : change.sixths < 0 ? say("shorter", "挡 %@ 秒", seconds) : .literal("—")
        let first = entry.parts[0]
        return PrintMapLine(
            name: entry.name, action: action, time: time,
            softness: first.kind == .linear ? say("gradient", "渐变") : .literal(String(format: "%.0f%%", first.shape.feather * 100)),
            contrast: abs(change.contrast) < 0.005 ? "—" : String(format: "%+.0f", change.contrast * 100), isByHand: isByHand
        )
    }

    // MARK: Panel

    func beginPrintMap() {
        guard canPrintMap, let asset = selectedAsset else { return }
        finishSpatialEditing(silent: true)
        printMapPicture = nil
        printMap = PrintMapSession(assetID: asset.id, lines: printMapAreas(for: asset).map(\.line))
    }

    func endPrintMap() {
        printMapTask?.cancel()
        printMapTask = nil
        printMapPicture = nil
        printMap = nil
    }

    /// Changes the base time or the kind of file.
    func setPrintMap(_ settings: PrintMapSettings) {
        let settings = settings.normalized
        guard settings != printMapSettings, printMap?.isBusy != true else { return }
        printMapSettings = settings
        guard var session = printMap, let asset = asset(withID: session.assetID) else { return }
        session.lines = printMapAreas(for: asset).map(\.line)
        session.revision += 1
        session.file = nil
        printMap = session
    }

    private func printMapText(for asset: FilmAsset, _ lines: [PrintMapLine]) -> PrintMapText {
        func say(_ key: String, _ fallback: String, _ value: String? = nil) -> String {
            let format = L10n.catalogueTitle("windows.printmap." + key, fallback: fallback)
            return value.map { format.replacingOccurrences(of: "%@", with: $0) } ?? format
        }
        let roll = location(of: asset.id).map { rolls[$0.roll] }, record = roll?.processing
        let film = [roll?.filmStock, roll?.name, frameLabel(of: asset).map { "№ " + $0 }]
        let processing = ProcessingField.allCases.compactMap { field -> String? in
            guard let value = record?[field] else { return nil }
            return field == .sleeve || field == .push ? field.title + " " + value : value
        }
        var grade = ""
        if let mono = asset.adjustments.activeMonochrome {
            let dark = PaperGrade.label(mono.shadowPaperGrade)
            grade = mono.isSplitGrade
                ? say("split", "相纸：暗部 %@ 号，亮部 %@ 号").replacingFirst("%@", dark).replacingFirst("%@", PaperGrade.label(mono.highlightPaperGrade))
                : say("grade", "相纸：%@ 号", dark)
        }
        func joined(_ values: [String?]) -> String { values.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "   ·   ") }
        return PrintMapText(
            title: asset.filenameStem, details: [joined(film), joined(processing), grade].filter { !$0.isEmpty },
            heading: say("start", "起点，请先做试条"),
            base: say("base", "基础曝光 %@ 秒", String(format: "%g", printMapSettings.seconds)),
            columns: .init(name: say("area", "区域"), action: say("change", "加光或减光"), seconds: say("time", "时间"),
                           softness: say("softness", "边缘柔和"), contrast: say("contrast", "反差")),
            rows: lines.map {
                .init(name: $0.name, action: $0.action.text, seconds: $0.time.text, softness: $0.softness.text, contrast: $0.contrast,
                      remark: $0.isByHand ? nil : $0.time.text)
            }
        )
    }

    private func printMapPage(pixelsPerMillimetre unit: Double) async throws -> PrintRaster {
        guard let session = printMap, let asset = asset(withID: session.assetID) else { throw CancellationError() }
        let engine = exportPipeline, printed = finished(asset)
        if printMapPicture?.asset != printed {
            let image = try await engine.thumbnail(
                for: printed, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: CGFloat(PrintMap.pictureEdge)
            )
            let raster = try await Task.detached(priority: .userInitiated) { try engine.raster(image) }.value
            guard printMap?.assetID == session.assetID else { throw CancellationError() }
            printMapPicture = (printed, raster)
        }
        let picture = printMapPicture?.raster, areas = printMapAreas(for: asset)
        let text = printMapText(for: asset, areas.map(\.line)), shapes = areas.map(\.area)
        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return PrintMap.page(picture: picture, areas: shapes, text: text, pixelsPerMillimetre: unit, typesetter: engine.typesetter)
        }.value
    }

    func printMapImage(maxDimension: Int) async throws -> StudioImage {
        let unit = Double(min(2400, max(200, maxDimension))) / PrintMap.pageHeight
        return try pipeline.image(try await printMapPage(pixelsPerMillimetre: unit))
    }

    // MARK: File

    func savePrintMapWithPanel() {
        guard let session = printMap, !session.isBusy, let asset = asset(withID: session.assetID) else { return }
        let name = L10n.catalogueTitle("windows.printmap.file", fallback: "%@ 加减光示意图")
            .replacingOccurrences(of: "%@", with: ExportFilenameTemplate.sanitizedComponent(asset.filenameStem))
        guard let url = platform.choose(.printMap(name + "." + printMapSettings.format.rawValue)).first else { return }
        savePrintMap(to: url)
    }

    @discardableResult
    func savePrintMap(to url: URL) -> Task<Void, Never>? {
        guard let session = printMap, !session.isBusy, let asset = asset(withID: session.assetID) else { return nil }
        let format = printMapSettings.format, title = asset.filenameStem
        let url = Self.withExtension(format.rawValue, url)
        printMap?.isBusy = true
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let page = try await printMapPage(pixelsPerMillimetre: Double(PrintMap.pixelsPerInch) / 25.4)
                let engine = exportPipeline
                try Task.checkCancellation()
                try await Task.detached(priority: .userInitiated) {
                    let data = switch format {
                    case .png: PrintFile.png(page, pixelsPerInch: PrintMap.pixelsPerInch)
                    case .pdf: try PrintFile.pdf(
                        [PrintFile.jpeg(engine.jpeg(page, quality: 0.94), pixelsPerInch: PrintMap.pixelsPerInch)],
                        pixelsPerInch: PrintMap.pixelsPerInch, title: title)
                    }
                    try Task.checkCancellation()
                    try data.write(to: url, options: .atomic)
                }.value
                try Task.checkCancellation()
                printMap?.file = url
                statusNotice = StudioMessage("studio.printMapSaved", L10n.catalogueTitle(
                    "windows.studio.printMapSaved", fallback: "加减光示意图已保存：%@"), url.lastPathComponent)
            } catch {
                // Closing the panel gives the page up.
                guard !Task.isCancelled else { return }
                if !(error is CancellationError) {
                    alert = StudioMessage("studio.printMapFailed", L10n.catalogueTitle(
                        "windows.studio.printMapFailed", fallback: "加减光示意图没有保存：")) + .failure(error)
                }
            }
            guard !Task.isCancelled else { return }
            printMap?.isBusy = false
            printMapTask = nil
        }
        printMapTask = task
        return task
    }

    func revealPrintMap() {
        if let file = printMap?.file { platform.reveal(file) }
    }
}

private extension String {
    func replacingFirst(_ text: String, _ value: String) -> String {
        range(of: text).map { replacingCharacters(in: $0, with: value) } ?? self
    }
}
