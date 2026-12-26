import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// Interim host codecs compress opaque RGBA8 or Gray8 without interpreting colour.
/// Profile and XMP markers are common to both platforms.
package struct CompositeEncoder: ScanEncoder {
    let jpeg: @Sendable (Int, Int, Data, Double) throws -> Data
    package init(jpeg: @escaping @Sendable (Int, Int, Data, Double) throws -> Data) { self.jpeg = jpeg }

    package func jpeg(_ raster: PrintRaster, quality: Double) throws -> Data {
        try jpeg(raster.width, raster.height, Data(raster.rgba), quality)
    }

    package func encode(to file: URL, recipe: ExportRecipe, metadata: ExportMetadata?,
                        rows: (_ consume: (Int, RenderedPixels) throws -> Void) throws -> Void) throws -> Bool {
        let tags = recipe.embedded(metadata)
        if recipe.format == .tiff {
            return try PortableTIFF().encode(to: file, recipe: recipe, metadata: tags, rows: rows)
        }
        var rgba = Data()
        var width = 0, height = 0
        try rows { y, tile in
            guard tile.bitDepth == .eight, y == height else { throw RenderError.invalidSettings }
            width = tile.width
            height += tile.height
            if recipe.grayscale == true {
                for i in stride(from: 0, to: tile.data.count, by: 4) { rgba.append(tile.data[i]) }
            } else {
                rgba.append(tile.data)
            }
        }
        var data = try jpeg(width, height, rgba, recipe.jpegQuality)
        let resolution = recipe.pixelsPerInch(width: width, height: height)
        if resolution != nil { data = Data([0xff, 0xd8]) + (try PrintFile.jpegBody(data)) }
        guard data.starts(with: [0xff, 0xd8]) else { throw RenderError.invalidFile }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: data.prefix(2))
        if let resolution { try handle.write(contentsOf: PrintFile.jfif(pixelsPerInch: resolution)) }
        func segment(_ marker: UInt8, _ payload: Data) throws {
            let count = payload.count + 2
            guard count <= 65535 else { throw ImagePipelineError.metadataWriteFailed }
            try handle.write(contentsOf: Data([255, marker, UInt8(count >> 8), UInt8(count & 255)]))
            try handle.write(contentsOf: payload)
        }
        try segment(0xe2, Data("ICC_PROFILE\0\u{1}\u{1}".utf8) + recipe.outputProfile)
        if let tags {
            if let dates = tags.dateDirectory(at: 26) {
                let header = Data([73, 73, 42, 0, 8, 0, 0, 0, 1, 0, 105, 135, 4, 0, 1, 0, 0, 0, 26, 0, 0, 0, 0, 0, 0, 0])
                try segment(0xe1, Data("Exif\0\0".utf8) + header + dates)
            }
            try segment(0xe1, Data(("http://ns.adobe.com/xap/1.0/\0" + PortableTIFF.xmpPacket(for: tags)).utf8))
        }
        try handle.write(contentsOf: data.dropFirst(2))
        try handle.synchronize()
        return true
    }
}
