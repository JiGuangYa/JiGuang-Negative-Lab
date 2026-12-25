import Foundation
import JNLCore

/// A named state of one photo's development. It is saved with the photo in
/// the library, so unlike the undo history it survives a restart.
package struct DevelopmentSnapshot: Identifiable, Codable, Hashable, Sendable {
    package static let maximumCount = 40
    package static let nameLimit = 60

    package let id: UUID
    package var name: String
    package let createdAt: Date
    package var updatedAt: Date?
    package var adjustments: FilmAdjustments
    package var isConverted: Bool
    package var isSlide: Bool?
    package var isBlackAndWhite: Bool?
    /// Only the user's aperture. Measurements always follow the current file.
    package var manualAperture: NormalizedRect?
    /// The turn of the scan it was drawn on.
    package var manualApertureLevel: ScanLevel?

    package init(id: UUID = UUID(), name: String, createdAt: Date = .now, of asset: FilmAsset) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        adjustments = Self.settled(asset.adjustments)
        isConverted = asset.isConverted
        isSlide = asset.isSlide
        isBlackAndWhite = asset.isBlackAndWhite
        manualAperture = asset.filmAnalysis?.manualAperture
        manualApertureLevel = asset.filmAnalysis?.manualApertureLevel
    }

    package mutating func update(from asset: FilmAsset) {
        adjustments = Self.settled(asset.adjustments)
        isConverted = asset.isConverted
        isSlide = asset.isSlide
        isBlackAndWhite = asset.isBlackAndWhite
        manualAperture = asset.filmAnalysis?.manualAperture
        manualApertureLevel = asset.filmAnalysis?.manualApertureLevel
        updatedAt = .now
    }

    package func matches(_ asset: FilmAsset) -> Bool {
        adjustments == Self.settled(asset.adjustments) && isConverted == asset.isConverted
            && isSlide == asset.isSlide && isBlackAndWhite == asset.isBlackAndWhite
            && manualAperture == asset.filmAnalysis?.manualAperture
            && manualApertureLevel == asset.filmAnalysis?.manualApertureLevel
    }

    package var filmKind: FilmKind { isSlide == true ? .slide : isBlackAndWhite == true ? .blackAndWhite : .negative }

    /// Control characters and surrounding blanks never reach the library.
    package static func cleanName(_ raw: String) -> String {
        let visible = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        return String(visible.trimmingCharacters(in: .whitespacesAndNewlines).prefix(nameLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Dust proposals still waiting for review are not part of a finished state.
    private static func settled(_ adjustments: FilmAdjustments) -> FilmAdjustments {
        guard let spots = adjustments.healSpots, spots.contains(where: \.needsReview) else { return adjustments }
        var result = adjustments
        let accepted = spots.filter { !$0.needsReview }
        result.healSpots = accepted.isEmpty ? nil : accepted
        return result
    }
}
