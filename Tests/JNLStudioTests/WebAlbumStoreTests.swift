import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct WebAlbumStoreTests {
    private func album(_ names: [String] = ["A.png", "B.png", "C.png"]) async throws -> DarkroomLibrary {
        try await DarkroomLibrary(names) { assets in
            var record = FrameRecord()
            record.set(.number, "12")
            record.set(.aperture, "8")
            record.set(.shutter, "125")
            record.set(.place, "京都 <鸭川>")
            record.set(.note, "不公开")
            assets[0].record = record
        }
    }

    private func contents(_ folder: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: folder.path).map { $0.replacingOccurrences(of: "\\", with: "/") }.sorted()
    }

    @Test func aFolderHoldsThePageAndItsPictures() async throws {
        let library = try await album()
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        #expect(store.perform(.webAlbum))
        #expect(store.webAlbum?.title == "测试" && store.webAlbum?.assetIDs.count == 3 && store.webAlbum?.leftOut == 0)
        store.describeWebAlbum(title: "秋: 日", note: "你好")
        await store.writeWebAlbum(to: out)?.value
        let page = try #require(store.webAlbum?.file)
        // The name keeps out what a file name cannot hold.
        #expect(page.lastPathComponent == "index.html" && page.deletingLastPathComponent().lastPathComponent == "秋 日")
        #expect(try contents(page.deletingLastPathComponent()) == [
            "index.html", "overview", "overview/001.jpg", "overview/002.jpg", "overview/003.jpg",
            "photos", "photos/001.jpg", "photos/002.jpg", "photos/003.jpg",
        ])
        let html = try String(contentsOf: page, encoding: .utf8)
        #expect(html.contains("<h1>秋: 日</h1>") && html.contains("#12 · f/8 · 1/125 · 京都 &lt;鸭川&gt;"))
        // The note is private until it is asked for.
        #expect(!html.contains("不公开") && html.hasSuffix("</html>\n"))

        // A second album stands beside the first.
        await store.writeWebAlbum(to: out)?.value
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted() == ["秋 日", "秋 日 2"])
        store.endWebAlbum()
        #expect(store.webAlbum == nil)
    }

    @Test func oneFileHoldsEverythingAndReplacesOnlyItself() async throws {
        let library = try await album()
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let page = out.appendingPathComponent("album.html")
        try Data("old".utf8).write(to: page)
        store.webAlbumRecipe.packaging = .file
        store.webAlbumRecipe.captions = [.note]
        store.beginWebAlbum()
        await store.writeWebAlbum(to: page)?.value
        #expect(try contents(out) == ["album.html"] && store.webAlbum?.file == page)
        let html = try String(contentsOf: page, encoding: .utf8)
        #expect(html.components(separatedBy: "data:image/jpeg;base64,").count == 4 && html.contains("不公开"))
        // The settings are remembered.
        #expect(LibraryStore.storedWebAlbumRecipe(library.platform.defaults) == store.webAlbumRecipe)
    }

    @Test func negativesStayOutAndACancelledAlbumLeavesNothing() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png", "C.png"]) { $0[2].isConverted = false }
        defer { library.close() }
        let store = library.store, out = library.root.appendingPathComponent("web", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        store.beginWebAlbum()
        #expect(store.webAlbum?.assetIDs.count == 2 && store.webAlbum?.leftOut == 1)
        let task = store.writeWebAlbum(to: out)
        #expect(store.webAlbum?.isWriting == true && store.blocksUpdateRestart)
        store.describeWebAlbum(title: "太晚了", note: "")
        #expect(store.webAlbum?.title == "测试")
        store.cancelWebAlbum()
        await task?.value
        #expect(try contents(out).isEmpty && store.webAlbum?.file == nil && store.webAlbum?.isWriting == false)
        #expect(store.alert == nil)
    }
}
