import Foundation

public enum SharedRecipeError: Error, Equatable {
    /// Nothing in the text or the picture looks like a recipe.
    case notFound
    /// Made by a newer JNL.
    case newerVersion
    case damaged
}

/// Development settings on their way to somebody else: a line of text, also
/// printed on recipe cards as a QR code. Only the look travels, never
/// anything that belongs to one frame or one library.
public struct SharedRecipe: Hashable, Sendable {
    public private(set) var name: String
    public private(set) var note: String
    /// The film the recipe was made for.
    public private(set) var filmStock: String
    /// File name of the 3D LUT, which is too large to travel along.
    public private(set) var colorLookFilename: String
    public private(set) var adjustments: FilmAdjustments

    public init(name: String, note: String = "", filmStock: String = "", colorLookFilename: String = "",
                adjustments: FilmAdjustments) {
        self.name = Self.clean(name, maximumBytes: 120)
        self.note = Self.clean(note, maximumBytes: 240)
        self.filmStock = Self.clean(filmStock, maximumBytes: 120)
        self.colorLookFilename = Self.clean(colorLookFilename, maximumBytes: 120)
        self.adjustments = Self.shareable(adjustments)
    }

    /// One line without control characters that also fits onto the card.
    public static func clean(_ text: String, maximumBytes: Int) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        var result = "", bytes = 0
        for character in line {
            guard !character.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { continue }
            let count = character.utf8.count
            guard bytes + count <= maximumBytes else { break }
            result.append(character)
            bytes += count
        }
        while result.last == " " { result.removeLast() }
        return result
    }

    // MARK: Text

    public static let scheme = "jnl-recipe:"
    static let prefix = "jnl-recipe:v1:"

    /// `jnl-recipe:v1:` followed by JSON in base64url.
    public var link: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Every value is finite, so encoding cannot fail.
        let data = (try? encoder.encode(Wire(self))) ?? Data()
        return Self.prefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Finds the recipe in a message, whatever surrounds it.
    public init(text: String) throws {
        try self.init(bytes: Array(text.utf8))
    }

    /// Finds the recipe in the comment of a card, or in a text file.
    public init(file: Data) throws {
        try self.init(bytes: [UInt8](file))
    }

    private init(bytes: [UInt8]) throws {
        let marker = Array(Self.scheme.utf8)
        var failure = SharedRecipeError.notFound
        var start = 0
        while let found = Self.firstIndex(of: marker, in: bytes, from: start) {
            start = found + marker.count
            // The code is short. Anything longer is not a recipe.
            let code = bytes[start...].prefix(4096)
            do {
                self = try Self.decode(code)
                return
            } catch let error as SharedRecipeError {
                if failure == .notFound || error == .newerVersion { failure = error }
            }
        }
        throw failure
    }

    private static func firstIndex(of marker: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
        guard bytes.count >= marker.count else { return nil }
        return bytes.withUnsafeBufferPointer { buffer in
            var index = start
            while index <= buffer.count - marker.count {
                if buffer[index] == marker[0], (1..<marker.count).allSatisfy({ buffer[index + $0] == marker[$0] }) { return index }
                index += 1
            }
            return nil
        }
    }

    private static func decode(_ code: ArraySlice<UInt8>) throws -> SharedRecipe {
        guard code.first == UInt8(ascii: "v") else { throw SharedRecipeError.damaged }
        let digits = code.dropFirst().prefix { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0) }
        guard let version = Int(String(decoding: digits, as: UTF8.self)), version > 0,
              code.dropFirst(1 + digits.count).first == UInt8(ascii: ":") else { throw SharedRecipeError.damaged }
        guard version == 1 else { throw SharedRecipeError.newerVersion }
        var body = code.dropFirst(2 + digits.count).prefix { byte in
            byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
                || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
        }.map { $0 == UInt8(ascii: "-") ? UInt8(ascii: "+") : $0 == UInt8(ascii: "_") ? UInt8(ascii: "/") : $0 }
        body += Array(repeating: UInt8(ascii: "="), count: (4 - body.count % 4) % 4)
        guard let data = Data(base64Encoded: Data(body)), let wire = try? JSONDecoder().decode(Wire.self, from: data)
        else { throw SharedRecipeError.damaged }
        return wire.recipe
    }

    // MARK: Limits

    /// The ranges of the sliders. A recipe from elsewhere cannot leave them.
    public static var ranges: [(WritableKeyPath<FilmAdjustments, Double>, ClosedRange<Double>)] {
        [
            (\.exposure, -2...2), (\.contrast, -0.5...0.5), (\.highlights, -1...1), (\.shadows, -1...1),
            (\.whites, -1...1), (\.blacks, -1...1), (\.temperature, -2_000...2_000), (\.tint, -100...100),
            (\.saturation, -1...1), (\.gamma, 0.4...2)
        ]
    }

    private static func round(_ value: Double, _ range: ClosedRange<Double>, or fallback: Double) -> Double {
        guard value.isFinite else { return fallback }
        return (min(range.upperBound, max(range.lowerBound, value)) * 10_000).rounded() / 10_000
    }

    /// The reusable part of the settings, in range and with short numbers.
    static func shareable(_ source: FilmAdjustments) -> FilmAdjustments {
        var result = source.reusablePresetAdjustments
        let neutral = FilmAdjustments.neutral
        for (path, range) in ranges { result[keyPath: path] = round(result[keyPath: path], range, or: neutral[keyPath: path]) }
        result.setFilmEdgeChoice(neutral.resolvedFilmEdgeChoice)
        result.borderTone = neutral.borderTone
        result.colorLookID = nil
        result.toneModel = source.resolvedToneModel
        if let grading = source.colorGrading, !grading.isNeutral {
            func wheel(_ value: TonalColorAdjustment) -> TonalColorAdjustment {
                let amount = round(value.amount, 0...1, or: 0)
                return amount == 0 ? .neutral : TonalColorAdjustment(hueDegrees: round(value.hueDegrees, 0...360, or: 0), amount: amount)
            }
            let graded = ThreeWayColorGrading(shadows: wheel(grading.shadows), midtones: wheel(grading.midtones),
                                              highlights: wheel(grading.highlights))
            result.colorGrading = graded.isNeutral ? nil : graded
        } else {
            result.colorGrading = nil
        }
        result.monochrome = source.activeMonochrome.map {
            MonochromeSettings(filter: $0.filter, filterStrength: round($0.filterStrength, 0...1, or: 1), toning: $0.toning,
                               toningStrength: round($0.toningStrength, 0...1, or: 0.5), paperWarmth: round($0.paperWarmth, -1...1, or: 0),
                               paperGrade: $0.shadowPaperGrade == PaperGrade.normal ? nil : $0.shadowPaperGrade,
                               highlightGrade: $0.isSplitGrade ? $0.highlightPaperGrade : nil)
        }
        result.highlightRollOff = source.highlightRollOff.map { round($0, 0...1, or: 0) }
        result.shadowRollOff = source.shadowRollOff.map { round($0, 0...1, or: 0) }
        result.chromaNoiseReduction = source.chromaNoiseReduction.map { round($0, 0...1, or: 0) }
        result.colorMixer = source.activeMixer
        result.toneCurve = source.toneCurve.flatMap { curve in
            guard !curve.isNeutral else { return nil }
            var short = curve.normalized
            for channel in CurveChannel.allCases {
                short[channel] = short[channel].map { CurvePoint(round($0.x, 0...1, or: 0), round($0.y, 0...1, or: 0)) }
            }
            return short
        }
        return result
    }
}

/// Short keys, and only values that differ from an untouched negative, keep
/// the QR code coarse enough for small pictures.
private struct Wire: Codable {
    var n: String?, d: String?, s: String?, l: String?
    var e: Double?, c: Double?, hi: Double?, sh: Double?, w: Double?, b: Double?
    var t: Double?, ti: Double?, sa: Double?, g: Double?
    /// Hue and amount of the shadows, midtones and highlights.
    var cg: [Double]?
    var m: Mono?
    var hr: Double?, sr: Double?
    var cn: Double?
    var mx: [Double]?
    var tm: ToneModel?
    /// Inputs and outputs of the master, red, green and blue curves in
    /// thousandths; a straight line is an empty list.
    var tc: [[Int]]?

    struct Mono: Codable {
        var f: MonochromeFilter?, fs: Double?, t: MonochromeToning?, ts: Double?, p: Double?
        /// Paper grade, and that of the light tones when it is split.
        var g: Double?, gh: Double?
    }

    private static var values: [(WritableKeyPath<Wire, Double?>, WritableKeyPath<FilmAdjustments, Double>)] {
        [
            (\.e, \.exposure), (\.c, \.contrast), (\.hi, \.highlights), (\.sh, \.shadows), (\.w, \.whites),
            (\.b, \.blacks), (\.t, \.temperature), (\.ti, \.tint), (\.sa, \.saturation), (\.g, \.gamma)
        ]
    }

    init(_ recipe: SharedRecipe) {
        func text(_ value: String) -> String? { value.isEmpty ? nil : value }
        n = text(recipe.name)
        d = text(recipe.note)
        s = text(recipe.filmStock)
        l = text(recipe.colorLookFilename)
        let source = recipe.adjustments
        for (short, long) in Self.values where source[keyPath: long] != FilmAdjustments.neutral[keyPath: long] {
            self[keyPath: short] = source[keyPath: long]
        }
        hr = source.highlightRollOff
        sr = source.shadowRollOff
        cn = source.chromaNoiseReduction
        mx = source.activeMixer?.flatMap { [$0.hue, $0.saturation, $0.luminance] }
        cg = source.colorGrading.map { grading in
            TonalRange.allCases.flatMap { [grading[$0].hueDegrees, grading[$0].amount] }
        }
        m = source.activeMonochrome.map {
            Mono(f: $0.filter == .none ? nil : $0.filter, fs: $0.filter == .none ? nil : $0.filterStrength,
                 t: $0.toning == .none ? nil : $0.toning, ts: $0.toning == .none ? nil : $0.toningStrength,
                 p: $0.paperWarmth == 0 ? nil : $0.paperWarmth, g: $0.paperGrade, gh: $0.highlightGrade)
        }
        tc = source.toneCurve.map { curve in
            CurveChannel.allCases.map { channel in
                ToneCurve.isLine(curve[channel]) ? []
                    : curve[channel].flatMap { [Int(($0.x * 1000).rounded()), Int(($0.y * 1000).rounded())] }
            }
        }
        tm = source.resolvedToneModel == .levelsV1 ? nil : source.resolvedToneModel
    }

    var recipe: SharedRecipe {
        var result = FilmAdjustments.neutral
        for (short, long) in Self.values { if let value = self[keyPath: short] { result[keyPath: long] = value } }
        result.highlightRollOff = hr
        result.shadowRollOff = sr
        result.chromaNoiseReduction = cn.map { min(1, max(0, $0.isFinite ? $0 : 0)) }
        if let mx, mx.count == 3 * MixerHue.allCases.count {
            result.colorMixer = stride(from: 0, to: mx.count, by: 3).map {
                MixerBand(hue: mx[$0], saturation: mx[$0 + 1], luminance: mx[$0 + 2])
            }
        }
        if let cg, cg.count == TonalRange.allCases.count * 2 {
            var grading = ThreeWayColorGrading.neutral
            for (index, range) in TonalRange.allCases.enumerated() {
                grading[range] = TonalColorAdjustment(hueDegrees: cg[index * 2], amount: cg[index * 2 + 1])
            }
            result.colorGrading = grading
        }
        if let m {
            let plain = MonochromeSettings()
            result.monochrome = MonochromeSettings(filter: m.f ?? .none, filterStrength: m.fs ?? plain.filterStrength,
                                                   toning: m.t ?? .none, toningStrength: m.ts ?? plain.toningStrength,
                                                   paperWarmth: m.p ?? 0, paperGrade: m.g, highlightGrade: m.gh)
        }
        if let tc, tc.count == CurveChannel.allCases.count {
            var curve = ToneCurve()
            for (channel, values) in zip(CurveChannel.allCases, tc) where values.count >= 4 && values.count <= 2 * ToneCurve.maximumPoints {
                curve[channel] = stride(from: 0, to: values.count - 1, by: 2).map {
                    CurvePoint(Double(values[$0]) / 1000, Double(values[$0 + 1]) / 1000)
                }
            }
            result.toneCurve = curve.normalized
        }
        result.toneModel = tm ?? .levelsV1
        return SharedRecipe(name: n ?? "", note: d ?? "", filmStock: s ?? "", colorLookFilename: l ?? "", adjustments: result)
    }
}
