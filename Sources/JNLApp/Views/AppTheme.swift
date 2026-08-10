import SwiftUI

enum AppTheme {
    static let canvas = Color(red: 0.055, green: 0.060, blue: 0.066)
    static let panel = Color(red: 0.085, green: 0.092, blue: 0.102)
    static let panelRaised = Color(red: 0.115, green: 0.123, blue: 0.136)
    static let divider = Color.white.opacity(0.105)
    static let label = Color.white.opacity(0.94)
    static let secondaryLabel = Color.white.opacity(0.54)
    static let tertiaryLabel = Color.white.opacity(0.34)
    static let accent = Color(red: 0.18, green: 0.49, blue: 0.98)
    static let success = Color(red: 0.28, green: 0.78, blue: 0.43)
    static let warmWhite = Color(red: 0.95, green: 0.93, blue: 0.88)

    static let sidebarWidth: CGFloat = 242
    static let contactSheetWidth: CGFloat = 468
    static let inspectorWidth: CGFloat = 282
    static let toolbarHeight: CGFloat = 54
    static let bottomStripHeight: CGFloat = 194
}

extension View {
    func jnlPanel(cornerRadius: CGFloat = 12) -> some View {
        background(AppTheme.panelRaised.opacity(0.62), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.075), lineWidth: 1)
            }
    }

    func jnlGlass(cornerRadius: CGFloat = 14, interactive: Bool = false) -> some View {
        glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: .rect(cornerRadius: cornerRadius)
        )
    }
}

