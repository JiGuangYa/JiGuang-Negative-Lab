import JNLStudio
import Observation
import SwiftUI

/// The text size chosen in the settings. macOS has none that an app could
/// follow, so the fonts of the interface are scaled here: every view that asks
/// for a font below is drawn again when the setting changes.
@Observable
final class TextScale: @unchecked Sendable {
    static let shared = TextScale()

    /// Only set on the main thread, from the settings.
    private(set) var factor: CGFloat = InterfaceTextSize.current().scale

    static var factor: CGFloat { shared.factor }

    @MainActor static func apply(_ size: InterfaceTextSize) {
        guard shared.factor != size.scale else { return }
        shared.factor = size.scale
    }
}

extension CGFloat {
    /// A box with text in it.
    var withText: CGFloat { (self * TextScale.factor).rounded(.up) }
}

/// These take the place of the ones in SwiftUI within the app, so that no view
/// has to think of the setting. At the standard size they are the same.
extension Font {
    static func system(size: CGFloat, weight: Font.Weight? = nil, design: Font.Design? = nil) -> Font {
        SwiftUI.Font.SwiftUI::system(size: size * TextScale.factor, weight: weight, design: design)
    }

    /// The sizes of the styles on macOS.
    private static func style(_ style: Font.TextStyle, _ size: CGFloat, _ weight: Font.Weight? = nil) -> Font {
        TextScale.factor == 1 ? .system(style) : .system(size: size, weight: weight)
    }

    static var title: Font { style(.title, 22) }
    static var title2: Font { style(.title2, 17) }
    static var title3: Font { style(.title3, 15) }
    static var headline: Font { style(.headline, 13, .bold) }
    static var body: Font { style(.body, 13) }
    static var callout: Font { style(.callout, 12) }
    static var subheadline: Font { style(.subheadline, 11) }
    static var footnote: Font { style(.footnote, 10) }
    static var caption: Font { style(.caption, 10) }
    static var caption2: Font { style(.caption2, 10, .medium) }
}

private extension ControlSize {
    /// Bordered controls choose their own font by their size.
    var withText: ControlSize {
        let sizes: [ControlSize] = [.mini, .small, .regular, .large, .extraLarge]
        let steps = TextScale.factor > 1.2 ? 2 : TextScale.factor > 1 ? 1 : 0
        guard steps > 0, let index = sizes.firstIndex(of: self) else { return self }
        return sizes[min(index + steps, sizes.count - 1)]
    }
}

extension View {
    /// Instead of `controlSize` for whatever shows text. Spinners keep theirs.
    func textControlSize(_ size: ControlSize) -> some View {
        controlSize(size.withText)
    }

    /// A sidebar gives its rows a font of its own. At the standard size it stays.
    @ViewBuilder func sidebarText() -> some View {
        if TextScale.factor == 1 { self } else { font(.body) }
    }

    /// For the root of a window: text and controls that name no size.
    func scalesText() -> some View { modifier(ScaledText()) }
}

private struct ScaledText: ViewModifier {
    func body(content: Content) -> some View {
        let isStandard = TextScale.factor == 1
        content
            .environment(\.font, isStandard ? nil : .body)
            .textControlSize(.regular)
    }
}
