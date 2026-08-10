import SwiftUI

struct FilmPreviewView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        ZStack {
            AppTheme.canvas

            if let image = store.previewImage {
                GeometryReader { proxy in
                    ZStack {
                        Color.black.opacity(0.36)

                        Image(nsImage: image)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFit()
                            .padding(store.selectedAsset?.adjustments.preserveSprockets == true ? 11 : 0)
                            .scaleEffect(1.34)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                    .shadow(color: .black.opacity(0.48), radius: 18, y: 7)
                    .padding(.horizontal, max(14, proxy.size.width * 0.035))
                    .padding(.vertical, max(20, proxy.size.height * 0.08))
                }
            } else if store.selectedAsset == nil {
                ContentUnavailableView {
                    Label("选择一张底片", systemImage: "photo")
                } description: {
                    Text("从接触印样表中选择照片")
                }
            } else {
                ProgressView("正在解码 RAW…")
                    .controlSize(.small)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            VStack {
                HStack {
                    Button {
                    } label: {
                        Image(systemName: "info")
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 25, height: 25)
                    }
                    .buttonStyle(.glass)
                    .help("图像信息")

                    Spacer()

                    if store.isRendering {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.mini)
                            Text("显影中")
                                .font(.system(size: 10, weight: .medium))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .jnlGlass(cornerRadius: 13)
                    }
                }
                Spacer()
            }
            .padding(12)
        }
        .clipped()
    }

}
