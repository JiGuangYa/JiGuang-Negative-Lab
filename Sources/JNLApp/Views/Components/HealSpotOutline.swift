import JNLStudio
import JNLCore
import SwiftUI

struct HealSpotOutline: Equatable {
    let color: Color
    let isDashed: Bool

    init(_ spot: HealSpot) {
        isDashed = !spot.isEnabled
        if spot.needsReview {
            color = .orange
        } else if !spot.isEnabled {
            // Reviewed spots should look disabled regardless of how they were found.
            color = .white
        } else {
            color = switch spot.origin {
            case .manual: .white
            case .infrared: .cyan
            case .automatic: .orange
            }
        }
    }
}
