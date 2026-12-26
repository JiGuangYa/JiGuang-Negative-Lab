import Foundation
import Testing
@testable import JNLCore

@Suite("Frames in similar light")
struct LightGroupsTests {
    private static let base = 1e6 / 5500

    /// Frames as the comparison of a roll reports them. Scenes differ a
    /// little in colour, also in the same light.
    private func frames(_ kelvin: [Double?], tint: [Int: Double] = [:]) -> [RollConsistencyFrame] {
        kelvin.enumerated().map { index, kelvin in
            var frame = RollConsistencyFrame(id: UUID(), number: index + 1, issues: [])
            guard let kelvin else { return frame }
            frame.exposure = Double(index % 5) - 2
            frame.warmth = 1e6 / kelvin - Self.base + sin(Double(index) * 2.1) * 14
            frame.tint = (tint[index] ?? 0) + cos(Double(index) * 1.7) * 3
            frame.cast = RGBValue(red: 0.6, green: 0.6, blue: 0.6)
            return frame
        }
    }

    @Test("Two and three lights are told apart")
    func lights() {
        let two = LightGroups(frames(Array(repeating: 5500, count: 8) + Array(repeating: 3000, count: 7)))
        #expect(two.groups.map(\.spans) == [["1–8"], ["9–15"]] && two.ungrouped == 0)
        let three = LightGroups(frames(Array(repeating: 5500, count: 6) + Array(repeating: 9500, count: 5) + Array(repeating: 3000, count: 4)))
        #expect(three.groups.map(\.spans) == [["1–6"], ["7–11"], ["12–15"]])
        #expect(three.groups.map(\.tendencies) == [[], [.cool], [.warm]])
    }

    @Test("One light is one group, however the exposure changes")
    func oneLight() {
        let result = LightGroups(frames(Array(repeating: 5200, count: 36)))
        #expect(result.groups.count == 1 && result.groups.first?.ids.count == 36 && result.ungrouped == 0)
    }

    @Test("A frame full of red stays outside, and so does one without colour")
    func outsiders() {
        var kelvin = [Double?](repeating: 5500, count: 12)
        kelvin[4] = 2300
        kelvin[9] = nil
        let result = LightGroups(frames(kelvin))
        #expect(result.groups.map(\.spans) == [["1–4", "6–9", "11–12"]] && result.ungrouped == 2 && result.measured == 11)
    }

    @Test("Light that changes back and forth is found in any order")
    func mixed() {
        let result = LightGroups(frames((0..<16).map { [2, 3, 7, 8, 12].contains($0) ? 3000 : 5500 }))
        #expect(result.groups.map(\.spans) == [["1–2", "5–7", "10–12", "14–16"], ["3–4", "8–9", "13"]])
        let shuffled = LightGroups(frames((0..<16).map { [2, 3, 7, 8, 12].contains($0) ? 3000 : 5500 }).reversed())
        #expect(Set(shuffled.groups.map(\.spans)) == Set(result.groups.map(\.spans)))
    }

    @Test("Green lamps are a light of their own")
    func green() {
        let result = LightGroups(frames(Array(repeating: 5500, count: 12), tint: [8: 30, 9: 30, 10: 30, 11: 30]))
        #expect(result.groups.map(\.spans) == [["1–8"], ["9–12"]] && result.groups.last?.tendencies == [.green])
    }

    @Test("No two frames of a group differ by more than its width")
    func width() throws {
        // The light slowly turns from noon to evening.
        let all = frames((0..<40).map { 6500 - Double($0) * 90 })
        let result = LightGroups(all)
        #expect(result.groups.count > 2)
        for group in result.groups {
            let warmths = all.filter { group.ids.contains($0.id) }.compactMap(\.warmth)
            let widest = try #require(warmths.max()) - #require(warmths.min())
            #expect(widest <= LightGroups.warmthWidth / LightGroups.neighbourDistance)
        }
    }

    @Test("Too few frames are not grouped")
    func tooFew() {
        let result = LightGroups(frames([5500, 5500, 3000, 3000, 5500, nil, nil]))
        #expect(result.groups.isEmpty && result.measured == 5 && result.ungrouped == 7)
        #expect(LightGroups([]).groups.isEmpty)
    }
}
