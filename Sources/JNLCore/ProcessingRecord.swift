import Foundation

public enum ProcessingField: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case sleeve, date, process, developer, time, temperature, push, lab

    public var id: String { rawValue }
}

/// How a film was developed, and the sleeve its negatives are kept in. Every
/// value is stored the way it is shown.
public struct ProcessingRecord: Codable, Hashable, Sendable {
    /// The number on the negative sleeve: "2026-014".
    public var sleeve: String?
    /// "2026-10-03"
    public var date: String?
    /// "C-41", "ECN-2", "E-6" or whatever was typed. Absent before 0.32.
    public var process: String?
    /// Developer and dilution: "Rodinal 1+50".
    public var developer: String?
    /// Minutes and seconds: "9:30".
    public var time: String?
    /// "20 °C"
    public var temperature: String?
    /// Stops in thirds: "+1 2/3", "0" or "-1/3".
    public var push: String?
    public var lab: String?

    public static let textLimit = 120
    /// Thirds of a stop.
    public static let pushRange = -9...15
    public static let pushes = pushRange.map(push(thirds:))

    public init() {}

    public var isEmpty: Bool { self == ProcessingRecord() }

    private static func path(_ field: ProcessingField) -> WritableKeyPath<ProcessingRecord, String?> {
        switch field {
        case .sleeve: \.sleeve
        case .date: \.date
        case .process: \.process
        case .developer: \.developer
        case .time: \.time
        case .temperature: \.temperature
        case .push: \.push
        case .lab: \.lab
        }
    }

    public subscript(field: ProcessingField) -> String? {
        get { self[keyPath: Self.path(field)] }
        set { self[keyPath: Self.path(field)] = newValue }
    }

    /// Takes a field the way it is typed in a hurry. Empty text clears it.
    /// Returns false, and keeps the old value, if it cannot be understood.
    @discardableResult
    public mutating func set(_ field: ProcessingField, _ text: String) -> Bool {
        let value = FrameRecord.clean(text, limit: Self.textLimit)
        guard !value.isEmpty else {
            self[field] = nil
            return true
        }
        let parsed: String? = switch field {
        case .sleeve, .developer, .lab: value
        case .process: Self.process(value)
        case .date: FrameRecord.date(value, dayFirst: false).map { String($0.prefix(10)) }
        case .time: Self.time(value)
        case .temperature: Self.temperature(value)
        case .push: Self.pushThirds(value).map(Self.push(thirds:))
        }
        guard let parsed else { return false }
        self[field] = parsed
        return true
    }

    /// What another roll knows and this one does not. A sleeve number belongs
    /// to one roll only.
    public func filled(from other: ProcessingRecord) -> ProcessingRecord {
        var result = self
        for field in ProcessingField.allCases where field != .sleeve && result[field] == nil { result[field] = other[field] }
        return result
    }

    /// "+1.7" for file names, which cannot hold a fraction. Empty for normal
    /// development.
    public var pushForFilename: String {
        guard let thirds = push.flatMap(Self.pushThirds), thirds != 0 else { return "" }
        let tenths = Int((Double(abs(thirds)) * 10 / 3).rounded())
        return (thirds < 0 ? "-" : "+") + String(tenths / 10) + (tenths % 10 == 0 ? "" : ".\(tenths % 10)")
    }

    // MARK: Reading

    /// The ones a lab offers for colour film.
    public static let colourProcesses = ["C-41", "ECN-2", "E-6"]

    /// "c41", "ECN II" and "e 6" are written as on the label.
    static func process(_ text: String) -> String {
        func bare(_ text: String) -> String {
            FrameRecord.plain(text).filter { $0.isLetter || $0.isNumber }.replacingOccurrences(of: "ii", with: "2")
        }
        let key = bare(text)
        return colourProcesses.first { bare($0) == key } ?? text
    }

    /// 9:30, 9.5, 9'30", 9 分 30 秒 or 1 h. A bare number means minutes.
    static func time(_ text: String) -> String? {
        var value = FrameRecord.plain(text)
        for (long, short) in [
            ("hours", "h"), ("hour", "h"), ("hrs", "h"), ("hr", "h"), ("小时", "h"),
            ("minutes", "m"), ("minute", "m"), ("mins", "m"), ("min", "m"), ("分钟", "m"), ("分", "m"),
            ("seconds", "s"), ("second", "s"), ("secs", "s"), ("sec", "s"), ("秒", "s"),
            ("''", "s"), ("”", "s"), ("″", "s"), ("\"", "s"), ("’", "m"), ("′", "m"), ("'", "m"), (" ", "")
        ] { value = value.replacingOccurrences(of: long, with: short) }
        let seconds: Double
        if value.contains(":") {
            if value.last == "m" { value.removeLast() }
            let parts = value.split(separator: ":", omittingEmptySubsequences: false)
            let numbers = parts.compactMap { $0.count <= 4 && $0.allSatisfy { $0.isASCII && $0.isNumber } ? Int($0) : nil }
            guard numbers.count == parts.count, (2...3).contains(parts.count),
                  numbers.dropFirst().allSatisfy({ $0 < 60 }) else { return nil }
            seconds = Double(numbers.reduce(0) { $0 * 60 + $1 })
        } else if value.contains(where: { "hms".contains($0) }) {
            var number = "", total = 0.0, unit = 3_600.0 * 60
            for character in value {
                guard let size = ["h": 3_600.0, "m": 60, "s": 1][character] else {
                    number.append(character)
                    continue
                }
                guard size < unit, let amount = FrameRecord.decimal(number) else { return nil }
                total += amount * size
                unit = size
                number = ""
            }
            if !number.isEmpty {
                // The last unit is often left out: 9'30.
                guard unit > 1, let amount = FrameRecord.decimal(number), amount < 60 else { return nil }
                total += amount * unit / 60
            }
            seconds = total
        } else {
            guard let minutes = FrameRecord.decimal(value) else { return nil }
            seconds = minutes * 60
        }
        guard seconds.rounded() >= 1, seconds <= 86_400 else { return nil }
        let whole = Int(seconds.rounded())
        return "\(whole / 60):" + (whole % 60 < 10 ? "0" : "") + String(whole % 60)
    }

    /// 20, 20C, 68F. No bath is hotter than 60 °C, so a bare 68 is Fahrenheit.
    static func temperature(_ text: String) -> String? {
        var value = FrameRecord.plain(text)
        let isNamedFahrenheit = value.contains("华氏")
        for (sign, plain) in [("℃", "c"), ("℉", "f"), ("摄氏", ""), ("华氏", ""), ("度", ""), ("°", ""), ("º", ""), ("˚", ""), (" ", "")] {
            value = value.replacingOccurrences(of: sign, with: plain)
        }
        let unit = value.last
        if unit == "c" || unit == "f" { value.removeLast() }
        guard let number = FrameRecord.decimal(value) else { return nil }
        let isFahrenheit = unit == "f" || isNamedFahrenheit || (unit != "c" && number > 60)
        let celsius = ((isFahrenheit ? (number - 32) / 1.8 : number) * 10).rounded() / 10
        guard (1...60).contains(celsius) else { return nil }
        return (celsius == celsius.rounded() ? String(Int(celsius)) : String(celsius)) + " °C"
    }

    /// +1 2/3, -1/3, 1.7, N+1, 推一档 or 正常.
    public static func pushThirds(_ text: String) -> Int? {
        var value = FrameRecord.plain(text)
        for (sign, plain) in [
            ("−", "-"), ("–", "-"), ("—", "-"), ("⅓", " 1/3"), ("⅔", " 2/3"), ("±", ""), ("⁄", "/"),
            ("一", "1"), ("二", "2"), ("两", "2"), ("三", "3"), ("四", "4"), ("五", "5")
        ] { value = value.replacingOccurrences(of: sign, with: plain) }
        if ["normal", "正常", "正常冲洗", "n", "0"].contains(value) { return 0 }
        var sign = 1
        for (word, direction) in [("push", 1), ("pull", -1), ("迫冲", 1), ("推冲", 1), ("增感", 1), ("减感", -1), ("推", 1), ("降", -1), ("n", 1)]
        where value.hasPrefix(word) {
            value.removeFirst(word.count)
            sign = direction
            break
        }
        for word in ["stops", "stop", "档", "级", "ev"] where value.hasSuffix(word) {
            value.removeLast(word.count)
            break
        }
        value = value.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("+") || value.hasPrefix("-") { if value.removeFirst() == "-" { sign = -1 } }
        let parts = value.split { $0 == " " || $0 == "+" }
        guard (1...2).contains(parts.count) else { return nil }
        var thirds = 0
        for (index, part) in parts.enumerated() {
            if let slash = part.firstIndex(of: "/") {
                guard index == parts.count - 1, let top = Int(part[..<slash]), let bottom = Int(part[part.index(after: slash)...]),
                      (0...99).contains(top), (1...99).contains(bottom), top * 3 % bottom == 0 else { return nil }
                thirds += top * 3 / bottom
            } else {
                // 1.3 and 1.7 are thirds, half a stop is not.
                guard index == 0, let number = FrameRecord.decimal(String(part)), number < 100,
                      parts.count == 1 || number == number.rounded(),
                      abs(number * 3 - (number * 3).rounded()) < 0.11 else { return nil }
                thirds += Int((number * 3).rounded())
            }
        }
        thirds *= sign
        return pushRange.contains(thirds) ? thirds : nil
    }

    public static func push(thirds: Int) -> String {
        guard thirds != 0 else { return "0" }
        let whole = abs(thirds) / 3, rest = abs(thirds) % 3
        return (thirds < 0 ? "-" : "+") + [whole > 0 ? "\(whole)" : nil, rest > 0 ? "\(rest)/3" : nil]
            .compactMap { $0 }.joined(separator: " ")
    }
}
