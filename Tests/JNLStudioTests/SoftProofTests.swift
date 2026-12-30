import Foundation
import Testing
@testable import JNLStudio

struct SoftProofTests {
    @Test func intentValuesStayICCStable() {
        #expect(SoftProofIntent.perceptual.rawValue == 0)
        #expect(SoftProofIntent.relativeColorimetric.rawValue == 1)
        #expect(SoftProofIntent.saturation.rawValue == 2)
        #expect(SoftProofIntent.absoluteColorimetric.rawValue == 3)
    }

    @Test func validPrinterProfileDirectoryIsAccepted() throws {
        try SoftProofProfile.validate(profile())
    }

    @Test func legalV2ProfileMayHaveZeroIDAndNoChad() throws {
        var bytes = [UInt8](profile(withChad: false))
        bytes.replaceSubrange(84..<100, with: repeatElement(UInt8(0), count: 16))
        try SoftProofProfile.validate(Data(bytes))
    }

    @Test func malformedOrMissingTagsAreRejected() {
        var bytes = [UInt8](profile())
        bytes[12] = UInt8(ascii: "m")
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(bytes)) }
        bytes = [UInt8](profile().dropLast(8))
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(bytes)) }
    }

    @Test func damagedTagPayloadsAndInvalidHeaderFieldsAreRejected() throws {
        // Truncated 8-byte LUT/tag payloads must be rejected before reaching a CMM.
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(damagedTruncatedTagsProfile()) }

        // Garbage device color space signature.
        var badSpace = [UInt8](profile())
        badSpace.replaceSubrange(16..<20, with: "XXXX".utf8)
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(badSpace)) }

        // Invalid ICC major version (0 or 99).
        for badVersion in [UInt8(0), UInt8(99)] {
            var bad = [UInt8](profile())
            bad[8] = badVersion
            #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(bad)) }
        }

        // Truncated wtpt (wrong type or < 20 bytes) and corrupted mft1 grid size exceeding tag length.
        var badGrid = [UInt8](profile())
        // Locate first "mft1" payload and bump its grid size from 2 to 64 (64^3 * 3 >> tag size).
        let marker = Array("mft1".utf8)
        let pos = try #require((132..<(badGrid.count - 12)).first { Array(badGrid[$0..<($0 + 4)]) == marker })
        badGrid[pos + 10] = 64
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(badGrid)) }

        // Huge mft1 grid^inCh must not crash with integer overflow.
        var overflowGrid = [UInt8](profile())
        overflowGrid[pos + 8] = 16
        overflowGrid[pos + 10] = 255
        #expect(throws: SoftProofError.self) { try SoftProofProfile.validate(Data(overflowGrid)) }

        // Directory path instead of regular file.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-softproof-dir-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: SoftProofError.self) { try SoftProofProfile.read(dir) }
    }

    #if os(macOS)
    @Test func systemGenericCMYKProfileLoads() throws {
        let candidates = [
            URL(fileURLWithPath: "/System/Library/ColorSync/Profiles/Generic CMYK Profile.icc"),
            URL(fileURLWithPath: "/Library/ColorSync/Profiles/Generic CMYK Profile.icc")
        ]
        guard let url = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            #expect(Bool(false), "macOS Generic CMYK profile is unavailable")
            return
        }
        let data = try SoftProofProfile.read(url)
        #expect(data.count >= 132)
    }
    #endif

    @Test func movedProfileIsReportedBeforeTransform() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("jnl-softproof-moved-\(UUID().uuidString).icc")
        #expect(throws: SoftProofError.self) { try SoftProofProfile.read(url) }
    }

    private func damagedTruncatedTagsProfile() -> Data {
        let names = ["desc", "cprt", "wtpt", "A2B0", "A2B1", "A2B2", "B2A0", "B2A1", "B2A2", "gamt"]
        var bytes = [UInt8](repeating: 0, count: 128)
        func write(_ offset: Int, _ text: String) {
            bytes.replaceSubrange(offset..<(offset + text.utf8.count), with: text.utf8)
        }
        func u32(_ value: Int) -> [UInt8] {
            [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
        }
        bytes[8] = 2; bytes[9] = 0x40
        write(12, "prtr"); write(16, "RGB "); write(20, "XYZ "); write(36, "acsp")
        bytes.replaceSubrange(68..<80, with: u32(0x0000f6d6) + u32(0x00010000) + u32(0x0000d32d))
        bytes += u32(names.count)
        let directoryStart = bytes.count
        bytes += [UInt8](repeating: 0, count: names.count * 12)
        var cursor = bytes.count
        for (index, name) in names.enumerated() {
            cursor = (cursor + 3) & ~3
            if bytes.count < cursor { bytes += [UInt8](repeating: 0, count: cursor - bytes.count) }
            let payload = Array("mft2\0\0\0\0".utf8)
            let offset = cursor
            bytes += payload
            cursor += payload.count
            let base = directoryStart + index * 12
            bytes.replaceSubrange(base..<(base + 4), with: name.utf8)
            bytes.replaceSubrange((base + 4)..<(base + 8), with: u32(offset))
            bytes.replaceSubrange((base + 8)..<(base + 12), with: u32(payload.count))
        }
        bytes.replaceSubrange(0..<4, with: u32(bytes.count))
        return Data(bytes)
    }

    private func profile(withChad: Bool = true) -> Data {
        func u32(_ value: Int) -> [UInt8] {
            [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
        }
        func mft1(inCh: UInt8, outCh: UInt8, grid: UInt8) -> [UInt8] {
            var out = Array("mft1\0\0\0\0".utf8) + [inCh, outCh, grid, 0]
            // Identity 3x3 s15Fixed16 matrix
            let id = [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x0001_0000]
            for v in id { out += u32(v) }
            for _ in 0..<Int(inCh) { out += (0..<256).map(UInt8.init) }
            var clutCount = Int(outCh)
            for _ in 0..<Int(inCh) { clutCount *= Int(grid) }
            out += [UInt8](repeating: 0, count: clutCount)
            for _ in 0..<Int(outCh) { out += (0..<256).map(UInt8.init) }
            return out
        }
        let descPayload = Array("desc\0\0\0\0".utf8) + u32(5) + Array("Test\0".utf8) + [UInt8](repeating: 0, count: 78)
        let cprtPayload = Array("text\0\0\0\0JNL\0".utf8)
        let wtptPayload = Array("XYZ \0\0\0\0".utf8) + u32(0x0000f6d6) + u32(0x00010000) + u32(0x0000d32d)
        let chadPayload = Array("sf32\0\0\0\0".utf8) + [0x0001_0000, 0, 0, 0, 0x0001_0000, 0, 0, 0, 0x0001_0000].flatMap(u32)
        let lut3 = mft1(inCh: 3, outCh: 3, grid: 2)
        let gamt = mft1(inCh: 3, outCh: 1, grid: 2)
        let entries: [(String, [UInt8])] = [
            ("desc", descPayload), ("cprt", cprtPayload), ("wtpt", wtptPayload)
        ] + (withChad ? [("chad", chadPayload)] : []) + [
            ("A2B0", lut3), ("A2B1", lut3), ("A2B2", lut3),
            ("B2A0", lut3), ("B2A1", lut3), ("B2A2", lut3),
            ("gamt", gamt)
        ]
        var bytes = [UInt8](repeating: 0, count: 128)
        func write(_ offset: Int, _ text: String) {
            bytes.replaceSubrange(offset..<(offset + text.utf8.count), with: text.utf8)
        }
        bytes[8] = 2; bytes[9] = 0x40
        write(12, "prtr"); write(16, "RGB "); write(20, "XYZ "); write(36, "acsp")
        bytes[84] = 1
        bytes.replaceSubrange(68..<80, with: u32(0x0000f6d6) + u32(0x00010000) + u32(0x0000d32d))
        bytes += u32(entries.count)
        let directoryStart = bytes.count
        bytes += [UInt8](repeating: 0, count: entries.count * 12)
        var cursor = bytes.count
        for (index, entry) in entries.enumerated() {
            cursor = (cursor + 3) & ~3
            if bytes.count < cursor { bytes += [UInt8](repeating: 0, count: cursor - bytes.count) }
            let offset = cursor
            bytes += entry.1
            cursor += entry.1.count
            let base = directoryStart + index * 12
            bytes.replaceSubrange(base..<(base + 4), with: entry.0.utf8)
            bytes.replaceSubrange((base + 4)..<(base + 8), with: u32(offset))
            bytes.replaceSubrange((base + 8)..<(base + 12), with: u32(entry.1.count))
        }
        bytes.replaceSubrange(0..<4, with: u32(bytes.count))
        return Data(bytes)
    }
}
