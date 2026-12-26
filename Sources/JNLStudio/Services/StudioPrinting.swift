import Foundation
import JNLCore

/// One document on its way to the printer the user chose. Its pages are made
/// one after another. Nothing is asked of the printer after `cancel`.
@MainActor
package protocol PagePrinter: AnyObject {
    var paper: PrinterPaper { get }
    /// Adds a page with this sRGB picture at a place in millimetres.
    func print(_ picture: PrintRaster, in rect: PrintRect) async throws
    func finish() async throws
    /// Gives the document up. Also called after an error.
    func cancel()
}

package enum PrintJob {
    /// What a printer queue shows to everyone who shares it: no names of
    /// photos or rolls.
    package static let title = "JiGuang Negative Lab"
    static let pixelsPerInch = 300.0

    package struct Failure: StudioMessageError {
        package init() {}
        package var notice: StudioMessage { StudioMessage("studio.printRefused", "打印系统没有接受这份文档。") }
        package var errorDescription: String? { notice.text }
    }
}
