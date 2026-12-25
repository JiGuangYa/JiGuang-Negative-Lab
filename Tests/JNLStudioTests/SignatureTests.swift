import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct SignatureTests {
    private var plain: ExportMetadata { ExportMetadata(title: "A", rating: 3, colorLabel: 0, filmStock: "Gold 200") }

    @Test func nothingIsWrittenUntilItIsFilledIn() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        try await library.export([library.asset])
        let metadata = try #require(library.store.exportJobs.first?.metadata)
        #expect(!metadata.isSigned)
        let packet = metadata.xmpPacket(version: "1")
        #expect(!packet.contains("dc:creator") && !packet.contains("dc:rights"))
        let text = String(decoding: try JSONEncoder().encode(metadata), as: UTF8.self)
        #expect(!text.contains("creator") && !text.contains("rights") && !text.contains("isSignatureOnly"))
        #expect(ExportRecipe(embedsMetadata: false).embedded(plain) == nil)
        #expect(ExportRecipe().embedded(plain) == plain)
        // Blank text is no signature.
        library.store.exportAuthor = " \n "
        #expect(!library.store.signedMetadata(plain, date: .now).isSigned)
    }

    @Test func theSignatureIsCopiedIntoTheJob() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store
        store.exportAuthor = " Li\nMing "
        store.exportCopyright = "© {year} Li <Ming> & Co"
        store.setSelectedRecord(.date, "1998-05-02")
        store.isExportQueuePausedForSave = true
        try await library.export(store.allAssets)
        store.exportAuthor = "Someone else"
        let year = Calendar(identifier: .gregorian).component(.year, from: .now)
        #expect(store.exportJobs.map(\.metadata?.creator) == ["Li Ming", "Li Ming"])
        #expect(store.exportJobs.map(\.metadata?.rights) == ["© 1998 Li <Ming> & Co", "© \(year) Li <Ming> & Co"])
        #expect(library.platform.defaults.string(forKey: "JNLExportAuthor") == "Someone else")
        store.exportAuthor = ""
        #expect(library.platform.defaults.object(forKey: "JNLExportAuthor") == nil)
        // A signature does not make an exported photo a changed one.
        store.resumeExportQueue()
        try await library.finishExports()
        #expect(library.state(0) == .current)
    }

    @Test func aSignatureStandsAloneWhenRatingsAreNotWanted() throws {
        var metadata = plain
        metadata.creator = "Li"
        metadata.rights = "© 2026 <Li>"
        let whole = metadata.xmpPacket(version: "1")
        #expect(whole.contains("<dc:creator><rdf:Seq><rdf:li>Li</rdf:li></rdf:Seq></dc:creator>") && whole.contains("Gold 200"))
        let alone = try #require(ExportRecipe(embedsMetadata: false).embedded(metadata)).xmpPacket(version: "1")
        #expect(alone.contains("© 2026 &lt;Li&gt;") && alone.contains("dc:creator"))
        #expect(!alone.contains("Gold 200") && !alone.contains("Rating") && !alone.contains("dc:subject"))
        #expect(XMLParser(data: Data(alone.utf8)).parse() && XMLParser(data: Data(whole.utf8)).parse())
    }
}
