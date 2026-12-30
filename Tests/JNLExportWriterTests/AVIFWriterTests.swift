import CoreGraphics
import Foundation
import ImageIO
import JNLCore
import JNLStudio
import Testing
@testable import JNLApp

@Suite(.serialized)
struct AVIFWriterTests {
    @Test func writesEightAndTenBitProfilesAndHonoursMetadataPrivacy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let input = root.appendingPathComponent("scan.jpg")
        let context = try #require(CGContext(data: nil, width: 9, height: 7, bitsPerComponent: 8,
                                             bytesPerRow: 36, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 9, height: 7))
        let writer = try #require(CGImageDestinationCreateWithURL(input as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(writer))
        let asset = FilmAsset(url: input)
        let metadata = try JSONDecoder().decode(ExportMetadata.self, from: Data(
            #"{"title":"AVIF","rating":4,"colorLabel":1}"#.utf8))
        for (depth, privateData) in [(nil, false), (10, true)] {
            var recipe = ExportRecipe(format: .avif, jpegQuality: 0.82, avifBitDepth: depth)
            recipe.embedsMetadata = privateData ? false : true
            let file = root.appendingPathComponent("r-\(depth ?? 8).avif")
            #expect(try await ImagePipeline().export(asset: asset, to: file, recipe: recipe, metadata: metadata))
            let bytes = try Data(contentsOf: file)
            #expect(bytes.starts(with: Data([0x00, 0x00, 0x00])))
            #expect(CGImageSourceCreateWithURL(file as CFURL, nil) != nil)
            if privateData {
                #expect(bytes.range(of: Data("xmpmeta".utf8)) == nil)
            } else {
                #expect(bytes.range(of: Data("xmpmeta".utf8)) != nil)
            }
        }
    }
}
