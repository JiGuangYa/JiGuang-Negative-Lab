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
        self.title = title
        self.size = size
        self.domainMin = domainMin
        self.domainMax = domainMax
        self.values = values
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
            let upper = line.uppercased()

            if upper.hasPrefix("TITLE") {
                let rawTitle = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                title = rawTitle.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if title.isEmpty { title = fallbackTitle }
                continue
            }
            if upper.hasPrefix("LUT_1D_SIZE") { throw ParseError.unsupportedOneDimensional }
            if upper.hasPrefix("LUT_3D_SIZE") {
                let fields = line.split(whereSeparator: \.isWhitespace)
                guard fields.count == 2, let parsed = Int(fields[1]) else {
                    throw ParseError.missingSize
                }
                guard (2...65).contains(parsed) else { throw ParseError.invalidSize(parsed) }
                size = parsed
                continue
            }
            if upper.hasPrefix("DOMAIN_MIN") {
                domainMin = try parseRGB(line, keyword: "DOMAIN_MIN")
                continue
            }
            if upper.hasPrefix("DOMAIN_MAX") {
                domainMax = try parseRGB(line, keyword: "DOMAIN_MAX")
                continue
            }

            let fields = line.split(whereSeparator: \.isWhitespace)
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
        min(1, max(0, (value - minimum) / (maximum - minimum)))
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

    public init(schemaVersion: Int = currentSchemaVersion, looks: [ColorLook]) {
        self.schemaVersion = schemaVersion
        self.looks = looks
    }
}
