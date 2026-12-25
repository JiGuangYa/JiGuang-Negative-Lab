import AppKit
import JNLCore
import JNLStudio
import SwiftUI

/// Stays on the photo while the magnified cast does, so that nobody takes it
/// for the real picture.
// jnl-feature: preview.cast-reading
struct CastBadge: View {
    @Environment(LibraryStore.self) private var store
    let reading: CastReading?

    var body: some View {
        // A narrow stage keeps the warning and drops the numbers.
        ViewThatFits(in: .horizontal) {
            content(reading?.text)
            content(nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(store.title(for: .castView))
    }

    private func content(_ text: String?) -> some View {
        HStack(spacing: 8) {
            Label(L10n.catalogueTitle("windows.cast.badge", fallback: "偏色 ×4"), systemImage: "drop.fill")
                .font(.system(size: 11, weight: .semibold))
            if let text {
                Text(text)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Button { store.endCastView() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(L10n.catalogueTitle("windows.cast.end", fallback: "结束放大偏色"))
            .accessibilityLabel(L10n.catalogueTitle("windows.cast.end", fallback: "结束放大偏色"))
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(height: 28)
        .glassEffect(.regular, in: .capsule)
    }
}

/// The picture on screen with its casts magnified. Computed off the main
/// actor; the last one stays up until the next is ready.
struct CastOverlayImage: View {
    let image: StudioImage
    var found: ((CastReading) -> Void)?
    @State private var overlay: CGImage?

    var body: some View {
        ZStack {
            if let overlay {
                Image(decorative: overlay, scale: 1).resizable().interpolation(.high)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: ObjectIdentifier(image)) {
            let source = image.cgImage
            let result = await Task.detached(priority: .userInitiated) { source.castView() }.value
            guard !Task.isCancelled, let result else { return }
            overlay = result.image
            found?(result.reading)
        }
    }
}

private extension CGImage {
    /// In the colour space of this preview, or nil for a layout the preview
    /// renderer never produces.
    func castView() -> (image: CGImage, reading: CastReading)? {
        guard bitsPerPixel == 32, bitsPerComponent == 8, alphaInfo == .premultipliedLast,
              let space = colorSpace, let bytes = dataProvider?.data as Data? else { return nil }
        let (width, height, rowBytes) = (self.width, self.height, self.bytesPerRow)
        let result = bytes.withUnsafeBytes { CastView.render(rgba: $0, width: width, height: height, rowBytes: rowBytes) }
        guard !result.pixels.isEmpty, let provider = CGDataProvider(data: Data(result.pixels) as CFData),
              let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
              ) else { return nil }
        return (image, result.reading)
    }
}
