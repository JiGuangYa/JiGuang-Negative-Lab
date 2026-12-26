import Foundation

// A darkroom test strip: the same photo nine times, each a step further, with
// the present setting in the middle.

public enum TestStripPage: String, Codable, CaseIterable, Sendable {
    /// Cooler to warmer across, greener to more magenta down.
    case color
    /// Darker to lighter across, softer to harder down.
    case tone
}

public enum TestStripStep: String, Codable, CaseIterable, Sendable {
    case small, medium, large
}

public struct TestStripValues: Codable, Hashable, Sendable {
    public var exposure: Double
    public var contrast: Double
    public var temperature: Double
    public var tint: Double

    public init(exposure: Double, contrast: Double, temperature: Double, tint: Double) {
        self.exposure = exposure
        self.contrast = contrast
        self.temperature = temperature
        self.tint = tint
    }

    public init(_ adjustments: FilmAdjustments) {
        self.init(exposure: adjustments.exposure, contrast: adjustments.contrast,
                  temperature: adjustments.temperature, tint: adjustments.tint)
    }

    public func apply(to adjustments: inout FilmAdjustments) {
        adjustments.exposure = exposure
        adjustments.contrast = contrast
        adjustments.temperature = temperature
        adjustments.tint = tint
    }

    /// The nine settings row by row. Beyond the end of a slider there is
    /// nothing to choose; such a cell repeats the one before it.
    public func cells(_ page: TestStripPage, _ step: TestStripStep) -> [TestStripCell] {
        var seen: Set<TestStripValues> = [self]
        var cells = [TestStripCell](repeating: .init(values: self, isAvailable: true), count: 9)
        // Those next to the middle come first.
        for index in [1, 3, 5, 7, 0, 2, 6, 8] {
            let across = Double(index % 3 - 1), down = Double(index / 3 - 1)
            var next = self
            switch page {
            case .color:
                next.temperature = Self.moved(temperature, WhiteBalanceScale.flipped(across * step.temperature), within: 2_000)
                next.tint = Self.moved(tint, WhiteBalanceScale.flipped(down * step.tint), within: 100)
            case .tone:
                next.exposure = Self.moved(exposure, across * step.exposure, within: 2)
                next.contrast = Self.moved(contrast, down * step.contrast, within: 0.5)
            }
            cells[index] = TestStripCell(values: next, isAvailable: seen.insert(next).inserted)
        }
        return cells
    }

    // Steps must add up to where they started from.
    private static func moved(_ value: Double, _ by: Double, within limit: Double) -> Double {
        guard by != 0 else { return value }
        return min(limit, max(-limit, ((value + by) * 1e6).rounded() / 1e6))
    }
}

public struct TestStripCell: Codable, Equatable, Sendable {
    public let values: TestStripValues
    public let isAvailable: Bool
}

public extension TestStripStep {
    var exposure: Double { self == .small ? 0.1 : self == .medium ? 0.25 : 0.5 }
    var contrast: Double { self == .small ? 0.04 : self == .medium ? 0.08 : 0.16 }
    var temperature: Double { self == .small ? 100 : self == .medium ? 250 : 500 }
    var tint: Double { self == .small ? 4 : self == .medium ? 8 : 16 }
}
