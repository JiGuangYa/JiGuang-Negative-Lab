import Foundation

public struct CubeLUT: Codable, Hashable, Sendable {
    public enum ParseError: LocalizedError, Equatable {
        case invalidText
        case unsupportedOneDimensional
        case missingSize
        case invalidSize(Int)
        case invalidDomain
        case invalidSample(String)
        case sampleCount(expected: Int, actual: Int)

        public var errorDescription: String? {
            switch self {
            case .invalidText: "LUT 文件不是有效的 UTF-8 文本。"
            case .unsupportedOneDimensional: "JNL 当前支持 3D .cube LUT，不支持 1D LUT。"
            case .missingSize: "LUT 缺少 LUT_3D_SIZE。"
            case let .invalidSize(size): "LUT 网格尺寸 \(size) 无效；支持 2 到 65。"
            case .invalidDomain: "LUT 的 DOMAIN_MIN / DOMAIN_MAX 无效。"
            case let .invalidSample(line): "LUT 含有无效采样：\(line)"
            case let .sampleCount(expected, actual):
                "LUT 应包含 \(expected) 个采样，实际为 \(actual) 个。"
            }
        }
    }

    public var title: String
    public var size: Int
    public var domainMin: RGBValue
    public var domainMax: RGBValue
    /// `.cube` convention: red changes fastest, then green, then blue.
    public var values: [RGBValue]

    public init(
        title: String,
        size: Int,
        domainMin: RGBValue = RGBValue(red: 0, green: 0, blue: 0),
        domainMax: RGBValue = RGBValue(red: 1, green: 1, blue: 1),
        values: [RGBValue]
    ) throws {
        guard (2...65).contains(size) else { throw ParseError.invalidSize(size) }
        guard values.count == size * size * size else {
            throw ParseError.sampleCount(expected: size * size * size, actual: values.count)
        }
        guard Self.hasValidDomain(minimum: domainMin, maximum: domainMax) else {
            throw ParseError.invalidDomain
        }
        if let invalid = values.first(where: { !($0.red.isFinite && $0.green.isFinite && $0.blue.isFinite) }) {
            throw ParseError.invalidSample("\(invalid.red) \(invalid.green) \(invalid.blue)")
        }
        self.title = title
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.values = values
    }

    private enum CodingKeys: String, CodingKey {
        case title
        case size
        case domainMin
        case domainMax
        case values
    }

    /// Catalogs and export queues store the parsed grid. A damaged or
    /// hand-edited file must not bypass the checks `init` makes, or sampling
    /// indexes past `values` and the GPU divides by a zero-width domain.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        do {
            try self.init(
                title: container.decode(String.self, forKey: .title),
                size: container.decode(Int.self, forKey: .size),
                domainMin: container.decode(RGBValue.self, forKey: .domainMin),
                domainMax: container.decode(RGBValue.self, forKey: .domainMax),
                values: container.decode([RGBValue].self, forKey: .values)
            )
        } catch let error as ParseError {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: error.localizedDescription,
                    underlyingError: error
                )
            )
        }
    }

    public static func parse(data: Data, fallbackTitle: String = "Imported LUT") throws -> CubeLUT {
        guard let text = String(data: data, encoding: .utf8) else { throw ParseError.invalidText }
        return try parse(text: text, fallbackTitle: fallbackTitle)
    }

    public static func parse(text: String, fallbackTitle: String = "Imported LUT") throws -> CubeLUT {
        var title = fallbackTitle
        var size: Int?
        var domainMin = RGBValue(red: 0, green: 0, blue: 0)
        var domainMax = RGBValue(red: 1, green: 1, blue: 1)
        var values: [RGBValue] = []

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine
                .split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let fields = line.split(whereSeparator: \.isWhitespace)
            let directive = fields.first.map(String.init)?.uppercased()

            if directive == "TITLE" {
                let rawTitle = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                title = rawTitle.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if title.isEmpty { title = fallbackTitle }
                continue
            }
            if directive == "LUT_1D_SIZE" { throw ParseError.unsupportedOneDimensional }
            if directive == "LUT_3D_SIZE" {
                guard fields.count == 2, let parsed = Int(fields[1]) else {
                    throw ParseError.missingSize
                }
                guard (2...65).contains(parsed) else { throw ParseError.invalidSize(parsed) }
                size = parsed
                continue
            }
            // DaVinci Resolve writes one input range for all channels.
            if directive == "LUT_3D_INPUT_RANGE" {
                guard fields.count == 3,
                      let minimum = Double(fields[1]),
                      let maximum = Double(fields[2]) else {
                    throw ParseError.invalidDomain
                }
                domainMin = RGBValue(red: minimum, green: minimum, blue: minimum)
                domainMax = RGBValue(red: maximum, green: maximum, blue: maximum)
                continue
            }
            if directive == "DOMAIN_MIN" {
                domainMin = try parseRGB(line, keyword: "DOMAIN_MIN")
                continue
            }
            if directive == "DOMAIN_MAX" {
                domainMax = try parseRGB(line, keyword: "DOMAIN_MAX")
                continue
            }

            guard fields.count == 3,
                  let red = Double(fields[0]),
                  let green = Double(fields[1]),
                  let blue = Double(fields[2])
            else { throw ParseError.invalidSample(line) }
            values.append(RGBValue(red: red, green: green, blue: blue))
        }

        guard let size else { throw ParseError.missingSize }
        return try CubeLUT(
            title: title,
            size: size,
            domainMin: domainMin,
            domainMax: domainMax,
            values: values
        )
    }

    public func sample(_ input: RGBValue) -> RGBValue {
        let normalized = RGBValue(
            red: normalize(input.red, minimum: domainMin.red, maximum: domainMax.red),
            green: normalize(input.green, minimum: domainMin.green, maximum: domainMax.green),
            blue: normalize(input.blue, minimum: domainMin.blue, maximum: domainMax.blue)
        )
        let maximumIndex = Double(size - 1)
        let position = RGBValue(
            red: normalized.red * maximumIndex,
            green: normalized.green * maximumIndex,
            blue: normalized.blue * maximumIndex
        )
        let r0 = Int(floor(position.red))
        let g0 = Int(floor(position.green))
        let b0 = Int(floor(position.blue))
        let r1 = min(size - 1, r0 + 1)
        let g1 = min(size - 1, g0 + 1)
        let b1 = min(size - 1, b0 + 1)
        let redFraction = position.red - Double(r0)
        let greenFraction = position.green - Double(g0)
        let blueFraction = position.blue - Double(b0)

        let c00 = interpolate(value(r: r0, g: g0, b: b0), value(r: r1, g: g0, b: b0), redFraction)
        let c10 = interpolate(value(r: r0, g: g1, b: b0), value(r: r1, g: g1, b: b0), redFraction)
        let c01 = interpolate(value(r: r0, g: g0, b: b1), value(r: r1, g: g0, b: b1), redFraction)
        let c11 = interpolate(value(r: r0, g: g1, b: b1), value(r: r1, g: g1, b: b1), redFraction)
        let c0 = interpolate(c00, c10, greenFraction)
        let c1 = interpolate(c01, c11, greenFraction)
        return interpolate(c0, c1, blueFraction)
    }

    private func value(r: Int, g: Int, b: Int) -> RGBValue {
        values[r + size * g + size * size * b]
    }

    private func normalize(_ value: Double, minimum: Double, maximum: Double) -> Double {
        guard value.isFinite else {
            if value == .infinity { return 1 }
            return 0
        }
        return min(1, max(0, (value - minimum) / (maximum - minimum)))
    }

    private func interpolate(_ lhs: RGBValue, _ rhs: RGBValue, _ amount: Double) -> RGBValue {
        RGBValue(
            red: lhs.red + (rhs.red - lhs.red) * amount,
            green: lhs.green + (rhs.green - lhs.green) * amount,
            blue: lhs.blue + (rhs.blue - lhs.blue) * amount
        )
    }

    private static func parseRGB(_ line: String, keyword: String) throws -> RGBValue {
        let fields = line.split(whereSeparator: \.isWhitespace)
        guard fields.count == 4,
              String(fields[0]).caseInsensitiveCompare(keyword) == .orderedSame,
              let red = Double(fields[1]),
              let green = Double(fields[2]),
              let blue = Double(fields[3])
        else { throw ParseError.invalidSample(line) }
        return RGBValue(red: red, green: green, blue: blue)
    }

    private static func hasValidDomain(minimum: RGBValue, maximum: RGBValue) -> Bool {
        minimum.red.isFinite && minimum.green.isFinite && minimum.blue.isFinite
            && maximum.red.isFinite && maximum.green.isFinite && maximum.blue.isFinite
            && maximum.red > minimum.red
            && maximum.green > minimum.green
            && maximum.blue > minimum.blue
    }
}

public struct ColorLook: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var sourceFilename: String
    public var cube: CubeLUT
    public var importedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        sourceFilename: String,
        cube: CubeLUT,
        importedAt: Date = .now
    ) {
        self.id = id
        self.name = name
        self.sourceFilename = sourceFilename
        self.cube = cube
        self.importedAt = importedAt
    }
}

public struct ColorLookDocument: Codable, Hashable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var looks: [ColorLook]
    /// Looks in the decoded file that could not be read.
    public private(set) var damagedLookCount = 0

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case looks
    }

    public init(schemaVersion: Int = currentSchemaVersion, looks: [ColorLook]) {
        self.schemaVersion = schemaVersion
        self.looks = looks
    }

    /// One damaged look does not cost the user every other LUT: unreadable
    /// entries are skipped and counted so the app can say so.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        var entries = try container.nestedUnkeyedContainer(forKey: .looks)
        var looks: [ColorLook] = []
        var damaged = 0
        while !entries.isAtEnd {
            if let look = try? entries.decode(ColorLook.self) {
                looks.append(look)
            } else {
                damaged += 1
                // A failed decode does not advance the container.
                _ = try entries.decode(SkippedEntry.self)
            }
        }
        self.looks = looks
        damagedLookCount = damaged
    }

    private struct SkippedEntry: Decodable {
        init(from decoder: Decoder) throws {}
    }
}
