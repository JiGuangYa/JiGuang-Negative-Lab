import Foundation
import Testing
@testable import JNLCore

@Suite("JNLCore film edge mount")
struct FilmEdgeMountTests {
    /// A scan of 3000 × 2000 pixels with the opening in its middle and two
    /// rows of eight holes; `tilt` turns the film on the stand, in degrees.
    private func source(tilt: Double = 0) -> FilmEdgeSourceSnapshot {
        let size = FilmEdgePixelSize(width: 3000, height: 2000)
        func point(_ x: Double, _ y: Double) -> NormalizedPoint {
            let a = tilt * .pi / 180, dx = x - 1500, dy = y - 1000
            return NormalizedPoint(x: (1500 + dx * cos(a) - dy * sin(a)) / 3000, y: (1000 + dx * sin(a) + dy * cos(a)) / 2000)
        }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [NormalizedPoint] {
            [point(x, y), point(x + w, y), point(x + w, y + h), point(x, y + h)]
        }
        let holes = (0..<8).flatMap { i in [150.0, 1813].map { FilmEdgeHole(contour: box(450 + 270 * Double(i), $0, 110, 110), pixelSize: size) } }
        return FilmEdgeSourceSnapshot(assetID: UUID(), fingerprint: "f", corners: box(400, 300, 2210, 1473.33), sourceSize: size,
                                      matte: FilmEdgeMatte(size: size, holes: holes))
    }

    @Test("The picture keeps its pixels and the canvas grows by the film around it")
    func upright() throws {
        let picture = FilmEdgePixelSize(width: 6000, height: 4000), mount = try #require(FilmEdgeMount(source(), picture: picture))
        let scale = 6000 / 2210.0
        #expect(abs(Double(mount.canvas.width) - 3000 * scale) <= 2 && abs(Double(mount.canvas.height) - 2000 * 4000 / 1473.33) <= 2)
        #expect(abs(Double(mount.pictureX) - 400 * scale) <= 1)
        // 2000 − 300 − 1473.33 of the scan lie above the opening.
        #expect(abs(Double(mount.pictureY) - 226.67 * 4000 / 1473.33) <= 2)
        #expect(mount.holes.count == 16 && mount.holes.allSatisfy(\.isValid))
    }

    @Test("Holes lie where the scan has them and never on the picture", arguments: [0, 1, 2, 3])
    func holes(turns: Int) throws {
        for mirrored in [false, true] {
            let picture = turns % 2 == 0 ? FilmEdgePixelSize(width: 600, height: 400) : FilmEdgePixelSize(width: 400, height: 600)
            let mount = try #require(FilmEdgeMount(source(), picture: picture, orientation: .init(quarterTurns: turns, horizontallyMirrored: mirrored)))
            #expect((mount.canvas.width > mount.canvas.height) == (turns % 2 == 0))
            let paper = mount.paper(), width = mount.canvas.width
            #expect(paper.count == width * mount.canvas.height)
            let share = Double(paper.reduce(0) { $0 + Int($1) }) / 255 / Double(paper.count), scan = 16 * 110.0 * 110 / (3000 * 2000)
            #expect(abs(share / scan - 1) < 0.04)
            var onPicture = false
            for y in mount.pictureY..<mount.pictureY + picture.height { for x in mount.pictureX..<mount.pictureX + picture.width where paper[y * width + x] > 0 { onPicture = true } }
            #expect(!onPicture)
        }
    }

    @Test("A crooked source is put straight")
    func tilted() throws {
        let picture = FilmEdgePixelSize(width: 1500, height: 1000)
        let straight = try #require(FilmEdgeMount(source(), picture: picture)), tilted = try #require(FilmEdgeMount(source(tilt: 1.2), picture: picture))
        #expect(abs(straight.canvas.width - tilted.canvas.width) <= 8 && abs(straight.canvas.height - tilted.canvas.height) <= 8)
        let holes = tilted.holes.map(\.contour)
        #expect(holes.allSatisfy { abs($0[0].y - $0[1].y) * Double(tilted.canvas.height) < 1 })
    }

    @Test("A portrait picture on a landscape scan turns the edge; another shape lies whole on film")
    func shapes() throws {
        let portrait = try #require(FilmEdgeMount(source(), picture: .init(width: 400, height: 600)))
        #expect(portrait.canvas.height > portrait.canvas.width)
        let square = try #require(FilmEdgeMount(source(), picture: .init(width: 500, height: 500)))
        #expect(square.pictureFrame.width < 0.55 && abs(square.pictureFrame.x + square.pictureFrame.width / 2 - 0.502) < 0.01)
        let wide = try #require(FilmEdgeMount(source(), picture: .init(width: 1000, height: 400)))
        #expect(wide.picture == .init(width: 1000, height: 400) && wide.canvas.height > 900)
    }

    @Test("A size limit counts for the canvas and moves nothing")
    func smaller() throws {
        let whole = try #require(FilmEdgeMount(source(), picture: .init(width: 6000, height: 4000)))
        for limit in [240, 1999, 3000, 6001] {
            let scale = Double(limit) / Double(max(whole.canvas.width, whole.canvas.height))
            let picture = FilmEdgePixelSize(width: Int((6000 * scale).rounded()), height: Int((4000 * scale).rounded()))
            let small = whole.scaled(by: scale, picture: picture)
            #expect(small.canvas.width == limit && small.picture == picture)
            #expect(small.pictureX + picture.width <= small.canvas.width && small.pictureY + picture.height <= small.canvas.height)
            #expect(abs(small.pictureFrame.x - whole.pictureFrame.x) * Double(limit) <= 1.01 && small.holes.map(\.contour) == whole.holes.map(\.contour))
        }
    }

    @Test("Only a developed negative that asks for it is mounted")
    func wanted() {
        let picture = FilmEdgePixelSize(width: 600, height: 400)
        var edits = FilmAdjustments.neutral
        #expect(FilmEdgeMount(source(), for: edits, isNegative: true, picture: picture) == nil)
        edits.setFilmEdgeChoice(.roll)
        #expect(FilmEdgeMount(source(), for: edits, isNegative: true, picture: picture) != nil)
        #expect(FilmEdgeMount(source(), for: edits, isNegative: false, picture: picture) == nil)
        #expect(FilmEdgeMount(nil, for: edits, isNegative: true, picture: picture) == nil)
    }

    @Test("Without holes or a believable opening there is no mount")
    func refused() {
        var plain = source()
        plain.matte = nil
        #expect(FilmEdgeMount(plain, picture: .init(width: 600, height: 400)) == nil)
        var outside = source()
        outside.corners = [.init(x: -0.2, y: 0.1), .init(x: 0.9, y: 0.1), .init(x: 0.9, y: 0.9), .init(x: -0.2, y: 0.9)]
        #expect(FilmEdgeMount(outside, picture: .init(width: 600, height: 400)) == nil)
    }
}
