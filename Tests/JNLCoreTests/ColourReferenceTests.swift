@testable import JNLCore
import Testing

extension ColourAccuracyTests {
    @Test("ColorChecker Classic patches agree with the independent D65 table in chart order")
    func chartReference() throws {
        #expect(ColorChecker.rows == 4 && ColorChecker.columns == 6)
        #expect(ColorChecker.grayPatchIndices == Array(18..<24))
        try #require(ColourReferences.linear.count == 24 && ColorChecker.referenceLinear.count == 24)
        for (i, target) in ColourReferences.linear.enumerated() {
            let actual = ColorChecker.referenceLinear[i]
            #expect(abs(actual.red - target.red) <= 1e-12, "patch \(i + 1) R")
            #expect(abs(actual.green - target.green) <= 1e-12, "patch \(i + 1) G")
            #expect(abs(actual.blue - target.blue) <= 1e-12, "patch \(i + 1) B")
        }
    }

    @Test("IEC sRGB transfer including the linear segment and knee")
    func decodeSRGB() {
        let samples: [(Double, Double)] = [
            (0, 0), (0.01, 0.000773993808050), (0.04045, 0.003130804953560),
            (0.04046, 0.003131594552689), (0.18, 0.027211780951381), (0.5, 0.214041140482233), (1, 1)
        ]
        for (input, expected) in samples {
            #expect(abs(ColorScience.decodeSRGB(input) - expected) < 1e-12, "sRGB \(input)")
        }
    }

    @Test("Linear sRGB to D65 CIELAB including the dark linear segment")
    func labD65() {
        // Offline XYZ conversion, white (0.95047, 1, 1.08883). No D50 adaptation.
        let samples: [(RGBValue, Double, Double, Double)] = [
            (.init(red: 0, green: 0, blue: 0), 0, 0, 0),
            (.init(red: 1, green: 1, blue: 1), 100, 0, 0),
            (.init(red: 1, green: 0, blue: 0), 53.240794, 80.092460, 67.203197),
            (.init(red: 0, green: 1, blue: 0), 87.734722, -86.182716, 83.179321),
            (.init(red: 0, green: 0, blue: 1), 32.297011, 79.187520, -107.860162),
            (.init(red: 0.001, green: 0.004, blue: 0.008), 3.297647, -0.752112, -5.898136)
        ]
        for (rgb, l, a, b) in samples {
            let lab = ColorScience.lab(fromLinearSRGB: rgb)
            #expect(abs(lab.l - l) <= 2e-5, "\(rgb) L*")
            #expect(abs(lab.a - a) <= 2e-5, "\(rgb) a*")
            #expect(abs(lab.b - b) <= 2e-5, "\(rgb) b*")
        }
    }

    @Test("CIEDE2000 supplementary reference pairs")
    func ciede2000() {
        // Sharma, Wu & Dalal (2005), including both sides of the hue discontinuities.
        // https://hajim.rochester.edu/ece/sites/gsharma/ciede2000/dataNprograms/ciede2000testdata.txt
        typealias Lab = ColorScience.Lab
        let samples: [(Int, Lab, Lab, Double)] = [
            (1, Lab(l: 50, a: 2.6772, b: -79.7751), Lab(l: 50, a: 0, b: -82.7485), 2.0425),
            (2, Lab(l: 50, a: 3.1571, b: -77.2803), Lab(l: 50, a: 0, b: -82.7485), 2.8615),
            (4, Lab(l: 50, a: -1.3802, b: -84.2814), Lab(l: 50, a: 0, b: -82.7485), 1.0000),
            (7, Lab(l: 50, a: 0, b: 0), Lab(l: 50, a: -1, b: 2), 2.3669),
            (9, Lab(l: 50, a: 2.49, b: -0.001), Lab(l: 50, a: -2.49, b: 0.0009), 7.1792),
            (11, Lab(l: 50, a: 2.49, b: -0.001), Lab(l: 50, a: -2.49, b: 0.0011), 7.2195),
            (13, Lab(l: 50, a: -0.001, b: 2.49), Lab(l: 50, a: 0.0009, b: -2.49), 4.8045),
            (15, Lab(l: 50, a: -0.001, b: 2.49), Lab(l: 50, a: 0.0011, b: -2.49), 4.7461),
            (17, Lab(l: 50, a: 2.5, b: 0), Lab(l: 73, a: 25, b: -18), 27.1492),
            (18, Lab(l: 50, a: 2.5, b: 0), Lab(l: 61, a: -5, b: 29), 22.8977),
            (21, Lab(l: 50, a: 2.5, b: 0), Lab(l: 50, a: 3.1736, b: 0.5854), 1.0000),
            (25, Lab(l: 60.2574, a: -34.0099, b: 36.2677), Lab(l: 60.4626, a: -34.1751, b: 39.4387), 1.2644)
        ]
        for (number, first, second, expected) in samples {
            #expect(abs(ColorScience.deltaE2000(first, second) - expected) <= 5e-5, "pair \(number)")
            #expect(abs(ColorScience.deltaE2000(second, first) - expected) <= 5e-5, "reverse pair \(number)")
        }
    }
}
