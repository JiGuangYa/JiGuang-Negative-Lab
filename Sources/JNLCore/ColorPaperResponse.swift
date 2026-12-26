import Foundation

/// A small set of colour-print response curves applied immediately after a
/// density inversion. The neutral curve is deliberately the historic density
/// curve so a missing value in an older library remains pixel-identical.
public enum ColorPaperResponse: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case neutral
    case soft
    case contrasty

    public var id: String { rawValue }

    /// Multiplier for the density-to-paper grade. Values are intentionally
    /// modest and preserve exact black and white endpoints.
    public var gradeMultiplier: Double {
        switch self {
        case .neutral: 1
        case .soft: 0.78
        case .contrasty: 1.22
        }
    }

    /// Compact value passed to the shared Core Image kernel.
    public var gpuValue: Double {
        switch self {
        case .neutral: 0
        case .soft: 1
        case .contrasty: 2
        }
    }

    public func applying(to normalizedDensity: Double, baseGrade: Double) -> Double {
        guard self != .neutral else {
            return DensityDevelopmentProfile.paperCurve(normalizedDensity, grade: baseGrade)
        }
        return DensityDevelopmentProfile.paperCurve(
            normalizedDensity,
            grade: baseGrade * gradeMultiplier
        )
    }
}
