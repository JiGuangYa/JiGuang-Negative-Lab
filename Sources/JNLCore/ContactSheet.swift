import Foundation

/// How a roll is cut and laid on the paper.
public enum ContactSheetLayout: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    /// 35 mm film in seven strips of five.
    case fiveBySeven
    /// 35 mm film in six strips of six.
    case sixBySix
    /// 120 film in four strips of three.
    case medium

    public var id: String { rawValue }
    public var columns: Int {
        switch self {
        case .fiveBySeven: 5
        case .sixBySix: 6
        case .medium: 3
        }
    }
    public var rows: Int {
        switch self {
        case .fiveBySeven: 7
        case .sixBySix: 6
        case .medium: 4
        }
    }
    public var capacity: Int { columns * rows }

    /// Millimetres on the film itself.
    var pitch: Double { self == .medium ? 60 : 38 }
    var strip: Double { self == .medium ? 61.5 : 35 }
    var frame: (width: Double, height: Double) { self == .medium ? (56, 56) : (36, 24) }
}

public enum ContactSheetPaper: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case black, white

    public var id: String { rawValue }

    public var color: RGBValue {
        self == .black ? RGBValue(red: 15.0 / 255, green: 15.0 / 255, blue: 16.0 / 255) : RGBValue(red: 1, green: 1, blue: 1)
    }
    public var ink: RGBValue { gray(self == .black ? 0.93 : 0.11) }
    public var secondaryInk: RGBValue { gray(self == .black ? 0.62 : 0.42) }

    /// Unexposed film, a little lighter than black paper.
    static let film = RGBValue(red: 38.0 / 255, green: 35.0 / 255, blue: 32.0 / 255)
    /// Edge printing.
    static let print = RGBValue(red: 238.0 / 255, green: 184.0 / 255, blue: 104.0 / 255)

    private func gray(_ value: Double) -> RGBValue { RGBValue(red: value, green: value, blue: value) }
}

public enum ContactSheetSize: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case a4
    /// The usual box of darkroom paper, 8 × 10 inches.
    case eightByTen

    public var id: String { rawValue }
    /// Millimetres, upright.
    public var width: Double { self == .a4 ? 210 : 203.2 }
    public var height: Double { self == .a4 ? 297 : 254 }
}

public enum ContactSheetFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case pdf, jpeg, tiff

    public var id: String { rawValue }
    public var fileExtension: String {
        switch self {
        case .pdf: "pdf"
        case .jpeg: "jpg"
        case .tiff: "tif"
        }
    }
}

public enum ContactSheetAnnotation: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case number, stock, date, filename

    public var id: String { rawValue }
}

public struct ContactSheetRecipe: Codable, Hashable, Sendable {
    public var layout: ContactSheetLayout
    public var size: ContactSheetSize
    public var paper: ContactSheetPaper
    public var format: ContactSheetFormat
    public var pixelsPerInch: Int
    /// Strips with perforations and edge printing, like film under glass.
    public var showsFilm: Bool
    public var annotations: [ContactSheetAnnotation]

    public static let resolutions = [300, 600]

    public init(layout: ContactSheetLayout = .fiveBySeven, size: ContactSheetSize = .a4,
                paper: ContactSheetPaper = .black, format: ContactSheetFormat = .pdf, pixelsPerInch: Int = 300,
                showsFilm: Bool = true, annotations: [ContactSheetAnnotation] = [.number, .stock]) {
        self.layout = layout
        self.size = size
        self.paper = paper
        self.format = format
        self.pixelsPerInch = pixelsPerInch
        self.showsFilm = showsFilm
        self.annotations = annotations
    }

    public var normalized: ContactSheetRecipe {
        var value = self
        if !Self.resolutions.contains(pixelsPerInch) { value.pixelsPerInch = Self.resolutions[0] }
        value.annotations = ContactSheetAnnotation.allCases.filter(annotations.contains)
        return value
    }

    public func pageCount(for frames: Int) -> Int { max(1, (frames + layout.capacity - 1) / layout.capacity) }

    public func frames(onPage page: Int, of count: Int) -> Range<Int> {
        let first = min(count, max(0, page) * layout.capacity)
        return first..<min(count, first + layout.capacity)
    }
}

/// The label at the top of every page.
public struct ContactSheetHeader: Hashable, Sendable {
    public var title: String
    public var details: String
    public var page: String

    public init(title: String, details: String, page: String) {
        self.title = title
        self.details = details
        self.page = page
    }
}

public struct ContactSheetFrame: Hashable, Sendable {
    /// Missing for an original that is offline.
    public var picture: PrintRaster?
    /// The picture includes the edge of the film, so none is drawn around it.
    public var includesFilmEdge: Bool
    public var texts: [ContactSheetAnnotation: String]

    public init(picture: PrintRaster?, includesFilmEdge: Bool = false, texts: [ContactSheetAnnotation: String] = [:]) {
        self.picture = picture
        self.includesFilmEdge = includesFilmEdge
        self.texts = texts
    }
}

/// Everything on the page, in millimetres from the top left. Film is printed
/// in its real size whenever the paper is large enough.
public struct ContactSheetGeometry: Hashable, Sendable {
    public let recipe: ContactSheetRecipe
    /// Printed size of the film relative to the film itself.
    public let scale: Double
    let left: Double
    let top: Double
    let rowHeight: Double
    let rowGap: Double

    static let margin = 10.0
    static let headerHeight = 15.0
    static let captionLine = 3.2

    public init(_ recipe: ContactSheetRecipe) {
        let recipe = recipe.normalized
        let layout = recipe.layout
        self.recipe = recipe
        let width = recipe.size.width - 2 * Self.margin
        let height = recipe.size.height - 2 * Self.margin - Self.headerHeight
        let columns = Double(layout.columns), rows = Double(layout.rows)
        // Captions keep their size on the paper, so only the film scales.
        let film = recipe.showsFilm ? layout.strip : layout.frame.height
        let caption = recipe.showsFilm ? 0 : Double(Self.captionLines(recipe)) * Self.captionLine + 1
        let minimumGap = recipe.showsFilm ? 1.5 : 1
        let room = height - rows * caption - (rows - 1) * minimumGap
        scale = min(1, width / (columns * layout.pitch), room / (rows * film))
        rowHeight = film * scale + caption
        let spare = height - rows * rowHeight
        rowGap = min(8, spare / (rows - 1))
        left = Self.margin + (width - columns * layout.pitch * scale) / 2
        top = Self.margin + Self.headerHeight
    }

    static func captionLines(_ recipe: ContactSheetRecipe) -> Int {
        let has = Set(recipe.annotations)
        return (has.isDisjoint(with: [.number, .filename]) ? 0 : 1) + (has.isDisjoint(with: [.stock, .date]) ? 0 : 1)
    }

    /// The piece of film that belongs to one frame, or its place without film.
    public func cell(_ index: Int) -> PrintRect {
        let layout = recipe.layout
        return PrintRect(x: left + Double(index % layout.columns) * layout.pitch * scale,
                         y: top + Double(index / layout.columns) * (rowHeight + rowGap),
                         width: layout.pitch * scale, height: rowHeight)
    }

    /// Where the picture goes. One with its own film edge fills the strip,
    /// apart from the edge printing.
    public func picture(_ index: Int, includesFilmEdge: Bool = false) -> PrintRect {
        let layout = recipe.layout
        let cell = cell(index)
        if recipe.showsFilm, includesFilmEdge {
            let edge = Self.edge(layout) * scale
            return PrintRect(x: cell.x, y: cell.y + edge, width: cell.width, height: cell.height - 2 * edge)
        }
        let width = layout.frame.width * scale, height = layout.frame.height * scale
        return PrintRect(x: cell.x + (cell.width - width) / 2,
                         y: cell.y + (recipe.showsFilm ? (cell.height - height) / 2 : 0), width: width, height: height)
    }

    /// Film outside the perforations, where the maker prints.
    static func edge(_ layout: ContactSheetLayout) -> Double { layout == .medium ? 2.75 : 2.01 }
}

public enum ContactSheet {
    public static func page(_ recipe: ContactSheetRecipe, frames: [ContactSheetFrame], header: ContactSheetHeader,
                            pixelsPerMillimetre unit: Double, text: (any TextRasterizer)?) -> PrintRaster {
        let geometry = ContactSheetGeometry(recipe)
        let recipe = geometry.recipe
        let paper = recipe.paper
        var page = PrintRaster(width: Int((recipe.size.width * unit).rounded()),
                               height: Int((recipe.size.height * unit).rounded()), color: paper.color)
        let labels = Labels(text: text, unit: unit)
        label(&page, header, geometry, labels)
        let visible = frames.prefix(recipe.layout.capacity)
        if recipe.showsFilm {
            for row in stride(from: 0, to: visible.count, by: recipe.layout.columns) {
                film(&page, row..<min(visible.count, row + recipe.layout.columns), Array(visible), geometry, unit)
            }
        }
        for (index, frame) in visible.enumerated() {
            place(frame, index, on: &page, geometry, labels)
        }
        return page
    }

    private struct Labels {
        let text: (any TextRasterizer)?
        let unit: Double

        enum Side { case left, right, center }

        /// `size` and all positions in millimetres.
        @discardableResult
        func draw(_ value: String?, on page: inout PrintRaster, x: Double, baseline: Double, size: Double,
                  width: Double, side: Side = .left, emphasized: Bool = false, ink: RGBValue) -> Double {
            guard let value, !value.isEmpty, width > 0, size * unit >= 3,
                  let mask = text?.mask(value, size: size * unit, emphasized: emphasized,
                                        fitting: max(1, Int(width * unit))) else { return 0 }
            let left: Double = switch side {
            case .left: x * unit
            case .right: x * unit - Double(mask.width)
            case .center: x * unit - Double(mask.width) / 2
            }
            page.draw(mask, x: Int(left.rounded()), baseline: Int((baseline * unit).rounded()), ink: ink)
            return Double(mask.width) / unit
        }
    }

    private static func label(_ page: inout PrintRaster, _ header: ContactSheetHeader, _ geometry: ContactSheetGeometry,
                              _ labels: Labels) {
        let layout = geometry.recipe.layout, paper = geometry.recipe.paper
        let inset = geometry.recipe.showsFilm ? 0 : (layout.pitch - layout.frame.width) / 2 * geometry.scale
        let left = geometry.left + inset
        let width = Double(layout.columns) * layout.pitch * geometry.scale - 2 * inset
        let top = ContactSheetGeometry.margin
        let used = labels.draw(header.page, on: &page, x: left + width, baseline: top + 3.6, size: 2.9, width: width * 0.2,
                               side: .right, ink: paper.secondaryInk)
        labels.draw(header.title, on: &page, x: left, baseline: top + 3.6, size: 5, width: width - used - 4,
                    emphasized: true, ink: paper.ink)
        labels.draw(header.details, on: &page, x: left, baseline: top + 8.8, size: 2.9, width: width,
                    ink: paper.secondaryInk)
    }

    /// One strip, perforated everywhere except behind pictures that bring
    /// their own edge.
    private static func film(_ page: inout PrintRaster, _ indices: Range<Int>, _ frames: [ContactSheetFrame],
                             _ geometry: ContactSheetGeometry, _ unit: Double) {
        guard let first = indices.first, let last = indices.last else { return }
        let start = geometry.cell(first), end = geometry.cell(last)
        page.fill(PrintRect(x: start.x, y: start.y, width: end.x + end.width - start.x, height: start.height)
            .scaled(by: unit), ContactSheetPaper.film)
        guard geometry.recipe.layout != .medium else { return }
        let scale = geometry.scale
        for index in indices where !frames[index].includesFilmEdge {
            let cell = geometry.cell(index)
            for hole in 0..<8 {
                let x = cell.x + (Double(hole) + 0.5) * cell.width / 8 - 0.99 * scale
                for y in [cell.y + 2.01 * scale, cell.y + cell.height - 4.8 * scale] {
                    page.fill(PrintRect(x: x, y: y, width: 1.98 * scale, height: 2.79 * scale).scaled(by: unit),
                              geometry.recipe.paper.color, radius: 0.5 * scale * unit)
                }
            }
        }
    }

    private static func place(_ frame: ContactSheetFrame, _ index: Int, on page: inout PrintRaster,
                              _ geometry: ContactSheetGeometry, _ labels: Labels) {
        let recipe = geometry.recipe, unit = labels.unit
        let box = geometry.picture(index, includesFilmEdge: frame.includesFilmEdge && frame.picture != nil)
        if let picture = frame.picture {
            let target = box.scaled(by: unit).fitting(Double(picture.width), Double(picture.height))
            let width = max(1, Int(target.width.rounded())), height = max(1, Int(target.height.rounded()))
            page.draw(picture.scaled(to: width, height), x: Int(target.x.rounded()), y: Int(target.y.rounded()))
        } else {
            page.fill(box.scaled(by: unit), recipe.showsFilm ? RGBValue(red: 1, green: 1, blue: 1) : recipe.paper.ink,
                      opacity: 0.09)
            labels.draw(frame.texts[.filename], on: &page, x: box.x + box.width / 2, baseline: box.y + box.height / 2 + 0.8,
                        size: 2.3, width: box.width * 0.86, side: .center,
                        ink: recipe.showsFilm ? ContactSheetPaper.black.secondaryInk : recipe.paper.secondaryInk)
        }
        func value(_ field: ContactSheetAnnotation) -> String? {
            recipe.annotations.contains(field) ? frame.texts[field] : nil
        }
        /// Two texts on one line share the width; the left one is never hidden.
        func line(_ left: String?, _ right: String?, _ x: Double, _ width: Double, _ baseline: Double, _ size: Double,
                  _ inks: (RGBValue, RGBValue), emphasized: Bool) {
            let used = labels.draw(left, on: &page, x: x, baseline: baseline, size: size,
                                   width: right == nil ? width : width * 0.62, emphasized: emphasized, ink: inks.0)
            labels.draw(right, on: &page, x: x + width, baseline: baseline, size: size,
                        width: width - (used > 0 ? used + 1.5 : 0), side: .right, ink: inks.1)
        }
        let cell = geometry.cell(index)
        let inset = (cell.width - recipe.layout.frame.width * geometry.scale) / 2
        let x = cell.x + inset, width = cell.width - 2 * inset
        if recipe.showsFilm {
            let edge = ContactSheetGeometry.edge(recipe.layout) * geometry.scale
            let size = edge * 0.88
            let rise = (edge - size * 0.7) / 2
            let ink = ContactSheetPaper.print
            line(value(.stock)?.uppercased(), value(.date), x, width, cell.y + edge - rise, size, (ink, ink), emphasized: true)
            line(value(.number), value(.filename), x, width, cell.y + cell.height - rise, size, (ink, ink), emphasized: true)
        } else {
            var baseline = box.y + recipe.layout.frame.height * geometry.scale + 2.9
            if value(.number) != nil || value(.filename) != nil {
                line(value(.number), value(.filename), x, width, baseline, 2.4,
                     (recipe.paper.ink, recipe.paper.secondaryInk), emphasized: true)
            }
            if !Set(recipe.annotations).isDisjoint(with: [.number, .filename]) { baseline += ContactSheetGeometry.captionLine }
            line(value(.stock), value(.date), x, width, baseline, 2.2,
                 (recipe.paper.secondaryInk, recipe.paper.secondaryInk), emphasized: false)
        }
    }
}
