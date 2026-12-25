import CJNLWindowsShare
import Foundation
import Testing
import WinSDK

/// What other programs read, taken from the clipboard formats themselves.
/// The clipboard of the machine is left alone.
@Suite(.serialized) struct WindowsShareTests {
    private func list(_ paths: [String]) -> [UInt16] { paths.flatMap { Array($0.utf16) + [0] } + [0] }

    private func names(_ memory: UnsafeMutableRawPointer) -> [String] {
        let drop = memory.assumingMemoryBound(to: HDROP__.self)
        return (0..<DragQueryFileW(drop, 0xffff_ffff, nil, 0)).map { index in
            var text = [UInt16](repeating: 0, count: Int(DragQueryFileW(drop, index, nil, 0)) + 1)
            _ = DragQueryFileW(drop, index, &text, UINT(text.count))
            return String(decodingCString: text, as: UTF16.self)
        }
    }

    @Test func aFileListKeepsEveryName() throws {
        var memory: UnsafeMutableRawPointer?
        #expect(jnl_share_file_list(list([#"C:/照片/A 01.jpg"#, #"C:\Photos\B.jpg"#]), &memory) >= 0)
        let files = try #require(memory)
        defer { GlobalFree(files) }
        #expect(names(files) == [#"C:\照片\A 01.jpg"#, #"C:\Photos\B.jpg"#])
        var none: UnsafeMutableRawPointer?
        #expect(jnl_share_file_list([0], &none) < 0 && none == nil)
    }

    @Test func aPictureComesOutAsABitmapWithItsPixels() throws {
        // Two rows of three pixels, 24-bit, stored from the bottom up.
        let rows: [[UInt8]] = [[1, 2, 3, 4, 5, 6, 7, 8, 9, 0, 0, 0], [10, 20, 30, 40, 50, 60, 70, 80, 90, 0, 0, 0]]
        var file = Data("BM".utf8)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        append(UInt32(78)); append(UInt32(0)); append(UInt32(54))
        append(UInt32(40)); append(Int32(3)); append(Int32(2)); append(UInt16(1)); append(UInt16(24))
        append(UInt32(0)); append(UInt32(24)); append(Int32(0)); append(Int32(0)); append(UInt32(0)); append(UInt32(0))
        rows.forEach { file.append(contentsOf: $0) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bmp")
        try file.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        #expect(CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue)) >= 0)
        defer { CoUninitialize() }
        var memory: UnsafeMutableRawPointer?
        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        #expect(jnl_share_picture(Array(path.utf16) + [0], &memory) >= 0)
        let picture = try #require(memory)
        defer { GlobalFree(picture) }
        let start = try #require(GlobalLock(picture))
        defer { GlobalUnlock(picture) }
        let header = start.assumingMemoryBound(to: BITMAPINFOHEADER.self).pointee
        #expect(header.biWidth == 3 && header.biHeight == 2 && header.biBitCount == 24)
        let pixels = Array(UnsafeRawBufferPointer(start: start + MemoryLayout<BITMAPINFOHEADER>.size, count: 24))
        #expect(pixels == rows.flatMap { $0 })
    }

    @Test func aMissingPictureLeavesTheClipboardAlone() {
        _ = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue))
        defer { CoUninitialize() }
        #expect(jnl_share_copy(list([#"C:\nowhere\\#(UUID().uuidString).jpg"#])) < 0)
    }
}
