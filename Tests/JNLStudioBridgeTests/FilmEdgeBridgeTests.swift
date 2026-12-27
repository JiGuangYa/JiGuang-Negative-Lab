import Foundation
import Testing
import JNLCore
@testable import JNLStudioBridge

@Test func rollEdgeMountBridgeCarriesShapeColoursAndOneMask() throws {
    let mask = FilmEdgeMaskImage(width: 3, height: 2, pixels: Data([0, 64, 255, 255, 64, 0]))
    let state = FilmEdgeMountState(
        canvas: .init(width: 30, height: 20),
        pictureFrame: .init(x: 0.2, y: 0.15, width: 0.6, height: 0.7),
        borderColor: .init(red: 0.01, green: 0.02, blue: 0.03),
        paperColor: .init(red: 0.9, green: 0.8, blue: 0.7),
        maskID: "source:30x20",
        mask: mask
    )
    let decoded = try JSONDecoder().decode(FilmEdgeMountState.self, from: JSONEncoder().encode(state))
    #expect(decoded.canvas == state.canvas)
    #expect(decoded.pictureFrame == state.pictureFrame)
    #expect(decoded.maskID == state.maskID)
    #expect(decoded.mask.pixels == mask.pixels)
    #expect(decoded.borderColor == state.borderColor)
    #expect(decoded.paperColor == state.paperColor)
}
