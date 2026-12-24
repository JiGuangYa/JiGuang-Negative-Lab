import Foundation
import JNLCore
import Testing

@Suite struct WebAlbumTests {
    private func page(_ style: WebAlbumStyle = .dark, photos: [WebAlbumPhoto]) -> String {
        WebAlbum.head(title: "京都 <秋>", details: "Portra 400 & 800", note: "第一行\n\n\"第二行\"", style: style)
            + photos.enumerated().map { WebAlbum.photo($1, number: $0 + 1) }.joined() + WebAlbum.tail
    }

    @Test func whatPeopleWriteStaysText() {
        let photo = WebAlbumPhoto(source: "photos/001.jpg", overview: "overview/001.jpg", width: 3000, height: 2000,
                                  facts: ["f/8 · 1/125", "<script>alert(1)</script>"], note: "a & b")
        let html = page(photos: [photo])
        #expect(html.contains("<title>京都 &lt;秋&gt;</title>") && html.contains("Portra 400 &amp; 800"))
        #expect(html.contains("<p>第一行</p><p>&quot;第二行&quot;</p>") && html.contains("a &amp; b"))
        #expect(!html.contains("<script>alert"))
        #expect(WebAlbum.escaped("'\"") == "&#39;&quot;")
    }

    @Test func thePageNeedsNoNetwork() {
        let html = page(.system, photos: [WebAlbumPhoto(source: "photos/001.jpg", width: 10, height: 10, facts: [])])
        for word in ["http:", "https:", "//cdn", "@import", "url("] { #expect(!html.contains(word), "\(word)") }
        #expect(html.contains("data-style=\"system\"") && html.contains("content=\"dark light\""))
    }

    @Test func aFolderLinksToTheLargePictureAndAFileToItself() {
        var photo = WebAlbumPhoto(source: "photos/001.jpg", overview: "overview/001.jpg", width: 3000, height: 2000, facts: ["#1"])
        var html = WebAlbum.photo(photo, number: 1)
        #expect(html.contains("href=\"photos/001.jpg\"") && html.contains("src=\"overview/001.jpg\"") && html.contains("--shape:1.5"))
        photo.source = "data:image/jpeg;base64,AAAA"
        photo.overview = nil
        photo.facts = []
        // XPan frames keep room for their neighbours.
        photo.width = 6500
        photo.height = 1000
        html = WebAlbum.photo(photo, number: 7)
        #expect(html.contains("href=\"#7\"") && html.components(separatedBy: "base64").count == 2)
        #expect(html.contains("--shape:3.0") && html.contains("alt=\"7\""))
    }

    @Test func unknownSettingsFallBack() throws {
        let recipe = WebAlbumRecipe(longEdge: 5, captions: [.date, .number, .date]).normalized
        #expect(recipe.longEdge == 2048 && recipe.captions == [.number, .date])
        #expect(try JSONDecoder().decode(WebAlbumRecipe.self, from: JSONEncoder().encode(recipe)) == recipe)
    }
}
