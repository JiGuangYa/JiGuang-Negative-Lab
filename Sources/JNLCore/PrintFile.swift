import Foundation

public enum PrintFileError: Error, Equatable {
    case invalidJPEG
    case tooLarge
}

/// Files made from composed sRGB pages. The platform only compresses JPEG;
/// profile, resolution, TIFF and PDF are written here, so a sheet is the same
/// document on macOS and Windows.
public enum PrintFile {
    /// The compressed picture with an sRGB profile, its printed size and an
    /// optional comment, replacing whatever the platform's encoder wrote.
    public static func jpeg(_ encoded: Data, pixelsPerInch: Int, comment: Data? = nil) throws -> Data {
        let body = try JPEGBody(encoded)
        var result = Data([0xff, 0xd8])
        func segment(_ marker: UInt8, _ payload: Data) throws {
            let count = payload.count + 2
            guard count <= 65535 else { throw PrintFileError.tooLarge }
            result.append(contentsOf: [0xff, marker, UInt8(count >> 8), UInt8(count & 255)])
            result.append(payload)
        }
        let density = [UInt8(pixelsPerInch >> 8 & 255), UInt8(pixelsPerInch & 255)]
        try segment(0xe0, Data("JFIF\0".utf8) + Data([1, 2, 1] + density + density + [0, 0]))
        try segment(0xe2, Data("ICC_PROFILE\0\u{1}\u{1}".utf8) + ICCProfile.data(for: .sRGB))
        if let comment { try segment(0xfe, comment) }
        result.append(body.data)
        return result
    }

    /// The compressed picture alone, to stand behind segments of its own.
    public static func jpegBody(_ encoded: Data) throws -> Data { try JPEGBody(encoded).data }

    /// The JFIF segment with the resolution of the print.
    public static func jfif(pixelsPerInch: Int) -> Data {
        let density = [UInt8(pixelsPerInch >> 8 & 255), UInt8(pixelsPerInch & 255)]
        return Data([0xff, 0xe0, 0, 16]) + Data("JFIF\0".utf8) + Data([1, 2, 1] + density + density + [0, 0])
    }

    /// Baseline uncompressed RGB.
    public static func tiff(_ page: PrintRaster, pixelsPerInch: Int) throws -> Data {
        let count = page.width * page.height * 3
        guard count < Int(UInt32.max) - 65536 else { throw PrintFileError.tooLarge }
        let profile = ICCProfile.data(for: .sRGB)
        var data = Data(capacity: count + profile.count + 256)
        func number(_ value: Int, _ bytes: Int = 4) {
            for i in 0..<bytes { data.append(UInt8(truncatingIfNeeded: value >> (8 * i))) }
        }
        let padding = count % 2
        let details = 8 + count + padding
        let directory = details + 6 + 16 + profile.count + profile.count % 2
        data.append(contentsOf: [73, 73, 42, 0])
        number(directory)
        data.append(contentsOf: [UInt8](unsafeUninitializedCapacity: count) { target, length in
            page.rgba.withUnsafeBufferPointer { source in
                // Every pixel is copied whole and the next one covers its alpha.
                let from = UnsafeRawPointer(source.baseAddress!), to = UnsafeMutableRawPointer(target.baseAddress!)
                let last = page.width * page.height - 1
                for i in 0..<last {
                    to.storeBytes(of: from.load(fromByteOffset: i * 4, as: UInt32.self), toByteOffset: i * 3, as: UInt32.self)
                }
                for channel in 0..<3 { target[last * 3 + channel] = source[last * 4 + channel] }
            }
            length = count
        })
        if padding == 1 { data.append(0) }
        for _ in 0..<3 { number(8, 2) }
        for _ in 0..<2 { number(pixelsPerInch); number(1) }
        data.append(profile)
        if profile.count % 2 == 1 { data.append(0) }
        func tag(_ id: Int, _ kind: Int, _ length: Int, _ value: Int) {
            number(id, 2)
            number(kind, 2)
            number(length)
            number(value)
        }
        number(14, 2)
        tag(256, 4, 1, page.width)
        tag(257, 4, 1, page.height)
        tag(258, 3, 3, details)
        tag(259, 3, 1, 1)
        tag(262, 3, 1, 2)
        tag(273, 4, 1, 8)
        tag(277, 3, 1, 3)
        tag(278, 4, 1, page.height)
        tag(279, 4, 1, count)
        tag(282, 5, 1, details + 6)
        tag(283, 5, 1, details + 14)
        tag(284, 3, 1, 1)
        tag(296, 3, 1, 2)
        tag(34675, 7, profile.count, details + 22)
        number(0)
        return data
    }

    /// One full-bleed picture per page.
    public static func pdf(_ pages: [Data], pixelsPerInch: Int, title: String) throws -> Data {
        guard !pages.isEmpty else { throw PrintFileError.invalidJPEG }
        var data = Data("%PDF-1.4\n%".utf8) + Data([0xe2, 0xe3, 0xcf, 0xd3, 10])
        var offsets = [Int]()
        func object(_ header: String, stream: Data? = nil) {
            offsets.append(data.count)
            data.append(Data("\(offsets.count) 0 obj\n\(header)\n".utf8))
            if let stream {
                data.append(Data("stream\n".utf8))
                data.append(stream)
                data.append(Data("\nendstream\n".utf8))
            }
            data.append(Data("endobj\n".utf8))
        }
        // UTF-16 with a byte order mark holds any roll name.
        let name = "FEFF" + title.utf16.map { unit in
            let hex = String(unit, radix: 16, uppercase: true)
            return String(repeating: "0", count: 4 - hex.count) + hex
        }.joined()
        let first = 5
        let kids = pages.indices.map { "\(first + $0 * 3) 0 R" }.joined(separator: " ")
        object("<< /Type /Catalog /Pages 2 0 R >>")
        object("<< /Type /Pages /Count \(pages.count) /Kids [\(kids)] >>")
        object("<< /Title <\(name)> /Creator (JiGuang Negative Lab) >>")
        let profile = ICCProfile.data(for: .sRGB)
        object("<< /N 3 /Alternate /DeviceRGB /Length \(profile.count) >>", stream: profile)
        for (index, page) in pages.enumerated() {
            let picture = try JPEGBody(page)
            let number = first + index * 3
            func points(_ pixels: Int) -> String {
                // Hundredths of a point, without a locale's decimal comma.
                let value = Int((Double(pixels) * 7200 / Double(max(1, pixelsPerInch))).rounded())
                let rest = value % 100
                return "\(value / 100).\(rest < 10 ? "0" : "")\(rest)"
            }
            let width = points(picture.width), height = points(picture.height)
            object("""
                << /Type /Page /Parent 2 0 R /MediaBox [0 0 \(width) \(height)] /Contents \(number + 1) 0 R \
                /Resources << /XObject << /Sheet \(number + 2) 0 R >> >> >>
                """)
            let drawing = Data("q \(width) 0 0 \(height) 0 0 cm /Sheet Do Q".utf8)
            object("<< /Length \(drawing.count) >>", stream: drawing)
            object("""
                << /Type /XObject /Subtype /Image /Width \(picture.width) /Height \(picture.height) \
                /ColorSpace [/ICCBased 4 0 R] /BitsPerComponent 8 /Filter /DCTDecode /Length \(page.count) >>
                """, stream: page)
        }
        let start = data.count
        var table = "xref\n0 \(offsets.count + 1)\n0000000000 65535 f \n"
        for offset in offsets {
            let digits = String(offset)
            guard digits.count <= 10 else { throw PrintFileError.tooLarge }
            table += String(repeating: "0", count: 10 - digits.count) + digits + " 00000 n \n"
        }
        table += "trailer\n<< /Size \(offsets.count + 1) /Root 1 0 R /Info 3 0 R >>\nstartxref\n\(start)\n%%EOF\n"
        data.append(Data(table.utf8))
        return data
    }
}

/// The compressed picture without the start marker, JFIF, profile or comments.
private struct JPEGBody {
    let data: Data
    let width: Int
    let height: Int

    init(_ file: Data) throws {
        let bytes = [UInt8](file)
        guard bytes.count > 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { throw PrintFileError.invalidJPEG }
        var kept = Data()
        var size: (Int, Int)?
        var i = 2
        while i + 4 <= bytes.count {
            guard bytes[i] == 0xff else { throw PrintFileError.invalidJPEG }
            let marker = bytes[i + 1]
            if marker == 0xff { i += 1; continue }
            let end = i + 2 + Int(bytes[i + 2]) << 8 + Int(bytes[i + 3])
            guard end > i + 3, end <= bytes.count else { throw PrintFileError.invalidJPEG }
            if (0xc0...0xcf).contains(marker), ![0xc4, 0xc8, 0xcc].contains(marker), end >= i + 9 {
                size = (Int(bytes[i + 7]) << 8 + Int(bytes[i + 8]), Int(bytes[i + 5]) << 8 + Int(bytes[i + 6]))
            }
            if marker == 0xda {
                kept.append(contentsOf: bytes[i...])
                break
            }
            // An Adobe segment says how the colours were transformed.
            if !(0xe0...0xed).contains(marker), marker != 0xef, marker != 0xfe {
                kept.append(contentsOf: bytes[i..<end])
            }
            i = end
        }
        guard let size, size.0 > 0, size.1 > 0, !kept.isEmpty else { throw PrintFileError.invalidJPEG }
        data = kept
        width = size.0
        height = size.1
    }
}
