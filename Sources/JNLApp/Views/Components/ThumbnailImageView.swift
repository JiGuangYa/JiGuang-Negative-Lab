import JNLStudio
import AppKit
import SwiftUI

/// Keep the last image on the mat until the new render is ready.
struct ThumbnailImageView: View {
    @Environment(ThumbnailCache.self) private var cache
    @Environment(LibraryStore.self) private var store
    let asset: FilmAsset
    let sourceMissing: Bool
    var inset: CGFloat = 3
    var badgeNegative = false

    var body: some View {
        let image = sourceMissing && !store.thumbnailIsCurrent(for: asset) ? nil : cache.images[asset.id]
        ZStack {
            AppTheme.mat
            if let image {
                Image(nsImage: image.nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(inset)
            } else if sourceMissing {
                Image(systemName: "externaldrive.badge.exclamationmark")
                    .font(.title3)
                    .foregroundStyle(.orange)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .overlay(alignment: .bottomLeading) {
            // jnl-feature: contact.retouched
            if asset.isRetouched && image != nil {
                Image(systemName: "paintbrush.pointed.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 15)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(5)
                    .help(L10n.catalogueTitle("windows.contact.retouched", fallback: "已在外部修图"))
                    .accessibilityHidden(true)
            }
            // jnl-feature: contact.stitched
            if image != nil, asset.isStitched || store.isStitchPart(asset) {
                let isPart = !asset.isStitched
                Image(systemName: isPart ? "square.dashed" : "square.grid.2x2.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 15)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(5)
                    .offset(y: badgeNegative ? -18 : 0)
                    .help(isPart ? L10n.catalogueTitle("windows.contact.stitch-part", fallback: "已拼入另一张照片")
                        : L10n.catalogueTitle("windows.contact.stitched", fallback: "拼接而成"))
                    .accessibilityHidden(true)
            }
            if badgeNegative && image != nil {
                Text("负片")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5)
                    .frame(height: 15)
                    .background(.black.opacity(0.62), in: Capsule())
                    .padding(5)
                    .help("尚未去色罩")
                    .accessibilityHidden(true)
            }
        }
        .task(id: ThumbnailTaskID(
            assetID: asset.id, fingerprint: store.thumbnailFingerprint(for: asset),
            isMissing: image == nil, sourceMissing: sourceMissing
        )) {
            guard !store.thumbnailIsCurrent(for: asset) else { return }
            if !sourceMissing && (image != nil || store.selectedAssetID == asset.id) {
                // Let the preview supply the thumbnail during a slider drag.
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled else { return }
            }
            await store.loadThumbnail(for: asset)
        }
    }
}

private struct ThumbnailTaskID: Equatable {
    var assetID: UUID
    var fingerprint: ThumbnailRenderFingerprint
    var isMissing: Bool
    /// Reconnecting a drive must retry cells first shown while offline.
    var sourceMissing: Bool
}
