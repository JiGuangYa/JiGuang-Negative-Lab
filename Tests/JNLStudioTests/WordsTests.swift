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

    @Test func commonSidecarPacketsReadNamespacesLanguagesAndHierarchy() throws {
        let packets = [
            """
<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmlns:foo="http://ns.adobe.com/xap/1.0/" foo:Rating="4" foo:Label="Green"><dc:title xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li xml:lang="fr">Titre</rdf:li><rdf:li xml:lang="x-default">Title</rdf:li></rdf:Alt></dc:title><dc:subject xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Bag><rdf:li>Kyoto</rdf:li></rdf:Bag></dc:subject><lr:hierarchicalSubject xmlns:lr="http://ns.adobe.com/lightroom/1.0/"><rdf:Bag><rdf:li>Place|Kyoto</rdf:li></rdf:Bag></lr:hierarchicalSubject></rdf:Description></rdf:RDF></x:xmpmeta>
""",
            """
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description><xmp:Rating xmlns:xmp="http://ns.adobe.com/xap/1.0/">3</xmp:Rating><xmp:Label xmlns:xmp="http://ns.adobe.com/xap/1.0/">Red</xmp:Label><dc:description xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Alt><rdf:li xml:lang="x-default">Caption</rdf:li></rdf:Alt></dc:description></rdf:Description></rdf:RDF>
""",
            """
<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description><dc:subject xmlns:dc="http://purl.org/dc/elements/1.1/"><rdf:Bag><rdf:li>Street</rdf:li><rdf:li>Place|Kyoto</rdf:li></rdf:Bag></dc:subject><Iptc4xmpCore:Location xmlns:Iptc4xmpCore="http://iptc.org/std/Iptc4xmpCore/1.0/xmlns/">Kyoto</Iptc4xmpCore:Location></rdf:Description></rdf:RDF>
""",
            """
<x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"><rdf:Description xmp:Rating="-1" xmlns:xmp="http://ns.adobe.com/xap/1.0/"/></rdf:RDF></x:xmpmeta>
""",
        ]
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (index, packet) in packets.enumerated() {
            let original = folder.appendingPathComponent("photo\(index).jpg")
            try Data([0]).write(to: original)
            try Data(packet.utf8).write(to: original.deletingPathExtension().appendingPathExtension("xmp"))
            let value = try #require(XMPMetadata.read(for: original))
            if index == 0 { #expect(value.rating == 4 && value.title == "Title" && value.keywords == ["Place/Kyoto"] && value.label == "Green") }
            if index == 1 { #expect(value.rating == 3 && value.caption == "Caption" && value.label == "Red") }
            if index == 2 { #expect(value.place == "Kyoto" && value.keywords.contains("Place/Kyoto")) }
            if index == 3 { #expect(value.rating == nil) }
        }
    }
}

@Suite(.serialized)
@MainActor
struct WordsStoreTests {
    @Test func partialWordEditLeavesOtherFieldsAndSupportsSelectionKeywords() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let ids = library.store.rolls[0].assets.map(\.id)
        library.store.mutateAsset(ids[0]) { $0.caption = "one"; $0.keywords = ["Place/Kyoto"] }
        library.store.mutateAsset(ids[1]) { $0.caption = "two"; $0.keywords = ["Street"] }
        library.store.setWords(title: "Shared", for: ids)
        #expect(library.store.asset(withID: ids[0])?.caption == "one")
        #expect(library.store.asset(withID: ids[1])?.caption == "two")
        library.store.setWords(addKeywords: ["Film"], removeKeywords: ["Street"], for: ids)
        #expect(library.store.asset(withID: ids[0])?.keywords?.contains("Film") == true)
        #expect(library.store.asset(withID: ids[1])?.keywords == ["Film"])
    }

    @Test func typedKeywordsSplitAtEveryUsualSeparator() {
        #expect(LibraryStore.splitKeywords("地点/京都，夜景、鸭川; 人像；胶片,\n, 展览") == ["地点/京都", "夜景", "鸭川", "人像", "胶片", "展览"])
        #expect(LibraryStore.splitKeywords(" ， ") == [])
    }

    @Test func aSelectionEditsOnlyWhatItsPhotosShare() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let store = library.store, ids = store.rolls[0].assets.map(\.id)
        store.setSharedKeywords(from: "Kyoto，夜景", for: [ids[0]])
        store.setSharedKeywords(from: "人像、kyoto", for: [ids[1]])
        store.setWords(title: "春", for: [ids[0]])
        let words = store.words(of: ids)
        #expect(words.keywords == ["Kyoto"] && words.mixesKeywords && words.mixesTitles && words.title.isEmpty && !words.mixesCaptions)
        // The unchanged field changes nothing, and leaves no undo step.
        let position = store.editPosition
        store.setSharedKeywords(from: "Kyoto", for: ids)
        #expect(store.editPosition == position)
        store.setSharedKeywords(from: "展览", for: ids)
        #expect(ids.map { store.asset(withID: $0)?.keywords } == [["夜景", "展览"], ["人像", "展览"]])
        store.deleteKeyword("展览")
        #expect(ids.map { store.asset(withID: $0)?.keywords } == [["夜景"], ["人像"]])
    }

    @Test func renamingStartsWithTheKeyword() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, id = library.asset.id
        store.setWords(keywords: ["地点/京都"], for: [id])
        library.platform.answers = ["地点/大阪"]
        store.renameKeywordWithPrompt("地点/京都")
        #expect(library.platform.lastPrompt?.initialText == .literal("地点/京都"))
        #expect(store.asset(withID: id)?.keywords == ["地点/大阪"])
    }
}
