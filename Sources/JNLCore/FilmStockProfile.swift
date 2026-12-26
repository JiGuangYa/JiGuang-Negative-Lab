import Foundation

public enum FilmStockFamily: String, CaseIterable, Codable, Hashable, Sendable {
    case colorNegative
    case blackAndWhiteNegative
}

public struct FilmStockProfile: Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var family: FilmStockFamily
    public var summary: String
    public var recommendedAdjustments: FilmAdjustments
    /// Only names the film: nothing was measured on it, so the starting point
    /// is the one for any colour negative.
    public var isNameOnly = false

    public init(
        id: String,
        name: String,
        family: FilmStockFamily,
        summary: String,
        recommendedAdjustments: FilmAdjustments
    ) {
        self.id = id
        self.name = name
        self.family = family
        self.summary = summary
        self.recommendedAdjustments = recommendedAdjustments
    }
}

public enum FilmStockProfileCatalog {
    public static let builtIn: [FilmStockProfile] = [
        profile("kodak-gold-200", "Kodak Gold 200", "暖金日常色与柔和高光", 220, 5, 0.06, -0.18, .init(
            shadows: .init(hueDegrees: 215, amount: 0.05),
            midtones: .init(hueDegrees: 35, amount: 0.08),
            highlights: .init(hueDegrees: 48, amount: 0.05)
        )),
        profile("kodak-portra-160", "Kodak Portra 160", "低饱和、细腻肤色与宽容高光", 120, 7, -0.02, -0.28, .init(
            shadows: .init(hueDegrees: 205, amount: 0.04),
            midtones: .init(hueDegrees: 24, amount: 0.07),
            highlights: .init(hueDegrees: 42, amount: 0.04)
        )),
        profile("kodak-portra-400", "Kodak Portra 400", "自然肤色、柔和反差与暖中间调", 180, 8, 0.01, -0.24, .init(
            shadows: .init(hueDegrees: 210, amount: 0.05),
            midtones: .init(hueDegrees: 26, amount: 0.08),
            highlights: .init(hueDegrees: 42, amount: 0.04)
        )),
        profile("kodak-colorplus-200", "Kodak ColorPlus 200", "轻复古暖调与稍深黑位", 260, 5, 0.09, -0.14, .init(
            shadows: .init(hueDegrees: 205, amount: 0.04),
            midtones: .init(hueDegrees: 32, amount: 0.07),
            highlights: .init(hueDegrees: 50, amount: 0.06)
        )),
        profile("kodak-ultramax-400", "Kodak UltraMax 400", "更鲜明的日光色彩与清晰层次", 120, 3, 0.13, -0.16, .init(
            shadows: .init(hueDegrees: 220, amount: 0.06),
            midtones: .init(hueDegrees: 28, amount: 0.05),
            highlights: .init(hueDegrees: 45, amount: 0.04)
        )),
        profile("fujicolor-c200", "Fujicolor C200", "清爽绿蓝倾向与轻盈中间调", -80, -2, 0.04, -0.17, .init(
            shadows: .init(hueDegrees: 198, amount: 0.07),
            midtones: .init(hueDegrees: 155, amount: 0.04),
            highlights: .init(hueDegrees: 52, amount: 0.03)
        )),
        profile("fujifilm-superia-400", "Fujifilm Superia 400", "青绿阴影、鲜活色彩与较强反差", -100, -3, 0.12, -0.15, .init(
            shadows: .init(hueDegrees: 190, amount: 0.09),
            midtones: .init(hueDegrees: 145, amount: 0.04),
            highlights: .init(hueDegrees: 50, amount: 0.03)
        )),
        profile("cinestill-800t", "CineStill 800T", "钨丝灯色彩、冷阴影与暖高光", -420, 6, 0.10, -0.22, .init(
            shadows: .init(hueDegrees: 220, amount: 0.12),
            midtones: .init(hueDegrees: 205, amount: 0.04),
            highlights: .init(hueDegrees: 25, amount: 0.12)
        )),
        cinema("kodak-vision3-50d", "Kodak Vision3 50D 5203", "日光型电影负片，用 ECN-2 冲洗"),
        cinema("kodak-vision3-250d", "Kodak Vision3 250D 5207", "日光型电影负片，用 ECN-2 冲洗"),
        cinema("kodak-vision3-200t", "Kodak Vision3 200T 5213", "灯光型电影负片，用 ECN-2 冲洗"),
        cinema("kodak-vision3-500t", "Kodak Vision3 500T 5219", "灯光型电影负片，用 ECN-2 冲洗"),
        monochrome("ilford-hp5-plus", "Ilford HP5 Plus", "柔和颗粒感取向与开放阴影", 0.07, -0.20),
        monochrome("kodak-tri-x-400", "Kodak Tri-X 400", "经典深黑与强劲中间调反差", 0.18, -0.12),
        generic,
        monochrome("generic-bw-negative", "通用黑白负片", "中性黑白起点，保留完整层次", 0.08, -0.18)
    ]

    private static let generic = profile("generic-color-negative", "通用彩色负片", "中性起点，适合未知彩色胶片", 0, 0, 0.04, -0.18, .neutral)

    private static func cinema(_ id: String, _ name: String, _ kind: String) -> FilmStockProfile {
        var profile = FilmStockProfile(
            id: id, name: name, family: .colorNegative, summary: kind,
            recommendedAdjustments: generic.recommendedAdjustments
        )
        profile.isNameOnly = true
        return profile
    }

    public static func profile(named name: String) -> FilmStockProfile? {
        builtIn.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    public static func profile(id: String) -> FilmStockProfile? {
        builtIn.first { $0.id == id }
    }

    /// `warmth` and `magenta` read like the sliders, see WhiteBalanceScale.
    private static func profile(
        _ id: String,
        _ name: String,
        _ summary: String,
        _ warmth: Double,
        _ magenta: Double,
        _ contrast: Double,
        _ highlights: Double,
        _ grading: ThreeWayColorGrading
    ) -> FilmStockProfile {
        FilmStockProfile(
            id: id,
            name: name,
            family: .colorNegative,
            summary: summary,
            recommendedAdjustments: FilmAdjustments(
                exposure: 0.20,
                contrast: contrast,
                highlights: highlights,
                shadows: 0.14,
                whites: 0.06,
                blacks: -0.06,
                temperature: WhiteBalanceScale.flipped(warmth),
                tint: WhiteBalanceScale.flipped(magenta),
                saturation: 0,
                gamma: 0.90,
                colorGrading: grading
            )
        )
    }

    private static func monochrome(
        _ id: String,
        _ name: String,
        _ summary: String,
        _ contrast: Double,
        _ highlights: Double
    ) -> FilmStockProfile {
        FilmStockProfile(
            id: id,
            name: name,
            family: .blackAndWhiteNegative,
            summary: summary,
            recommendedAdjustments: FilmAdjustments(
                exposure: 0.18,
                contrast: contrast,
                highlights: highlights,
                shadows: 0.12,
                whites: 0.05,
                blacks: -0.10,
                temperature: 0,
                tint: 0,
                saturation: -1,
                gamma: 0.90,
                monochrome: MonochromeSettings()
            )
        )
    }
}
