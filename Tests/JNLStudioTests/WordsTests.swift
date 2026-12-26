import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import JNLCore
import Testing
@testable import JNLStudio

@Suite
struct WordsTests {
    @Test func hierarchyIsCleanedAndKeptOptional() throws {
        #expect(LibraryStore.cleanKeyword(" 地点 // 京都 ") == "地点/京都")
        #expect(LibraryStore.cleanKeywords(["地点/京都", "地点 / 京都", " "]) == ["地点/京都"])
        var asset = FilmAsset(url: URL(fileURLWithPath: "/tmp/a.jpg"))
        asset.title = "春"
        asset.caption = "鸭川"
        asset.keywords = ["地点/京都"]
        let data = try JSONEncoder().encode(asset)
        let decoded = try JSONDecoder().decode(FilmAsset.self, from: data)
        #expect(decoded.title == "春" && decoded.caption == "鸭川" && decoded.keywords == ["地点/京都"])
    }

    @Test func exportsPhotoWordsInStandardXMP() {
        let metadata = ExportMetadata(title: "春", rating: 4, colorLabel: 1, photoKeywords: ["地点/京都"], caption: "鸭川")
        let packet = metadata.xmpPacket(version: "1")
        #expect(packet.contains("dc:subject") && packet.contains("地点/京都"))
        #expect(packet.contains("lr:hierarchicalSubject") && packet.contains("地点|京都"))
        #expect(packet.contains("鸭川"))
        #if canImport(FoundationXML)
        #expect(XMLParser(data: Data(packet.utf8)).parse())
        #endif
    }

    @Test func hostileOrMissingSidecarsAreIgnored() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = folder.appendingPathComponent("photo.jpg")
        try Data([0]).write(to: original)
        #expect(XMPMetadata.read(for: original) == nil)
        try Data("<rdf:RDF><rdf:Description><dc:title>unterminated".utf8)
            .write(to: original.appendingPathExtension("xmp"))
        #expect(XMPMetadata.read(for: original) == nil)
    }
}
