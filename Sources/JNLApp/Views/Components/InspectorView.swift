import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                metadataSection
                Divider().overlay(AppTheme.divider)
                conversionSection
                Divider().overlay(AppTheme.divider)
                adjustmentSection
                    .disabled(store.isBatchRunning)
                Divider().overlay(AppTheme.divider)
                sprocketSection
                    .disabled(store.isBatchRunning)
                statusSection
            }
            .padding(12)
        }
        .background(.thinMaterial)
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(store.selectedAsset?.filename ?? "未选择")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(AppTheme.label)
                    .lineLimit(1)
                Spacer()
                Image(systemName: "photo.badge.exclamationmark")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }
            metadataLine("来源", store.selectedAsset?.url.pathExtension.uppercased() ?? "—")
            metadataLine("相机", store.metadata.camera.isEmpty ? "未知相机" : store.metadata.camera)
            metadataLine("镜头", store.metadata.lens)
            metadataLine("尺寸", sizeDescription)
        }
        .padding(10)
        .jnlPanel(cornerRadius: 11)
    }

    private var conversionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("转换")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button(action: {}) {
                    Image(systemName: "ellipsis")
                }
                .buttonStyle(.plain)
                .foregroundStyle(AppTheme.secondaryLabel)
            }

            Button {
                store.convertSelected()
            } label: {
                Text(store.selectedAsset?.isConverted == true ? "重新分析色罩" : "一键去色罩")
                .font(.system(size: 11.5, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: 28)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.small)
            .disabled(store.selectedAsset == nil || store.isRendering || store.isBatchRunning)

            HStack {
                Text("状态")
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                Label(
                    store.selectedAsset?.isConverted == true ? "已去色罩" : "原始负片",
                    systemImage: store.selectedAsset?.isConverted == true ? "checkmark.circle.fill" : "circle"
                )
                .foregroundStyle(store.selectedAsset?.isConverted == true ? AppTheme.success : AppTheme.secondaryLabel)
            }
            .font(.system(size: 10.5, weight: .medium))

            HStack {
                Text("方法")
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                Text("JNL 片基分析")
                    .foregroundStyle(AppTheme.label)
            }
            .font(.system(size: 10.5))
        }
    }

    private var adjustmentSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("基础调整")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button("自动") { store.convertSelected() }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                Button {
                    store.resetSelected()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.isBatchRunning)
            }

            if store.showHistogram {
                HistogramView(data: store.histogram)
                    .frame(height: 60)
                    .padding(7)
                    .jnlPanel(cornerRadius: 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    title: "曝光",
                    value: adjustments.exposure,
                    range: -2...2,
                    display: String(format: "%+.2f", adjustments.exposure),
                    set: store.setExposure
                )
                AdjustmentSlider(
                    title: "对比度",
                    value: adjustments.contrast,
                    range: -0.5...0.5,
                    display: String(format: "%+.0f", adjustments.contrast * 100),
                    set: store.setContrast
                )
                AdjustmentSlider(
                    title: "高光",
                    value: adjustments.highlights,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.highlights * 100),
                    set: store.setHighlights
                )
                AdjustmentSlider(
                    title: "阴影",
                    value: adjustments.shadows,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.shadows * 100),
                    set: store.setShadows
                )
                AdjustmentSlider(
                    title: "白色色阶",
                    value: adjustments.whites,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.whites * 100),
                    set: store.setWhites
                )
                AdjustmentSlider(
                    title: "黑色色阶",
                    value: adjustments.blacks,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.blacks * 100),
                    set: store.setBlacks
                )

                Text("白平衡")
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.top, 3)

                AdjustmentSlider(
                    title: "色温",
                    value: adjustments.temperature,
                    range: -2_000...2_000,
                    display: String(format: "%+.0f", adjustments.temperature),
                    tint: LinearGradient(colors: [.blue, .white, .orange], startPoint: .leading, endPoint: .trailing),
                    set: store.setTemperature
                )
                AdjustmentSlider(
                    title: "色调",
                    value: adjustments.tint,
                    range: -100...100,
                    display: String(format: "%+.0f", adjustments.tint),
                    tint: LinearGradient(colors: [.green, .white, .pink], startPoint: .leading, endPoint: .trailing),
                    set: store.setTint
                )
            }
        }
    }

    private var sprocketSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("保留齿孔")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle(
                    "保留齿孔",
                    isOn: Binding(
                        get: { store.selectedAsset?.adjustments.preserveSprockets ?? true },
                        set: store.setPreserveSprockets
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            Text("完整保留片基与齿孔，画面主体不会被覆盖或裁切。")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("边框底色")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                ForEach(BorderTone.allCases) { tone in
                    Button {
                        store.setBorderTone(tone)
                    } label: {
                        Circle()
                            .fill(borderColor(tone))
                            .frame(width: 18, height: 18)
                            .overlay {
                                Circle().strokeBorder(
                                    store.selectedAsset?.adjustments.borderTone == tone ? AppTheme.accent : Color.white.opacity(0.18),
                                    lineWidth: store.selectedAsset?.adjustments.borderTone == tone ? 2 : 0.5
                                )
                            }
                    }
                    .buttonStyle(.plain)
                    .help(tone.title)
                }
            }
        }
    }

    private var statusSection: some View {
        HStack(spacing: 8) {
            Image(systemName: store.isRendering ? "hourglass" : "checkmark.circle")
                .symbolEffect(.pulse, isActive: store.isRendering)
            Text(store.statusMessage)
                .lineLimit(1)
            Spacer()
        }
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(AppTheme.secondaryLabel)
        .padding(.horizontal, 9)
        .frame(height: 30)
        .jnlGlass(cornerRadius: 9)
    }

    private var sizeDescription: String {
        guard store.metadata.pixelWidth > 0 else { return "—" }
        return "\(store.metadata.pixelWidth) × \(store.metadata.pixelHeight) (\(store.metadata.megapixels))"
    }

    private func metadataLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(AppTheme.tertiaryLabel)
                .frame(width: 28, alignment: .leading)
            Text(value)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 9.5))
    }

    private func borderColor(_ tone: BorderTone) -> Color {
        switch tone {
        case .warmWhite: AppTheme.warmWhite
        case .charcoal: .black
        case .transparent: .gray.opacity(0.4)
        }
    }
}

private struct AdjustmentSlider<S: ShapeStyle>: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let display: String
    var tint: S
    let set: @MainActor @Sendable (Double) -> Void

    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        display: String,
        tint: S,
        set: @escaping @MainActor @Sendable (Double) -> Void
    ) {
        self.title = title
        self.value = value
        self.range = range
        self.display = display
        self.tint = tint
        self.set = set
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                Text(display)
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 38, minHeight: 16)
                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .font(.system(size: 9.5))

            Slider(
                value: Binding(get: { value }, set: { newValue in set(newValue) }),
                in: range
            )
            .tint(tint)
            .controlSize(.mini)
            .frame(height: 14)
        }
    }
}

private extension AdjustmentSlider where S == Color {
    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        display: String,
        set: @escaping @MainActor @Sendable (Double) -> Void
    ) {
        self.init(
            title: title,
            value: value,
            range: range,
            display: display,
            tint: Color.white.opacity(0.46),
            set: set
        )
    }
}

private struct HistogramView: View {
    let data: HistogramData

    var body: some View {
        Canvas { context, size in
            draw(data.red, color: .red.opacity(0.72), in: context, size: size)
            draw(data.green, color: .green.opacity(0.68), in: context, size: size)
            draw(data.blue, color: .blue.opacity(0.78), in: context, size: size)
        }
        .background(Color.black.opacity(0.18))
        .accessibilityLabel("RGB 直方图")
    }

    private func draw(
        _ values: [Double],
        color: Color,
        in context: GraphicsContext,
        size: CGSize
    ) {
        guard values.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for (index, value) in values.enumerated() {
            let x = CGFloat(index) / CGFloat(values.count - 1) * size.width
            let y = size.height - CGFloat(value) * size.height * 0.94
            path.addLine(to: CGPoint(x: x, y: y))
        }
        context.stroke(path, with: .color(color), lineWidth: 1.25)
    }
}
