import JNLStudio
import AppKit
import SwiftUI

/// Semantic colors and metrics. Everything resolves through the system so the
/// window follows the chosen appearance and the user's accent color, while
/// Liquid Glass surfaces sample the content behind them.
enum AppTheme {
    /// Neutral backdrop behind photos: deep graphite in Dark, soft gray in Light.
    static let canvas = Color(nsColor: NSColor(name: "JNLCanvas") { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.055, green: 0.060, blue: 0.066, alpha: 1)
            : NSColor(srgbRed: 0.885, green: 0.890, blue: 0.900, alpha: 1)
    })
    /// Opaque backing for scrolling photo grids under glass chrome.
    static let panel = Color(nsColor: NSColor(name: "JNLPanel") { appearance in
        appearance.isDark
            ? NSColor(srgbRed: 0.085, green: 0.092, blue: 0.102, alpha: 1)
            : NSColor(srgbRed: 0.955, green: 0.958, blue: 0.965, alpha: 1)
    })
    /// Photo mat inside thumbnails; stays dark so negatives read correctly.
    static let mat = Color(nsColor: NSColor(name: "JNLMat") { appearance in
        appearance.isDark
            ? NSColor(white: 0, alpha: 0.72)
            : NSColor(white: 0.12, alpha: 0.86)
    })
    static let divider = Color(nsColor: .separatorColor)
    static let label = Color.primary
    static let secondaryLabel = Color.secondary
    static let tertiaryLabel = Color(nsColor: .tertiaryLabelColor)
    static let accent = Color.accentColor
    static let success = Color.green
    static let warmWhite = Color(red: 0.95, green: 0.93, blue: 0.88)
    /// Very light fill for grouped rows and value badges.
    static let subtleFill = Color.primary.opacity(0.055)
    static let selectedFill = Color.accentColor.opacity(0.16)

    static let sidebarIdealWidth: CGFloat = 228
    static let contactSheetIdealWidth: CGFloat = 420
    static let inspectorIdealWidth: CGFloat = 304
    static let filmstripHeight: CGFloat = 112
}

extension NSAppearance {
    var isDark: Bool {
        bestMatch(from: [.darkAqua, .vibrantDark, .aqua, .vibrantLight]).map {
            $0 == .darkAqua || $0 == .vibrantDark
        } ?? false
    }
}

/// User-selectable window appearance. Dark is the default because negatives
/// and positives are judged most reliably against a dark surround.
enum AppAppearance: String, CaseIterable, Identifiable {
    case dark
    case light
    case system

    static let defaultsKey = "JNLAppearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dark: L10n.text("深色")
        case .light: L10n.text("浅色")
        case .system: L10n.text("跟随系统")
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .dark: NSAppearance(named: .darkAqua)
        case .light: NSAppearance(named: .aqua)
        case .system: nil
        }
    }

    @MainActor
    static func apply(_ rawValue: String) {
        NSApp.appearance = (AppAppearance(rawValue: rawValue) ?? .dark).nsAppearance
    }
}

extension FilmColorLabel {
    var color: Color {
        switch self {
        case .none: .gray
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .blue: .blue
        case .purple: .purple
        }
    }
}

extension View {
    /// A quiet grouped surface for inspector cards.
    func jnlPanel(cornerRadius: CGFloat = 12) -> some View {
        background(AppTheme.subtleFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            }
    }

    /// Liquid Glass with an optional interactive response for controls.
    func jnlGlass(cornerRadius: CGFloat = 14, interactive: Bool = false) -> some View {
        glassEffect(
            interactive ? .regular.interactive() : .regular,
            in: .rect(cornerRadius: cornerRadius)
        )
    }
}

/// Small colored dot used for color labels in grids, menus and filters.
struct ColorLabelDot: View {
    let label: FilmColorLabel
    var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(label == .none ? Color.clear : label.color)
            .overlay {
                Circle().strokeBorder(
                    label == .none ? AppTheme.tertiaryLabel : Color.black.opacity(0.25),
                    style: StrokeStyle(lineWidth: 0.75, dash: label == .none ? [2, 1.5] : [])
                )
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// Interactive five-star rating; clicking the current rating clears it.
struct StarRatingControl: View {
    let rating: Int
    var size: CGFloat = 11
    let setRating: (Int) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(StudioOptions.minimumRatings, id: \.self) { value in
                Button {
                    setRating(rating == value ? 0 : value)
                } label: {
                    Image(systemName: value <= rating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(value <= rating ? Color.yellow : AppTheme.tertiaryLabel)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(rating == value ? "清除评分" : "评为 \(value) 星（键盘 \(value)）")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("评分")
        .accessibilityValue("\(rating) 星")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: setRating(min(5, rating + 1))
            case .decrement: setRating(max(0, rating - 1))
            @unknown default: break
            }
        }
    }
}
