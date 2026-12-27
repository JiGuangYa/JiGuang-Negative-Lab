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
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.78, green: 0.64, blue: 0.58), above: clear))
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.52, green: 0.55, blue: 0.45), above: clear))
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
        #expect(FilmHole.isIlluminated(RGBValue(red: 0.55, green: 0.34, blue: 0.31), above: thin))
    }

    @Test("A neutral black-and-white clear base is not a hole")
    func neutralBase() {
        let clear = RGBValue(red: 0.44, green: 0.44, blue: 0.44)
        #expect(!FilmHole.isIlluminated(clear, above: clear))
    }
}
