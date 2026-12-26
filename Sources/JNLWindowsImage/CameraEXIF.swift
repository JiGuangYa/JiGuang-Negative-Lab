#if os(Windows)
import CJNLWindowsImage
#endif
import Foundation
import JNLStudio
import JNLCore

/// CIContext's JPEG writer carries capture EXIF forward independently
/// of the recipe's catalog XMP switch. Rebuild the two directories so
/// offsets never refer back to the original thumbnail, strips or MakerNote.
final class CameraEXIF {
    private struct Field {
        var type: UInt16
        var count: UInt32
        var data: Data

        static func text(_ s: String) -> Self {
            let bytes = Data(String(decoding: s.utf8.prefix(4095), as: UTF8.self).utf8) + Data([0])
            return Field(type: 2, count: UInt32(bytes.count), data: bytes)
        }
        static func short(_ value: UInt16) -> Self { Field(type: 3, count: 1, data: bytes(value)) }
        static func long(_ value: UInt32) -> Self { Field(type: 4, count: 1, data: bytes(value)) }
        static func fraction(_ value: Double) -> Self {
            let denominator = UInt32(value < 1 ? 1_000_000 : 1000)
            let numerator = UInt32(min(Double(UInt32.max), (value * Double(denominator)).rounded()))
            return Field(type: 5, count: 1, data: bytes(numerator) + bytes(denominator))
        }
        static func undefined(_ data: Data) -> Self {
            Field(type: 7, count: UInt32(data.count), data: data)
        }
    }

    private static func bytes<T: FixedWidthInteger>(_ value: T) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private var image: [UInt16: Field] = [
        282: .fraction(72), 283: .fraction(72), 296: .short(2), 531: .short(1)
    ]
    private var capture: [UInt16: Field] = [
        36864: .undefined(Data("0221".utf8)), 37121: .undefined(Data([1, 2, 3, 0])),
        40960: .undefined(Data("0100".utf8)), 41990: .short(0)
    ]

    private func add(_ field: Field, tag: UInt16, exif: Bool) {
        if !exif {
            switch tag {
            case 270, 271, 272, 305, 306, 315, 33432:
                if field.type == 2 { image[tag] = field }
            case 262 where field.data == Self.bytes(UInt16(2)): image[tag] = .short(2)
            default: break
            }
            return
        }
        // Only self-contained standard shooting tags. Never copy arbitrary
        // offset-bearing subdirectories, GPS or private camera blobs.
        switch tag {
        case 33434, 33437, 34850, 34855, 34864...34869, 36864, 36867, 36868, 36880...36882,
             37121, 37122, 37377...37386, 37396, 37520...37522, 37888...37893, 40960,
             41483, 41484, 41486...41488, 41492, 41493, 41495, 41728, 41729,
             41985...41994, 41996, 42016, 42032...42037, 42240:
            capture[tag] = field
        default: break
        }
    }

    init(scanTime: String? = nil) {
        if let scanTime { capture[36867] = .text(scanTime) }
    }

    #if os(Windows)
    init(source: URL) throws {
        // HEIF and non-TIFF RAW containers may expose capture data only
        // through WIC or LibRaw. Fill those fields before visiting any
        // original TIFF tags, whose exact rational values take precedence.
        try WindowsImageDecoder.withScan(source, limit: nil) { s, _ in
            func string<T>(_ value: T) -> Field? {
                let text = withUnsafeBytes(of: value) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                return text.isEmpty ? nil : .text(text)
            }
            image[271] = string(s.make)
            image[272] = string(s.model)
            capture[36867] = string(s.date)
            capture[42033] = string(s.serial)
            capture[42036] = string(s.lens)
            capture[42037] = string(s.lensSerial)
            if s.iso >= 1 && s.iso <= 65535 { capture[34855] = .short(UInt16(s.iso)) }
            for (tag, n) in [(33434, s.shutter), (33437, s.aperture), (37386, s.focal)] where n.isFinite && n > 0 {
                capture[UInt16(tag)] = .fraction(n)
            }
        }
        source.path.withCString(encodedAs: UTF16.self) { path in
            jnl_camera_tags(path, Unmanaged.passUnretained(self).toOpaque()) { opaque, exif, tag, type, count, data, size in
                guard let opaque, let data else { return }
                let table = Unmanaged<CameraEXIF>.fromOpaque(opaque).takeUnretainedValue()
                table.add(Field(type: type, count: count, data: Data(bytes: data, count: size)), tag: tag, exif: exif != 0)
            }
        }
    }

    #endif

    var scanTime: String? {
        guard let value = capture[36867] ?? capture[36868] else { return nil }
        return String(decoding: value.data.prefix { $0 != 0 }, as: UTF8.self)
    }

    func segment(width: Int, height: Int, colorSpace: ExportColorSpace, catalog: ExportMetadata?, version: String?, gray: Bool = false,
                 resolution: Int? = nil) -> Data {
        var image = image, capture = capture
        if let resolution { image[282] = .fraction(Double(resolution)); image[283] = .fraction(Double(resolution)) }
        if let original = catalog?.originalTime {
            if let scan = scanTime ?? catalog?.digitizedAt { capture[36868] = .text(scan) }
            capture[36867] = .text(original)
            // The source camera's offset and subseconds do not describe the film.
            capture[36881] = nil
            capture[37521] = nil
        }
        // The camera's owner digitised the film, which is another thing.
        if let creator = catalog?.creator { image[315] = .text(creator) }
        if let rights = catalog?.rights { image[33432] = .text(rights) }
        if let catalog, catalog.isSignatureOnly != true {
            image[305] = .text("JiGuang Negative Lab" + (version.map { " \($0)" } ?? ""))
            if !catalog.summary.isEmpty { image[270] = .text(catalog.summary) }
        }
        // Orientation is baked into the raster. For non-sRGB output the
        // embedded ICC profile describes the primaries and transfer curve.
        image[274] = .short(1)
        capture[40961] = .short(!gray && colorSpace == .sRGB ? 1 : 0xffff)
        if gray {
            image[262] = nil
            capture[37121] = .undefined(Data([1, 0, 0, 0]))
        }
        capture[40962] = .long(UInt32(width))
        capture[40963] = .long(UInt32(height))
        let second = 8 + 6 + 12 * (image.count + 1)
        image[34665] = .long(UInt32(second))
        let start = second + 6 + 12 * capture.count
        var header = Data([73, 73, 42, 0, 8, 0, 0, 0])
        var payload = Data()
        for directory in [image, capture] {
            header.append(Self.bytes(UInt16(directory.count)))
            for (id, field) in directory.sorted(by: { $0.key < $1.key }) {
                header.append(Self.bytes(id))
                header.append(Self.bytes(field.type))
                header.append(Self.bytes(field.count))
                if field.data.count <= 4 {
                    header.append(field.data)
                    header.append(Data(count: 4 - field.data.count))
                } else {
                    header.append(Self.bytes(UInt32(start + payload.count)))
                    payload.append(field.data)
                    if payload.count % 2 != 0 { payload.append(0) }
                }
            }
            header.append(Data(count: 4))
        }
        let body = Data("Exif\0\0".utf8) + header + payload
        // The bounded tag set, 256 bytes per source field and 4 KiB
        // catalog strings keep the result below JPEG's 64 KiB marker limit.
        return Data([255, 225]) + Self.bytes(UInt16(body.count + 2).bigEndian) + body
    }
}
