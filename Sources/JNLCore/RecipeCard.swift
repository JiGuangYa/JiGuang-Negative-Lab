import Foundation

/// What a recipe card says, already in the language of the user.
public struct RecipeCardText: Hashable, Sendable {
    public struct Row: Hashable, Sendable {
        public var title: String
        public var value: String

        public init(title: String, value: String) {
            self.title = title
            self.value = value
        }
    }

    public var name: String
    /// The film the recipe was made for.
    public var film: String
    public var note: String
    public var rows: [Row]
    /// One line below the code.
    public var hint: String

    public init(name: String, film: String, note: String, rows: [Row], hint: String) {
        self.name = name
        self.film = film
        self.note = note
        self.rows = rows
        self.hint = hint
    }
}

/// A photo with its recipe as text and as a QR code, on white paper. The size
/// suits the picture, and the code stays readable after a chat reduced it.
public enum RecipeCard {
    public static let width = 1440
    static let margin = 72
    static let codeWidth = 420
    static let paper = RGBValue(red: 1, green: 1, blue: 1)
    static let ink = RGBValue(red: 0.10, green: 0.10, blue: 0.10)
    static let soft = RGBValue(red: 0.45, green: 0.45, blue: 0.44)
    static let line = RGBValue(red: 0.86, green: 0.86, blue: 0.85)

    /// Everything the picture may cover.
    public static let pictureWidth = width - 2 * margin
    public static let pictureHeight = 1296

    public static func draw(picture: PrintRaster?, code: QRCode, text: RecipeCardText,
                            typesetter: (any TextRasterizer)?) -> PrintRaster {
        var photo: PrintRaster?
        if let picture {
            let box = PrintRect(x: 0, y: 0, width: Double(pictureWidth), height: Double(pictureHeight))
                .fitting(Double(picture.width), Double(picture.height))
            photo = picture.scaled(to: max(1, Int(box.width.rounded())), max(1, Int(box.height.rounded())))
        }
        let top = margin + (photo.map { $0.height + 56 } ?? 0)
        let textWidth = pictureWidth - codeWidth - 56
        let masks = lines(text, width: textWidth, typesetter)
        let rows = (text.rows.count + 1) / 2
        let titles = masks.reduce(0) { $0 + $1.advance }
        let height = top + max(codeWidth + 44, titles + (rows == 0 ? 0 : 28 + rows * 46)) + margin
        var card = PrintRaster(width: width, height: height, color: paper)
        if let photo { card.draw(photo, x: (width - photo.width) / 2, y: margin) }

        var y = top
        for line in masks {
            if let mask = line.mask { card.draw(mask, x: margin, baseline: y + line.baseline, ink: line.ink) }
            y += line.advance
        }
        if rows > 0 {
            card.fill(PrintRect(x: Double(margin), y: Double(y + 8), width: Double(textWidth), height: 2), line)
            y += 28
            let column = (textWidth - 48) / 2
            for (index, row) in text.rows.enumerated() {
                let x = margin + index % 2 * (column + 48), baseline = y + index / 2 * 46 + 33
                let value = typesetter?.mask(row.value, size: 26, emphasized: true, fitting: column * 3 / 5)
                let room = column - (value?.width ?? 0) - 16
                if let title = typesetter?.mask(row.title, size: 26, emphasized: false, fitting: room) {
                    card.draw(title, x: x, baseline: baseline, ink: soft)
                }
                if let value { card.draw(value, x: x + column - value.width, baseline: baseline, ink: ink) }
            }
        }
        draw(code, on: &card, x: width - margin - codeWidth, y: top, hint: text.hint, typesetter)
        return card
    }

    private struct Line {
        let mask: TextMask?
        let baseline: Int
        let advance: Int
        let ink: RGBValue
    }

    private static func lines(_ text: RecipeCardText, width: Int, _ typesetter: (any TextRasterizer)?) -> [Line] {
        func line(_ value: String, _ size: Double, _ emphasized: Bool, _ height: Int, _ ink: RGBValue) -> Line? {
            guard !value.isEmpty else { return nil }
            return Line(mask: typesetter?.mask(value, size: size, emphasized: emphasized, fitting: width),
                        baseline: Int(size * 0.92), advance: height, ink: ink)
        }
        return [line(text.name, 58, true, 80, ink), line(text.film, 32, false, 52, soft), line(text.note, 30, false, 52, ink)]
            .compactMap { $0 }
    }

    /// Whole pixels per module keep the edges sharp.
    private static func draw(_ code: QRCode, on card: inout PrintRaster, x: Int, y: Int, hint: String,
                             _ typesetter: (any TextRasterizer)?) {
        let modules = code.size + 2 * QRCode.quietZone
        let step = max(3, codeWidth / modules)
        // The paper around it is the quiet zone.
        let left = x + codeWidth - step * code.size
        let black = RGBValue(red: 0.04, green: 0.04, blue: 0.04)
        let side = step * code.size
        for row in 0..<code.size {
            var start = 0
            while start < code.size {
                var end = start
                while end < code.size, code[end, row] { end += 1 }
                if end > start {
                    card.fill(PrintRect(x: Double(left + start * step), y: Double(y + row * step),
                                        width: Double((end - start) * step), height: Double(step)), black)
                }
                start = end + 1
            }
        }
        if let mask = typesetter?.mask(hint, size: 22, emphasized: false, fitting: codeWidth) {
            card.draw(mask, x: left + (side - mask.width) / 2, baseline: y + side + 40, ink: soft)
        }
    }
}
