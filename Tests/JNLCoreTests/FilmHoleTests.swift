import Foundation
import Testing
import JNLCore

@Suite("Film-hole matte")
struct FilmHoleTests {
    @Test("A saturated hole may have unequal channel ceilings")
    func saturatedHole() {
        let clear = RGBValue(red: 1.4, green: 0.47, blue: 0.32)
        let hole = RGBValue(red: 1.4, green: 1.0, blue: 0.9)
        #expect(FilmHole.isIlluminated(hole, above: clear))
    }

    @Test("Dim holes and a half-transparent rim stay brighter than clear film")
    func dimHoleAndRim() {
        let clear = RGBValue(red: 0.52, green: 0.40, blue: 0.34)
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.78, green: 0.68, blue: 0.62), above: clear))
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.66, green: 0.70, blue: 0.62), above: clear))
    }

    @Test("A holder shadow and an edge print stay matte")
    func darkHolderAndEdgePrint() {
        let clear = RGBValue(red: 1.4, green: 0.47, blue: 0.32)
        let shadow = RGBValue(red: 0.06, green: 0.05, blue: 0.04)
        let edgePrint = RGBValue(red: 1.4, green: 0.52, blue: 0.30)
        #expect(!FilmHole.isIlluminated(shadow, above: clear))
        #expect(!FilmHole.isIlluminated(edgePrint, above: clear))
    }

    @Test("Pink and thin bases need the same relative headroom")
    func colouredBases() {
        let pink = RGBValue(red: 0.92, green: 0.55, blue: 0.67)
        let thin = RGBValue(red: 0.40, green: 0.22, blue: 0.18)
        #expect(!FilmHole.isIlluminated(pink, above: pink))
        #expect(FilmHole.isIlluminated(RGBValue(red: 1.10, green: 0.84, blue: 0.91), above: pink))
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.80, green: 0.65, blue: 0.60), above: thin))
    }

    @Test("A neutral black-and-white clear base is not a hole")
    func neutralBase() {
        let clear = RGBValue(red: 0.44, green: 0.44, blue: 0.44)
        #expect(!FilmHole.isIlluminated(clear, above: clear))
        #expect(FilmHole.isIlluminated(RGBValue(red: 1, green: 1, blue: 1), above: clear))
        #expect(FilmHole.isIlluminated(
            RGBValue(red: 1, green: 1, blue: 1),
            above: RGBValue(red: 0.60, green: 0.58, blue: 0.57)
        ))
    }

    @Test("Unequal sensor ceilings remain holes when red clips with the base")
    func unequalCeilings() {
        let clear = RGBValue(red: 1.4, green: 0.47, blue: 0.32)
        for hole in [
            RGBValue(red: 2.0, green: 0.98, blue: 1.30),
            RGBValue(red: 2.2, green: 1.0, blue: 1.4),
            RGBValue(red: 1.75, green: 1.0, blue: 0.78)
        ] {
            #expect(FilmHole.isIlluminated(hole, above: clear))
        }
        #expect(FilmHole.isIlluminated(
            RGBValue(red: 0.93, green: 0.93, blue: 0.91),
            above: RGBValue(red: 0.85, green: 0.55, blue: 0.35)
        ))
        #expect(FilmHole.isIlluminated(
            RGBValue(red: 1.75, green: 1.00, blue: 0.78), above: clear
        ))
        // Encoded luma 0.85 is dim stray light, even though it is above the
        // orange base in the unclipped channels.
        let dim = pow((0.85 + 0.055) / 1.055, 2.4)
        #expect(!FilmHole.isIlluminated(RGBValue(red: dim, green: dim, blue: dim), above: clear))
    }
}
