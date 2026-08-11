import JNLCore
import SwiftUI

private enum FilmStripSplitMode: String, CaseIterable, Identifiable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "自动识别"
        case .manual: "手动等分"
        }
    }
}

private final class FilmStripSplitState: ObservableObject {
    @Published var mode: FilmStripSplitMode
    @Published var axis: FilmStripAxis
    @Published var frameCount: Int
    @Published var leadingInset = 0.02
    @Published var trailingInset = 0.02
    @Published var crossInset = 0.0
    @Published var gap = 0.012

    init(draft: FilmStripSplitDraft) {
        let segmentation = draft.automaticSegmentation
        mode = segmentation.hasUsableFrames ? .automatic : .manual
        axis = segmentation.axis
        frameCount = draft.suggestedFrameCount
    }
}

struct FilmStripSplitView: View {
    @EnvironmentObject private var store: LibraryStore
    let draft: FilmStripSplitDraft
    @StateObject private var state: FilmStripSplitState

    init(draft: FilmStripSplitDraft) {
        self.draft = draft
        _state = StateObject(wrappedValue: FilmStripSplitState(draft: draft))
    }

    private var frames: [FilmStripFrame] {
        switch state.mode {
        case .automatic:
            draft.automaticSegmentation.frames
        case .manual:
            FilmStripLayout.equalFrames(
                axis: state.axis,
                count: state.frameCount,
                leadingInset: state.leadingInset,
                trailingInset: state.trailingInset,
                crossInset: state.crossInset,
                gap: state.gap
            )
        }
    }

    private var canCommit: Bool {
        (2...24).contains(frames.count)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.divider)

            HStack(spacing: 0) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider().overlay(AppTheme.divider)

                controls
                    .frame(width: 252)
            }

            Divider().overlay(AppTheme.divider)
            footer
        }
        .frame(width: 860, height: 620)
        .background(AppTheme.canvas)
        .preferredColorScheme(.dark)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(AppTheme.accent.opacity(0.13))
                Image(systemName: "rectangle.split.3x1")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
            }
            .frame(width: 38, height: 38)

            VStack(alignment: .leading, spacing: 3) {
                Text("分割长条底片")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(AppTheme.label)
                Text(draft.sourceFilename)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .lineLimit(1)
            }

            Spacer()
            detectionBadge
        }
        .padding(.horizontal, 18)
        .frame(height: 66)
        .background(.ultraThinMaterial)
    }

    private var detectionBadge: some View {
        let usable = draft.automaticSegmentation.hasUsableFrames
        let confidence = Int((draft.automaticSegmentation.confidence * 100).rounded())
        return Label(
            usable ? "识别 \(draft.automaticSegmentation.frames.count) 格 · \(confidence)%" : "未稳定识别 · 需检查",
            systemImage: usable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        )
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(usable ? AppTheme.success : Color.orange)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .jnlGlass(cornerRadius: 14)
        .accessibilityLabel(
            usable
                ? "自动识别到 \(draft.automaticSegmentation.frames.count) 个画格，置信度百分之 \(confidence)"
                : "未能稳定识别画格，需要手动检查"
        )
    }

    private var preview: some View {
        VStack(spacing: 10) {
            FilmStripOverlayPreview(
                image: draft.previewImage,
                pixelSize: draft.previewPixelSize,
                frames: frames
            )
            .padding(20)

            Label("原片保持不变；画格仅记录裁切边界，导出时才全尺寸渲染。", systemImage: "lock.shield")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityLabel("无损分割，原片不会被修改")
        }
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.30), AppTheme.canvas.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("分割方式")
                        .font(.system(size: 12, weight: .semibold))
                    Picker("分割方式", selection: $state.mode) {
                        ForEach(FilmStripSplitMode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                if state.mode == .automatic {
                    automaticSummary
                } else {
                    manualControls
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
            .padding(16)
        }
        .background(.thinMaterial)
    }

    private var automaticSummary: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(
                draft.automaticSegmentation.hasUsableFrames
                    ? "请逐格检查蓝色边界"
                    : "请切换到手动等分",
                systemImage: draft.automaticSegmentation.hasUsableFrames
                    ? "viewfinder"
                    : "slider.horizontal.3"
            )
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(
                draft.automaticSegmentation.hasUsableFrames
                    ? AppTheme.secondaryLabel
                    : Color.orange
            )

            Text("自动识别通过画面纹理与帧间低细节缝隙定位。若扫描中留白不均或画面过于平坦，手动等分会更可靠。")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .jnlPanel(cornerRadius: 10)
    }

    private var manualControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text("长条方向")
                    .font(.system(size: 10.5, weight: .medium))
                Picker("长条方向", selection: $state.axis) {
                    Text("横向").tag(FilmStripAxis.horizontal)
                    Text("竖向").tag(FilmStripAxis.vertical)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            HStack {
                Text("画格数量")
                    .font(.system(size: 10.5, weight: .medium))
                Spacer()
                Stepper(value: $state.frameCount, in: 2...24) {
                    Text("\(state.frameCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .frame(width: 24, alignment: .trailing)
                }
                .labelsHidden()
                Text("\(state.frameCount) 格")
                    .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                    .frame(width: 38, alignment: .trailing)
            }

            splitSlider("起始留边", value: $state.leadingInset, range: 0...0.18)
            splitSlider("结尾留边", value: $state.trailingInset, range: 0...0.18)
            splitSlider("横向留边", value: $state.crossInset, range: 0...0.16)
            splitSlider("帧间隔", value: $state.gap, range: 0...0.08)

            Text("留边和间隔均以原图尺寸的百分比记录，可以保留齿孔与边缘标记。")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func splitSlider(
        _ title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.1f%%", value.wrappedValue * 100))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            .font(.system(size: 9.5, weight: .medium))
            Slider(value: value, in: range)
                .tint(AppTheme.accent)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if draft.replacingFrameCount > 0 {
                Label("将替换现有 \(draft.replacingFrameCount) 个画格", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(Color.orange)
            }
            Spacer()
            Button("取消") {
                store.cancelFilmStripSplit()
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)

            Button {
                store.commitFilmStripFrames(sourceAssetID: draft.sourceAssetID, frames: frames)
            } label: {
                Label("创建 \(frames.count) 个画格", systemImage: "rectangle.stack.badge.plus")
                    .frame(minWidth: 126)
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!canCommit)
        }
        .padding(.horizontal, 18)
        .frame(height: 58)
        .background(.ultraThinMaterial)
    }
}

private struct FilmStripOverlayPreview: View {
    let image: NSImage
    let pixelSize: CGSize
    let frames: [FilmStripFrame]

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size
            let imageSize = fittedSize(source: pixelSize, inside: available)
            let origin = CGPoint(
                x: (available.width - imageSize.width) / 2,
                y: (available.height - imageSize.height) / 2
            )

            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.52)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: imageSize.width, height: imageSize.height)
                    .position(
                        x: origin.x + imageSize.width / 2,
                        y: origin.y + imageSize.height / 2
                    )

                ForEach(frames) { frame in
                    let displayCrop = frame.crop.verticallyFlipped()
                    let width = imageSize.width * displayCrop.width
                    let height = imageSize.height * displayCrop.height
                    let x = origin.x + imageSize.width * displayCrop.x
                    let y = origin.y + imageSize.height * displayCrop.y

                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(AppTheme.accent.opacity(0.075))
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(AppTheme.accent, lineWidth: 2)
                        if width >= 30, height >= 30 {
                            Text("\(frame.index)")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.white)
                                .frame(minWidth: 22, minHeight: 22)
                                .background(AppTheme.accent, in: Circle())
                                .padding(6)
                        }
                    }
                        .frame(width: width, height: height)
                        .offset(x: x, y: y)
                        .accessibilityLabel("第 \(frame.index) 个画格")
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func fittedSize(source: CGSize, inside available: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return available }
        let scale = min(available.width / source.width, available.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}
