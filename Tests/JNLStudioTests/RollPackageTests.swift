import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@Suite(.serialized)
@MainActor
struct RollPackageTests {
    private func look(_ name: String, gain: Double = 1) throws -> ColorLook {
        let corners = (0..<8).map { i in
            [i & 1, (i >> 1) & 1, i >> 2].map { String(Double($0) * gain) }.joined(separator: " ")
        }
        let text = "TITLE \"\(name)\"\nLUT_3D_SIZE 2\n" + corners.joined(separator: "\n") + "\n"
        return ColorLook(name: name, sourceFilename: name + ".cube", cube: try CubeLUT.parse(data: Data(text.utf8), fallbackTitle: name))
    }

    private func folder(_ library: DarkroomLibrary, _ name: String) throws -> URL {
        let url = library.root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Packs the first roll of a library as a user would.
    private func pack(_ library: DarkroomLibrary, originals: Bool) async throws -> URL {
        let out = try folder(library, "packed")
        library.platform.answers = [originals ? "" : StudioPrompt.alternativeAnswer]
        library.platform.choices = [[out]]
        await library.store.packageRoll(library.store.rolls[0].id)
        #expect(library.store.alert == nil)
        let name = try #require(try FileManager.default.contentsOfDirectory(atPath: out.path).sorted().last)
        return out.appendingPathComponent(name)
    }

    @Test func digestsAgreeWithTheStandards() {
        var sha = SHA256Digest(), crc = CRC32Digest()
        #expect(sha.hex() == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        for piece in ["a", "b", "c"] { sha.update(Data(piece.utf8)) }
        #expect(sha.hex() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        var long = SHA256Digest()
        for count in [1, 63, 64, 65, 200, 607] { long.update(Data(repeating: 97, count: count)) }
        #expect(long.hex() == "41edece42d63e8d9bf515a9ba6932e1c20cbc9f5a5d134645adb5db1b9737ea3")
        crc.update(Data("123456789".utf8))
        #expect(crc.value == 0xcbf4_3926)
    }

    @Test func fixedPackagesWrittenOnBothPlatformsOpenAndExtract() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["mac-written.jnlroll", "windows-written.jnlroll"] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/" + name)
            let package = try RollPackage(reading: url)
            #expect(package.roll.assets.count == 3 && package.contained.count == 2)
            let files = try package.extract(into: root.appendingPathComponent(name))
            #expect(files.keys.sorted() == ["A.png", "B.png"])
            for file in files.values {
                let data = try Data(contentsOf: file)
                #expect(data.starts(with: [0x89, 0x50, 0x4e, 0x47]))
            }
        }
    }

    @Test func aRollArrivesWithEverythingInAnotherLibrary() async throws {
        let lut = try look("Warm")
        let source = try await DarkroomLibrary(["A.png", "B.png", "gone.png"], looks: [lut]) { assets in
            assets[0].adjustments.exposure = 0.7
            assets[0].adjustments.colorLookID = lut.id
            assets[0].rating = 4
            assets[0].caption = "鸭川"
            var record = FrameRecord()
            record.set(.note, "雨")
            assets[0].record = record
            assets[0].snapshots = [DevelopmentSnapshot(name: "早", of: assets[0])]
            assets[0].lastExport = ExportRecord(date: .now, url: assets[0].url, edits: "x")
            var copy = assets[0].virtualCopy(index: 1, filename: "A 副本.png")
            copy.adjustments.exposure = -0.3
            assets.append(copy)
            assets[2].trashedAt = .now
        }
        defer { source.close() }
        source.store.rolls[0].rollNotes = "第一卷"
        // A library just opened measures its photos in the background.
        for _ in 0..<2_000 where source.store.rolls[0].assets.contains(where: { $0.trashedAt == nil && $0.filmAnalysis == nil }) {
            try await Task.sleep(for: .milliseconds(5))
        }
        let before = source.store.rolls[0]
        #expect(before.assets.allSatisfy { $0.trashedAt != nil || $0.filmAnalysis != nil })
        let file = try await pack(source, originals: true)
        #expect(source.platform.prompts == [.packageRoll] && file.lastPathComponent == "测试.jnlroll")
        #expect(source.store.rolls[0] == before && !source.store.isImporting)
        // Nothing tells where the photos were, and what was in the trash stays behind.
        let bytes = try Data(contentsOf: file)
        #expect(bytes.range(of: Data(source.root.lastPathComponent.utf8)) == nil)
        #expect(bytes.range(of: Data("gone.png".utf8)) == nil)

        let target = try await DarkroomLibrary(["Other.png"])
        defer { target.close() }
        let away = try folder(target, "away")
        target.platform.answers = [StudioPrompt.alternativeAnswer]
        target.platform.choices = [[away]]
        await target.store.importURLs([file])
        #expect(target.store.alert == nil && target.platform.prompts == [.unpackRoll])
        #expect(target.store.rolls.count == 2 && !target.store.isImporting)
        let roll = target.store.rolls[1]
        #expect(target.store.selectedRollID == roll.id && roll.name == "测试" && roll.rollNotes == "第一卷")
        #expect(roll.assets.count == 3 && roll.id != before.id)
        #expect(Set(roll.assets.map(\.id)).isDisjoint(with: before.assets.map(\.id)))
        let photo = roll.assets[0], copy = roll.assets[2]
        #expect(copy.copyOf == photo.id && copy.url == photo.url && copy.adjustments.exposure == -0.3)
        #expect(photo.adjustments == before.assets[0].adjustments && photo.filmAnalysis == before.assets[0].filmAnalysis)
        #expect(photo.rating == 4 && photo.caption == "鸭川" && photo.record == before.assets[0].record && photo.lastExport == nil)
        #expect(photo.snapshots?.map(\.name) == ["早"])
        #expect(target.store.customColorLooks.map(\.cube) == [lut.cube])
        #expect(roll.sourceFolder?.lastPathComponent == "测试")
        #expect(photo.url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == "away")
        #expect(try Data(contentsOf: photo.url) == Data("fixture A.png".utf8))

        // One step takes it back. The unpacked files stay.
        target.undo()
        #expect(target.store.rolls.count == 1 && FileManager.default.fileExists(atPath: photo.url.path))

        // Once more: a second folder beside the first, the LUT is known.
        target.platform.answers = [StudioPrompt.alternativeAnswer]
        target.platform.choices = [[away]]
        await target.store.importURLs([file])
        #expect(target.store.rolls.count == 2 && target.store.customColorLooks.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: away.path).sorted() == ["测试", "测试 2"])
    }

    @Test func aSecondPackageStandsBesideTheFirst() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let first = try await pack(library, originals: false)
        let bytes = try Data(contentsOf: first)
        _ = try await pack(library, originals: false)
        let folder = first.deletingLastPathComponent()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["测试 2.jnlroll", "测试.jnlroll"])
        #expect(try Data(contentsOf: first) == bytes)
    }

    @Test func missingOriginalsAreAskedFor() async throws {
        let source = try await DarkroomLibrary(["A.png", "B.png", "C.png"])
        defer { source.close() }
        let file = try await pack(source, originals: false)
        let target = try await DarkroomLibrary(["Other.png"])
        defer { target.close() }
        let here = try folder(target, "here"), there = try folder(target, "there/deep")
        let package = here.appendingPathComponent("roll.jnlroll")
        try FileManager.default.copyItem(at: file, to: package)
        func copy(_ name: String, to folder: URL) throws {
            try FileManager.default.copyItem(at: source.root.appendingPathComponent(name), to: folder.appendingPathComponent(name))
        }
        try copy("A.png", to: here)

        // Giving up leaves the library as it was.
        target.platform.answers = [nil]
        await target.store.importURLs([package])
        #expect(target.platform.prompts == [.missingOriginals] && target.store.rolls.count == 1 && !target.store.isImporting)

        // One lies beside the package. An empty folder leads to the same question.
        try copy("B.png", to: there)
        try copy("C.png", to: there)
        target.platform.prompts = []
        target.platform.answers = ["", ""]
        target.platform.choices = [[], [there.deletingLastPathComponent()]]
        await target.store.importURLs([package])
        #expect(target.platform.prompts == [.missingOriginals, .missingOriginals])
        let roll = try #require(target.store.rolls.last)
        #expect(roll.assets.map { $0.url.deletingLastPathComponent().lastPathComponent } == ["here", "deep", "deep"])

        // Later is an answer as well: the photo is offline until it is found.
        target.undo()
        try FileManager.default.removeItem(at: there.appendingPathComponent("C.png"))
        target.platform.answers = [StudioPrompt.alternativeAnswer]
        target.platform.choices = []
        await target.store.importURLs([package])
        #expect(target.store.rolls.count == 2 && target.store.rolls[1].assets.count == 3)
        #expect(target.store.statusNotice.parts.contains { $0.key == "package.offline" && $0.arguments == ["2"] })
    }

    @Test func offlineOriginalsAreCountedAndLeftOut() async throws {
        let source = try await DarkroomLibrary(["A.png", "B.png"])
        defer { source.close() }
        try FileManager.default.removeItem(at: source.root.appendingPathComponent("B.png"))
        let file = try await pack(source, originals: true)
        #expect(source.platform.lastPrompt?.message.parts.map(\.key) == ["package.askDetail", "package.askOffline"])
        let package = try RollPackage(reading: file)
        #expect(package.contained.keys.sorted() == ["A.png"] && package.roll.assets.count == 2)
    }

    @Test func cancellingLeavesNothingBehind() async throws {
        let source = try await DarkroomLibrary(["A.png", "B.png"])
        defer { source.close() }
        let out = try folder(source, "out"), roll = source.store.rolls[0]
        let urls = Set(roll.assets.map(\.url))
        let writing = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try RollPackage.write(roll, looks: [], originals: urls, in: out)
        }
        await #expect(throws: CancellationError.self) { _ = try await writing.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: out.path).isEmpty)

        let package = try RollPackage(reading: try await pack(source, originals: true))
        let target = out.appendingPathComponent("unpacked", isDirectory: true)
        let reading = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try package.extract(into: target)
        }
        await #expect(throws: CancellationError.self) { _ = try await reading.value }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func extractionRefusesSymlinkedPackageDirectories() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let original = nested.appendingPathComponent("A.png")
        try Data("fixture".utf8).write(to: original)
        let roll = FilmRoll(name: "Roll", sourceFolder: root, assets: [FilmAsset(url: original)])
        let packageURL = try RollPackage.write(roll, looks: [], originals: [original], in: root)
        let package = try RollPackage(reading: packageURL)
        let destination = root.appendingPathComponent("destination", isDirectory: true)
        let outside = root.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        #expect(throws: RollPackageError.damaged) {
            try package.extract(into: destination) { _, _, _ in
                try? FileManager.default.createSymbolicLink(at: destination.appendingPathComponent("source"), withDestinationURL: outside)
            }
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("A.png").path))
    }

    @Test func sameNamesAndForeignNamesStayApart() {
        let root = URL(fileURLWithPath: "/scans", isDirectory: true)
        func asset(_ path: String) -> FilmAsset { FilmAsset(url: URL(fileURLWithPath: path)) }
        let roll = FilmRoll(name: "R", sourceFolder: root, assets: [
            asset("/scans/a/1.tif"), asset("/scans/A/1.TIF"), asset("/else/x: 1?.tif"), asset("/else/CON.tif"),
        ])
        let names = RollPackage.names(for: roll)
        #expect(roll.assets.map { names[$0.url] } == ["a/1.tif", "2/A/1.TIF", "x_ 1_.tif", "_CON.tif"])
        #expect(names.values.allSatisfy(StoredZip.isSafe))
        for path in ["", "/a", "a//b", "../a", "a/..", "./a", "C:/a", "a\\b", "a/ ", "a.", "nul", "com1.tif", "a\u{0}b"] {
            #expect(!StoredZip.isSafe(path), "\(path)")
        }
    }

    // MARK: Files from anywhere

    private func refuses(_ data: Data, in folder: URL, _ expected: RollPackageError = .damaged, line: Int = #line) throws {
        let url = folder.appendingPathComponent(UUID().uuidString + ".jnlroll")
        try data.write(to: url)
        #expect(throws: expected, "line \(line)") { try RollPackage(reading: url) }
    }

    /// Replaces text of the same length, wherever it stands.
    private func replacing(_ old: String, _ new: String, in data: Data) -> Data {
        precondition(old.utf8.count == new.utf8.count)
        var result = data, from = data.startIndex
        while let range = result.range(of: Data(old.utf8), in: from..<result.endIndex) {
            result.replaceSubrange(range, with: Data(new.utf8))
            from = range.upperBound
        }
        return result
    }

    @Test func hostileAndDamagedPackagesAreRefused() async throws {
        let source = try await DarkroomLibrary(["AAAAAA.png", "BBBBBB.png"])
        defer { source.close() }
        let file = try await pack(source, originals: true), good = try Data(contentsOf: file)
        let bad = try folder(source, "bad")
        #expect(try RollPackage(reading: file).contained.count == 2)

        try refuses(Data(), in: bad)
        try refuses(Data(repeating: 0, count: 4_096), in: bad)
        try refuses(good.dropLast(1), in: bad)
        try refuses(good.prefix(good.count / 2), in: bad)
        try refuses(good.dropFirst(40), in: bad)
        // Two entries of one name, and names that leave the folder.
        try refuses(replacing("originals/BBBBBB.png", "originals/AAAAAA.png", in: good), in: bad)
        try refuses(replacing("originals/BBBBBB.png", "originals/../../x.pn", in: good), in: bad)
        // Something changed in the description of the roll.
        try refuses(replacing("\"rating\":0", "\"rating\":5", in: good), in: bad)

        // A directory whose entries claim more than there is, or each other's bytes.
        let end = good.count - 22
        let start = Int(good[end + 16]) | Int(good[end + 17]) << 8 | Int(good[end + 18]) << 16
        var large = good
        for offset in [20, 24] { large.replaceSubrange(start + offset..<start + offset + 4, with: [0xfe, 0xff, 0xff, 0x7f]) }
        try refuses(large, in: bad)
        var packed = good
        packed[start + 10] = 8
        try refuses(packed, in: bad)
        let first = start + 46 + Int(good[start + 28])
        var shared = good
        shared.replaceSubrange(first + 42..<first + 46, with: good[start + 42..<start + 46])
        try refuses(shared, in: bad)
        var many = good
        for offset in [8, 10] { many.replaceSubrange(end + offset..<end + offset + 2, with: [0xf0, 0xff]) }
        try refuses(many, in: bad)
    }

    @Test func aChangedOriginalStopsTheImportAndLeavesNoFolder() async throws {
        let source = try await DarkroomLibrary()
        defer { source.close() }
        let file = try await pack(source, originals: true)
        try replacing("fixture A.png", "fixture B.png", in: Data(contentsOf: file)).write(to: file)
        source.platform.prompts = []
        source.platform.answers = [""]
        await source.store.importURLs([file])
        #expect(source.platform.prompts == [.unpackRoll] && source.store.rolls.count == 1 && !source.store.isImporting)
        #expect(source.store.alert?.parts.map(\.key) == ["package.openFailed", "package.damaged"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) == [file.lastPathComponent])
    }

    @Test func aNewerPackageSaysSo() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("new.jnlroll")
        let zip = try StoredZip.Writer(file)
        _ = try zip.add("manifest.json", Data(#"{"format":"jnlroll","version":2,"something":"else"}"#.utf8))
        try zip.finish()
        #expect(throws: RollPackageError.newer) { try RollPackage(reading: file) }
    }

    @Test func nothingIsPackedWhileAnImportRuns() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let source = StudioCommand.Source.roll(library.store.rolls[0].id)
        #expect(library.store.canPerform(.packageRoll, source: source))
        library.store.isImporting = true
        #expect(!library.store.canPerform(.packageRoll, source: source) && library.store.refusal(of: .packageRoll) != nil)
        library.store.isImporting = false
    }
}
