import JNLStudio
import JNLCore
import SwiftUI

struct HealSpotOutline: Equatable {
    let color: Color
    let isDashed: Bool

    init(_ spot: HealSpot) {
        self.init(HealSpotStyle(spot))
    }

    init(_ style: HealSpotStyle) {
        isDashed = style.isDashed
        color = switch style.color {
        case .orange: .orange
        case .white: .white
        case .cyan: .cyan
        }
    }
}
