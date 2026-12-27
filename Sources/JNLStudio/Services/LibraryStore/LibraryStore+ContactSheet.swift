import Foundation
import JNLCore

/// Photos on their way to a contact sheet. Never saved.
package struct ContactSheetSession: Equatable, Sendable {
    package let assetIDs: [UUID]
    /// The roll, or the rolls, as the label on the sheet reads.
    package let title: String
    package let details: String
    /// Counts pictures that became ready, so a preview knows when to redraw.
    package fileprivate(set) var previewRevision = 0
    /// Pictures developed for the file so far. nil unless it is being written.
    package fileprivate(set) var printed: Int?
    package fileprivate(set) var files: [URL] = []
    /// What became of the sheet that was sent to a printer last.
    package fileprivate(set) var sent: StudioMessage?

    package var isPrinting: Bool { printed != nil }
    package var fraction: Double { Double(printed ?? 0) / Double(max(1, assetIDs.count)) }
}

struct ContactPicture {
    let fingerprint: ThumbnailRenderFingerprint
    let raster: PrintRaster?
}

package extension LibraryStore {
    static let contactSheetDefaultsKey = "JNLContactSheet"

    internal static func storedContactSheetRecipe(_ defaults: UserDefaults) -> ContactSheetRecipe {
        defaults.data(forKey: contactSheetDefaultsKey)
            .flatMap { try? JSONDecoder().decode(ContactSheetRecipe.self, from: $0).normalized } ?? ContactSheetRecipe()
    }

    var canMakeContactSheet: Bool {
        selectedSection != .trash && !filteredAssets.isEmpty && !isBatchRunning
    }

    /// Several selected photos, otherwise everything the grid shows.
    func beginContactSheet() {
        guard canMakeContactSheet else { return }
        beginContactSheet(selectedAssetCount > 1 ? selectedAssets : filteredAssets)
    }

    func beginContactSheet(ofRoll id: UUID) {
        guard let roll = rolls.first(where: { $0.id == id }) else { return }
        beginContactSheet(roll.assets.filter { $0.trashedAt == nil })
    }

    private func beginContactSheet(_ assets: [FilmAsset]) {
        guard !assets.isEmpty, contactSheet?.isPrinting != true else { return }
        finishSpatialEditing(silent: true)
        contactPictures.removeAll()
        let label = contactSheetLabel(for: assets, withSleeves: true)
        contactSheet = ContactSheetSession(assetIDs: assets.map(\.id), title: label.title, details: label.details)
    }

    /// Closing the panel also gives up a sheet that is not finished.
    func endContactSheet() {
        contactSheetTask?.cancel()
        contactPreviewTask?.cancel()
        contactPreviewTask = nil
        contactPreviewKey = nil
        contactPictures.removeAll()
        contactSheet = nil
    }

    func cancelContactSheet() { contactSheetTask?.cancel() }

    func revealContactSheet() {
        if let file = contactSheet?.files.first { platform.reveal(file) }
    }

    /// The film, the camera and the days it was exposed, as far as the whole
    /// sheet has them in common. The sleeve number helps to find the negatives
    /// and stays out of everything that is shared.
    internal func contactSheetLabel(for assets: [FilmAsset], withSleeves: Bool = false) -> (title: String, details: String) {
        var seen = Set<UUID>()
        let owners = assets.compactMap { location(of: $0.id).map { rolls[$0.roll] } }.filter { seen.insert($0.id).inserted }
        func shared(_ value: (FilmRoll) -> String) -> String? {
            let values = Set(owners.map { value($0).trimmingCharacters(in: .whitespacesAndNewlines) })
            return values.count == 1 ? values.first.flatMap { $0.isEmpty ? nil : $0 } : nil
        }
        let names = owners.map { roll in
            guard withSleeves, let sleeve = roll.processing?.sleeve, !roll.name.contains(sleeve) else { return roll.name }
            return sleeve + " · " + roll.name
        }
        let title = names.count > 3 ? names.prefix(3).joined(separator: " · ") + " …" : names.joined(separator: " · ")
        // The notes of the photographer, if there are any, else the scans.
        var dates = assets.compactMap(Self.recordedDate).sorted()
        if dates.isEmpty { dates = assets.compactMap(\.capturedAt).sorted().map(Self.contactSheetDate) }
        var days: String?
        if let start = dates.first, let end = dates.last { days = start == end ? start : start + " – " + end }
        let details = [
            shared { $0.filmStock }, shared { $0.filmCamera ?? "" }, shared { $0.filmLens ?? "" },
            shared { $0.ratedISO.map { "ISO \($0)" } ?? "" }, days
        ]
        return (title, details.compactMap { $0 }.joined(separator: "   ·   "))
    }

    internal static func recordedDate(_ asset: FilmAsset) -> String? {
        asset.record?.exposedAt.map { String($0.prefix(10)).replacingOccurrences(of: "-", with: ".") }
    }

    internal static func contactSheetDate(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        func two(_ value: Int?) -> String { (value ?? 0) < 10 ? "0\(value ?? 0)" : "\(value ?? 0)" }
        return "\(parts.year ?? 0).\(two(parts.month)).\(two(parts.day))"
    }

    // MARK: Pictures

    /// On drawn film every picture is shown without its own edges, so the
    /// strips line up. Otherwise photos look as they do in the library.
    private func contactRender(_ asset: FilmAsset, _ recipe: ContactSheetRecipe) -> ComparisonRender? {
        var variant = asset
        if recipe.showsFilm, asset.isConverted { variant.adjustments.setFilmEdgeChoice(.none) }
        return comparisonRender(nil, for: variant)
    }

    private func contactFrame(_ asset: FilmAsset, picture: PrintRaster?) -> ContactSheetFrame {
        let stock = location(of: asset.id).map { rolls[$0.roll].filmStock } ?? ""
        let words = [asset.title, asset.caption].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        var texts: [ContactSheetAnnotation: String] = [.filename: ([asset.filenameStem] + words).joined(separator: " · "), .stock: stock]
        texts[.number] = frameLabel(of: asset)
        texts[.date] = Self.recordedDate(asset) ?? asset.capturedAt.map(Self.contactSheetDate)
        return ContactSheetFrame(picture: picture, includesFilmEdge: !asset.isConverted, texts: texts)
    }

    internal func contactPicture(_ render: ComparisonRender, maxDimension: CGFloat) async throws -> PrintRaster {
        let asset = render.asset
        let image = try await exportPipeline.mounting(filmEdge(around: asset)) {
            try await exportPipeline.thumbnail(
                for: asset, colorLook: colorLook(for: asset), flatFieldProfile: flatFieldProfile(for: asset),
                rollDensityReference: renderedRollDensityReference(for: asset), maxDimension: maxDimension
            )
        }
        let engine = exportPipeline
        return try await Task.detached(priority: .userInitiated) { try engine.raster(image) }.value
    }

    private func contactHeader(_ session: ContactSheetSession, page: Int, of pages: Int) -> ContactSheetHeader {
        ContactSheetHeader(title: session.title, details: session.details, page: pages > 1 ? "\(page + 1) / \(pages)" : "")
    }

    // MARK: Preview

    /// The page with every picture developed so far. The missing ones follow
    /// in the background and raise the session's preview revision.
    func contactSheetPreview(_ recipe: ContactSheetRecipe, page: Int, maxDimension: Int) async throws -> StudioImage {
        guard let session = contactSheet else { throw CancellationError() }
        let recipe = recipe.normalized
        let pages = recipe.pageCount(for: session.assetIDs.count)
        let page = min(max(0, page), pages - 1)
        let assets = recipe.frames(onPage: page, of: session.assetIDs.count).compactMap { asset(withID: session.assetIDs[$0]) }
        let frames = assets.map { contactFrame($0, picture: contactPictures[$0.id]?.raster) }
        loadContactPictures(assets, recipe)
        let header = contactHeader(session, page: page, of: pages)
        let unit = Double(min(2400, max(200, maxDimension))) / max(recipe.size.width, recipe.size.height)
        let engine = pipeline
        return try await Task.detached(priority: .userInitiated) {
            try engine.image(ContactSheet.page(recipe, frames: frames, header: header, pixelsPerMillimetre: unit,
                                               text: engine.typesetter))
        }.value
    }

    private func loadContactPictures(_ assets: [FilmAsset], _ recipe: ContactSheetRecipe) {
        let wanted = assets.compactMap { asset in contactRender(asset, recipe).map { (asset.id, $0) } }
            .filter { contactPictures[$0.0]?.fingerprint != $0.1.fingerprint }
        let key = wanted.map { "\($0.0)\(recipe.showsFilm)" }
        // The same pictures are on their way already.
        if contactPreviewTask != nil, let current = contactPreviewKey, Set(key).isSubset(of: current) { return }
        contactPreviewTask?.cancel()
        contactPreviewTask = nil
        guard !wanted.isEmpty else { return }
        contactPreviewKey = Set(key)
        contactPreviewTask = Task { [weak self] in
            var last = ContinuousClock.now
            for (index, item) in wanted.enumerated() {
                guard let self, !Task.isCancelled else { return }
                let raster = isSourceMissing(item.1.asset) ? nil : try? await contactPicture(item.1, maxDimension: 360)
                guard !Task.isCancelled, contactSheet != nil else { return }
                contactPictures[item.0] = ContactPicture(fingerprint: item.1.fingerprint, raster: raster)
                // Redraw a few times a second at most, and always at the end.
                if index == wanted.count - 1 || ContinuousClock.now - last > .milliseconds(250) {
                    last = .now
                    if index == wanted.count - 1 { contactPreviewTask = nil }
                    contactSheet?.previewRevision += 1
                }
            }
        }
    }

    // MARK: File

    func printContactSheetWithPanel() {
        guard let session = contactSheet, !session.isPrinting else { return }
        let recipe = contactSheetRecipe.normalized
        let name = L10n.catalogueTitle("contact.file", fallback: "%@ 接触印样")
            .replacingOccurrences(of: "%@", with: ExportFilenameTemplate.sanitizedComponent(session.title))
        guard let url = platform.choose(.contactSheet(name + "." + recipe.format.fileExtension)).first else { return }
        printContactSheet(to: url)
    }

    @discardableResult
    func printContactSheet(to url: URL) -> Task<Void, Never>? {
        guard let session = contactSheet, !session.isPrinting else { return nil }
        let url = Self.withExtension(contactSheetRecipe.format.fileExtension, url)
        contactPreviewTask?.cancel()
        contactPreviewTask = nil
        contactSheet?.printed = 0
        contactSheet?.files = []
        contactSheet?.sent = nil
        let recipe = contactSheetRecipe.normalized
        let task = Task { [weak self] in
            guard let self else { return }
            var written = [URL]()
            let start = uptime()
            do {
                try await writeContactSheet(session, recipe, to: url, written: &written)
                contactSheet?.printed = nil
                contactSheet?.files = written
                statusNotice = StudioMessage("studio.contactSheetDone", "接触印样已保存：%@",
                                             written.first?.lastPathComponent ?? url.lastPathComponent)
                finished(since: start, StudioMessage("shell.sheet", "接触印样已保存")) { [first = written.first] store in
                    if let first { store.revealExport(first) }
                }
            } catch {
                for file in written { try? FileManager.default.removeItem(at: file) }
                contactSheet?.printed = nil
                if error is CancellationError || Task.isCancelled {
                    statusNotice = StudioMessage("studio.contactSheetCancelled", "已取消接触印样")
                } else {
                    alert = StudioMessage("studio.contactSheetFailed", "接触印样没有保存：") + .failure(error)
                    finished(since: start, StudioMessage("shell.sheetfailed", "接触印样没有保存"))
                }
            }
            contactSheetTask = nil
        }
        contactSheetTask = task
        return task
    }

    /// Develops the pictures of one page and counts them as printed.
    private func contactPage(_ session: ContactSheetSession, _ recipe: ContactSheetRecipe, page: Int, unit: Double) async throws -> PrintRaster {
        let geometry = ContactSheetGeometry(recipe), count = session.assetIDs.count
        var frames = [ContactSheetFrame]()
        for (place, index) in recipe.frames(onPage: page, of: count).enumerated() {
            try Task.checkCancellation()
            guard let asset = asset(withID: session.assetIDs[index]) else { throw CancellationError() }
            var picture: PrintRaster?
            if !isSourceMissing(asset), let render = contactRender(asset, recipe) {
                let size = await comparisonPixelSize(render)
                let box = geometry.picture(place, includesFilmEdge: !asset.isConverted).scaled(by: unit)
                    .fitting(Double(size.width), Double(size.height))
                picture = try await contactPicture(render, maxDimension: CGFloat(max(box.width, box.height).rounded(.up)))
            }
            frames.append(contactFrame(asset, picture: picture))
            contactSheet?.printed = index + 1
        }
        try Task.checkCancellation()
        let header = contactHeader(session, page: page, of: recipe.pageCount(for: count))
        let content = frames, engine = exportPipeline
        return await Task.detached(priority: .userInitiated) {
            ContactSheet.page(recipe, frames: content, header: header, pixelsPerMillimetre: unit, text: engine.typesetter)
        }.value
    }

    // MARK: Printer

    /// The same pages on the paper of a printer.
    @discardableResult
    func sendContactSheetToPrinter() -> Task<Void, Never>? {
        guard let session = contactSheet, !session.isPrinting else { return nil }
        let recipe = contactSheetRecipe.normalized, pages = recipe.pageCount(for: session.assetIDs.count)
        guard let printer = choosePrinter(pages: pages) else { return nil }
        guard let session = contactSheet, !session.isPrinting else {
            printer.cancel()
            return nil
        }
        contactPreviewTask?.cancel()
        contactPreviewTask = nil
        contactSheet?.printed = 0
        contactSheet?.files = []
        contactSheet?.sent = nil
        let task = Task { [weak self] in
            guard let self else { return printer.cancel() }
            do {
                let (placement, scale) = PrintPlacement.sheet(width: recipe.size.width, height: recipe.size.height, on: printer.paper)
                for page in 0..<pages {
                    let raster = try await contactPage(session, recipe, page: page, unit: PrintJob.pixelsPerInch / 25.4)
                    let picture = await Task.detached(priority: .userInitiated) { placement.picture(raster) }.value
                    try Task.checkCancellation()
                    try await printer.print(picture, in: placement.rect)
                }
                try Task.checkCancellation()
                try await printer.finish()
                let percent = Int((scale * 100).rounded())
                let done = percent >= 100 ? StudioMessage("studio.photosPrinted", "已送到打印机：%@ 页", pages)
                    : StudioMessage("studio.sheetPrintedSmaller", "已送到打印机：%@ 页，缩小到 %@% 以适合纸张", pages, percent)
                contactSheet?.printed = nil
                contactSheet?.sent = done
                statusNotice = done
            } catch {
                printer.cancel()
                contactSheet?.printed = nil
                if error is CancellationError || Task.isCancelled {
                    statusNotice = StudioMessage("studio.printCancelled", "已取消打印")
                } else {
                    alert = StudioMessage("studio.printFailed", "打印已中止：") + .failure(error)
                }
            }
            contactSheetTask = nil
        }
        contactSheetTask = task
        return task
    }

    private func writeContactSheet(_ session: ContactSheetSession, _ recipe: ContactSheetRecipe, to url: URL,
                                   written: inout [URL]) async throws {
        let count = session.assetIDs.count
        let pages = recipe.pageCount(for: count)
        let unit = Double(recipe.pixelsPerInch) / 25.4
        let resolution = recipe.pixelsPerInch
        let engine = exportPipeline
        let destinations = recipe.format == .pdf ? [url] : Self.pageFiles(url, pages: pages)
        var document = [Data]()
        for page in 0..<pages {
            let raster = try await contactPage(session, recipe, page: page, unit: unit)
            let data = try await Task.detached(priority: .userInitiated) {
                if recipe.format == .tiff { return try PrintFile.tiff(raster, pixelsPerInch: resolution) }
                return try PrintFile.jpeg(engine.jpeg(raster, quality: 0.94), pixelsPerInch: resolution)
            }.value
            try Task.checkCancellation()
            if recipe.format == .pdf { document.append(data) } else {
                try data.write(to: destinations[page], options: .atomic)
                written.append(destinations[page])
            }
        }
        if recipe.format == .pdf {
            try PrintFile.pdf(document, pixelsPerInch: resolution, title: session.title).write(to: url, options: .atomic)
            written.append(url)
        }
    }

    /// A name typed without its extension was not checked by the panel, so the
    /// completed one must not replace a file.
    internal static func withExtension(_ pathExtension: String, _ url: URL, accepting others: [String] = []) -> URL {
        guard !([pathExtension] + others).contains(url.pathExtension.lowercased()) else { return url }
        var candidate = url.appendingPathExtension(pathExtension)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent) \(number)")
                .appendingPathExtension(pathExtension)
            number += 1
        }
        return candidate
    }

    /// The panel confirmed replacing the one name it showed. Numbered pages
    /// never replace anything.
    internal static func pageFiles(_ url: URL, pages: Int) -> [URL] {
        guard pages > 1 else { return [url] }
        let folder = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        var attempt = 1
        while true {
            let base = attempt == 1 ? stem : "\(stem) \(attempt)"
            let files = (1...pages).map {
                folder.appendingPathComponent("\(base)-\($0)").appendingPathExtension(url.pathExtension)
            }
            if !files.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { return files }
            attempt += 1
        }
    }
}
