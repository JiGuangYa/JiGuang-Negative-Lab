import Foundation
import JNLCore

package extension ExportMetadata {
    /// Use film order only when the photographer did not write down the time.
    var filmTimestamp: String? {
        var validated = FrameRecord()
        guard isSignatureOnly != true, let raw = record?.exposedAt,
              validated.set(.date, raw), validated.exposedAt == raw, let day = record?.isoDate else { return nil }
        guard day.count == 10 else { return day }
        let seconds = min(43_199, max(0, exposureIndex ?? 0))
        return day + String(format: "T%02d:%02d:%02d", 12 + seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    var originalTime: String? {
        filmTimestamp?.replacingOccurrences(of: "-", with: ":").replacingOccurrences(of: "T", with: " ")
    }

    static func scanTime(_ date: Date?) -> String? {
        guard let date else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.string(from: date)
    }

    /// Little-endian ExifIFD with self-contained ASCII date values. TIFF offsets
    /// are absolute, including when the TIFF is wrapped in JPEG's APP1 marker.
    func dateDirectory(at offset: UInt32) -> Data? {
        guard let originalTime else { return nil }
        let fields = [originalTime, digitizedAt].compactMap { $0 }.filter { $0.utf8.count == 19 }
        guard !fields.isEmpty else { return nil }
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var directory = bytes(UInt16(fields.count)), values = Data()
        for (i, field) in fields.enumerated() {
            directory += bytes(UInt16(36867 + i)) + bytes(UInt16(2)) + bytes(UInt32(20))
            directory += bytes(offset + UInt32(6 + fields.count * 12 + values.count))
            values += Data(field.utf8) + Data([0])
        }
        return directory + bytes(UInt32(0)) + values
    }
}
