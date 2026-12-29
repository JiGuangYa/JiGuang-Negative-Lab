import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// FrameRecord keeps wall time to the minute. Retain only the first measured
/// position in that minute. Never interpolate or cross a segment boundary.
package struct GPXTrack: Sendable {
    package static let offsets = -840...840

    package struct Point: Sendable, Equatable {
        let minute: Int
        let second: Double
        let segment: Int
        package let time: String
        package let place: String
    }

    private var minutes: [Int: Point] = [:]
    private var ambiguous: Set<Int> = []
    package private(set) var skipped = 0

    package enum Failure: Error { case invalid, limit }

    private init() {}

    package init(data: Data) throws {
        guard data.count <= FrameLog.maximumBytes else { throw Failure.limit }
        // Only XML 1.x in UTF-8. Exclude DTDs *before* handing bytes to
        // Foundation, including internal or parameter entity declarations.
        guard !data.contains(0), String(data: data, encoding: .utf8) != nil,
              data.range(of: Data("<!DOCTYPE".utf8)) == nil,
              data.range(of: Data("<!ENTITY".utf8)) == nil else { throw Failure.invalid }
        let start = data.dropFirst(data.starts(with: [239, 187, 191]) ? 3 : 0)
        if start.starts(with: "<?xml".utf8) {
            guard let end = start.prefix(512).firstIndex(of: 62) else { throw Failure.invalid }
            let declaration = String(decoding: start[..<end], as: UTF8.self).lowercased().filter { !$0.isWhitespace }
            if let encoding = declaration.range(of: "encoding=") {
                let tail = declaration[encoding.upperBound...]
                guard tail.hasPrefix("\"utf-8\"") || tail.hasPrefix("'utf-8'") else { throw Failure.invalid }
            }
        }
        let reader = Reader()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.shouldResolveExternalEntities = false
        xml.externalEntityResolvingPolicy = .never
        xml.delegate = reader
        let parsed = xml.parse()
        try Task.checkCancellation()
        if let failure = reader.failure { throw failure }
        guard parsed, xml.parserError == nil, reader.namespace != nil, reader.stack.isEmpty else { throw Failure.invalid }
        self = reader.track
    }

    package func match(_ time: String, offset: Int) -> Point? {
        guard let minute = Self.utcMinute(time, offset) else { return nil }
        return minutes[minute]
    }

    package func isAmbiguous(_ time: String, offset: Int) -> Bool {
        guard let minute = Self.utcMinute(time, offset) else { return false }
        return ambiguous.contains(minute)
    }

    private static func utcMinute(_ wall: String, _ offset: Int) -> Int? {
        guard offsets.contains(offset), wall.utf8.count == 16, let minute = minute(Array(wall.utf8), separator: 32) else { return nil }
        return minute - offset
    }

    private static func digits(_ bytes: [UInt8], _ range: Range<Int>) -> Int? {
        var result = 0
        for i in range {
            guard (48...57).contains(bytes[i]) else { return nil }
            result = result * 10 + Int(bytes[i] - 48)
        }
        return result
    }

    /// A Gregorian day index. No machine time zone, calendar or DST rules.
    private static func minute(_ b: [UInt8], separator: UInt8) -> Int? {
        guard b.count >= 16, b[4] == 45, b[7] == 45, b[10] == separator, b[13] == 58,
              let y = digits(b, 0..<4), (1826...2999).contains(y),
              let m = digits(b, 5..<7), (1...12).contains(m),
              let d = digits(b, 8..<10), d > 0,
              let h = digits(b, 11..<13), h < 24, let min = digits(b, 14..<16), min < 60 else { return nil }
        let leap = y.isMultiple(of: 4) && (!y.isMultiple(of: 100) || y.isMultiple(of: 400))
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard d <= lengths[m - 1] else { return nil }
        let prior = y - 1
        let days = prior * 365 + prior / 4 - prior / 100 + prior / 400 + lengths.prefix(m - 1).reduce(0, +) + d
        return (days * 24 + h) * 60 + min
    }

    private static func timestamp(_ value: String) -> (minute: Int, second: Double)? {
        let b = Array(value.utf8)
        guard b.count >= 20, let local = minute(b, separator: 84), b[16] == 58,
              let seconds = digits(b, 17..<19), seconds < 60 else { return nil }
        var index = 19, fraction = 0.0
        if b[index] == 46 {
            index += 1
            let start = index
            while index < b.count, (48...57).contains(b[index]) { index += 1 }
            guard (1...9).contains(index - start), let part = digits(b, start..<index) else { return nil }
            fraction = Double(part) / pow(10, Double(index - start))
        }
        let offset: Int
        if b.count == index + 1, b[index] == 90 {
            offset = 0
        } else {
            guard b.count == index + 6, b[index] == 43 || b[index] == 45, b[index + 3] == 58,
                  let hours = digits(b, (index + 1)..<(index + 3)), let mins = digits(b, (index + 4)..<(index + 6)), mins < 60 else { return nil }
            offset = (b[index] == 45 ? -1 : 1) * (hours * 60 + mins)
            guard offsets.contains(offset) else { return nil }
        }
        return (local - offset, Double(seconds) + fraction)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var track = GPXTrack()
        var stack: [String] = []
        var namespace: String?
        var failure: Failure?
        private var elements = 0, points = 0, segment = 0
        private var previous: Point?
        private var coordinates: String?
        private var time: String?, name: String?
        private var text = "", invalid = false

        private func stop(_ xml: XMLParser, _ cause: Failure) {
            failure = cause
            xml.abortParsing()
        }

        private func coordinate(_ raw: String?, limit: Double) -> String? {
            guard let raw, raw.utf8.count <= 32, let value = Double(raw), abs(value) <= limit,
                  raw.utf8.allSatisfy({ (48...57).contains($0) || [43, 45, 46].contains($0) }) else { return nil }
            return raw
        }

        func parser(_ xml: XMLParser, didStartElement element: String, namespaceURI uri: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            elements += 1
            guard !Task.isCancelled, stack.count < 32, elements <= 500_000, attributes.count <= 64 else { return stop(xml, .limit) }
            let ns = uri ?? ""
            if stack.isEmpty {
                guard namespace == nil, element == "gpx", let version = attributes["version"], ["1.0", "1.1"].contains(version),
                      ns.isEmpty || ns == "http://www.topografix.com/GPX/" + version.replacingOccurrences(of: ".", with: "/")
                else { return stop(xml, .invalid) }
                namespace = ns
            }
            let tag = ns == namespace ? element : ""
            stack.append(tag)
            if ["trkpt", "wpt", "rtept"].contains(element) {
                points += 1
                guard points <= FrameLog.maximumRecords else { return stop(xml, .limit) }
                if !inPoint { track.skipped += 1 }
            }
            if stack == ["gpx", "trk", "trkseg"] {
                segment += 1
                previous = nil
            } else if inPoint {
                time = nil
                name = nil
                invalid = false
                coordinates = nil
                if let lat = coordinate(attributes["lat"], limit: 90), let lon = coordinate(attributes["lon"], limit: 180) {
                    coordinates = lat + ", " + lon
                }
            } else if inField {
                text = ""
            } else if stack.dropLast().last == "time" || stack.dropLast().last == "name" {
                invalid = true
            }
        }

        private var inPoint: Bool {
            stack == ["gpx", "trk", "trkseg", "trkpt"] || stack == ["gpx", "wpt"]
        }

        private var inField: Bool {
            guard stack.last == "name" || stack.last == "time" else { return false }
            let parent = stack.dropLast()
            return parent.elementsEqual(["gpx", "trk", "trkseg", "trkpt"]) || parent.elementsEqual(["gpx", "wpt"])
        }

        func parser(_ xml: XMLParser, foundCharacters string: String) {
            guard inField, !invalid else { return }
            guard text.utf8.count + string.utf8.count <= 512 else { invalid = true; return }
            text += string
        }

        func parser(_ xml: XMLParser, foundCDATA data: Data) {
            parser(xml, foundCharacters: String(decoding: data, as: UTF8.self))
        }

        func parser(_ xml: XMLParser, didEndElement: String, namespaceURI: String?, qualifiedName: String?) {
            if inField {
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if stack.last == "time" {
                    if time != nil { invalid = true }
                    time = value
                } else {
                    if name != nil || value.count > FrameRecord.textLimit { invalid = true }
                    name = value
                }
            } else if inPoint {
                finishPoint()
            }
            _ = stack.popLast()
        }

        private func finishPoint() {
            guard !invalid, let coordinates, let time, let instant = GPXTrack.timestamp(time) else { track.skipped += 1; return }
            let waypoint = stack.last == "wpt"
            let point = Point(minute: instant.minute, second: instant.second, segment: waypoint ? -points : segment,
                              time: time, place: name.flatMap { $0.isEmpty ? nil : $0 } ?? coordinates)
            let key = point.minute
            if !waypoint {
                if let prior = previous, (key, point.second) < (prior.minute, prior.second) { track.skipped += 1; return }
                if let prior = previous, key == prior.minute, point.second == prior.second { track.ambiguous.insert(key) }
                previous = point
            }
            if let first = track.minutes[key], first.segment != point.segment { track.ambiguous.insert(key) }
            if track.ambiguous.contains(key) {
                track.minutes[key] = nil
            } else if track.minutes[key] == nil {
                track.minutes[key] = point
            }
        }
    }
}
