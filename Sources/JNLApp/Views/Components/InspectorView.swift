import JNLCore
import SwiftUI

struct InspectorView: View {
    @EnvironmentObject private var store: LibraryStore

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    metadataSection
                    Divider().overlay(AppTheme.divider)
                    conversionSection
                    Divider().overlay(AppTheme.divider)
                    developmentPresetSection
                        .disabled(store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing)
                    Divider().overlay(AppTheme.divider)
                    filmAnalysisSection
                        .disabled(store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing)
                    Divider().overlay(AppTheme.divider)
                    adjustmentSection
                        .disabled(store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing)
                    Divider().overlay(AppTheme.divider)
                    geometrySection
                        .disabled(store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing)
                    Divider().overlay(AppTheme.divider)
                    sprocketSection
                        .disabled(store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing)
                    statusSection
                }
                .frame(width: max(0, proxy.size.width - 24), alignment: .leading)
                .padding(12)
            }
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
                Image(systemName: selectedSourceMissing ? "externaldrive.badge.exclamationmark" : "photo")
                    .font(.system(size: 10))
                    .foregroundStyle(selectedSourceMissing ? .orange : AppTheme.tertiaryLabel)
            }
            metadataLine("来源", store.selectedAsset?.url.pathExtension.uppercased() ?? "—")
            metadataLine("相机", store.metadata.camera.isEmpty ? "未知相机" : store.metadata.camera)
            metadataLine("镜头", store.metadata.lens)
            metadataLine("尺寸", sizeDescription)
            if let asset = store.selectedAsset, asset.isVirtualFrame {
                Label("无损虚拟画格 \(asset.sourceFrameIndex ?? 0)", systemImage: "rectangle.inset.filled")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityLabel("这是第 \(asset.sourceFrameIndex ?? 0) 个无损虚拟画格")
            }
            if selectedSourceMissing, let asset = store.selectedAsset {
                Button("重新定位所在胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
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
                Text(store.selectedAsset?.isConverted == true ? "正片" : "负片")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(AppTheme.tertiaryLabel)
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
            .disabled(
                store.selectedAsset == nil
                    || store.isRendering
                    || store.isBatchRunning
                    || store.selectedSection == .trash
                    || selectedSourceMissing
            )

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

    private var geometrySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("方向与预览")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(rotationDescription)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            HStack(spacing: 7) {
                geometryButton("rotate.left", help: "逆时针旋转") {
                    store.rotateSelection(clockwise: false)
                }
                geometryButton("rotate.right", help: "顺时针旋转") {
                    store.rotateSelection(clockwise: true)
                }
                geometryButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "水平翻转") {
                    store.flipSelectionHorizontally()
                }
                geometryButton(
                    store.isShowingOriginal ? "eye.slash" : "eye",
                    help: store.isShowingOriginal ? "返回显影效果" : "对比未调整原片"
                ) {
                    store.toggleOriginalPreview()
                }
                .disabled(store.selectedAsset == nil || store.isRendering)
            }

            Button {
                store.beginFilmStripSplit()
            } label: {
                HStack(spacing: 7) {
                    if store.isAnalyzingFilmStrip {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "rectangle.split.3x1")
                    }
                    Text(
                        store.isAnalyzingFilmStrip
                            ? "正在识别画格…"
                            : store.filmStripSplitCandidates.count > 1
                                ? "批量分割 \(store.filmStripSplitCandidates.count) 张长条…"
                                : "分割长条底片…"
                    )
                    Spacer()
                }
                .font(.system(size: 10.5, weight: .medium))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .disabled(!store.canSplitSelectedFilmStrip)
            .help(
                store.filmStripSplitCandidates.count > 1
                    ? "使用同一可编辑布局批量分割所选长条"
                    : "自动识别长条扫描中的画格，并以无损虚拟切片加入图库"
            )
            .accessibilityLabel(
                store.isAnalyzingFilmStrip
                    ? "正在识别长条底片画格"
                    : store.filmStripSplitCandidates.count > 1
                        ? "批量分割所选 \(store.filmStripSplitCandidates.count) 张长条底片"
                        : "分割长条底片"
            )

            Text("双击预览可在适合窗口与 200% 之间切换；放大后拖动查看细节。")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var developmentPresetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("显影预设")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if store.selectedAssetCount > 1 {
                    Label("\(store.selectedAssetCount) 张", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                        .accessibilityLabel("将批量应用到 \(store.selectedAssetCount) 张照片")
                }
            }

            Menu {
                Section("内置外观") {
                    ForEach(store.builtInDevelopmentPresets) { preset in
                        developmentPresetButton(preset)
                    }
                }

                Section("自定义") {
                    if store.customDevelopmentPresets.isEmpty {
                        Text("尚无自定义预设")
                    } else {
                        ForEach(store.customDevelopmentPresets) { preset in
                            developmentPresetButton(preset)
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "camera.filters")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.activeDevelopmentPreset?.name ?? "选择显影外观")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(AppTheme.label)
                            .lineLimit(1)
                        Text(store.activeDevelopmentPreset?.summary ?? "调整后可存为个人预设")
                            .font(.system(size: 8.5))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                .jnlGlass(cornerRadius: 9, interactive: true)
            }
            .menuStyle(.borderlessButton)
            .disabled(store.selectedAsset == nil)
            .accessibilityLabel("显影预设：\(store.activeDevelopmentPreset?.name ?? "未选择")")

            HStack(spacing: 7) {
                Button {
                    store.saveCurrentDevelopmentPresetWithPrompt()
                } label: {
                    Label("存储当前", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .help("将当前显影参数存为自定义预设")

                Button {
                    store.importDevelopmentPresetWithPanel()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 22)
                }
                .help("导入 JNL 显影预设")
                .accessibilityLabel("导入显影预设")

                Button {
                    store.exportActiveDevelopmentPresetWithPanel()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 22)
                }
                .disabled(!store.canExportActiveDevelopmentPreset)
                .help("导出当前显影预设")
                .accessibilityLabel("导出当前显影预设")

                Button(role: .destructive) {
                    store.deleteActiveDevelopmentPresetWithConfirmation()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 22)
                }
                .disabled(!store.canDeleteActiveDevelopmentPreset)
                .help("删除当前自定义预设")
                .accessibilityLabel("删除当前自定义预设")
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Text(store.selectedAssetCount > 1
                 ? "应用后会更新所选 \(store.selectedAssetCount) 张；各自方向保持不变。"
                 : "预设不会改变照片的旋转和翻转。")
                .font(.system(size: 9))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func developmentPresetButton(_ preset: DevelopmentPreset) -> some View {
        Button {
            store.applyDevelopmentPreset(preset.id)
        } label: {
            Label(
                preset.name,
                systemImage: store.activeDevelopmentPresetID == preset.id
                    ? "checkmark.circle.fill"
                    : "circle"
            )
        }
        .help(preset.summary)
    }

    private var filmAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("片基与画幅")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                if let analysis = store.filmAnalysis {
                    Label(
                        analysis.isManuallyAdjusted ? "手动画幅" : analysisHealth(analysis),
                        systemImage: analysis.isManuallyAdjusted ? "hand.draw.fill" : analysisHealthSymbol(analysis)
                    )
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(analysis.isManuallyAdjusted ? AppTheme.accent : analysisHealthColor(analysis))
                }
            }

            if let analysis = store.filmAnalysis {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            Color(
                                red: analysis.filmBase.red,
                                green: analysis.filmBase.green,
                                blue: analysis.filmBase.blue
                            )
                        )
                        .frame(width: 28, height: 22)
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动片基色")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppTheme.label)
                        Text("采样 \(analysis.filmBaseSampleCount) 点")
                            .font(.system(size: 9))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                    }
                    Spacer()
                    Text("\(Int((analysis.effectiveAperture.width * 100).rounded())) × \(Int((analysis.effectiveAperture.height * 100).rounded()))%")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }

                HStack {
                    Text("信号端点")
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Text(
                        String(
                            format: "Dmin %.3f · Dmax %.3f",
                            analysis.high.average,
                            analysis.low.average
                        )
                    )
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                }
                .font(.system(size: 9.5))

                if store.isEditingFilmAperture {
                    manualApertureControls(analysis)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 7) {
                        Button {
                            store.showFilmAnalysisOverlay.toggle()
                        } label: {
                            Label(
                                store.showFilmAnalysisOverlay ? "隐藏边界" : "检查边界",
                                systemImage: store.showFilmAnalysisOverlay ? "eye.slash" : "rectangle.dashed"
                            )
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(store.selectedAsset?.adjustments.preserveSprockets != true)

                        Button(analysis.isManuallyAdjusted ? "继续微调" : "手动微调") {
                            store.beginManualApertureEditing()
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                        .disabled(store.selectedAsset?.adjustments.preserveSprockets != true)
                    }

                    HStack(spacing: 7) {
                        Button("恢复自动") {
                            store.restoreAutomaticAperture()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .disabled(!analysis.isManuallyAdjusted)

                        Button("重新分析") {
                            store.reanalyzeSelectedFilm()
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                }
            } else {
                Text(store.selectedAsset?.isConverted == true ? "正在生成画幅与片基分析…" : "一键去色罩后会自动识别主体边界、片基色与信号端点。")
                    .font(.system(size: 9.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func manualApertureControls(_ analysis: FilmAnalysis) -> some View {
        let insets = FilmApertureInsets(aperture: analysis.effectiveAperture)
        VStack(alignment: .leading, spacing: 5) {
            Text("可直接拖动大图上的四条边；滑杆用于精确调整。")
                .font(.system(size: 9.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            ApertureInsetSlider(
                title: "左边",
                value: insets.left,
                upperBound: max(insets.left, 1 - insets.right - FilmApertureInsets.minimumExtent),
                set: store.setManualApertureLeft
            )
            ApertureInsetSlider(
                title: "上边",
                value: insets.top,
                upperBound: max(insets.top, 1 - insets.bottom - FilmApertureInsets.minimumExtent),
                set: store.setManualApertureTop
            )
            ApertureInsetSlider(
                title: "右边",
                value: insets.right,
                upperBound: max(insets.right, 1 - insets.left - FilmApertureInsets.minimumExtent),
                set: store.setManualApertureRight
            )
            ApertureInsetSlider(
                title: "下边",
                value: insets.bottom,
                upperBound: max(insets.bottom, 1 - insets.top - FilmApertureInsets.minimumExtent),
                set: store.setManualApertureBottom
            )

            HStack(spacing: 7) {
                Button("完成") {
                    store.finishManualApertureEditing()
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)

                Button("恢复自动") {
                    store.restoreAutomaticAperture()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(!analysis.isManuallyAdjusted)
            }
        }
        .padding(8)
        .background(AppTheme.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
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
                    .accessibilityLabel("齿孔边框：\(tone.title)")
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

    private var selectedSourceMissing: Bool {
        guard let asset = store.selectedAsset else { return false }
        return store.isSourceMissing(asset)
    }

    private var rotationDescription: String {
        let turns = store.selectedAsset?.adjustments.rotationQuarterTurns ?? 0
        let degrees = ((turns % 4 + 4) % 4) * 90
        let flipped = store.selectedAsset?.adjustments.isHorizontallyFlipped == true ? " · 已翻转" : ""
        return "\(degrees)°\(flipped)"
    }

    private func geometryButton(
        _ symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .help(help)
        .accessibilityLabel(help)
    }

    private func metadataLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(AppTheme.tertiaryLabel)
                .frame(width: 28, alignment: .leading)
            Text(value)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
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

    private func analysisHealth(_ analysis: FilmAnalysis) -> String {
        if analysis.confidence >= 0.55 { return "可靠 \(Int((analysis.confidence * 100).rounded()))%" }
        if analysis.confidence >= 0.18 { return "可用 \(Int((analysis.confidence * 100).rounded()))%" }
        return "安全回退"
    }

    private func analysisHealthSymbol(_ analysis: FilmAnalysis) -> String {
        analysis.confidence >= 0.55 ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
    }

    private func analysisHealthColor(_ analysis: FilmAnalysis) -> Color {
        analysis.confidence >= 0.55 ? AppTheme.success : .orange
    }
}

private struct ApertureInsetSlider: View {
    let title: String
    let value: Double
    let upperBound: Double
    let set: @MainActor @Sendable (Double) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(String(format: "%.1f%%", value * 100))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                    .padding(.horizontal, 6)
                    .frame(width: 52, height: 16, alignment: .trailing)
                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .font(.system(size: 9.5))

            Slider(
                value: Binding(get: { value }, set: { set($0) }),
                in: 0...max(0.001, upperBound)
            )
            .tint(AppTheme.accent.opacity(0.78))
            .controlSize(.mini)
            .frame(height: 14)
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(display)
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                    .padding(.horizontal, 6)
                    .frame(width: 52, height: 16, alignment: .trailing)
                    .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .font(.system(size: 9.5))
            .frame(maxWidth: .infinity)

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
