import Foundation

// A darkroom test strip: the same photo nine times, each a step further, with
// the present setting in the middle.

package enum TestStripPage: String, Codable, CaseIterable, Sendable {
    /// Cooler to warmer across, greener to more magenta down.
    case color
    /// Darker to lighter across, softer to harder down.
    case tone
}

package enum TestStripStep: String, Codable, CaseIterable, Sendable {
    case small, medium, large
}

package struct TestStripValues: Codable, Hashable, Sendable {
    package var exposure: Double
    package var contrast: Double
    package var temperature: Double
    package var tint: Double

    package init(exposure: Double, contrast: Double, temperature: Double, tint: Double) {
        self.exposure = exposure
        self.contrast = contrast
        self.temperature = temperature
        self.tint = tint
    }

    package init(_ adjustments: FilmAdjustments) {
        self.init(exposure: adjustments.exposure, contrast: adjustments.contrast,
                  temperature: adjustments.temperature, tint: adjustments.tint)
    }

    package func apply(to adjustments: inout FilmAdjustments) {
        adjustments.exposure = exposure
        adjustments.contrast = contrast
        adjustments.temperature = temperature
        adjustments.tint = tint
    }

    /// The nine settings row by row. Beyond the end of a slider there is
    /// nothing to choose; such a cell repeats the one before it.
    package func cells(_ page: TestStripPage, _ step: TestStripStep) -> [TestStripCell] {
        var seen: Set<TestStripValues> = [self]
        var cells = [TestStripCell](repeating: .init(values: self, isAvailable: true), count: 9)
        // Those next to the middle come first.
        for index in [1, 3, 5, 7, 0, 2, 6, 8] {
            let across = Double(index % 3 - 1), down = Double(index / 3 - 1)
            var next = self
            switch page {
            case .color:
                next.temperature = Self.moved(temperature, across * step.temperature, within: 2_000)
                next.tint = Self.moved(tint, down * step.tint, within: 100)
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

package struct TestStripCell: Codable, Equatable, Sendable {
    package let values: TestStripValues
    package let isAvailable: Bool
}

package extension TestStripStep {
    var exposure: Double { self == .small ? 0.1 : self == .medium ? 0.25 : 0.5 }
    var contrast: Double { self == .small ? 0.04 : self == .medium ? 0.08 : 0.16 }
    var temperature: Double { self == .small ? 100 : self == .medium ? 250 : 500 }
    var tint: Double { self == .small ? 4 : self == .medium ? 8 : 16 }
}
