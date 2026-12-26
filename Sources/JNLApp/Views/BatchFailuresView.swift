import JNLStudio
import SwiftUI

/// The photos a batch left as they were, with the reason of each.
// jnl-feature: failures.show
struct BatchFailuresView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(store.batchFailuresTitle).font(.headline)
                Text(L10n.catalogueTitle("windows.failures.hint", fallback: "这些照片保持原样，已在图库中选中。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(EdgeInsets(top: 16, leading: 20, bottom: 12, trailing: 20))
            Divider()
            // jnl-feature: failures.photo
            List(store.openBatchFailures) { photo in
                HStack(spacing: 10) {
                    if let asset = store.asset(id: photo.id) {
                        ThumbnailImageView(asset: asset, sourceMissing: store.isSourceMissing(asset))
                            .frame(width: 54, height: 38)
                            .clipShape(.rect(cornerRadius: 4))
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(photo.filename).lineLimit(1).truncationMode(.middle)
                        Text(photo.reason.text)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .padding(.vertical, 3)
                .accessibilityElement(children: .combine)
            }
            .scrollContentBackground(.hidden)
            Divider()
            HStack {
                Spacer()
                Button("关闭") { store.isShowingBatchFailures = false }
                    .keyboardShortcut(.cancelAction)
                // jnl-feature: failures.retry
                Button(store.batchRetryTitle) { store.retryBatch() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!store.canRetryBatch)
            }
            .padding(14)
        }
        .frame(width: CGFloat(520).withText, height: 400)
        .background(.ultraThinMaterial)
    }
}
