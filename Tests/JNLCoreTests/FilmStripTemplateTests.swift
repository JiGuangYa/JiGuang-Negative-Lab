import Foundation
import JNLCore
import Testing

struct FilmStripTemplateTests {
    private let catalog = FilmStripTemplateCatalog.builtIn

    private func suggest(
        _ width: Int, _ height: Int, axis: FilmStripAxis = .horizontal,
        frames: [FilmStripFrame] = [], candidates: [FilmStripTemplate]? = nil
    ) -> FilmStripTemplate? {
        let segmentation = FilmStripSegmentation(axis: axis, frames: frames, confidence: frames.isEmpty ? 0 : 1)
        return FilmStripTemplateCatalog.recommendedTemplate(
            for: segmentation, pixelSize: (width, height), from: candidates ?? catalog
        )
    }

    @Test(arguments: [(900, 6), (600, 4), (300, 3), (375, 3)])
    func scanAspectAndDetectedFrames(width: Int, count: Int) {
        #expect(suggest(width, 100)?.frames.count == count)
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: count)
        #expect(suggest(width, 100, frames: frames)?.frames.count == count)
        #expect(suggest(width, 100, frames: [frames[0], frames[0]])?.frames.count == count)
    }

    @Test func verticalAndCustomCoverage() {
        let frames = FilmStripLayout.equalFrames(axis: .vertical, count: 5, crossInset: 0.15)
        let custom = FilmStripTemplate(name: "Vertical", axis: .vertical, frames: frames)
        #expect(suggest(100, 580, axis: .vertical, frames: frames) == nil)
        #expect(suggest(100, 580, axis: .vertical, candidates: catalog + [custom]) == custom)
        #expect(suggest(100, 580, axis: .vertical, frames: frames, candidates: catalog + [custom]) == custom)
        #expect(suggest(580, 100, axis: .vertical, candidates: [custom]) == nil)
    }

    @Test func prioritizeCountThenOverlapAndPreferRigOnCloseTies() {
        let six = catalog[0]
        let rig = FilmStripTemplate(name: "Rig", axis: six.axis, frames: six.frames)
        let shifted = FilmStripTemplate(name: "Offset", axis: .horizontal,
            frames: FilmStripLayout.equalFrames(axis: .horizontal, count: 6, leadingInset: 0.1))
        let candidates = catalog + [shifted, rig]
        #expect(suggest(900, 100, candidates: candidates) == rig)
        #expect(suggest(900, 100, frames: six.frames, candidates: candidates.reversed()) == rig)
        #expect(suggest(900, 100, frames: shifted.frames, candidates: candidates) == shifted)
        #expect(suggest(900, 100, frames: six.frames, candidates: catalog + [shifted]) == six)
        #expect(suggest(680, 100, frames: six.frames) == six)
        #expect(suggest(900, 100, frames: six.frames, candidates: [catalog[1]]) == nil)
    }

    @Test func compareMappedRAWFramesInVisualOrder() {
        let frames = FilmStripLayout.equalFrames(axis: .horizontal, count: 4, leadingInset: 0.1)
        let rig = FilmStripTemplate(name: "Rig", axis: .horizontal, frames: frames, rawCoordinates: .sensor)
        let other = FilmStripTemplate(name: "Other", axis: .horizontal, frames: frames)
        let detected = FilmStripSegmentation(axis: .horizontal, frames: rig.frames(for: .sensorRotated180), confidence: 1)
        let result = FilmStripTemplateCatalog.recommendedTemplate(
            for: detected, pixelSize: (600, 100), from: [other, rig], rawCoordinates: .sensorRotated180
        )
        #expect(result == rig)
    }

    @Test func rejectUnreliableMatches() {
        let invalid = FilmStripTemplate(name: "Empty", axis: .horizontal, frames: [])
        #expect(suggest(900, 100, candidates: [invalid]) == nil)
        #expect(suggest(900, 100, candidates: []) == nil)
        #expect(suggest(100, 100) == nil)
        #expect(suggest(0, 100) == nil)
        #expect(suggest(3000, 100, frames: catalog[0].frames) == nil)
        #expect(suggest(3000, 100) == nil)
    }

    @Test func validateWholePortableDocument() throws {
        func decode(_ templates: [FilmStripTemplate], schema: Int = 1) throws -> [FilmStripTemplate] {
            let doc = FilmStripTemplateDocument(schemaVersion: schema, templates: templates)
            let data = try JSONEncoder().encode(doc)
            let result = try FilmStripTemplateDocument.decodePortable(from: data)
            return result.templates
        }
        typealias Invalid = FilmStripTemplateDocument.ValidationError
        var template = catalog[0]
        template.name = "  Rig \n"
        let decoded = try #require(decode([template]).first)
        #expect(!decoded.isBuiltIn && decoded.name == "Rig")
        #expect(decoded.frames == template.frames)
        #expect(throws: Invalid.unsupportedSchema(2)) { try decode([template], schema: 2) }
        #expect(throws: Invalid.emptyDocument) { try decode([]) }
        template.name = "\n\t "
        #expect(throws: Invalid.emptyName) { try decode([decoded, template]) }
        template.name = "Bad crop"
        template.frames[0].crop.x = -0.01
        #expect(throws: Invalid.invalidLayout) { try decode([template]) }
        template.frames[0] = template.frames[1]
        #expect(throws: Invalid.invalidLayout) { try decode([decoded, template]) }
    }
}
