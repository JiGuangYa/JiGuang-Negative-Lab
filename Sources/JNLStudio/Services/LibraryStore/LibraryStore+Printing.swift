import Foundation
import JNLCore

/// Photos on their way to a printer, each on a page of its own. Never saved.
package struct PhotoPrintSession: Equatable, Sendable {
    package let assetIDs: [UUID]
    /// Names of the photos that stay out.
    package let offline: [String]
    package let undeveloped: [String]
    /// Pages made so far. nil unless a printer is at work.
    package internal(set) var printed: Int?
    package internal(set) var sequence: FrameSequenceSession?

    package var isPrinting: Bool { printed != nil || sequence?.preparing == true }
    package var fraction: Double { Double(printed ?? 0) / Double(max(1, assetIDs.count)) }
}

package extension LibraryStore {
    static let photoPrintDefaultsKey = "JNLPhotoPrint"
    static let printerPaperDefaultsKey = "JNLPrinterPaper"

    internal static func storedPhotoPrintSettings(_ defaults: UserDefaults) -> PhotoPrintSettings {
        defaults.data(forKey: photoPrintDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PhotoPrintSettings.self, from: $0).normalized } ?? PhotoPrintSettings()
    }

    /// The paper of the last print, for the preview. The dialog of the system
    /// has the last word.
    var printerPaper: PrinterPaper {
        platform.defaults.data(forKey: Self.printerPaperDefaultsKey)
            .flatMap { try? JSONDecoder().decode(PrinterPaper.self, from: $0) }.flatMap { $0.isValid ? $0 : nil } ?? .a4
    }

    var canPrintPhotos: Bool { selectedAsset != nil && selectedSection != .trash && !isBatchRunning }

    func beginPhotoPrint() {
        guard canPrintPhotos, photoPrint?.isPrinting != true, let (ready, _) = shareable(selectedAssets, limit: nil) else { return }
        finishSpatialEditing(silent: true)
        let offline = selectedAssets.filter(isSourceMissing)
        photoPrintPicture = nil
        photoPrint = PhotoPrintSession(assetIDs: ready.map(\.id), offline: offline.map(\.filename),
                                       undeveloped: selectedAssets.filter { !$0.isDeveloped && !isSourceMissing($0) }.map(\.filename))
    }

    /// Closing the panel also gives up a print that is not finished.
    func endPhotoPrint() {
        photoPrintTask?.cancel()
        if photoPrint?.sequence != nil {
            sequencePreviewLane.discardPending()
            photoPrintTask = nil
        }
        photoPrint = nil
        sequencePictures.removeAll()
        photoPrintPicture = nil
    }

    func cancelPhotoPrint() { photoPrintTask?.cancel() }

    // MARK: Preview

    /// The page as it will lie in the tray.
    func photoPrintPreview(_ settings: PhotoPrintSettings, page: Int, maxDimension: Int) async throws -> StudioImage {
        guard let session = photoPrint, session.sequence == nil else { throw CancellationError() }
        let id = session.assetIDs[min(max(0, page), session.assetIDs.count - 1)]
        guard let asset = asset(withID: id), let render = comparisonRender(nil, for: asset) else { throw CancellationError() }
        let edge = min(1600, max(200, maxDimension)), paper = printerPaper
        let picture: PrintRaster
        // Undo can restore another roll edge without changing the photo.
        let film = render.fingerprint.filmEdge
        if let known = photoPrintPicture, known.id == id, known.film == film, known.edge >= edge {
            picture = known.raster
        } else {
            picture = try await contactPicture(render, maxDimension: CGFloat(edge))
            if photoPrint != nil { photoPrintPicture = (id, film, edge, picture) }
        }
        let engine = pipeline
        return try await Task.detached(priority: .userInitiated) {
            let unit = Double(edge) / max(paper.width, paper.height)
            let placement = PrintPlacement.photo(width: Double(picture.width), height: Double(picture.height), on: paper, settings)
            let rect = placement.rect.scaled(by: unit)
            var sheet = PrintRaster(width: Int((paper.width * unit).rounded()), height: Int((paper.height * unit).rounded()),
                                    color: RGBValue(red: 1, green: 1, blue: 1))
            sheet.draw(placement.picture(picture).scaled(to: max(1, Int(rect.width.rounded())), max(1, Int(rect.height.rounded()))),
                       x: Int(rect.x.rounded()), y: Int(rect.y.rounded()))
            return try engine.image(sheet)
        }.value
    }

    // MARK: Printing

    /// Asks for the printer. nil if there is none, after saying so, or if the user thought better of it.
    internal func choosePrinter(pages: Int) -> (any PagePrinter)? {
        do {
            guard let printer = try platform.beginPrinting(pages: pages) else { return nil }
            guard printer.paper.isValid else {
                printer.cancel()
                throw PrintJob.Failure()
            }
            platform.defaults.set(try? JSONEncoder().encode(printer.paper), forKey: Self.printerPaperDefaultsKey)
            return printer
        } catch {
            alert = StudioMessage("studio.printStartFailed", "没能开始打印：") + .failure(error)
            return nil
        }
    }

    @discardableResult
    func printPhotos() -> Task<Void, Never>? {
        guard let session = photoPrint, session.sequence == nil, !session.isPrinting, let printer = choosePrinter(pages: session.assetIDs.count) else { return nil }
        // The dialog may have been open for a while.
        guard photoPrint == session else {
            printer.cancel()
            return nil
        }
        photoPrint?.printed = 0
        let settings = photoPrintSettings.normalized
        let task = Task { [weak self] in
            guard let self else { return printer.cancel() }
            var name = ""
            let start = uptime()
            do {
                for (index, id) in session.assetIDs.enumerated() {
                    try Task.checkCancellation()
                    await analyzeMissingRollDensity(forRollOf: id)
                    try Task.checkCancellation()
                    guard let asset = asset(withID: id) else { throw ImagePipelineError.renderFailed }
                    name = asset.filename
                    guard let render = comparisonRender(nil, for: asset) else { throw ImagePipelineError.renderFailed }
                    let size = filmEdgeCanvas(around: asset, picture: await comparisonPixelSize(render)), width = Double(size.width), height = Double(size.height)
                    let edge = PrintPlacement.photo(width: width, height: height, on: printer.paper, settings)
                        .longEdge(width: width, height: height, pixelsPerInch: PrintJob.pixelsPerInch)
                    let picture = try await contactPicture(render, maxDimension: CGFloat(edge.rounded(.up)))
                    let paper = printer.paper
                    let page = await Task.detached(priority: .userInitiated) {
                        let placement = PrintPlacement.photo(width: Double(picture.width), height: Double(picture.height), on: paper, settings)
                        return (picture: placement.picture(picture), rect: placement.rect)
                    }.value
                    try Task.checkCancellation()
                    try await printer.print(page.picture, in: page.rect)
                    photoPrint?.printed = index + 1
                }
                try Task.checkCancellation()
                name = ""
                try await printer.finish()
                photoPrint = nil
                photoPrintPicture = nil
                statusNotice = StudioMessage("studio.photosPrinted", "已送到打印机：%@ 页", session.assetIDs.count)
                finished(since: start, StudioMessage("shell.printed", "%@ 页已送到打印机", session.assetIDs.count))
            } catch {
                printer.cancel()
                photoPrint?.printed = nil
                if error is CancellationError || Task.isCancelled {
                    statusNotice = StudioMessage("studio.printCancelled", "已取消打印")
                } else {
                    alert = (name.isEmpty ? StudioMessage("studio.printFailed", "打印已中止：")
                        : StudioMessage("studio.printPhotoFailed", "打印已中止，出错的照片是 %@：", name)) + .failure(error)
                    finished(since: start, StudioMessage("shell.printfailed", "打印已中止"))
                }
            }
            photoPrintTask = nil
        }
        photoPrintTask = task
        return task
    }
}
