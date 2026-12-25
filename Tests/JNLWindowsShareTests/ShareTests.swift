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

    /// COM gets a thread of its own. Those of the test runner may belong to
    /// another kind of apartment already.
    private func onShellThread<Value: Sendable>(_ work: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            Thread {
                let started = CoInitializeEx(nil, DWORD(COINIT_APARTMENTTHREADED.rawValue))
                let result = Result { () throws -> Value in
                    guard started >= 0 else { throw ShellFailure(code: started) }
                    return try work()
                }
                if started >= 0 { CoUninitialize() }
                continuation.resume(with: result)
            }.start()
        }
    }

    private struct ShellFailure: Error { let code: Int32 }

    @Test func aFileListKeepsEveryName() throws {
        var memory: UnsafeMutableRawPointer?
        #expect(jnl_share_file_list(list([#"C:/照片/A 01.jpg"#, #"C:\Photos\B.jpg"#]), &memory) >= 0)
        let files = try #require(memory)
        defer { GlobalFree(files) }
        #expect(names(files) == [#"C:\照片\A 01.jpg"#, #"C:\Photos\B.jpg"#])
        var none: UnsafeMutableRawPointer?
        #expect(jnl_share_file_list([0], &none) < 0 && none == nil)
    }

    @Test func aPictureComesOutAsABitmapWithItsPixels() async throws {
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

        let path = url.withUnsafeFileSystemRepresentation { String(cString: $0!) }
        let bitmap = try await onShellThread { () throws -> (size: [Int32], bits: UInt16, pixels: [UInt8]) in
            var memory: UnsafeMutableRawPointer?
            let result = jnl_share_picture(Array(path.utf16) + [0], &memory)
            guard result >= 0, let picture = memory else { throw ShellFailure(code: result) }
            defer { GlobalFree(picture) }
            guard let start = GlobalLock(picture) else { throw ShellFailure(code: -1) }
            defer { GlobalUnlock(picture) }
            let header = start.assumingMemoryBound(to: BITMAPINFOHEADER.self).pointee
            let pixels = Array(UnsafeRawBufferPointer(start: start + MemoryLayout<BITMAPINFOHEADER>.size, count: 24))
            return ([header.biWidth, header.biHeight], header.biBitCount, pixels)
        }
        #expect(bitmap.size == [3, 2] && bitmap.bits == 24)
        #expect(bitmap.pixels == rows.flatMap { $0 })
    }

    /// Everything of a drag but the mouse: what a program finds when the
    /// photos are dropped on it.
    @Test func aDragCarriesEveryFile() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = ["照片 01.jpg", "B.jpg"].map { folder.appendingPathComponent($0) }
        for file in files { try Data("photo".utf8).write(to: file) }
        let paths = files.map { $0.withUnsafeFileSystemRepresentation { String(cString: $0!) } }
        let dragged = try await onShellThread { () throws -> [String] in
            var memory: UnsafeMutableRawPointer?
            let result = jnl_share_dragged_files(list(paths), &memory)
            guard result >= 0, let dragged = memory else { throw ShellFailure(code: result) }
            defer { GlobalFree(dragged) }
            return names(dragged)
        }
        #expect(dragged.map { $0.split(separator: "\\").last.map(String.init) } == ["照片 01.jpg", "B.jpg"])

        let missing = folder.path + "/missing.jpg"
        let refused = try await onShellThread { () throws -> [Bool] in
            [[], [missing]].map { paths in
                var none: UnsafeMutableRawPointer?
                return jnl_share_dragged_files(list(paths), &none) < 0 && none == nil
            }
        }
        #expect(refused == [true, true])
    }

    @Test func aMissingPictureLeavesTheClipboardAlone() async throws {
        let path = #"C:\nowhere\\#(UUID().uuidString).jpg"#
        let result = try await onShellThread { jnl_share_copy(list([path])) }
        #expect(result < 0)
    }
}
