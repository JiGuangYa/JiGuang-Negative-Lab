import Foundation
import JNLCore
import Testing

@Suite struct FrameSequenceTests {
    typealias Size = FilmEdgePixelSize
    private let half = Size(width: 1000, height: 1500)
    private let landscape = Size(width: 3000, height: 2000)

    @Test func aRowOrColumnUsesTheWholeOfEachPicture() throws {
        for n in [2, 3, 6] {
            let frames = Array(repeating: half, count: n)
            let row = try #require(FrameSequenceLayout(frames, settings: .init(gap: 0)))
            #expect(row.width == 1000 * n && row.height == 1500)
            #expect(row.cells.map(\.x) == (0..<n).map { 1000 * $0 })
            let column = try #require(FrameSequenceLayout(frames, settings: .init(vertical: true, gap: 10)))
            #expect(column.height == 1500 * n + 100 * (n - 1) && column.width == 1000)
            #expect(column.cells.map(\.y) == (0..<n).map { 1600 * $0 })
        }
        let mixed = [half, landscape, Size(width: 800, height: 800)]
        let row = try #require(FrameSequenceLayout(mixed, settings: .init(gap: 5)))
        #expect(row.cells.map(\.width) == [533, 1200, 800])
        #expect(row.width == 2613 && row.height == 800)
        let down = try #require(FrameSequenceLayout(mixed, settings: .init(vertical: true, gap: 5)))
        #expect(down.cells.map(\.height) == [1200, 533, 800])
        #expect(down.width == 800 && down.height == 2613)
        for edge in [256, 701, 1600] {
            let small = try #require(FrameSequenceLayout(mixed, settings: .init(gap: 5), limit: edge))
            #expect(small.width == edge)
            for (cell, full) in zip(small.cells, row.cells) {
                #expect(abs(Double(cell.x) - Double(full.x * edge) / Double(row.width)) <= 1)
                #expect(abs(Double(cell.width) - Double(full.width * edge) / Double(row.width)) <= 1)
            }
            #expect(small.cells.last!.x + small.cells.last!.width == edge)
        }
    }

    @Test func invalidCountsSourceExtentsAndLargeAllocationsAreRejected() {
        for n in [0, 1, 7] {
            #expect(FrameSequenceLayout(Array(repeating: half, count: n), settings: .init()) == nil)
        }
        for bad in [0, -1, Int.max] {
            #expect(FrameSequenceLayout([half, Size(width: bad, height: 100)], settings: .init()) == nil)
        }
        let large = Array(repeating: Size(width: 8000, height: 6000), count: 6)
        #expect(FrameSequenceLayout(large, settings: .init()) == nil)
        #expect(FrameSequenceLayout(large, settings: .init(), limit: 6000)?.width == 6000)
        #expect(FrameSequenceLayout([half, half], settings: .init(gap: -1)) == nil)
        #expect(FrameSequenceLayout([half, half], settings: .init(gap: Int.max)) == nil)
        #expect(!FrameSequenceSettings(format: .avif).valid)
        #expect(FrameSequenceLayout([half, half], settings: .init(format: .avif)) == nil)
    }

    @Test func tinyCellsAverageFineDetailAtBothDepths() throws {
        let sizes = Array(repeating: Size(width: 128, height: 64), count: 4)
        let layout = try #require(FrameSequenceLayout(sizes, settings: .init(gap: 0, longEdge: 256)))
        for depth in ExportBitDepth.allCases {
            var canvas = try SequencePixels(layout, depth: depth, background: .init(red: 0, green: 0, blue: 0))
            let stride = depth.rawValue / 2
            let bytes = Data((0..<(128 * 64 * stride)).map { ($0 / stride).isMultiple(of: 2) ? UInt8(0) : UInt8(255) })
            let tile = try SequencePixels(width: 128, height: 64, depth: depth, data: bytes)
            try canvas.draw(tile, in: layout.cells[2])
            let start = 128 * stride
            #expect(canvas.data[start + (stride == 4 ? 0 : 1)] == 128)
            #expect(canvas.data[start - 1] == 255)
        }
    }

    @Test func gapIsOnlyBetweenFramesAndNeverReplacesAPixel() throws {
        let sizes = [Size(width: 2, height: 10), Size(width: 10, height: 10)]
        for depth in ExportBitDepth.allCases {
            for gap in [0, 10] {
                let layout = try #require(FrameSequenceLayout(sizes, settings: .init(gap: gap)))
                let red = RGBValue(red: 1, green: 0, blue: 0)
                var canvas = try SequencePixels(layout, depth: depth, background: red)
                for (index, cell) in layout.cells.enumerated() {
                    let bytes = Data(repeating: UInt8(index + 1), count: cell.width * cell.height * depth.rawValue / 2)
                    let tile = try SequencePixels(width: cell.width, height: cell.height, depth: depth, data: bytes)
                    try canvas.draw(tile, in: cell)
                }
                for y in 0..<10 {
                    let row = (layout.width * y) * depth.rawValue / 2
                    #expect(canvas.data[row] == 1)
                    #expect(canvas.data[row + depth.rawValue] == (gap == 0 ? 2 : 255))
                    #expect(canvas.data[row + (layout.width - 1) * depth.rawValue / 2] == 2)
                }
            }
        }
    }
}
