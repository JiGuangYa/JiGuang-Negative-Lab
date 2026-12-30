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

    private func profile(withChad: Bool = true) -> Data {
        let names = ["desc", "cprt", "wtpt"] + (withChad ? ["chad"] : []) + ["A2B0", "A2B1", "A2B2", "B2A0", "B2A1", "B2A2", "gamt"]
        var bytes = [UInt8](repeating: 0, count: 128)
        func write(_ offset: Int, _ text: String) {
            bytes.replaceSubrange(offset..<(offset + text.utf8.count), with: text.utf8)
        }
        func u32(_ value: Int) -> [UInt8] {
            [UInt8((value >> 24) & 255), UInt8((value >> 16) & 255), UInt8((value >> 8) & 255), UInt8(value & 255)]
        }
        write(12, "prtr"); write(16, "RGB "); write(20, "XYZ "); write(36, "acsp")
        bytes[84] = 1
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
}
