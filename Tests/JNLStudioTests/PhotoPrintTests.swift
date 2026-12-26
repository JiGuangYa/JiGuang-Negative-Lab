import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized) @MainActor
struct PhotoPrintTests {
    private func select(_ library: DarkroomLibrary) async {
        await library.store.selectSection(.allPhotos)
        library.store.selectAllVisible()
        await library.store.awaitPreview()
    }

    @Test func everyPhotoGetsAPageOfItsOwn() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[2].isConverted = false }
        defer { library.close() }
        let store = library.store, printer = TestPrinter(PrinterPaper(width: 100, height: 150, left: 3, top: 3, right: 3, bottom: 3))
        await select(library)
        #expect(store.perform(.printPhotos))
        let session = try #require(store.photoPrint)
        #expect(session.assetIDs.count == 2 && session.undeveloped == ["C.png"] && session.offline.isEmpty)
        store.photoPrintSettings = PhotoPrintSettings(fit: .fill, margin: 10)

        // Cancelling the dialog of the system leaves the panel as it was.
        #expect(store.printPhotos() == nil && library.platform.printerDialogs == [2])
        #expect(store.photoPrint == session && store.alert == nil && store.printerPaper == .a4)

        library.platform.printer = printer
        let task = store.printPhotos()
        #expect(store.photoPrint?.printed == 0 && store.blocksUpdateRestart && store.printPhotos() == nil)
        await task?.value
        #expect(printer.pages.count == 2 && printer.isFinished && printer.cancels == 0, "\(store.alert?.text ?? "")")
        #expect(printer.pages.allSatisfy { $0.rect == PrintRect(x: 10, y: 10, width: 80, height: 130) })
        #expect(store.photoPrint == nil && !store.blocksUpdateRestart && store.statusNotice.text == "已送到打印机：2 页")
        // The panel shows this paper and these settings next time.
        #expect(store.printerPaper == printer.paper && LibraryStore.storedPhotoPrintSettings(library.platform.defaults) == PhotoPrintSettings(fit: .fill, margin: 10))
    }

    @Test func aJamAndACancelGiveTheWholeDocumentUp() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { library.close() }
        let store = library.store, jammed = TestPrinter()
        await select(library)
        store.beginPhotoPrint()
        library.platform.printer = jammed
        jammed.beforePage = { if $0 == 1 { throw CocoaError(.fileWriteUnknown) } }
        await store.printPhotos()?.value
        #expect(jammed.pages.count == 1 && !jammed.isFinished && jammed.cancels == 1)
        #expect(store.alert?.text.contains("B.png") == true && store.photoPrint?.isPrinting == false)

        store.alert = nil
        let stopped = TestPrinter()
        library.platform.printer = stopped
        stopped.beforePage = { [weak store] in if $0 == 1 { store?.cancelPhotoPrint() } }
        await store.printPhotos()?.value
        #expect(!stopped.isFinished && stopped.cancels == 1 && stopped.pages.count == 2)
        #expect(store.alert == nil && store.statusNotice.text == "已取消打印" && store.photoPrint != nil)

        // Closing the panel while a page is made does the same.
        let closed = TestPrinter()
        library.platform.printer = closed
        let task = store.printPhotos()
        store.endPhotoPrint()
        await task?.value
        #expect(store.photoPrint == nil && !closed.isFinished && closed.cancels == 1)
    }

    @Test func offlinePhotosAreListedAndNothingIsPrintedWithoutPhotos() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        #expect(store.canPerform(.printPhotos, source: .photo(store.rolls[0].assets[0].id)))
        library.platform.sourceProbe = SourceProbe(exists: { $0.lastPathComponent != "A.png" && FileManager.default.fileExists(atPath: $0.path) })
        store.refreshSourceAvailability()
        await select(library)
        for _ in 0..<400 where !store.isSourceMissing(store.rolls[0].assets[0]) { try await Task.sleep(for: .milliseconds(5)) }
        store.beginPhotoPrint()
        #expect(store.photoPrint?.offline == ["A.png"] && store.photoPrint?.assetIDs == [store.rolls[0].assets[1].id])
        let image = try await store.photoPrintPreview(.init(), page: 7, maxDimension: 297)
        #expect(image.width == 210 && image.height == 297)
        store.endPhotoPrint()
        await store.selectAsset(store.rolls[0].assets[0].id)
        store.beginPhotoPrint()
        #expect(store.photoPrint == nil && store.statusNotice.text.contains("A.png"))
    }

    @Test func aContactSheetShrinksToThePaperAndSaysSo() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, printer = TestPrinter()
        store.beginContactSheet()
        library.platform.printer = printer
        await store.sendContactSheetToPrinter()?.value
        #expect(printer.isFinished && printer.pages.count == 1 && library.platform.printerDialogs == [1], "\(store.alert?.text ?? "")")
        // The whole sheet at 300 ppi, wherever the paper is narrower.
        let page = try #require(printer.pages.first)
        #expect(abs(page.picture.width - 2480) <= 1 && abs(page.picture.height - 3508) <= 1 && page.rect.width < 202)
        #expect(store.contactSheet?.sent?.text == "已送到打印机：1 页，缩小到 96% 以适合纸张")
        #expect(store.contactSheet?.isPrinting == false && store.contactSheet?.files.isEmpty == true)

        let jammed = TestPrinter()
        jammed.beforePage = { _ in throw PrintJob.Failure() }
        library.platform.printer = jammed
        await store.sendContactSheetToPrinter()?.value
        #expect(store.alert?.text == "打印已中止：打印系统没有接受这份文档。" && store.contactSheet?.sent == nil && jammed.cancels == 1)
    }
}
