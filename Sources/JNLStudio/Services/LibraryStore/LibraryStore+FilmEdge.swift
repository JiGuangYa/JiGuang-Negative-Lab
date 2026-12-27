import Foundation
import JNLCore

package extension FilmAsset {
    /// The film edge of the roll around this photo, if it is to have one and
    /// the roll has one that fits. `picture` is the finished picture in pixels.
    func filmEdgeMount(_ source: FilmEdgeSourceSnapshot?, picture: FilmEdgePixelSize) -> FilmEdgeMount? {
        guard isConverted, adjustments.resolvedFilmEdgeChoice == .roll, let source else { return nil }
        return FilmEdgeMount(source, picture: picture, orientation: .init(
            quarterTurns: adjustments.rotationQuarterTurns ?? 0, horizontallyMirrored: adjustments.isHorizontallyFlipped == true))
    }
}
