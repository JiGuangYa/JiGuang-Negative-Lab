import AppKit
import ImageIO
import JNLCore
import JNLStudio
import PDFKit
import UniformTypeIdentifiers

/// Collects the pages in a temporary PDF, one at a time, and hands it to the
/// printer when the last one is there. A cancelled print never reaches it.
@MainActor
final class SystemPrinter: PagePrinter {
    let paper: PrinterPaper
    private let info: NSPrintInfo?
    private let file: URL
    private var context: CGContext?

    /// nil when the dialog was cancelled.
    init?(asking info: NSPrintInfo) {
        let panel = NSPrintPanel()
        panel.options = [.showsCopies, .showsPaperSize, .showsOrientation]
        guard panel.runModal(with: info) == NSApplication.ModalResponse.OK.rawValue else { return nil }
        let chosen = panel.printInfo
        self.info = chosen
        paper = Self.paper(size: chosen.paperSize, printable: chosen.imageablePageBounds)
        file = Self.temporaryFile()
    }

    /// Without a printer, for the tests of the document.
    init(paper: PrinterPaper, file: URL) {
        info = nil
        self.paper = paper
        self.file = file
    }

    private static func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("JNL-Print-\(UUID().uuidString).pdf")
    }

    /// Points from the bottom left corner, as AppKit counts, in millimetres from the top left.
    static func paper(size: NSSize, printable: NSRect) -> PrinterPaper {
        func millimetres(_ points: CGFloat) -> Double { max(0, Double(points) / 72 * 25.4) }
        return PrinterPaper(width: millimetres(size.width), height: millimetres(size.height),
                            left: millimetres(printable.minX), top: millimetres(size.height - printable.maxY),
                            right: millimetres(size.width - printable.maxX), bottom: millimetres(printable.minY))
    }

    func print(_ picture: PrintRaster, in rect: PrintRect) async throws {
        let unit = 72 / 25.4
        var page = CGRect(x: 0, y: 0, width: paper.width * unit, height: paper.height * unit)
        if context == nil { context = CGContext(file as CFURL, mediaBox: &page, [kCGPDFContextTitle: PrintJob.title] as CFDictionary) }
        guard let context else { throw CocoaError(.fileWriteUnknown) }
        let image = try await Task.detached(priority: .userInitiated) { try Self.image(picture) }.value
        try Task.checkCancellation()
        context.beginPDFPage(nil)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: rect.x * unit, y: (paper.height - rect.y - rect.height) * unit,
                                       width: rect.width * unit, height: rect.height * unit))
        context.endPDFPage()
    }

    /// A PDF keeps a JPEG as it is, so a long roll stays small.
    nonisolated private static func image(_ picture: PrintRaster) throws -> CGImage {
        let data = NSMutableData()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB), let source = CGDataProvider(data: Data(picture.rgba) as CFData),
              let plain = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32,
                                  bytesPerRow: picture.width * 4, space: space,
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: source,
                                  decode: nil, shouldInterpolate: true, intent: .relativeColorimetric),
              let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(destination, plain, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: data),
              let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .relativeColorimetric)
        else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    func finish() async throws {
        context?.closePDF()
        context = nil
        guard let info else { return }
        defer { cancel() }
        // The pages already keep clear of the edges.
        info.leftMargin = 0
        info.rightMargin = 0
        info.topMargin = 0
        info.bottomMargin = 0
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = true
        guard let operation = PDFDocument(url: file)?.printOperation(for: info, scalingMode: .pageScaleNone, autoRotate: false)
        else { throw CocoaError(.fileReadCorruptFile) }
        operation.jobTitle = PrintJob.title
        operation.showsPrintPanel = false
        operation.showsProgressPanel = false
        guard operation.run() else { throw PrintJob.Failure() }
    }

    func cancel() {
        context?.closePDF()
        context = nil
        try? FileManager.default.removeItem(at: file)
    }
}
