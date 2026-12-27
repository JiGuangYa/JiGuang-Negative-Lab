import Foundation
import Testing
@testable import JNLStudio

struct RenamedFolderSearchTests {
    private func fixture(_ names: [String], copies: Int = 1) async throws -> (TestEngine, FilmRoll, URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-renamed-\(UUID().uuidString)")
        let old = root.appendingPathComponent("scans/胶卷 100", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        let engine = TestEngine()
        var assets: [FilmAsset] = []
        for (index, name) in names.enumerated() {
            let url = old.appendingPathComponent(name)
            try Data(repeating: UInt8(index + 3), count: 24 + index).write(to: url)
            await engine.record(ImageMetadata(pixelWidth: 96, pixelHeight: 64), for: url)
            assets += await engine.importSources([url])
        }
        let renamed = old.deletingLastPathComponent().appendingPathComponent("胶卷 100_20250605-柯达GC400", isDirectory: true)
        try FileManager.default.createDirectory(at: renamed, withIntermediateDirectories: true)
        for copy in 0..<copies {
            let folder = copy == 0 ? renamed : renamed.deletingLastPathComponent().appendingPathComponent("copy-\(copy)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for name in names {
                try FileManager.default.copyItem(at: old.appendingPathComponent(name), to: folder.appendingPathComponent(name))
            }
        }
        try FileManager.default.removeItem(at: old)
        return (engine, FilmRoll(name: "胶卷 100", sourceFolder: old, assets: assets), root)
    }

    @Test func renamedFolderIsFoundAndDuplicateIsListed() async throws {
        let (engine, roll, root) = try await fixture(["one.png", "two.png"], copies: 2)
        defer { try? FileManager.default.removeItem(at: root) }
        let offer = try #require(await engine.renamedFolderOffer(for: [roll], availability: Dictionary(uniqueKeysWithValues: roll.assets.map { ($0.url, false) })))
        #expect(offer.candidates.count == 2)
        #expect(offer.candidates.allSatisfy { $0.matches.allSatisfy { $0.isFull } })
    }

    @Test func partialAndDifferentSizeAreNotFullMatches() async throws {
        let (engine, roll, root) = try await fixture(["one.png", "two.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let candidate = root.appendingPathComponent("scans/胶卷 100_20250605-柯达GC400/two.png")
        try FileManager.default.removeItem(at: candidate)
        let offer = try #require(await engine.renamedFolderOffer(for: [roll], availability: Dictionary(uniqueKeysWithValues: roll.assets.map { ($0.url, false) })))
        #expect(offer.partial)
        #expect(offer.candidates.allSatisfy { $0.matches.allSatisfy { !$0.isFull } })
    }

    @Test func renamedParentIsFoundThroughItsReachableGrandparent() async throws {
        let (engine, original, root) = try await fixture(["one.png", "two.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let oldParent = root.appendingPathComponent("scans")
        let oldRoll = oldParent.appendingPathComponent("胶卷 100")
        let newParent = root.appendingPathComponent("renamed-scans")
        try FileManager.default.createDirectory(at: newParent, withIntermediateDirectories: true)
        let existing = oldParent.appendingPathComponent("胶卷 100_20250605-柯达GC400")
        try FileManager.default.moveItem(at: existing, to: newParent.appendingPathComponent("胶卷 100_20250605-柯达GC400"))
        try FileManager.default.removeItem(at: oldParent)
        let moved = FilmRoll(name: original.name, sourceFolder: oldRoll, assets: original.assets)
        let offer = try #require(await engine.renamedFolderOffer(for: [moved], availability: Dictionary(uniqueKeysWithValues: moved.assets.map { ($0.url, false) })))
        #expect(offer.candidates.contains { $0.matches.contains(where: { $0.isFull }) && $0.folder.hasSuffix("renamed-scans") })
    }

    @Test func sameNamesWithDifferentBytesDoNotBecomeAFullMatch() async throws {
        let (engine, roll, root) = try await fixture(["one.png", "two.png"])
        defer { try? FileManager.default.removeItem(at: root) }
        let wrong = root.appendingPathComponent("scans/胶卷 100_20250605-柯达GC400/one.png")
        try Data(repeating: 0, count: 999).write(to: wrong)
        let offer = await engine.renamedFolderOffer(for: [roll], availability: Dictionary(uniqueKeysWithValues: roll.assets.map { ($0.url, false) }))
        #expect(offer != nil)
        #expect(offer?.candidates.allSatisfy { $0.matches.allSatisfy { !$0.isFull } } == true)
    }

    #if os(Windows)
    @Test func unreachableUNCVolumeIsReportedOffline() async throws {
        let engine = TestEngine()
        let asset = FilmAsset(url: URL(fileURLWithPath: #"\\nas\share\胶卷 100\DSC_0001.png"#))
        let roll = FilmRoll(name: "UNC", assets: [asset])
        let offer = await engine.renamedFolderOffer(for: [roll], availability: [asset.url: false])
        #expect(offer?.offlineVolume == true)
    }
    #endif
}
