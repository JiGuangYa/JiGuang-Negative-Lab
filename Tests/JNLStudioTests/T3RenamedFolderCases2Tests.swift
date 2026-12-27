import Foundation
import Testing
@testable import JNLStudio
@Suite(.serialized) @MainActor struct ZZReviewTwoTests {
    private func run(_ label: String, names: [(String, String)], trashedIn: Int?, size: (Int, Int) -> Int) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-zz-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let engine = TestEngine()
        var rolls: [FilmRoll] = []
        for (r, name) in names.enumerated() {
            let old = root.appendingPathComponent("scans/\(name.0)", isDirectory: true)
            try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
            var assets: [FilmAsset] = []
            for n in 1...3 {
                let u = old.appendingPathComponent("DSC_000\(n).png")
                try Data(repeating: UInt8(n), count: size(r, n)).write(to: u)
                await engine.record(ImageMetadata(pixelWidth: 96, pixelHeight: 64), for: u)
                assets += await engine.importSources([u])
            }
            if trashedIn == r { assets[2].trashedAt = .now }
            rolls.append(FilmRoll(name: name.0, sourceFolder: old, assets: assets))
        }
        try JSONEncoder().encode(rolls).write(to: root.appendingPathComponent("library.json"))
        let library = try await DarkroomLibrary(root: root); defer { library.close() }
        let store = library.store
        for name in names { if name.1.isEmpty { try FileManager.default.removeItem(at: root.appendingPathComponent("scans/\(name.0)")); continue }; try FileManager.default.moveItem(at: root.appendingPathComponent("scans/\(name.0)"), to: root.appendingPathComponent("scans/\(name.1)")) }
        store.refreshSourceAvailability(); store.checkSources()
        while let task = store.sourceCheck.task { await task.value }
        for _ in 0..<80 { if store.renamedFolderOffer != nil { break }; try await Task.sleep(for: .milliseconds(25)) }
        let offer = try #require(store.renamedFolderOffer)
        for r in store.rolls {
            let mine = offer.candidates.compactMap { c in c.matches.first { $0.rollID == r.id }.map { (c, $0) } }
            let full = mine.filter { $0.1.isFull }.count
            let target = offer.relinkAll.first { $0.rollID == r.id }.map { ($0.folder as NSString).lastPathComponent } ?? "-"
            print("REVIEW   \(r.name): full \(full), partial \(mine.count - full) -> relink-all target \(target)")
            #expect(full >= 1)
        }
        let targets = Dictionary(uniqueKeysWithValues: offer.relinkAll.map { ($0.rollID, URL(fileURLWithPath: $0.folder, isDirectory: true)) })
        await store.relinkRolls(to: targets)
        let linked = store.rolls.map { $0.assets.filter { FileManager.default.fileExists(atPath: $0.url.path) }.count }
        if trashedIn != nil {
            #expect(linked == [3, 2, 3] && store.statusNotice.text.contains("8 张"))
        } else if label.contains("only one folder") {
            #expect(linked[0] == 0 && linked[1] == 0 && linked[2] <= 3)
        } else if label.contains("roll 10") {
            #expect(offer.relinkAll.count == 1 && linked == [0, 3])
            #expect(store.statusNotice.text.contains("3 张"))
        } else if label.contains("one size") {
            #expect(offer.relinkAll.count == 3 && linked == [3, 3, 3])
        } else {
            #expect(offer.relinkAll.count == 3 && linked == [3, 3, 3])
        }
    }
    @Test func cases() async throws {
        let plain = [("胶卷 100", "胶卷 100_2025"), ("胶卷 101", "胶卷 101_2025"), ("胶卷 102", "胶卷 102_2025")]
        try await run("one binned photo in roll 101", names: plain, trashedIn: 1, size: { 64 + $0 * 100 + $1 })
        try await run("one size coincides", names: plain, trashedIn: nil, size: { r, n in n == 1 ? 64 : 64 + r * 100 + n })
        try await run("roll 10 moved away for good, roll 100 renamed, same sizes", names: [("胶卷 10", ""), ("胶卷 100", "胶卷 100_2025")], trashedIn: nil, size: { _, _ in 64 })
        try await run("three rolls, only one folder left, same sizes", names: [("胶卷 10", ""), ("胶卷 11", ""), ("胶卷 100", "西班牙")], trashedIn: nil, size: { _, _ in 64 })
    }
}
