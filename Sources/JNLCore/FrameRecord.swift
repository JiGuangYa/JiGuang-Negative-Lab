import Foundation

public enum FrameRecordField: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case number, date, aperture, shutter, lens, place, note

    public var id: String { rawValue }
}

/// What the photographer wrote down while exposing one frame. It describes the
/// film camera, never the camera that digitised the negative.
public struct FrameRecord: Codable, Hashable, Sendable {
    /// The number printed next to the frame: "0", "12", "12A".
    public var number: String?
    /// A wall clock without a time zone: "2026-10-03" or "2026-10-03 14:20".
    public var exposedAt: String?
    public var aperture: Double?
    /// "1/125", "2 s", "B" or "T".
    public var shutter: String?
    public var lens: String?
    public var place: String?
    /// Library only. Earlier versions and exporters see no public place.
    public var trackPlace: String?
    public var note: String?

    public static let textLimit = 120
    public static let noteLimit = 1_000

    public init() {}

    public var isEmpty: Bool { self == FrameRecord() }

    public func text(_ field: FrameRecordField) -> String {
        switch field {
        case .number: number ?? ""
        case .date: exposedAt ?? ""
        case .aperture: aperture.map { "f/" + Self.short($0) } ?? ""
        case .shutter: shutter ?? ""
        case .lens: lens ?? ""
        case .place: place ?? trackPlace ?? ""
        case .note: note ?? ""
        }
    }

    /// Takes a field the way it is written in a notebook or typed in a hurry.
    /// Empty text clears it. Returns false, and keeps the old value, if the
    /// text cannot be understood.
    @discardableResult
    public mutating func set(_ field: FrameRecordField, _ text: String, dayFirst: Bool = false) -> Bool {
        let value = Self.clean(text, limit: field == .note ? Self.noteLimit : Self.textLimit)
        guard !value.isEmpty else {
            clear(field)
            return true
        }
        switch field {
        case .number:
            guard let parsed = Self.number(value) else { return false }
            number = parsed
        case .date:
            guard let parsed = Self.date(value, dayFirst: dayFirst) else { return false }
            exposedAt = parsed
        case .aperture:
            guard let parsed = Self.aperture(value) else { return false }
            aperture = parsed
        case .shutter:
            guard let parsed = Self.shutter(value) else { return false }
            shutter = parsed
        case .lens: lens = value
        case .place: place = value; trackPlace = nil
        case .note: note = value
        }
        return true
    }

    public mutating func clear(_ field: FrameRecordField) {
        switch field {
        case .number: number = nil
        case .date: exposedAt = nil
        case .aperture: aperture = nil
        case .shutter: shutter = nil
        case .lens: lens = nil
        case .place: place = nil; trackPlace = nil
        case .note: note = nil
        }
    }

    public mutating func copy(_ field: FrameRecordField, from other: FrameRecord) {
        switch field {
        case .number: number = other.number
        case .date: exposedAt = other.exposedAt
        case .aperture: aperture = other.aperture
        case .shutter: shutter = other.shutter
        case .lens: lens = other.lens
        case .place: place = other.place; trackPlace = other.trackPlace
        case .note: note = other.note
        }
    }

    /// Takes over everything `other` knows.
    public mutating func merge(_ other: FrameRecord) {
        for field in FrameRecordField.allCases where !other.text(field).isEmpty { copy(field, from: other) }
    }

    // MARK: Derived

    /// "f/2.8 · 1/125"
    public var exposure: String {
        [text(.aperture), text(.shutter)].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Exposure time in seconds. Unknown for B and T.
    public var seconds: Double? { shutter.flatMap(Self.seconds) }

    /// The light the frame was exposed for, normalised to ISO 100.
    public func exposureValue(iso: Int?) -> Double? {
        guard let aperture, let seconds, seconds > 0, let iso, iso > 0 else { return nil }
        let base = log2(aperture * aperture / seconds)
        return base - log2(Double(iso) / 100)
    }

    /// "2026-10-03T14:20:00", or only the day.
    public var isoDate: String? {
        exposedAt.map { $0.count > 10 ? $0.replacingOccurrences(of: " ", with: "T") + ":00" : $0 }
    }

    /// "20261003", for file names.
    public var compactDate: String? {
        exposedAt.map { String($0.prefix(10)).replacingOccurrences(of: "-", with: "") }
    }

    /// Orders frames as they lie on the film: 00, 0, 1 … 12, 12A, 13.
    public var numberOrder: Double? { number.flatMap(Self.order) }

    public static func order(_ number: String) -> Double? {
        if number == "00" { return -1 }
        let digits = number.prefix { $0.isASCII && $0.isNumber }
        guard let value = Double(digits) else { return nil }
        guard let letter = number.dropFirst(digits.count).first?.asciiValue else { return value }
        return value + Double(Int(letter) - 64) / 27
    }

    // MARK: Reading

    public static func clean(_ value: String, limit: Int) -> String {
        // Characters that are illegal in XML would make the XMP unreadable.
        let legal = value.unicodeScalars.filter {
            ($0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff) || [9, 10, 13].contains($0.value)
        }
        let text = String(String.UnicodeScalarView(legal)).trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Full-width digits and signs of a Chinese keyboard read as plain ones.
    static func plain(_ value: String) -> String {
        let scalars = value.unicodeScalars.map { scalar -> Unicode.Scalar in
            if (0xff01...0xff5e).contains(scalar.value) { return Unicode.Scalar(scalar.value - 0xfee0) ?? scalar }
            if scalar.value == 0x3000 { return " " }
            return scalar
        }
        return String(String.UnicodeScalarView(scalars)).lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func number(_ text: String) -> String? {
        var value = plain(text)
        for prefix in ["no.", "no", "nr.", "№", "#", "第"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        for suffix in ["张", "格", "帧"] where value.hasSuffix(suffix) { value.removeLast() }
        value = value.trimmingCharacters(in: .whitespaces).uppercased()
        // Spreadsheets like to turn 12 into 12.0.
        if value.hasSuffix(".0") { value.removeLast(2) }
        let digits = value.prefix { $0.isASCII && $0.isNumber }
        let letter = value.dropFirst(digits.count)
        guard (1...4).contains(digits.count), letter.count <= 1,
              letter.allSatisfy({ $0.isASCII && $0.isLetter }) else { return nil }
        if digits == "00" { return "00" + letter }
        return String(Int(digits) ?? 0) + letter
    }

    static func aperture(_ text: String) -> Double? {
        var value = plain(text).replacingOccurrences(of: " ", with: "")
        for prefix in ["f/", "ƒ/", "f:", "1:", "f", "ƒ", "光圈"] where value.hasPrefix(prefix) {
            value.removeFirst(prefix.count)
            break
        }
        guard let number = decimal(value), (0.5...512).contains(number) else { return nil }
        return (number * 100).rounded() / 100
    }

    /// A whole number is what the dial shows: 125 is 1/125 s. Full seconds
    /// carry a mark: 2", 2s, 2 秒.
    static func shutter(_ text: String) -> String? {
        var value = plain(text)
        for (long, short) in [("seconds", "s"), ("second", "s"), ("secs", "s"), ("sec", "s"), ("秒", "s"), ("”", "s"), ("″", "s"), ("\"", "s"),
                              ("minutes", "m"), ("minute", "m"), ("mins", "m"), ("min", "m"), ("分钟", "m"), ("分", "m"), ("’", "m"), ("′", "m"), ("'", "m"), (" ", "")] {
            value = value.replacingOccurrences(of: long, with: short)
        }
        if ["b", "bulb", "b门"].contains(value) { return "B" }
        if ["t", "time", "t门"].contains(value) { return "T" }
        if value.hasPrefix("1/") {
            value.removeFirst(2)
            if value.hasSuffix("s") { value.removeLast() }
            guard let speed = decimal(value), (1...100_000).contains(speed) else { return nil }
            return speed == 1 ? "1 s" : "1/" + short(speed)
        }
        if let minute = value.firstIndex(of: "m") {
            var rest = value[value.index(after: minute)...]
            if rest.last == "s" { rest.removeLast() }
            guard let minutes = decimal(String(value[..<minute])), let extra = rest.isEmpty ? 0 : decimal(String(rest)) else { return nil }
            return written(minutes * 60 + extra)
        }
        if value.last == "s" {
            value.removeLast()
            return decimal(value).flatMap(written)
        }
        guard let number = decimal(value) else { return nil }
        if number == number.rounded(), number > 1 { return number <= 100_000 ? "1/" + short(number) : nil }
        return written(number)
    }

    private static func written(_ seconds: Double) -> String? {
        guard seconds > 0, seconds <= 86_400, seconds >= 1 / 100_000 else { return nil }
        if seconds >= 0.3 {
            let fraction = 1 / seconds
            if seconds < 1, abs(fraction - fraction.rounded()) < 0.02 { return "1/" + short(fraction.rounded()) }
            return short((seconds * 10).rounded() / 10) + " s"
        }
        return "1/" + short((1 / seconds).rounded())
    }

    static func seconds(_ shutter: String) -> Double? {
        if shutter.hasPrefix("1/") { return Double(shutter.dropFirst(2)).map { 1 / $0 } }
        guard shutter.hasSuffix(" s") else { return nil }
        return Double(shutter.dropLast(2))
    }

    static func decimal(_ text: String) -> Double? {
        let value = text.replacingOccurrences(of: ",", with: ".")
        guard !value.isEmpty, value.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }) else { return nil }
        return Double(value)
    }

    private static func short(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]

    static func date(_ text: String, dayFirst: Bool) -> String? {
        var value = plain(text)
        let isAfternoon = value.contains("pm") || value.contains("下午") || value.contains("晚")
        let isMorning = value.contains("am") || value.contains("上午") || value.contains("早")
        // 20261003 is written without separators.
        if value.count == 8, value.allSatisfy(\.isNumber) {
            let digits = Array(value)
            value = String(digits[0..<4]) + "-" + String(digits[4..<6]) + "-" + String(digits[6..<8])
        }
        // A zone or fraction behind the seconds says nothing about the day.
        var month: Int?
        var numbers = [Int]()
        var word = "", run = ""
        func flush() -> Bool {
            if !run.isEmpty {
                guard run.count <= 4 || numbers.count >= 6, let number = Int(run.prefix(9)) else { return false }
                numbers.append(number)
                run = ""
            }
            if word.count >= 3, let index = months.firstIndex(of: String(word.prefix(3))) {
                // The month sits where the word stands.
                month = index + 1
            }
            word = ""
            return true
        }
        for character in value {
            if character.isASCII, character.isNumber {
                if !word.isEmpty, !flush() { return nil }
                run.append(character)
            } else if character.isASCII, character.isLetter {
                if !run.isEmpty, !flush() { return nil }
                word.append(character)
            } else if !flush() {
                return nil
            }
        }
        guard flush() else { return nil }

        let year: Int, day: Int
        var rest: ArraySlice<Int>
        if let month {
            guard numbers.count >= 2 else { return nil }
            (year, day) = numbers[0] > 31 ? (numbers[0], numbers[1]) : (numbers[1], numbers[0])
            rest = numbers[2...]
            return stamp(year, month, day, &rest, isAfternoon: isAfternoon, isMorning: isMorning)
        }
        guard numbers.count >= 3 else { return nil }
        rest = numbers[3...]
        if numbers[0] > 31 {
            return stamp(numbers[0], numbers[1], numbers[2], &rest, isAfternoon: isAfternoon, isMorning: isMorning)
        }
        let isDayFirst = numbers[0] > 12 || (dayFirst && numbers[1] <= 12)
        return stamp(numbers[2], numbers[isDayFirst ? 1 : 0], numbers[isDayFirst ? 0 : 1], &rest,
                     isAfternoon: isAfternoon, isMorning: isMorning)
    }

    private static func stamp(
        _ writtenYear: Int, _ month: Int, _ day: Int, _ time: inout ArraySlice<Int>, isAfternoon: Bool, isMorning: Bool
    ) -> String? {
        let year = writtenYear < 100 ? writtenYear + (writtenYear < 70 ? 2_000 : 1_900) : writtenYear
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1_826...2_999).contains(year), (1...12).contains(month), day >= 1, day <= lengths[month - 1] else { return nil }
        func two(_ value: Int) -> String { value < 10 ? "0\(value)" : "\(value)" }
        let date = "\(year)-\(two(month))-\(two(day))"
        guard var hour = time.popFirst(), let minute = time.popFirst() else { return date }
        if isAfternoon, hour < 12 { hour += 12 }
        if isMorning, hour == 12 { hour = 0 }
        guard (0...23).contains(hour), (0...59).contains(minute) else { return date }
        return date + " \(two(hour)):\(two(minute))"
    }
}

/// Numbers the frames of a roll the way the film does.
public struct FrameNumbering: Codable, Hashable, Sendable {
    public var start: Int
    /// The film was digitised from its end.
    public var isDescending: Bool

    public static let startRange = 0...999

    public init(start: Int = 1, isDescending: Bool = false) {
        self.start = start
        self.isDescending = isDescending
    }

    /// Below frame 0 lies 00. Anything before that has no number.
    public func numbers(count: Int) -> [String?] {
        let first = min(Self.startRange.upperBound, max(Self.startRange.lowerBound, start))
        return (0..<max(0, count)).map { index in
            let value = isDescending ? first - index : first + index
            return value >= 0 ? String(value) : value == -1 ? "00" : nil
        }
    }
}
