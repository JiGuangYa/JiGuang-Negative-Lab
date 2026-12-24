import Foundation
import Testing
@testable import JNLStudio

@MainActor
struct StudioLogTests {
    @Test func notesBelongToThisReleaseAndAppearOnce() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let url = library.root.appendingPathComponent("CHANGELOG.md")
        try "## Unreleased\n\nNext\n\n## 1.2.0 — Today\n\nNow\n- One\n- Two\n- Three\n- Four\n\n## 1.1.0 — Yesterday\n\nOld".write(to: url, atomically: true, encoding: .utf8)
        let store = library.store
        store.configureRelease("1.1.0", changelog: url)
        store.releaseNotes = nil
        store.configureRelease("1.2.0", changelog: url)
        #expect(store.releaseNotes?.lines == ["Now", "- One", "- Two", "- Three", "- Four"])
        store.releaseNotes = nil
        store.configureRelease("1.2.0", changelog: url)
        #expect(store.releaseNotes == nil)
        #expect(store.perform(.whatsNew) && store.releaseNotes?.version == "1.2.0")
    }

    @Test func logRotatesAndNeverIncludesFilenames() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let store = library.store, log = store.studioLog
        let url = library.root.appendingPathComponent("private-roll/secret-photo.TIFF")
        try Data(repeating: 10, count: StudioLog.limit).write(to: log.url)
        store.recordEvent(.failure, source: url)
        store.recordEvent(.failure, source: url.appendingPathExtension("secret"))
        #expect(store.perform(.revealLog))
        #expect(library.platform.revealed == log.url)
        let data = try Data(contentsOf: log.url)
        #expect(data.count <= StudioLog.limit)
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains(".tiff") && !text.contains("secret") && !text.contains("private-roll"))
        store.alert = StudioMessage("studio.saveLibrary", "图库保存失败：%@", url.path)
        store.alert = .literal(url.path)
        let after = String(decoding: try Data(contentsOf: log.url), as: UTF8.self)
        #expect(after.contains("failure studio.saveLibrary") && !after.contains("secret") && !after.contains("private-roll"))
    }
}
