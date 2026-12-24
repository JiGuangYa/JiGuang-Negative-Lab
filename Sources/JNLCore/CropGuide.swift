import Foundation

/// Lines over the crop that help to compose.
public enum CropGuide: String, Codable, CaseIterable, Sendable {
    case thirds, golden, diagonal, triangle, grid, center, none

    /// The one after this, and round again.
    public var next: CropGuide {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + 1) % all.count]
    }

    /// Normalized to a crop that is `aspect` times as wide as high, with the
    /// origin at the top left.
    public func lines(aspect: Double) -> [CropGuideLine] {
        switch self {
        case .thirds: return Self.cross(at: [1.0 / 3, 2.0 / 3])
        case .golden:
            let short = 1 - 2 / (1 + 5.0.squareRoot())
            return Self.cross(at: [short, 1 - short])
        case .center: return Self.cross(at: [0.5])
        case .grid: return Self.grid(parts: 6)
        case .none: return []
        case .diagonal:
            // Half a right angle from every corner.
            guard aspect.isFinite, aspect > 0 else { return [] }
            let across = min(1, 1 / aspect), down = min(1, aspect)
            return [
                CropGuideLine(x1: 0, y1: 0, x2: across, y2: down), CropGuideLine(x1: 1, y1: 0, x2: 1 - across, y2: down),
                CropGuideLine(x1: 0, y1: 1, x2: across, y2: 1 - down), CropGuideLine(x1: 1, y1: 1, x2: 1 - across, y2: 1 - down),
            ]
        case .triangle:
            // The long diagonal and the plumb lines on it from the other corners.
            guard aspect.isFinite, aspect > 0 else { return [] }
            let foot = 1 / (1 + aspect * aspect)
            return [
                CropGuideLine(x1: 0, y1: 1, x2: 1, y2: 0),
                CropGuideLine(x1: 0, y1: 0, x2: foot, y2: 1 - foot), CropGuideLine(x1: 1, y1: 1, x2: 1 - foot, y2: foot),
            ]
        }
    }

    /// A fine net to find the horizon while the photo is turned.
    public static let turning = grid(parts: 9)

    private static func grid(parts: Int) -> [CropGuideLine] { cross(at: (1..<parts).map { Double($0) / Double(parts) }) }

    private static func cross(at places: [Double]) -> [CropGuideLine] {
        places.flatMap { [CropGuideLine(x1: $0, y1: 0, x2: $0, y2: 1), CropGuideLine(x1: 0, y1: $0, x2: 1, y2: $0)] }
    }
}

/// From one point of the crop to another, measured from its top left.
public struct CropGuideLine: Codable, Hashable, Sendable {
    public let x1: Double
    public let y1: Double
    public let x2: Double
    public let y2: Double
}
