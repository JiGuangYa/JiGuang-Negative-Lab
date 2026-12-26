import Foundation

/// Contrast grades of variable-contrast paper, as the filters under an
/// enlarger number them. Grade 00 is stored as -1. The figures are the ISO R
/// values ILFORD publishes for MULTIGRADE IV RC; the half grades lie between
/// their neighbours. This scales contrast only and does not imitate a paper.
public enum PaperGrade {
    /// Grade 2 is the paper every other tone control was judged on.
    public static let normal = 2.0
    /// Softest first. There is no filter between 00 and 0.
    public static let all: [Double] = [-1, 0, 0.5, 1, 1.5, 2, 2.5, 3, 3.5, 4, 4.5, 5]
    static let isoR: [Double] = [180, 160, 145, 130, 120, 110, 100, 90, 75, 60, 50, 40]
    /// Two grades meet around the middle grey, over this part of the scale.
    static let blend = 0.25...0.75

    /// Position in `all` of the filter nearest to a stored number.
    public static func index(of grade: Double) -> Int {
        guard grade.isFinite else { return all.firstIndex(of: normal)! }
        return all.indices.min { abs(all[$0] - grade) < abs(all[$1] - grade) }!
    }

    public static func nearest(to grade: Double) -> Double { all[index(of: grade)] }

    /// As printed on the filter: 00, 0, ½, 1, 1½ …
    public static func label(_ grade: Double) -> String {
        let grade = nearest(to: grade)
        guard grade >= 0 else { return "00" }
        let whole = Int(grade)
        guard grade != Double(whole) else { return String(whole) }
        return (whole == 0 ? "" : String(whole)) + "½"
    }

    /// The exposure range the paper takes, in hundredths of a density.
    public static func range(of grade: Double) -> Double { isoR[index(of: grade)] }

    /// Contrast in the middle grey, compared with grade 2.
    public static func slope(_ grade: Double) -> Double { range(of: normal) / range(of: grade) }

    /// The filter whose range is nearest to the density range of a negative.
    public static func suited(toDensityRange density: Double) -> Double? {
        guard density.isFinite, density > 0 else { return nil }
        return all[isoR.indices.min { abs(isoR[$0] - density * 100) < abs(isoR[$1] - density * 100) }!]
    }

    /// Print values for display values from 0 to 1. Black, white and middle
    /// grey stay: `logit(y) = s · logit(x)`, where s passes from the grade of
    /// the dark tones to that of the light ones.
    static func values(shadows: Double, highlights: Double, at inputs: [Double]) -> [Double] {
        let dark = slope(shadows), light = slope(highlights)
        return inputs.map { x in
            guard x > 0 else { return 0 }
            guard x < 1 else { return 1 }
            let t = min(1, max(0, (x - blend.lowerBound) / (blend.upperBound - blend.lowerBound)))
            let s = dark + (light - dark) * t * t * (3 - 2 * t)
            let up = pow(x, s), down = pow(1 - x, s)
            return up / (up + down)
        }
    }
}

public extension MonochromeSettings {
    var isSplitGrade: Bool { highlightGrade != nil }
    /// The grade of the whole print, or of its dark tones when it is split.
    var shadowPaperGrade: Double { PaperGrade.nearest(to: paperGrade ?? PaperGrade.normal) }
    var highlightPaperGrade: Double { highlightGrade.map(PaperGrade.nearest) ?? shadowPaperGrade }
    /// False on grade 2, where the print is exactly the one without a grade.
    var changesContrast: Bool { shadowPaperGrade != PaperGrade.normal || highlightPaperGrade != PaperGrade.normal }

    /// Grade 2 is stored as nothing, so untouched photos keep their file.
    mutating func setPaperGrade(_ grade: Double) {
        let grade = PaperGrade.nearest(to: grade)
        paperGrade = grade == PaperGrade.normal ? nil : grade
    }
}
