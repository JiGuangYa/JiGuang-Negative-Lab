import AppKit
import SwiftUI

/// A photo's thumbnail on its mat. It requests rendering whenever it is shown
/// without an image, including after the cache evicts or invalidates it.
struct ThumbnailImageView: View {
    @EnvironmentObject private var cache: ThumbnailCache
    let assetID: UUID
    let sourceMissing: Bool
    var inset: CGFloat = 3
    var badgeNegative = false
    let load: @MainActor () async -> Void

    var body: some View {
        let image = cache.images[assetID]
        ZStack {
            AppTheme.mat
            if let image {
                Image(nsImage: image)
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
        .task(id: ThumbnailTaskID(assetID: assetID, isMissing: image == nil, sourceMissing: sourceMissing)) {
            guard image == nil, !sourceMissing else { return }
            await load()
        }
    }
}

private struct ThumbnailTaskID: Hashable {
    var assetID: UUID
    var isMissing: Bool
    /// Reconnecting a drive must retry cells first shown while offline.
    var sourceMissing: Bool
}
