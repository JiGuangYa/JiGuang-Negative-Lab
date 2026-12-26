import Foundation
import JNLCore
@testable import JNLStudio
@testable import JNLStudioBridge
import Testing

@MainActor
private final class PageCounter: PagePrinter {
    let paper = PrinterPaper(width: 215.9, height: 279.4)
    var pages = 0, isFinished = false
    func print(_ picture: PrintRaster, in rect: PrintRect) async throws { pages += 1 }
    func finish() async throws { isFinished = true }
    func cancel() {}
}

@Suite("Printing through the bridge")
struct PhotoPrintBridgeTests {
    @MainActor
    @Test func theHostPrintsThePagesOfTheStore() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let store = session.bridge.store, printer = PageCounter()
        session.platform.startPrinting = { _ in printer }
        await store.selectSection(.allPhotos)
        await store.awaitPreview()
        store.mutateAsset(try #require(store.selectedAssetID)) { $0.markDeveloped() }
        try await session.send("command", ["type": "photoPrint", "action": "open"])
        let state = try #require(session.bridge.snapshot().photoPrint)
        #expect(state.count == 1 && state.paper == "A4" && state.width == 210 && state.printed == nil)
        try await session.send("command", ["type": "photoPrint", "action": "print", "settings": ["fit": "fill", "margin": 12]])
        for _ in 0..<2000 where store.photoPrint != nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(printer.pages == 1 && printer.isFinished && session.bridge.snapshot().photoPrintSettings == .init(fit: .fill, margin: 12))
        #expect(store.printerPaper.title == "Letter" && session.bridge.snapshot().photoPrint == nil)
    }
}
