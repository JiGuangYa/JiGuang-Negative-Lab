import Foundation
import JNLCore
import Testing

struct FlatMasterTests {
    @Test func oldRecipesStayFinishedAndMasterLocksOnlyOutputSettings() throws {
        let finished = ExportRecipe(colorSpace: .adobeRGB1998, filenameSuffix: "-proof", maxLongEdge: 1600,
                                    grayscale: true, filenameTemplate: "{seq}", frame: ExportFrame(), sharpening: ExportSharpening())
        let data = try JSONEncoder().encode(finished)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["picture"] == nil)
        #expect(try JSONDecoder().decode(ExportRecipe.self, from: data) == finished)
        json["picture"] = "flatMaster"
        let draft = try JSONDecoder().decode(ExportRecipe.self, from: JSONSerialization.data(withJSONObject: json))
        let master = draft.normalized
        #expect(master.format == .tiff && master.bitDepth == .sixteen)
        #expect(master.filenameSuffix == "-flat")
        #expect(master.frame == nil && master.sharpening == nil && master.grayscale == nil)
        #expect(master.maxLongEdge == 1600 && master.filenameTemplate == "{seq}")
        #expect(master.outputProfile != finished.outputProfile)
        #expect(master == master.normalized)
    }
}
