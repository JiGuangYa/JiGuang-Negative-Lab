import Foundation
import JNLCore
import Testing

@Suite("JNLCore contact sheets")
struct ContactSheetTests {
    private static let recipes: [ContactSheetRecipe] = ContactSheetLayout.allCases.flatMap { layout in
        ContactSheetSize.allCases.flatMap { size in
            [true, false].flatMap { film in
                [[], [.number], ContactSheetAnnotation.allCases].map {
                    ContactSheetRecipe(layout: layout, size: size, showsFilm: film, annotations: $0)
                }
            }
        }
    }

    @Test("Frames stay on the paper and never overlap", arguments: recipes)
    func geometry(_ recipe: ContactSheetRecipe) {
        let geometry = ContactSheetGeometry(recipe)
        #expect(geometry.scale > 0.7 && geometry.scale <= 1)
        let cells = (0..<recipe.layout.capacity).map(geometry.cell)
        for (index, cell) in cells.enumerated() {
            #expect(cell.x >= 9.99 && cell.x + cell.width <= recipe.size.width - 9.99)
            #expect(cell.y >= 24.99 && cell.y + cell.height <= recipe.size.height - 9.99)
            for edge in [true, false] {
                let picture = geometry.picture(index, includesFilmEdge: edge)
                #expect(picture.x >= cell.x - 0.001 && picture.x + picture.width <= cell.x + cell.width + 0.001)
                #expect(picture.y >= cell.y - 0.001 && picture.y + picture.height <= cell.y + cell.height + 0.001)
            }
            if index + 1 < cells.count, (index + 1) % recipe.layout.columns != 0 {
                #expect(abs(cells[index + 1].x - cell.x - cell.width) < 0.001)
            }
            if index + recipe.layout.columns < cells.count {
                #expect(cells[index + recipe.layout.columns].y >= cell.y + cell.height + 0.99)
            }
        }
    }

    @Test("Seven strips of five and 120 film are printed in their real size on A4")
    func realSize() {
        #expect(ContactSheetGeometry(ContactSheetRecipe(layout: .fiveBySeven)).scale == 1)
        #expect(ContactSheetGeometry(ContactSheetRecipe(layout: .medium)).scale == 1)
        let picture = ContactSheetGeometry(ContactSheetRecipe()).picture(0)
        #expect(abs(picture.width - 36) < 0.001 && abs(picture.height - 24) < 0.001)
    }

    @Test("Long rolls continue on another page")
    func pages() {
        let recipe = ContactSheetRecipe(layout: .fiveBySeven)
        #expect(recipe.pageCount(for: 0) == 1 && recipe.pageCount(for: 35) == 1 && recipe.pageCount(for: 36) == 2)
        #expect(recipe.frames(onPage: 0, of: 38) == 0..<35 && recipe.frames(onPage: 1, of: 38) == 35..<38)
        #expect(recipe.frames(onPage: 4, of: 38).isEmpty)
    }

    @Test("Unknown settings fall back to the ones the panel offers")
    func normalization() {
        let recipe = ContactSheetRecipe(pixelsPerInch: 7, annotations: [.filename, .number, .number]).normalized
        #expect(recipe.pixelsPerInch == 300 && recipe.annotations == [.number, .filename])
    }

    @Test("Pictures, film, perforations and labels are drawn where the geometry says")
    func composition() throws {
        let red = PrintRaster(width: 90, height: 60, color: RGBValue(red: 1, green: 0, blue: 0))
        let recipe = ContactSheetRecipe(paper: .white, annotations: [.number])
        let geometry = ContactSheetGeometry(recipe), unit = 4.0
        let page = ContactSheet.page(
            recipe, frames: [ContactSheetFrame(picture: red, texts: [.number: "1"]), ContactSheetFrame(picture: nil)],
            header: ContactSheetHeader(title: "Roll", details: "", page: ""), pixelsPerMillimetre: unit, text: BoxText())
        #expect(page.width == 840 && page.height == 1188)
        func color(_ x: Double, _ y: Double) -> RGBValue { page.color(Int(x * unit), Int(y * unit)) }
        let first = geometry.picture(0), second = geometry.picture(1), cell = geometry.cell(0)
        #expect(color(first.x + 1, first.y + 1) == RGBValue(red: 1, green: 0, blue: 0))
        #expect(color(first.x + 35, first.y + 23) == RGBValue(red: 1, green: 0, blue: 0))
        // A frame whose original is missing leaves a pale place on the film.
        let missing = color(second.x + 2, second.y + 2), film = color(cell.x + 0.4, cell.y + 17)
        #expect(missing.red > film.red && missing.red < 0.4 && film.red < 0.2)
        // Perforations let the paper through, the rest of the page is blank.
        #expect(color(cell.x + 38.0 / 16, cell.y + 3.4) == ContactSheetPaper.white.color)
        #expect(color(geometry.cell(2).x + 5, cell.y + 10) == ContactSheetPaper.white.color)
        // The roll's name at the top left, set in the paper's ink.
        #expect(color(11, 12) == RGBValue(red: 28.0 / 255, green: 28.0 / 255, blue: 28.0 / 255))
        // The number is printed on the edge below the picture.
        #expect(color(first.x + 0.4, cell.y + 34).red > 0.8)
    }

    @Test("Scaling keeps flat areas exact and averages while reducing")
    func scaling() throws {
        let flat = PrintRaster(width: 640, height: 480, color: RGBValue(red: 0.2, green: 0.5, blue: 0.8))
        for (width, height) in [(320, 240), (33, 77), (1000, 700)] {
            let small = flat.scaled(to: width, height)
            #expect(small.width == width && small.height == height)
            let first: [UInt8] = Array(flat.rgba[0..<4])
            let pixels: [[UInt8]] = stride(from: 0, to: small.rgba.count, by: 4).map { Array(small.rgba[$0..<$0 + 4]) }
            #expect(pixels.allSatisfy { $0 == first })
        }
        let stripes = try #require(PrintRaster(width: 200, height: 2, rgba: (0..<400).flatMap { i -> [UInt8] in
            let v: UInt8 = i % 2 == 0 ? 0 : 255
            return [v, v, v, 255]
        }))
        let grey = stripes.scaled(to: 20, 1)
        #expect(stride(from: 8, to: 72, by: 4).allSatisfy { abs(Int(grey.rgba[$0]) - 128) < 12 })
    }

    @Test("Rounded and partly covered pixels blend, and nothing is drawn outside")
    func drawing() {
        var page = PrintRaster(width: 20, height: 20, color: RGBValue(red: 0, green: 0, blue: 0))
        let white = RGBValue(red: 1, green: 1, blue: 1)
        page.fill(PrintRect(x: 2.5, y: 2, width: 10, height: 10), white, radius: 3)
        #expect(page.color(7, 7) == white && page.color(2, 2).red < 0.3 && abs(page.color(2, 7).red - 0.5) < 0.02)
        page.fill(PrintRect(x: -50, y: -50, width: 10, height: 10), white)
        page.draw(PrintRaster(width: 4, height: 4, color: white), x: 18, y: -2)
        #expect(page.color(19, 1) == white && page.color(19, 2).red == 0)
        page.draw(PrintRaster(width: 4, height: 4, color: white), x: 40, y: 40)
        #expect(PrintRaster(width: Int.max, height: 1, rgba: []) == nil)
    }
}

@Suite("JNLCore printed files")
struct PrintFileTests {
    /// The headers of a JPEG with extra segments, without a real picture.
    private let encoded = Data([0xff, 0xd8, 0xff, 0xe0, 0, 4, 9, 9, 0xff, 0xe2, 0, 5, 1, 2, 3, 0xff, 0xdb, 0, 3, 7,
                                0xff, 0xc0, 0, 11, 8, 0, 40, 0, 30, 1, 1, 0x11, 0, 0xff, 0xda, 0, 2, 0xab, 0xff, 0xd9])

    @Test("The JPEG gets its printed size, a profile and a comment")
    func jpeg() throws {
        let file = try PrintFile.jpeg(encoded, pixelsPerInch: 300, comment: Data("hello".utf8))
        let bytes = [UInt8](file)
        #expect(Array(bytes[0..<20]) == [0xff, 0xd8, 0xff, 0xe0, 0, 16] + Array("JFIF\0".utf8) + [1, 2, 1, 1, 44, 1, 44, 0, 0])
        #expect(file.range(of: Data("ICC_PROFILE\0".utf8)) != nil && file.range(of: Data("hello".utf8)) != nil)
        // The platform's own header is gone, the picture is untouched.
        #expect(file.range(of: Data([0xff, 0xe0, 0, 4])) == nil)
        #expect(Array(bytes.suffix(20)) == Array(encoded.suffix(20)))
        #expect(throws: PrintFileError.invalidJPEG) { try PrintFile.jpeg(Data([1, 2, 3, 4, 5]), pixelsPerInch: 300) }
        #expect(throws: PrintFileError.invalidJPEG) { try PrintFile.jpeg(encoded.prefix(12), pixelsPerInch: 300) }
    }

    @Test("Every PDF object is where the table says it is")
    func pdf() throws {
        let page = try PrintFile.jpeg(encoded, pixelsPerInch: 300)
        let file = try PrintFile.pdf([page, page], pixelsPerInch: 300, title: "镰仓 (1)")
        let text = String(decoding: file, as: UTF8.self)
        #expect(text.hasPrefix("%PDF-1.4") && text.hasSuffix("%%EOF\n"))
        #expect(text.contains("/Count 2 /Kids [5 0 R 8 0 R]") && text.contains("/MediaBox [0 0 7.20 9.60]"))
        #expect(text.contains("/Title <FEFF95704ED300200028003100290>".replacingOccurrences(of: "0290>", with: "029>")))
        let tail = try #require(text.components(separatedBy: "startxref\n").last?.components(separatedBy: "\n").first)
        let start = try #require(Int(tail))
        let table = String(decoding: file[start...], as: UTF8.self).components(separatedBy: "\n")
        #expect(table[0] == "xref" && table[1] == "0 11")
        for number in 1...10 {
            let offset = try #require(Int(table[number + 2].prefix(10)))
            #expect(file[offset...].starts(with: Data("\(number) 0 obj".utf8)))
        }
    }

    @Test("The TIFF directory describes the pixels that follow the header")
    func tiff() throws {
        let page = PrintRaster(width: 3, height: 5, color: RGBValue(red: 1, green: 0, blue: 1))
        let file = [UInt8](try PrintFile.tiff(page, pixelsPerInch: 600))
        func number(_ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(file[at + $1]) << (8 * $1) } }
        #expect(Array(file[0..<4]) == [73, 73, 42, 0] && Array(file[8..<14]) == [255, 0, 255, 255, 0, 255])
        let directory = number(4, 4)
        #expect(directory % 2 == 0 && number(directory, 2) == 14)
        var tags = [Int: Int]()
        for entry in 0..<14 {
            let at = directory + 2 + entry * 12
            tags[number(at, 2)] = number(at + 8, 4)
        }
        #expect(tags[256] == 3 && tags[257] == 5 && tags[273] == 8 && tags[279] == 45)
        let resolution = try #require(tags[282])
        #expect(number(resolution, 4) == 600 && number(resolution + 4, 4) == 1)
        let profile = try #require(tags[34675])
        #expect(Array(file[profile + 36..<profile + 40]) == Array("acsp".utf8))
    }
}
