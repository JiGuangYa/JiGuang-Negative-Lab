import Foundation

public enum PrintMapFormat: String, CaseIterable, Codable, Hashable, Sendable {
    case png, pdf
}

/// What the page of dodging and burning is made with.
public struct PrintMapSettings: Codable, Hashable, Sendable {
    /// The exposure of the whole print.
    public var seconds: Double
    public var format: PrintMapFormat

    public static let secondsRange = 1.0...600.0

    public init(seconds: Double = 10, format: PrintMapFormat = .png) {
        self.seconds = seconds
        self.format = format
    }

    public var normalized: PrintMapSettings {
        guard seconds.isFinite else { return PrintMapSettings(format: format) }
        let rounded = (seconds * 10).rounded() / 10
        return PrintMapSettings(seconds: min(Self.secondsRange.upperBound, max(Self.secondsRange.lowerBound, rounded)), format: format)
    }
}

/// The part of a print that gets more or less light than the rest.
public struct PrintMapArea: Sendable {
    /// Sixths of a stop of light for the paper: more makes it darker.
    public var sixths: Int
    /// Written beside the number.
    public var label: String
    /// Share of the full correction at a place of the picture, whose origin
    /// is at the top left. nil where no hand could follow the shape.
    public var weight: (@Sendable (Double, Double) -> Double)?

    public init(sixths: Int, label: String, weight: (@Sendable (Double, Double) -> Double)?) {
        self.sixths = sixths
        self.label = label
        self.weight = weight
    }
}

/// The words of the page, already in the language of the user.
public struct PrintMapText: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var name: String
        public var action: String
        public var seconds: String
        public var softness: String
        public var contrast: String
        /// Takes the place of the last three.
        public var remark: String?

        public init(name: String, action: String, seconds: String = "", softness: String = "", contrast: String = "", remark: String? = nil) {
            self.name = name
            self.action = action
            self.seconds = seconds
            self.softness = softness
            self.contrast = contrast
            self.remark = remark
        }
    }

    public var title: String
    public var details: [String]
    public var heading: String
    public var base: String
    public var columns: Row
    /// One for each area, in the same order.
    public var rows: [Row]

    public init(title: String, details: [String], heading: String, base: String, columns: Row, rows: [Row]) {
        self.title = title
        self.details = details
        self.heading = heading
        self.base = base
        self.columns = columns
        self.rows = rows
    }
}

/// A sheet for the darkroom: the picture in pale grey, the masks as areas to
/// burn or to dodge, and a table with their times. A4.
public enum PrintMap {
    public static let pageWidth = 210.0
    public static let pageHeight = 297.0
    public static let pixelsPerInch = 300
    static let margin = 12.0
    static let pictureHeight = 150.0

    /// Long side of the picture that the finished page needs.
    public static let pictureEdge = Int((pageWidth - 2 * margin) / 25.4 * Double(pixelsPerInch))

    // MARK: Numbers

    /// A mask that darkens the picture stands for more light on the paper.
    public static func sixths(exposure: Double) -> Int { Int((-exposure * 6).rounded()) }

    /// "+½", "−1 ⅓", "0".
    public static func label(sixths: Int) -> String {
        guard sixths != 0 else { return "0" }
        let whole = abs(sixths) / 6, part = ["", "⅙", "⅓", "½", "⅔", "⅚"][abs(sixths) % 6]
        return (sixths > 0 ? "+" : "−") + (whole == 0 ? "" : String(whole) + (part.isEmpty ? "" : " ")) + part
    }

    /// How much longer the area gets light, or how long it is held back.
    public static func seconds(sixths: Int, base: Double) -> Double {
        sixths > 0 ? base * (pow(2, Double(sixths) / 6) - 1) : base * (1 - pow(2, Double(sixths) / 6))
    }

    // MARK: Shapes

    /// The line where a mask has half its strength, as short pieces.
    static func outline(_ weight: (Double, Double) -> Double, columns: Int, rows: Int) -> [(NormalizedPoint, NormalizedPoint)] {
        let across = columns + 1
        func point(_ column: Double, _ row: Double) -> NormalizedPoint {
            NormalizedPoint(x: column / Double(columns), y: row / Double(rows))
        }
        var inside = [Bool](repeating: false, count: across * (rows + 1))
        for row in 0...rows {
            for column in 0...columns {
                let p = point(Double(column), Double(row))
                inside[row * across + column] = weight(p.x, p.y) >= 0.5
            }
        }
        /// Halving finds the place also where a mask has a hard edge.
        func crossing(_ a: (Int, Int), _ b: (Int, Int)) -> NormalizedPoint {
            let starts = inside[a.1 * across + a.0]
            var low = 0.0, high = 1.0
            for _ in 0..<10 {
                let middle = (low + high) / 2
                let p = point(Double(a.0) + Double(b.0 - a.0) * middle, Double(a.1) + Double(b.1 - a.1) * middle)
                if (weight(p.x, p.y) >= 0.5) == starts { low = middle } else { high = middle }
            }
            let t = (low + high) / 2
            return point(Double(a.0) + Double(b.0 - a.0) * t, Double(a.1) + Double(b.1 - a.1) * t)
        }
        var pieces = [(NormalizedPoint, NormalizedPoint)]()
        for row in 0..<rows {
            for column in 0..<columns {
                let corners = [(column, row), (column + 1, row), (column + 1, row + 1), (column, row + 1)]
                let states = corners.map { inside[$0.1 * across + $0.0] }
                guard states.contains(true), states.contains(false) else { continue }
                let crossings = (0..<4).filter { states[$0] != states[($0 + 1) % 4] }
                    .map { crossing(corners[$0], corners[($0 + 1) % 4]) }
                for start in stride(from: 0, to: crossings.count - 1, by: 2) { pieces.append((crossings[start], crossings[start + 1])) }
            }
        }
        return pieces
    }

    /// Whether any of the area is on the picture.
    public static func reaches(_ weight: (Double, Double) -> Double) -> Bool {
        (0...96).contains { y in (0...96).contains { x in weight(Double(x) / 96, Double(y) / 96) >= 0.5 } }
    }

    /// The middle of the widest part, away from the numbers already there.
    /// `aspect` is width / height of the picture.
    static func anchor(_ weight: (Double, Double) -> Double, aspect: Double, taken: [NormalizedPoint]) -> NormalizedPoint? {
        let columns = max(12, aspect >= 1 ? 60 : Int(60 * aspect)), rows = max(12, aspect >= 1 ? Int(60 / aspect) : 60)
        let across = columns + 2
        // Zero around the picture: its edge ends an area as well.
        var depth = [Double](repeating: 0, count: across * (rows + 2))
        func place(_ column: Int, _ row: Int) -> NormalizedPoint {
            NormalizedPoint(x: (Double(column) - 0.5) / Double(columns), y: (Double(row) - 0.5) / Double(rows))
        }
        for row in 1...rows {
            for column in 1...columns {
                let p = place(column, row)
                guard weight(p.x, p.y) >= 0.5 else { continue }
                let i = row * across + column
                depth[i] = min(depth[i - 1] + 1, depth[i - across] + 1, depth[i - across - 1] + 1.41, depth[i - across + 1] + 1.41)
            }
        }
        var best: (score: Double, point: NormalizedPoint)?
        for row in stride(from: rows, through: 1, by: -1) {
            for column in stride(from: columns, through: 1, by: -1) {
                let i = row * across + column
                guard depth[i] > 0 else { continue }
                depth[i] = min(depth[i], depth[i + 1] + 1, depth[i + across] + 1, depth[i + across + 1] + 1.41, depth[i + across - 1] + 1.41)
            }
        }
        for row in 1...rows {
            for column in 1...columns where depth[row * across + column] > 0 {
                let p = place(column, row)
                let crowded = taken.contains { abs($0.x - p.x) * Double(columns) < 11 && abs($0.y - p.y) * Double(rows) < 4 }
                let score = depth[row * across + column] - (crowded ? 100 : 0)
                if best.map({ score > $0.score }) ?? true { best = (score, p) }
            }
        }
        return best?.point
    }

    // MARK: Page

    static let ink = RGBValue(red: 0.10, green: 0.10, blue: 0.10)
    static let soft = RGBValue(red: 0.42, green: 0.42, blue: 0.42)
    static let line = RGBValue(red: 0.80, green: 0.80, blue: 0.80)
    static let paper = RGBValue(red: 1, green: 1, blue: 1)

    public static func page(picture: PrintRaster?, areas: [PrintMapArea], text: PrintMapText,
                            pixelsPerMillimetre unit: Double, typesetter: (any TextRasterizer)?) -> PrintRaster {
        var page = PrintRaster(width: Int((pageWidth * unit).rounded()), height: Int((pageHeight * unit).rounded()), color: paper)
        let width = pageWidth - 2 * margin
        func write(_ value: String, x: Double, y: Double, size: Double, bold: Bool = false, ink: RGBValue = ink, within: Double) {
            guard !value.isEmpty, let mask = typesetter?.mask(value, size: size * unit, emphasized: bold, fitting: Int(within * unit)) else { return }
            page.draw(mask, x: Int((x * unit).rounded()), baseline: Int((y * unit).rounded()), ink: ink)
        }
        var y = margin + 5
        write(text.title, x: margin, y: y, size: 6, bold: true, within: width)
        y += 2
        for detail in text.details where !detail.isEmpty {
            y += 5
            write(detail, x: margin, y: y, size: 3.3, ink: soft, within: width)
        }
        y += 5
        if let picture {
            let box = PrintRect(x: margin, y: y, width: width, height: pictureHeight).fitting(Double(picture.width), Double(picture.height))
            let drawn = drawing(picture.scaled(to: max(1, Int((box.width * unit).rounded())), max(1, Int((box.height * unit).rounded()))),
                                areas: areas, unit: unit, typesetter)
            page.draw(drawn, x: Int((box.x * unit).rounded()), y: Int((y * unit).rounded()))
            y += box.height
        }
        y += 9
        write(text.heading, x: margin, y: y, size: 4.2, bold: true, within: width * 0.6)
        if let mask = typesetter?.mask(text.base, size: 3.6 * unit, emphasized: false, fitting: Int(width * 0.38 * unit)) {
            page.draw(mask, x: Int(((pageWidth - margin) * unit).rounded()) - mask.width, baseline: Int((y * unit).rounded()), ink: ink)
        }
        let places: [(x: Double, width: Double)] = [(9, 47), (58, 38), (98, 32), (132, 26), (160, 26)]
        func cells(_ row: PrintMapText.Row, size: Double, ink color: RGBValue) {
            let values = row.remark.map { [row.name, row.action, $0] } ?? [row.name, row.action, row.seconds, row.softness, row.contrast]
            for (index, value) in values.enumerated() {
                let room = index == 2 && row.remark != nil ? width - places[2].x : places[index].width
                write(value, x: margin + places[index].x, y: y, size: size, bold: index == 1 && color == ink, ink: color, within: room)
            }
        }
        y += 7
        cells(text.columns, size: 3, ink: soft)
        for (index, row) in text.rows.enumerated() {
            page.fill(PrintRect(x: margin * unit, y: ((y + 2.4) * unit).rounded(), width: width * unit, height: max(1, (0.2 * unit).rounded())), line)
            y += 7.6
            draw(index + 1, on: &page, x: (margin + 2.6) * unit, y: (y - 1.2) * unit, unit: unit, typesetter)
            cells(row, size: 3.5, ink: ink)
        }
        return page
    }

    private static func draw(_ number: Int, on page: inout PrintRaster, x: Double, y: Double, unit: Double, _ typesetter: (any TextRasterizer)?) {
        let radius = 2.5 * unit
        page.fill(PrintRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), ink, radius: radius)
        if let mask = typesetter?.mask(String(number), size: 3.4 * unit, emphasized: true, fitting: Int(2 * radius)) {
            page.draw(mask, x: Int((x - Double(mask.width) / 2).rounded()), baseline: Int((y + 1.2 * unit).rounded()), ink: paper)
        }
    }

    private static func drawing(_ picture: PrintRaster, areas: [PrintMapArea], unit: Double, _ typesetter: (any TextRasterizer)?) -> PrintRaster {
        var sheet = picture.paled()
        let width = Double(sheet.width), height = Double(sheet.height)
        for (index, area) in areas.enumerated() {
            guard let weight = area.weight else { continue }
            if area.sixths > 0 { hatch(&sheet, weight, leaning: index % 2 == 0 ? 1 : -1, unit: unit) }
            let fine = 220 / max(width, height)
            for (a, b) in outline(weight, columns: max(8, Int(width * fine)), rows: max(8, Int(height * fine))) {
                sheet.stroke((a.x * width, a.y * height), (b.x * width, b.y * height), width: max(1, 0.5 * unit), ink)
            }
        }
        // Above all lines, whatever overlaps.
        var taken = [NormalizedPoint]()
        for (index, area) in areas.enumerated() {
            guard let weight = area.weight, let spot = anchor(weight, aspect: width / height, taken: taken) else { continue }
            taken.append(spot)
            let mask = typesetter?.mask(area.label, size: 3.6 * unit, emphasized: true, fitting: Int(width * 0.4))
            let pill = 6 * unit + (mask.map { Double($0.width) + 2.6 * unit } ?? 0), tall = 6 * unit
            let x = min(max(0.5 * unit, spot.x * width - pill / 2), width - pill - 0.5 * unit)
            let y = min(max(tall / 2 + 0.5 * unit, spot.y * height), height - tall / 2 - 0.5 * unit)
            sheet.fill(PrintRect(x: x - 0.25 * unit, y: y - tall / 2 - 0.25 * unit, width: pill + 0.5 * unit, height: tall + 0.5 * unit), ink, radius: tall)
            sheet.fill(PrintRect(x: x, y: y - tall / 2, width: pill, height: tall), paper, radius: tall)
            draw(index + 1, on: &sheet, x: x + tall / 2, y: y, unit: unit, typesetter)
            if let mask { sheet.draw(mask, x: Int((x + tall).rounded()), baseline: Int((y + 1.25 * unit).rounded()), ink: ink) }
        }
        return sheet
    }

    private static func hatch(_ sheet: inout PrintRaster, _ weight: (Double, Double) -> Double, leaning: Double, unit: Double) {
        let width = Double(sheet.width), height = Double(sheet.height)
        let gap = 2.6 * unit, half = max(0.5, 0.13 * unit)
        for y in 0..<sheet.height {
            for x in 0..<sheet.width {
                let place = (Double(x) + 0.5 + leaning * (Double(y) + 0.5)) / 2.0.squareRoot() / gap
                let distance = abs(place - place.rounded()) * gap
                guard distance < half + 0.5, weight((Double(x) + 0.5) / width, (Double(y) + 0.5) / height) >= 0.5 else { continue }
                sheet.blend(x, y, soft, half - distance + 0.5)
            }
        }
    }
}
