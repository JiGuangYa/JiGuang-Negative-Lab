import Foundation
import Testing
import JNLCore
@testable import JNLStudio

struct RollPackageTests {
    @Test func roundTripHasNoAbsolutePathsAndCanRemapIDs() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("scans", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let original = source.appendingPathComponent("frame 01.ppm")
        try PortablePixmap.encode(try RGBA8Image(width: 2, height: 2, pixels: [0, 0, 0, 255, 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255])).write(to: original)
        let asset = FilmAsset(url: original)
        let roll = FilmRoll(id: UUID(), name: "Archive", sourceFolder: source, assets: [asset])
        let output = root.appendingPathComponent("archive.jnlroll")
        try RollPackage.write(roll: roll, to: output, includeOriginals: true)
        let contents = try RollPackage.read(from: output)
        #expect(contents.roll.id != roll.id)
        #expect(contents.roll.sourceFolder == nil)
        #expect(!contents.roll.assets[0].url.path.hasPrefix("/"))
        #expect(contents.originals.count == 1)
        #expect(contents.manifest.entries.contains { $0.path == "roll.json" })
    }

    @Test func existingDestinationAndUnsafePathAreRejected() throws {
        let root = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let output = root.appendingPathComponent("archive.jnlroll")
        try RollPackage.write(roll: FilmRoll(name: "A"), to: output)
        #expect(throws: (any Error).self) { try RollPackage.write(roll: FilmRoll(name: "B"), to: output) }
        let bad = root.appendingPathComponent("bad.jnlroll")
        var bytes = Data()
        func u16(_ v: UInt16) { var x = v.littleEndian; bytes.append(Data(bytes: &x, count: 2)) }
        func u32(_ v: UInt32) { var x = v.littleEndian; bytes.append(Data(bytes: &x, count: 4)) }
        u32(0x04034b50); u16(20); u16(0); u16(0); u16(0); u16(0); u32(0); u32(0); u32(0); u16(4); u16(0); bytes.append(Data("../x".utf8))
        try bytes.write(to: bad)
        #expect(throws: RollPackageError.self) { try RollPackage.read(from: bad) }
    }
}
