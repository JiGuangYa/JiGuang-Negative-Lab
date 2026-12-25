import Foundation
import JNLCore

package extension LibraryStore {
    /// Black-and-white film, by its stock or else by its base without a mask.
    /// Nil while nothing tells.
    func isBlackAndWhiteFilm(_ asset: FilmAsset, statistics: DensityStatistics?) -> Bool? {
        if let stock = selectedRoll(of: asset)?.filmStock, let family = filmFamily(named: stock) {
            return family == .blackAndWhiteNegative
        }
        guard let statistics, statistics.hasOwnFilmBorder else { return nil }
        let base = statistics.filmBaseLinear
        let low = min(base.red, base.green, base.blue)
        return low > 0 && max(base.red, base.green, base.blue) / low < 1.25
    }

    private func selectedRoll(of asset: FilmAsset) -> FilmRoll? {
        rolls.first { $0.assets.contains { $0.id == asset.id } }
    }

    /// The filter to begin with under a real enlarger. It never moves the
    /// slider: the picture here has been stretched to its own black and white.
    var paperAdvice: StudioMessage? {
        guard let asset = selectedAsset, asset.isConverted, asset.isSlide != true, asset.adjustments.activeMonochrome != nil,
              let statistics = filmAnalysis?.densityStatistics,
              isBlackAndWhiteFilm(asset, statistics: statistics) == true,
              let thin = statistics.apertureHighlightLinear?.green, thin > 0, statistics.maximumDensityLinear.green > 0
        else { return nil }
        let range = log10(thin / statistics.maximumDensityLinear.green)
        // Less than this is an empty frame.
        guard range >= 0.2, let grade = PaperGrade.suited(toDensityRange: range) else { return nil }
        return StudioMessage(
            "mono.paperAdvice",
            L10n.catalogueTitle("windows.mono.paperAdvice",
                fallback: "按底片推荐：在暗房放大时可以先用 %@ 号滤镜。翻拍测得的密度范围是 %@，接近 ISO R %@。这里的设置不会跟着改。"),
            PaperGrade.label(grade), String(format: "%.2f", range), String(Int(PaperGrade.range(of: grade)))
        )
    }
}
