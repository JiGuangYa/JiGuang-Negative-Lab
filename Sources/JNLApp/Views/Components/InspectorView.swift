import JNLStudio
import JNLCore
import SwiftUI

enum InspectorTab: String, CaseIterable, Identifiable {
    case develop
    case color
    case local
    case frame
    case info

    var id: String { rawValue }

    var title: String {
        switch self {
        case .develop: "显影"
        case .color: "色彩"
        case .local: "局部"
        case .frame: "画幅"
        case .info: "信息"
        }
    }

    var symbol: String {
        switch self {
        case .develop: "wand.and.stars"
        case .color: "paintpalette"
        case .local: "circle.dotted"
        case .frame: "crop"
        case .info: "info.circle"
        }
    }
}

struct InspectorView: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage("JNLInspectorTab") private var tab: InspectorTab = .develop

    var body: some View {
        VStack(spacing: 0) {
            if store.showHistogram {
                HistogramView(data: store.histogram)
                    .frame(height: 78)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Picker("检查器分区", selection: $tab) {
                ForEach(InspectorTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.tabs)
            .labelsHidden()
            .controlSize(.large)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if store.selectedAsset == nil {
                ContentUnavailableView {
                    Label("未选择照片", systemImage: "photo")
                } description: {
                    Text("在接触印样或胶片条中选择一张底片后即可显影、调色和检查元数据。")
                }
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        tabContent
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .id(tab)
            }
        }
        .animation(.snappy(duration: 0.2), value: store.showHistogram)
        .inspectorColumnWidth(min: 280, ideal: AppTheme.inspectorIdealWidth, max: 400)
    }

    private var editingDisabled: Bool {
        store.isBatchRunning || store.selectedSection == .trash || selectedSourceMissing
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        case .develop:
            sourceBanner
            conversionSection
            Divider()
            filmStockSection.disabled(editingDisabled)
            Divider()
            developmentPresetSection.disabled(editingDisabled)
            Divider()
            adjustmentSection.disabled(editingDisabled)
        case .color:
            sourceBanner
            colorLabSection.disabled(editingDisabled)
            Divider()
            skinProtectionSection.disabled(editingDisabled)
        case .local:
            sourceBanner
            localCorrectionSection.disabled(editingDisabled)
            Divider()
            dustSection.disabled(editingDisabled)
        case .frame:
            sourceBanner
            filmAnalysisSection.disabled(editingDisabled)
            Divider()
            geometrySection.disabled(editingDisabled)
            Divider()
            cropSection.disabled(editingDisabled)
            Divider()
            sprocketSection.disabled(editingDisabled)
            Divider()
            flatFieldSection.disabled(editingDisabled)
        case .info:
            infoSection
        }
    }

    /// Explains why controls are unavailable instead of silently greying out.
    @ViewBuilder
    private var sourceBanner: some View {
        if selectedSourceMissing, let asset = store.selectedAsset {
            VStack(alignment: .leading, spacing: 8) {
                Label("原片已离线", systemImage: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("连接外置硬盘，或重新定位胶卷文件夹后即可继续显影。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重新定位所在胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .jnlPanel(cornerRadius: 11)
        } else if store.selectedSection == .trash {
            Label("回收站中的照片不可编辑，恢复后即可继续显影。", systemImage: "trash")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 11)
        } else if store.selectedAssetCount > 1 {
            Label("已选择 \(store.selectedAssetCount) 张：预设、型号建议、LUT、旋转和粘贴会应用到全部所选；滑杆只调整当前照片。", systemImage: "square.stack.3d.up.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.selectedFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let asset = store.selectedAsset {
                VStack(alignment: .leading, spacing: 4) {
                    Text(asset.filename)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text(asset.isConverted ? "已去色罩" : "原始负片")
                        .font(.system(size: 12))
                        .foregroundStyle(asset.isConverted ? AppTheme.success : AppTheme.secondaryLabel)
                    if asset.isVirtualFrame {
                        Label("无损虚拟画格 \(asset.sourceFrameIndex ?? 0) · 来自 \(asset.sourceFilename)", systemImage: "rectangle.inset.filled")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                }

                if store.selectedSection != .trash {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("评分")
                                .foregroundStyle(AppTheme.secondaryLabel)
                                .frame(width: 44, alignment: .leading)
                            StarRatingControl(rating: asset.rating, size: 13) { store.setRating($0) }
                            Spacer()
                            Button {
                                store.toggleFavoriteForSelection()
                            } label: {
                                Image(systemName: store.selectionIsFavorite ? "heart.fill" : "heart")
                                    .foregroundStyle(store.selectionIsFavorite ? Color.red : AppTheme.secondaryLabel)
                            }
                            .buttonStyle(.plain)
                            .help(store.selectionIsFavorite ? "取消收藏（.）" : "收藏（.）")
                            .accessibilityLabel(store.selectionIsFavorite ? "取消收藏" : "收藏")
                        }
                        HStack(spacing: 7) {
                            Text("色标")
                                .foregroundStyle(AppTheme.secondaryLabel)
                                .frame(width: 44, alignment: .leading)
                            ForEach(FilmColorLabel.allCases) { label in
                                let isCurrent = FilmColorLabel(storedValue: asset.colorLabel) == label
                                Button {
                                    store.setColorLabel(label)
                                } label: {
                                    ColorLabelDot(label: label, size: 15)
                                        .padding(2)
                                        .overlay {
                                            Circle().strokeBorder(isCurrent ? AppTheme.accent : Color.clear, lineWidth: 1.5)
                                        }
                                }
                                .buttonStyle(.plain)
                                .help(label.title + (label.keyboardDigit.map { "（\(String($0))）" } ?? ""))
                                .accessibilityLabel(label.title)
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            }
                        }
                    }
                    .font(.system(size: 13))
                    .padding(10)
                    .jnlPanel(cornerRadius: 11)
                }

                VStack(alignment: .leading, spacing: 7) {
                    metadataLine("胶卷", store.selectedAssetRoll?.name ?? "—")
                    metadataLine("型号", store.selectedAssetRoll.map { $0.filmStock.isEmpty ? "未指定" : $0.filmStock } ?? "—")
                    metadataLine("格式", asset.url.pathExtension.uppercased())
                    metadataLine("尺寸", sizeDescription)
                    metadataLine("相机", store.metadata.camera.isEmpty ? "未知相机" : store.metadata.camera)
                    metadataLine("镜头", store.metadata.lens)
                    if let focal = store.metadata.focalLengthMM {
                        metadataLine("焦距", String(format: "%.0f mm", focal))
                    }
                    if let aperture = store.metadata.apertureFNumber {
                        metadataLine("光圈", String(format: "f/%.1f", aperture))
                    }
                    if let captured = store.metadata.capturedTimeText {
                        metadataLine("翻拍", captured)
                    }
                    metadataLine("导入", asset.importedAt.formatted(date: .abbreviated, time: .shortened))
                    metadataLine("方向", rotationDescription)
                }
                .padding(10)
                .jnlPanel(cornerRadius: 11)

                VStack(alignment: .leading, spacing: 6) {
                    Text("原片位置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Text(asset.url.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(selectedSourceMissing ? Color.orange : AppTheme.secondaryLabel)
                        .lineLimit(4)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    HStack {
                        if selectedSourceMissing {
                            Button("重新定位所在胶卷…") {
                                store.relinkRollContainingAsset(asset.id)
                            }
                            .buttonStyle(.glassProminent)
                        } else {
                            Button {
                                store.revealSelectedOriginal()
                            } label: {
                                Label("在访达中显示", systemImage: "folder")
                            }
                            .buttonStyle(.glass)
                        }
                        Spacer()
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    private var flatFieldSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("翻拍平场")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let profile = store.activeFlatFieldProfile {
                    Label(
                        !profile.isValid ? "需重建" : (profile.isEnabled ? "已启用" : "已暂停"),
                        systemImage: !profile.isValid
                            ? "exclamationmark.triangle.fill"
                            : (profile.isEnabled ? "checkmark.circle.fill" : "pause.circle")
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(
                        !profile.isValid
                            ? Color.orange
                            : (profile.isEnabled ? AppTheme.success : AppTheme.secondaryLabel)
                    )
                } else {
                    Text("未设置")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
            }

            if let profile = store.activeFlatFieldProfile {
                Toggle(
                    "应用于本卷全部画格",
                    isOn: Binding(
                        get: { profile.isEnabled },
                        set: store.setFlatFieldEnabled
                    )
                )
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!profile.isValid)

                VStack(alignment: .leading, spacing: 4) {
                    Label(profile.sourceFilename, systemImage: "light.overhead.right")
                        .lineLimit(1)
                    Text(
                        String(
                            format: "%d×%d 源 · %d×%d 网格 · 最大补偿 %.2f EV",
                            profile.sourcePixelWidth,
                            profile.sourcePixelHeight,
                            profile.gridWidth,
                            profile.gridHeight,
                            profile.diagnostics.maximumCompensationEV
                        )
                    )
                    if let signature = profile.captureSignature {
                        Text(flatFieldRigDescription(signature))
                            .lineLimit(2)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)

                if store.densityReferencesNeedFlatFieldResampling
                    || store.neutralWhiteBalanceNeedsFlatFieldResampling {
                    Label(
                        store.flatFieldRowFixNeedsResampling
                            ? "旧版本的平场图上下颠倒，已自动更正；这张照片的旧取样无法自动重测，已暂停使用，请重新取样"
                            : "旧取样已保留，但在当前平场下暂停使用；请重新取样",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    Button("替换…") {
                        store.importFlatFieldWithPanel()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Button("移除", role: .destructive) {
                        store.removeFlatFieldWithConfirmation()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)

                    Spacer()

                    if store.isImportingFlatField {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            } else {
                Text("修正灯箱不均和镜头暗角，在密度显影之前应用，不改变全局色偏。")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.importFlatFieldWithPanel()
                } label: {
                    Label("导入空白灯箱图…", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.selectedAsset == nil || store.isImportingFlatField)
            }

            Text("请保持相机位置、镜头、光圈、焦距、灯箱和片夹不变，拍摄参考图时取下胶片。")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func flatFieldRigDescription(_ signature: FlatFieldCaptureSignature) -> String {
        var components: [String] = []
        if let camera = signature.camera { components.append(camera) }
        if let lens = signature.lens { components.append(lens) }
        if let focalLength = signature.focalLengthMM {
            components.append(String(format: "%.0f mm", focalLength))
        }
        if let aperture = signature.apertureFNumber {
            components.append(String(format: "f/%.1f", aperture))
        }
        if let orientation = signature.sourceOrientation {
            components.append("参考图 EXIF 方向 \(orientation)")
        }
        return components.isEmpty ? "未读取到拍摄装置元数据" : components.joined(separator: " · ")
    }

    private var conversionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("转换")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(store.selectedAsset?.isConverted == true ? "正片" : "负片")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            Button {
                store.convertSelected()
            } label: {
                Text(store.selectedAsset?.isConverted == true ? "重新分析色罩" : "一键去色罩")
                .font(.system(size: 12.5, weight: .semibold))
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
            .font(.system(size: 12, weight: .medium))

            VStack(alignment: .leading, spacing: 6) {
                Text("显影方法")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)

                Picker(
                    "显影方法",
                    selection: Binding(
                        get: {
                            store.selectedAsset?.adjustments.resolvedNegativeConversionMethod
                                ?? .densityV1
                        },
                        set: store.setNegativeConversionMethod
                    )
                ) {
                    ForEach(NegativeConversionMethod.allCases) { method in
                        Text(method.title).tag(method)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .disabled(store.selectedAsset == nil || store.isRendering)
            }

            if store.selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1 {
                densityCalibrationPanel
            }
        }
    }

    private var densityCalibrationPanel: some View {
        let calibration = store.selectedAsset?.adjustments.densityCalibration
        let profile = store.activeDensityProfile
        let twoPoint = profile?.usesManualBase == true && profile?.usesManualMaximumDensity == true
        let statistics = store.filmAnalysis?.densityStatistics
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    store.beginDensityFilmBaseSampling()
                } label: {
                    Label("Dmin 片基", systemImage: "eyedropper.halffull")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .help("点选未曝光、均匀的橙色透明片基")

                Button {
                    store.beginDensityMaximumSampling()
                } label: {
                    Label("Dmax 片头", systemImage: "eyedropper")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("点选充分曝光的最深色片头；没有时可保持自动")
            }
            .disabled(store.selectedAsset?.isConverted != true)

            if store.spatialEditingMode == .densityFilmBase
                || store.spatialEditingMode == .densityMaximum {
                Label(
                    store.spatialEditingMode == .densityFilmBase
                        ? "请在大图点选橙色透明片基"
                        : "请在大图点选最深色片头",
                    systemImage: "scope"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.accent)
            }

            HStack(spacing: 8) {
                densityBaseStatus(profile?.filmBaseOrigin)
                densityMaximumStatus(
                    isManual: profile?.usesManualMaximumDensity == true,
                    source: statistics?.maximumDensitySource
                )
                Spacer()
                Text(twoPoint ? "双锚点" : "自动补全")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        twoPoint
                            ? AppTheme.success
                            : AppTheme.tertiaryLabel
                    )
            }

            densityAnchorNotes(profile: profile, statistics: statistics)

            if let profile, profile.isValid {
                Text(
                    String(
                        format: "有效 ΔD  %.2f / %.2f / %.2f",
                        profile.densityRange.red,
                        profile.densityRange.green,
                        profile.densityRange.blue
                    )
                )
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(AppTheme.tertiaryLabel)
            } else if store.selectedAsset?.isConverted == true, profile != nil {
                Label("动态范围不足 · 已回退兼容显影", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("请重新分析或取样，也可切换到 0.14 兼容模式")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            } else {
                Text(store.isRendering ? "正在分析 Float32 线性密度…" : "转换后会自动估计有效 ΔD")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            if calibration?.hasAnyManualReference(for: store.activeFlatFieldRevision) == true {
                HStack(spacing: 6) {
                    Button("同步到本卷 \(store.selectedAssetRoll?.assets.count ?? 0) 张") {
                        store.synchronizeDensityCalibrationToCurrentRoll()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                    .help("仅用于同一灯源、相机和固定曝光的整卷翻拍")

                    Spacer()

                    Button("恢复自动") {
                        store.clearDensityCalibration()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                }
            }

            colorChartSection(calibration)

            if store.densityReferencesNeedFlatFieldResampling,
               profile?.usesManualBase != true, profile?.usesManualMaximumDensity != true {
                Label(
                    store.flatFieldRowFixNeedsResampling
                        ? "平场方向已更正，旧 Dmin/Dmax 需要重新取样，当前使用自动参考"
                        : "旧 Dmin/Dmax 属于其他平场状态，当前使用自动参考",
                    systemImage: "arrow.clockwise.circle"
                )
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
            }

            Text("整卷同步要求同一灯源与固定相机曝光")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
        }
        .padding(8)
        .jnlPanel(cornerRadius: 9)
    }

    /// ColorChecker calibration: fits channel crosstalk and per-channel
    /// contrast from a chart shot on the same roll.
    @ViewBuilder
    private func colorChartSection(_ calibration: DensityCalibration?) -> some View {
        let calibrated = calibration?.hasColorChartCalibration == true
        Divider()
            .padding(.vertical, 2)
        Button {
            store.beginColorCheckerCalibration()
        } label: {
            Label(calibrated ? "重新校准色卡" : "色卡校准…", systemImage: "checkerboard.rectangle")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .disabled(!store.canCalibrateColorChecker || store.spatialEditingMode == .colorChecker)
        .help("用本卷上拍摄的 24 色 ColorChecker 色卡，校准串色与三通道反差；结果可同步到整卷")

        if let calibration, calibrated {
            if let fit = calibration.colorChart {
                Label(
                    String(format: "色卡校准 · 平均色差 ΔE %.1f → %.1f", fit.uncalibratedMeanDeltaE, fit.meanDeltaE),
                    systemImage: "checkmark.seal.fill"
                )
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.success)
                .help(String(format: "拟合后最大色差 ΔE %.1f；只在同一胶片、灯源与相机设置下有效", fit.maxDeltaE))
            }
            AdjustmentSlider(
                title: "校准强度",
                value: (calibration.crosstalkStrength ?? 1) * 100,
                range: 0...100,
                display: String(format: "%.0f%%", (calibration.crosstalkStrength ?? 1) * 100),
                tint: AppTheme.accent,
                defaultValue: 100,
                set: { store.setColorChartStrength($0 / 100) }
            )
            HStack(spacing: 6) {
                Button("同步到本卷 \(store.selectedAssetRoll?.assets.count ?? 0) 张") {
                    store.synchronizeColorChartToCurrentRoll()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
                .help("只复制色卡校准并切换到 JNL 密度显影，各帧保留自己的 Dmin/Dmax")
                Spacer()
                Button("清除") {
                    store.clearColorChartCalibration()
                }
                .buttonStyle(.glass)
                .controlSize(.mini)
            }
        } else {
            Text("在本卷某一帧拍下色卡，即可校准胶片与相机的串色，让整卷颜色更准")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func densityBaseStatus(_ origin: DensityFilmBaseOrigin?) -> some View {
        let (title, symbol, color): (String, String, Color) = switch origin {
        case .manual: ("Dmin 手动", "checkmark.circle.fill", AppTheme.success)
        case .filmBorder: ("Dmin 片边", "wand.and.stars", AppTheme.secondaryLabel)
        case .roll: ("Dmin 同卷", "film.stack", AppTheme.accent)
        case .frameHighlight: ("Dmin 估计", "exclamationmark.triangle.fill", .orange)
        case nil: ("Dmin 自动", "wand.and.stars", AppTheme.secondaryLabel)
        }
        return Label(title, systemImage: symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
    }

    private func densityMaximumStatus(isManual: Bool, source: DensityMaximumSource?) -> some View {
        let corrected = !isManual && (source == .neutralHighlight || source == .chromaLimited)
        return Label(
            isManual ? "Dmax 手动" : (corrected ? "Dmax 去偏色" : "Dmax 自动"),
            systemImage: isManual ? "checkmark.circle.fill" : "wand.and.stars"
        )
        .font(.system(size: 10, weight: .medium))
        .foregroundStyle(isManual ? AppTheme.success : AppTheme.secondaryLabel)
        .help(
            corrected
                ? "画面最亮处是彩色高光（如晚霞），已改用中性高光或限制其偏色，避免整张偏色"
                : "画面中密度最高的区域作为白点"
        )
    }

    /// Explains where the automatic anchors came from and, without a film
    /// border, asks for a Dmin sample instead of silently guessing.
    @ViewBuilder
    private func densityAnchorNotes(
        profile: DensityDevelopmentProfile?,
        statistics: DensityStatistics?
    ) -> some View {
        // An invalid profile renders with the 0.14 fallback; its anchors
        // explain nothing on screen.
        if let profile, profile.isValid {
            densityAnchorDetails(profile: profile, statistics: statistics)
        }
    }

    @ViewBuilder
    private func densityAnchorDetails(
        profile: DensityDevelopmentProfile,
        statistics: DensityStatistics?
    ) -> some View {
        switch profile.filmBaseOrigin {
        case .frameHighlight:
            Label("未找到片边，片基按画面最亮处估计", systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            Text("暗部可能偏色或偏暗。请用“Dmin 片基”点选片边；本帧没有片边时，可在同卷带片边的画格取样后同步到本卷。")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        case .roll:
            Text("本帧没有片边，片基取自同卷 \(store.activeRollDensityReference?.contributingFrameCount ?? 0) 张带片边画格（自动参考，不写入手动标定）")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        case .manual, .filmBorder:
            EmptyView()
        }
        if !profile.usesManualMaximumDensity {
            switch statistics?.maximumDensitySource {
            case .neutralHighlight:
                Text("最亮处是彩色高光，白点已改用同样明亮的中性高光")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            case .chromaLimited:
                Text("最亮处是彩色高光且没有中性高光，已限制它对整张色彩的影响；可用“Dmax 片头”取样获得准确白点")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            default:
                EmptyView()
            }
        }
        if statistics != nil, statistics?.filmBaseSource == nil, profile.filmBaseOrigin != .manual {
            Text("旧版分析：点“重新分析色罩”可校验片边并识别彩色高光")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var filmStockSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("胶片型号")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityHidden(true)
            }

            Menu {
                Section("彩色负片") {
                    ForEach(store.filmStockProfiles.filter { $0.family == .colorNegative }) { profile in
                        filmStockButton(profile)
                    }
                }
                Section("黑白负片") {
                    ForEach(store.filmStockProfiles.filter { $0.family == .blackAndWhiteNegative }) { profile in
                        filmStockButton(profile)
                    }
                }
                Divider()
                Button {
                    store.clearSelectedFilmStock()
                } label: {
                    Label(
                        "未指定",
                        systemImage: store.selectedAssetRoll?.filmStock.isEmpty == true ? "checkmark.circle.fill" : "circle"
                    )
                }
                .help("不在文件名模板和导出的 XMP 中写入胶片型号")
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "film.stack")
                        .foregroundStyle(AppTheme.accent)
                    Text(
                        store.selectedFilmStockProfile?.name
                            ?? store.selectedAssetRoll.flatMap { $0.filmStock.isEmpty ? nil : $0.filmStock }
                            ?? "选择胶片型号"
                    )
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.label)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 32)
                .jnlGlass(cornerRadius: 9, interactive: true)
            }
            .menuStyle(.borderlessButton)
            .disabled(store.selectedAssetRoll == nil)
            .accessibilityLabel("当前胶片型号：\(store.selectedFilmStockProfile?.name ?? "未指定")")

            if let profile = store.selectedFilmStockProfile {
                Text(profile.summary)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.applySelectedFilmStockRecommendation()
                } label: {
                    Label(
                        store.selectedAssetCount > 1
                            ? "应用建议到 \(store.selectedAssetCount) 张"
                            : "应用型号建议",
                        systemImage: "wand.and.stars"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(store.selectedAsset == nil)
                .help("应用为该胶片准备的明暗、白平衡与三向调色起点")
            }
        }
    }

    private func filmStockButton(_ profile: FilmStockProfile) -> some View {
        Button {
            store.setSelectedFilmStock(profile.id)
        } label: {
            Label(
                profile.name,
                systemImage: store.selectedFilmStockProfile?.id == profile.id
                    ? "checkmark.circle.fill"
                    : "circle"
            )
        }
        .help(profile.summary)
    }

    private var geometrySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("方向与预览")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(rotationDescription)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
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

            if let adjustments = store.selectedAsset?.adjustments {
                HStack(alignment: .bottom, spacing: 8) {
                    // ±15° covers typical scans; the level tool can reach
                    // ±45°, so the slider widens to keep the value in range.
                    let straightenLimit = max(15, (abs(adjustments.resolvedStraightenDegrees) / 5).rounded(.up) * 5)
                    AdjustmentSlider(
                        title: "拉直",
                        value: adjustments.resolvedStraightenDegrees,
                        range: -straightenLimit...straightenLimit,
                        display: String(format: "%+.1f°", adjustments.resolvedStraightenDegrees),
                        defaultValue: 0,
                        set: store.setStraighten
                    )
                    Button {
                        store.beginStraightenLine()
                    } label: {
                        Image(systemName: "level")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(store.previewImage == nil || store.isRendering)
                    .help("沿地平线或垂直边缘画线自动拉直")
                    .accessibilityLabel("画线拉直")
                }
                AdjustmentSlider(
                    title: "垂直梯形",
                    value: adjustments.resolvedKeystoneVertical,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.resolvedKeystoneVertical * 100),
                    defaultValue: 0,
                    set: store.setKeystoneVertical
                )
                .help("正值加宽顶部，校正向上汇聚的竖线（相机未与底片平行）")
                AdjustmentSlider(
                    title: "水平梯形",
                    value: adjustments.resolvedKeystoneHorizontal,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.resolvedKeystoneHorizontal * 100),
                    defaultValue: 0,
                    set: store.setKeystoneHorizontal
                )
                .help("正值加高左侧，校正左右两边高度不一")
                Text("拉直顺时针为正；梯形校正修正翻拍时相机与底片不平行。校正后自动裁去空白区域，局部蒙版、取样点与画幅会一起变换。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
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
                .font(.system(size: 12, weight: .medium))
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

            Text("双击预览可在适合窗口与 2 倍放大之间切换，按 ⌥⌘0 查看实际像素。")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var developmentPresetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("显影预设")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.selectedAssetCount > 1 {
                    Label("\(store.selectedAssetCount) 张", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 10.5, weight: .semibold))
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
                if store.canDeleteActiveDevelopmentPreset {
                    Divider()
                    Button("重命名当前自定义预设…", systemImage: "pencil") {
                        store.renameActiveDevelopmentPresetWithPrompt()
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "camera.filters")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(store.activeDevelopmentPreset?.name ?? "选择显影外观")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.label)
                            .lineLimit(1)
                        Text(store.partiallyAppliedPresetID != nil
                             ? "LUT 不可用，已按无 LUT 套用"
                             : store.activeDevelopmentPreset?.summary ?? "调整后可存为个人预设")
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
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
                .font(.system(size: 10.5))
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
                    : store.partiallyAppliedPresetID == preset.id ? "exclamationmark.triangle" : "circle"
            )
        }
        .help(preset.summary)
    }

    private var filmAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("片基与画幅")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let analysis = store.filmAnalysis {
                    Label(
                        analysis.isManuallyAdjusted ? "手动画幅" : analysisHealth(analysis),
                        systemImage: analysis.isManuallyAdjusted ? "hand.draw.fill" : analysisHealthSymbol(analysis)
                    )
                        .font(.system(size: 11, weight: .medium))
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
                                .strokeBorder(Color.primary.opacity(0.20), lineWidth: 0.7)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动片基色")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.label)
                        Text("采样 \(analysis.filmBaseSampleCount) 点")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                    }
                    Spacer()
                    Text("\(Int((analysis.effectiveAperture.width * 100).rounded())) × \(Int((analysis.effectiveAperture.height * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }

                HStack {
                    Text("兼容信号端点")
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Text(
                        String(
                            format: "低 %.3f · 高 %.3f",
                            analysis.low.average,
                            analysis.high.average
                        )
                    )
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                }
                .font(.system(size: 11))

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
                    .font(.system(size: 11))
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
                .font(.system(size: 11))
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
                    .font(.system(size: 13, weight: .semibold))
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

            if let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    title: "曝光",
                    value: adjustments.exposure,
                    range: -2...2,
                    display: String(format: "%+.2f", adjustments.exposure),
                    defaultValue: FilmAdjustments().exposure,
                    set: store.setExposure
                )
                AdjustmentSlider(
                    title: "对比度",
                    value: adjustments.contrast,
                    range: -0.5...0.5,
                    display: String(format: "%+.0f", adjustments.contrast * 100),
                    defaultValue: FilmAdjustments().contrast,
                    set: store.setContrast
                )
                AdjustmentSlider(
                    title: "高光",
                    value: adjustments.highlights,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.highlights * 100),
                    defaultValue: FilmAdjustments().highlights,
                    set: store.setHighlights
                )
                AdjustmentSlider(
                    title: "阴影",
                    value: adjustments.shadows,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.shadows * 100),
                    defaultValue: FilmAdjustments().shadows,
                    set: store.setShadows
                )
                AdjustmentSlider(
                    title: "白色色阶",
                    value: adjustments.whites,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.whites * 100),
                    defaultValue: FilmAdjustments().whites,
                    set: store.setWhites
                )
                AdjustmentSlider(
                    title: "黑色色阶",
                    value: adjustments.blacks,
                    range: -1...1,
                    display: String(format: "%+.0f", adjustments.blacks * 100),
                    defaultValue: FilmAdjustments().blacks,
                    set: store.setBlacks
                )

                Text("白平衡")
                    .font(.system(size: 12.5, weight: .semibold))
                    .padding(.top, 3)

                AdjustmentSlider(
                    title: "色温",
                    value: adjustments.temperature,
                    range: -2_000...2_000,
                    display: String(format: "%+.0f", adjustments.temperature),
                    tint: LinearGradient(colors: [.blue, .white, .orange], startPoint: .leading, endPoint: .trailing),
                    defaultValue: FilmAdjustments().temperature,
                    set: store.setTemperature
                )
                AdjustmentSlider(
                    title: "色调",
                    value: adjustments.tint,
                    range: -100...100,
                    display: String(format: "%+.0f", adjustments.tint),
                    tint: LinearGradient(colors: [.green, .white, .pink], startPoint: .leading, endPoint: .trailing),
                    defaultValue: FilmAdjustments().tint,
                    set: store.setTint
                )
            }
        }
    }

    private var colorLabSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("色彩实验室")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    store.resetColorGrading()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.selectedAsset?.adjustments.resolvedColorGrading.isNeutral != false)
                .help("重置三向调色")
                .accessibilityLabel("重置三向调色")
            }

            if let adjustments = store.selectedAsset?.adjustments {
                let grading = adjustments.resolvedColorGrading
                HStack(spacing: 8) {
                    ForEach(TonalRange.allCases) { range in
                        TonalColorWheel(
                            title: range.title,
                            adjustment: grading[range],
                            isSelected: store.activeColorGradeRange == range,
                            select: { store.activeColorGradeRange = range },
                            set: { value in
                                store.activeColorGradeRange = range
                                store.setColorGrade(value, range: range)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity)

                Picker(
                    "精调范围",
                    selection: Binding(
                        get: { store.activeColorGradeRange },
                        set: { store.activeColorGradeRange = $0 }
                    )
                ) {
                    ForEach(TonalRange.allCases) { range in
                        Text(range.shortTitle).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .accessibilityLabel("三向调色精调范围")

                AdjustmentSlider(
                    title: "色相",
                    value: grading[store.activeColorGradeRange].hueDegrees,
                    range: 0...360,
                    display: String(format: "%.0f°", grading[store.activeColorGradeRange].hueDegrees),
                    tint: LinearGradient(
                        colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    set: { store.setColorGradeHue($0, range: store.activeColorGradeRange) }
                )
                AdjustmentSlider(
                    title: "强度",
                    value: grading[store.activeColorGradeRange].amount,
                    range: 0...1,
                    display: String(format: "%.0f", grading[store.activeColorGradeRange].amount * 100),
                    defaultValue: 0,
                    set: { store.setColorGradeAmount($0, range: store.activeColorGradeRange) }
                )
            }

            Divider().overlay(AppTheme.divider)

            let look = store.activeColorLook
            let unavailable = store.selectedColorLookUnavailable
            let lookName = look?.name ?? (unavailable ? "LUT 不可用" : "无 LUT")
            HStack {
                Text("3D LUT")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Text(look.map { "\($0.cube.size)³" } ?? (unavailable ? "不可用" : "关闭"))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            Menu {
                Button {
                    store.applyColorLook(nil)
                } label: {
                    Label(
                        "无 LUT",
                        systemImage: store.selectedAsset?.adjustments.colorLookID == nil ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                if store.customColorLooks.isEmpty {
                    Text("尚未导入 Cube LUT")
                } else {
                    ForEach(store.customColorLooks) { look in
                        Button {
                            store.applyColorLook(look.id)
                        } label: {
                            Label(
                                look.name,
                                systemImage: store.activeColorLook?.id == look.id
                                    ? "checkmark.circle.fill"
                                    : "circle"
                            )
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "cube.transparent")
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(lookName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.label)
                            .lineLimit(1)
                        Text(look?.sourceFilename ?? (unavailable ? "此图库中找不到所需的 LUT" : "导入标准 .cube 文件"))
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 38)
                .jnlGlass(cornerRadius: 9, interactive: true)
            }
            .menuStyle(.borderlessButton)
            .disabled(store.selectedAsset == nil)
            .accessibilityLabel("3D LUT：\(lookName)")

            if unavailable {
                Button("移除当前照片的失效引用") { store.removeUnavailableColorLook() }
                    .controlSize(.small)
                    .disabled(store.selectedSection == .trash)
            }

            HStack(spacing: 7) {
                Button {
                    store.importColorLookWithPanel()
                } label: {
                    Label("导入 .cube", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .help("导入 2 到 65 网格的 3D Cube LUT")

                Button(role: .destructive) {
                    store.deleteActiveColorLookWithConfirmation()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 22)
                }
                .disabled(store.activeColorLook == nil)
                .help("删除当前 LUT")
                .accessibilityLabel("删除当前 LUT")
            }
            .buttonStyle(.glass)
            .controlSize(.small)

            Text("调色与 LUT 只作用于主体画幅；保留齿孔时不会改变边框与齿孔颜色。")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var localCorrectionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("局部校正")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.spatialEditingMode == .neutralWhiteBalance || store.spatialEditingMode == .radialMask {
                    Button("完成") { store.finishSpatialEditing() }
                        .buttonStyle(.glassProminent)
                        .controlSize(.small)
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.beginNeutralWhiteBalanceSampling()
                } label: {
                    Label("取样白平衡", systemImage: "eyedropper")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(store.selectedAsset?.isConverted != true)
                .help("在大图主体画幅中点选有细节的中性灰或白色区域")

                Button {
                    store.addRadialLocalAdjustment()
                } label: {
                    Label("径向", systemImage: "circle.dotted")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(
                    store.selectedAsset?.isConverted != true || store.isAwaitingRelinkPreview
                        || (store.selectedAsset?.adjustments.resolvedLocalAdjustments.count ?? 0)
                            >= RadialLocalAdjustment.maximumCount
                )
                .help("添加一个可羽化的椭圆局部蒙版")
            }

            if let correction = store.selectedAsset?.adjustments.neutralWhiteBalance {
                VStack(alignment: .leading, spacing: 6) {
                    if store.neutralWhiteBalanceNeedsFlatFieldResampling {
                        Label(
                            store.flatFieldRowFixNeedsResampling
                                ? "平场方向已更正，这个白平衡取样需要重新取样，当前暂停使用"
                                : "这个白平衡取样属于其他平场状态，当前暂停使用；请重新取样",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Label("中性点已取样", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.success)
                        Spacer()
                        Button {
                            store.clearNeutralWhiteBalance()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                        .help("移除区域白平衡")
                        .accessibilityLabel("移除区域白平衡")
                    }
                    .font(.system(size: 11, weight: .medium))

                    AdjustmentSlider(
                        title: "校正强度",
                        value: correction.strength,
                        range: 0...1,
                        display: String(format: "%.0f", correction.strength * 100),
                        defaultValue: 1,
                        set: store.setNeutralWhiteBalanceStrength
                    )

                    Text(
                        String(
                            format: "位置 X %.1f%% · Y %.1f%% · 增益 %.2f / %.2f / %.2f",
                            correction.point.x * 100,
                            correction.point.y * 100,
                            correction.gains.red,
                            correction.gains.green,
                            correction.gains.blue
                        )
                    )
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .lineLimit(2)
                }
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            } else if store.spatialEditingMode == .neutralWhiteBalance {
                HStack(spacing: 7) {
                    Image(systemName: "scope")
                    Text("请在中央大图内点选中性区域")
                    Spacer()
                    Button("用画幅中心") {
                        store.sampleNeutralWhiteBalanceAtApertureCenter()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            }

            let entries = store.selectedAsset?.adjustments.resolvedLocalAdjustments ?? []
            if entries.isEmpty,
               store.selectedAsset?.adjustments.neutralWhiteBalance == nil,
               store.spatialEditingMode == .none {
                VStack(alignment: .leading, spacing: 8) {
                    Label("区域白平衡", systemImage: "eyedropper")
                        .font(.system(size: 12, weight: .semibold))
                    Text("在主体画幅内点选一块有细节的中性灰或白色区域，JNL 会计算 RGB 增益并可调整强度。")
                    Label("径向蒙版", systemImage: "circle.dotted")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.top, 4)
                    Text("每张最多 \(RadialLocalAdjustment.maximumCount) 个可羽化椭圆蒙版，单独调整曝光、对比度、饱和度与冷暖。可在大图上直接拖动中心和右下控制点。")
                    if store.selectedAsset?.isConverted != true {
                        Label("请先一键去色罩，再进行局部校正。", systemImage: "info.circle")
                            .foregroundStyle(.orange)
                            .padding(.top, 4)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 11)
            }
            if !entries.isEmpty {
                VStack(spacing: 5) {
                    ForEach(entries) { entry in
                        Button {
                            store.selectLocalAdjustment(entry.id)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: entry.isEnabled ? "circle.dotted" : "circle.slash")
                                    .foregroundStyle(
                                        store.selectedLocalAdjustmentID == entry.id
                                            ? AppTheme.accent
                                            : AppTheme.tertiaryLabel
                                    )
                                Text(entry.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(
                                    format: entry.tone.resolvedExposureModel == .linearV1 ? "%+.2f EV" : "旧版 %+.2f",
                                    entry.tone.exposure
                                ))
                                    .fontDesign(.monospaced)
                                    .foregroundStyle(AppTheme.tertiaryLabel)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(
                                store.selectedLocalAdjustmentID == entry.id
                                    ? AppTheme.accent.opacity(0.14)
                                    : AppTheme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isAwaitingRelinkPreview)
                        .accessibilityLabel("编辑\(entry.name)")
                    }
                }
            }

            if let entry = store.selectedLocalAdjustment {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Toggle("启用当前蒙版", isOn: Binding(
                            get: { entry.isEnabled },
                            set: store.setLocalAdjustmentEnabled
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        Spacer()
                        Button(role: .destructive) {
                            store.removeSelectedLocalAdjustment()
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }
                    .font(.system(size: 11, weight: .medium))

                    Text("蒙版几何")
                        .font(.system(size: 12, weight: .semibold))
                    AdjustmentSlider(
                        title: "中心 X",
                        value: entry.mask.center.x,
                        range: 0...1,
                        display: String(format: "%.0f", entry.mask.center.x * 100),
                        set: store.setLocalMaskCenterX
                    )
                    AdjustmentSlider(
                        title: "中心 Y",
                        value: entry.mask.center.y,
                        range: 0...1,
                        display: String(format: "%.0f", entry.mask.center.y * 100),
                        set: store.setLocalMaskCenterY
                    )
                    AdjustmentSlider(
                        title: "横向半径",
                        value: entry.mask.radiusX,
                        range: 0.015...1,
                        display: String(format: "%.0f", entry.mask.radiusX * 100),
                        set: store.setLocalMaskRadiusX
                    )
                    AdjustmentSlider(
                        title: "纵向半径",
                        value: entry.mask.radiusY,
                        range: 0.015...1,
                        display: String(format: "%.0f", entry.mask.radiusY * 100),
                        set: store.setLocalMaskRadiusY
                    )
                    AdjustmentSlider(
                        title: "羽化",
                        value: entry.mask.feather,
                        range: 0...1,
                        display: String(format: "%.0f", entry.mask.feather * 100),
                        defaultValue: RadialMask().feather,
                        set: store.setLocalMaskFeather
                    )

                    HStack {
                        Text("蒙版内调整")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Button("重置", action: store.resetLocalTone)
                            .controlSize(.small)
                            .disabled(entry.tone == LocalToneAdjustment())
                            .help("恢复默认影调并使用线性曝光，保留蒙版形状和位置")
                    }
                    let linear = entry.tone.resolvedExposureModel == .linearV1
                    AdjustmentSlider(
                        title: linear ? "曝光" : "曝光（旧版）",
                        value: entry.tone.exposure,
                        range: entry.tone.exposureRange,
                        display: String(format: linear ? "%+.2f EV" : "%+.2f", entry.tone.exposure),
                        defaultValue: LocalToneAdjustment().exposure,
                        onReset: store.resetLocalExposure,
                        set: store.setLocalExposure
                    )
                    AdjustmentSlider(
                        title: "对比度",
                        value: entry.tone.contrast,
                        range: -1...1,
                        display: String(format: "%+.0f", entry.tone.contrast * 100),
                        defaultValue: LocalToneAdjustment().contrast,
                        set: store.setLocalContrast
                    )
                    AdjustmentSlider(
                        title: "饱和度",
                        value: entry.tone.saturation,
                        range: -1...1,
                        display: String(format: "%+.0f", entry.tone.saturation * 100),
                        defaultValue: LocalToneAdjustment().saturation,
                        set: store.setLocalSaturation
                    )
                    AdjustmentSlider(
                        title: "冷暖",
                        value: entry.tone.temperature,
                        range: -1...1,
                        display: String(format: "%+.0f", entry.tone.temperature * 100),
                        tint: LinearGradient(colors: [.blue, .white, .orange], startPoint: .leading, endPoint: .trailing),
                        defaultValue: LocalToneAdjustment().temperature,
                        set: store.setLocalTemperature
                    )
                    AdjustmentSlider(
                        title: "绿 / 洋红",
                        value: entry.tone.tint,
                        range: -1...1,
                        display: String(format: "%+.0f", entry.tone.tint * 100),
                        tint: LinearGradient(colors: [.green, .white, .pink], startPoint: .leading, endPoint: .trailing),
                        defaultValue: LocalToneAdjustment().tint,
                        set: store.setLocalTint
                    )
                }
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            }

        }
    }

    // MARK: - Crop

    private var cropSection: some View {
        let crop = store.selectedAsset?.adjustments.crop
        let isEditing = store.spatialEditingMode == .crop
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("裁剪")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(cropSummary)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(store.selectedCropIsEffective ? AppTheme.accent : AppTheme.tertiaryLabel)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                ForEach(CropAspectPreset.allCases) { preset in
                    let isSelected = crop?.aspect == preset
                    Button {
                        store.setCropAspect(preset)
                    } label: {
                        Text(preset.shortTitle)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .frame(maxWidth: .infinity, minHeight: 22)
                    }
                    .buttonStyle(.glass)
                    .tint(isSelected ? AppTheme.accent : nil)
                    .controlSize(.small)
                    .disabled(!store.canEditCrop)
                    .help(preset == .original ? "保持画幅原有比例" : preset == .free ? "任意比例" : "裁剪为 \(preset.title)")
                    .accessibilityLabel("裁剪比例 \(preset.title)")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.toggleCropEditing()
                } label: {
                    Label(isEditing ? "完成裁剪" : "编辑裁剪", systemImage: isEditing ? "checkmark" : "crop")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(!store.canEditCrop && !isEditing)
                .help("在预览上拖动裁剪框（R）")

                Button {
                    store.toggleCropOrientation()
                } label: {
                    Image(systemName: crop?.orientation == .portrait ? "rectangle.portrait" : "rectangle")
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(!store.canEditCrop || crop == nil || crop?.aspect == .free || crop?.aspect == .square)
                .help("切换横向 / 竖向（X）")
                .accessibilityLabel("切换裁剪方向")

                Button {
                    store.resetCrop()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(crop == nil)
                .help("清除裁剪")
                .accessibilityLabel("清除裁剪")
            }

            Text(cropNote)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cropSummary: String {
        guard let crop = store.selectedAsset?.adjustments.crop, store.selectedCropIsEffective else { return "未裁剪" }
        guard let frame = store.cropFramePixelSize else { return crop.aspect.title }
        let rect = crop.resolvedRect(frameAspect: store.cropFrameAspect)
        return "\(crop.aspect.title) · \(Int((Double(frame.width) * rect.width).rounded())) × \(Int((Double(frame.height) * rect.height).rounded()))"
    }

    private var cropNote: String {
        guard let asset = store.selectedAsset, asset.isConverted else {
            return "一键去色罩后即可裁剪；裁剪框位于识别出的画幅内。"
        }
        if asset.adjustments.preserveSprockets {
            return "保留齿孔时，裁去的画面以边框色遮挡、片边与齿孔保留；关闭“保留齿孔”即输出裁剪后的画面。裁剪在拉直与梯形校正之后，导出一致。"
        }
        return "裁剪在拉直与梯形校正之后生效，导出与缩略图一致。按 R 进入裁剪，⏎ 完成，X 切换横竖。"
    }

    // MARK: - Dust removal

    private var dustSection: some View {
        @Bindable var store = store
        let spots = store.selectedAsset?.adjustments.resolvedHealSpots ?? []
        let detectedCount = spots.filter { $0.origin.isDetected }.count
        let isEditing = store.spatialEditingMode == .healSpots
        let hasInfrared = store.metadata.mayHaveInfraredChannel
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("除尘")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if !spots.isEmpty {
                    Label("\(spots.count) 处", systemImage: "bandage")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.toggleHealSpotEditing()
                } label: {
                    Label(isEditing ? "完成除尘" : "除尘画笔", systemImage: isEditing ? "checkmark" : "bandage")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
                .disabled(!store.canEditHealSpots && !isEditing)
                .help("点按灰尘或拖动涂抹划痕（Q）")

                Button {
                    store.detectDust()
                } label: {
                    HStack(spacing: 5) {
                        if store.isDetectingDust {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: hasInfrared ? "rays" : "sparkle.magnifyingglass")
                        }
                        Text(hasInfrared ? "红外除尘" : "自动检测")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .disabled(!store.canEditHealSpots || store.isDetectingDust)
                .help(hasInfrared
                    ? "用扫描文件的红外通道定位灰尘与划痕（类似 ICE），逐个修复为可编辑的除尘点"
                    : "在负片上检测明显的灰尘斑点；没有红外通道时较保守，请检查结果")
            }

            AdjustmentSlider(
                title: "画笔大小",
                value: log(store.healBrushRadius),
                range: log(0.001)...log(0.08),
                display: brushSizeDisplay(store.healBrushRadius),
                defaultValue: log(HealSpot.defaultRadius),
                set: { store.healBrushRadius = HealSpot.clampedRadius(exp($0)) }
            )
            .help("新除尘点的大小；除尘时按 [ 或 ] 调整")

            HStack {
                Text("新除尘点")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                Picker("新除尘点", selection: $store.healSpotMode) {
                    Text("修复").tag(HealSpotMode.heal)
                    Text("仿制").tag(HealSpotMode.clone)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 120)
            }
            .help("修复会匹配周围的明暗与颜色；仿制原样复制取样区域")

            AdjustmentSlider(
                title: "检测灵敏度",
                value: store.dustDetectionSensitivity,
                range: 0...1,
                display: String(format: "%.0f", store.dustDetectionSensitivity * 100),
                defaultValue: 0.5,
                set: { store.dustDetectionSensitivity = $0 }
            )

            if store.healProposalCount > 0 {
                VStack(alignment: .leading, spacing: 7) {
                    Label("\(store.healProposalCount) 处候选尚未修复", systemImage: "sparkle.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    Text("可见光检测分不清灰尘与细小高光。大图中橙色虚线圈是待审候选，点选可单独应用或删除。白色虚线圈标记已停用的修复点。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 7) {
                        Button("应用候选") { store.acceptHealProposals() }
                            .buttonStyle(.glassProminent)
                            .controlSize(.small)
                        Button("丢弃候选") { store.discardHealProposals() }
                            .buttonStyle(.glass)
                            .controlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 9)
            }

            if let spot = store.selectedHealSpot {
                selectedHealSpotPanel(spot)
            }

            if !spots.isEmpty {
                HStack(spacing: 7) {
                    Button("清除自动检测") {
                        store.removeHealSpots(detectedOnly: true)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(detectedCount == 0)
                    Button("清除全部", role: .destructive) {
                        store.removeHealSpots(detectedOnly: false)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                }
            }

            Text("点按灰尘自动寻找附近相似区域取样，拖动可涂抹划痕或发丝；拖动虚线圈手动选源。修复在负片线性数据上完成，随旋转、拉直、梯形与裁剪一起变换，预览、缩略图与导出一致。除尘点只属于当前画格，不进入预设和常规粘贴。")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func selectedHealSpotPanel(_ spot: HealSpot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(
                    spot.isStroke ? "笔刷 · \(spot.points.count) 点" : "除尘点",
                    systemImage: spot.origin == .infrared ? "rays" : (spot.isStroke ? "scribble" : "circle.dashed")
                )
                .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(spot.needsReview ? "候选" : !spot.isEnabled ? "已停用"
                     : spot.isSourceManual ? "手动取样" : spot.origin.isDetected ? "自动检测" : "自动取样")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                Button(role: .destructive) {
                    store.removeSelectedHealSpot()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("删除所选除尘点（⌫）")
                .accessibilityLabel("删除所选除尘点")
            }

            Toggle("应用此除尘点", isOn: Binding(
                get: { spot.isEnabled },
                set: { store.setSelectedHealSpotEnabled($0) }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.system(size: 11, weight: .medium))

            Picker("方式", selection: Binding(
                get: { spot.mode },
                set: { store.setSelectedHealSpotMode($0) }
            )) {
                Text("修复").tag(HealSpotMode.heal)
                Text("仿制").tag(HealSpotMode.clone)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.small)

            AdjustmentSlider(
                title: "半径",
                value: log(spot.radius),
                range: log(HealSpot.minimumRadius)...log(HealSpot.maximumRadius),
                display: brushSizeDisplay(spot.radius),
                set: { store.setSelectedHealSpotRadius(exp($0)) }
            )
            AdjustmentSlider(
                title: "羽化",
                value: spot.feather,
                range: 0...1,
                display: String(format: "%.0f", spot.feather * 100),
                defaultValue: HealSpot.defaultFeather,
                set: store.setSelectedHealSpotFeather
            )
            AdjustmentSlider(
                title: "不透明度",
                value: spot.opacity,
                range: 0...1,
                display: String(format: "%.0f", spot.opacity * 100),
                defaultValue: 1,
                set: store.setSelectedHealSpotOpacity
            )
            Button {
                store.repickSelectedHealSource()
            } label: {
                Label("自动选源", systemImage: "wand.and.rays")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .controlSize(.small)
            .help("重新自动寻找最相似的取样区域")
        }
        .padding(8)
        .jnlPanel(cornerRadius: 9)
    }

    /// Brush radius as an approximate pixel size on the full-resolution scan.
    private func brushSizeDisplay(_ radius: Double) -> String {
        let shortSide = Double(min(store.metadata.pixelWidth, store.metadata.pixelHeight))
        guard shortSide > 0 else { return String(format: "%.1f%%", radius * 100) }
        return "≈ \(max(1, Int((radius * shortSide).rounded()))) px"
    }

    private var skinProtectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("肤色保护")
                .font(.system(size: 13, weight: .semibold))
            if let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    title: "自动肤色保护",
                    value: adjustments.resolvedSkinProtection,
                    range: 0...1,
                    display: String(format: "%.0f", adjustments.resolvedSkinProtection * 100),
                    defaultValue: 0,
                    set: store.setSkinProtection
                )
                Text("肤色保护只在本机按像素色域判断，不做人脸识别；它保护局部色彩、三向调色和 LUT，不削弱局部曝光与对比度。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var sprocketSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("保留齿孔")
                    .font(.system(size: 13, weight: .semibold))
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
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Text("边框底色")
                    .font(.system(size: 12))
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
                                    store.selectedAsset?.adjustments.borderTone == tone ? AppTheme.accent : Color.primary.opacity(0.18),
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
        let straighten = store.selectedAsset?.adjustments.resolvedStraightenDegrees ?? 0
        let fine = straighten == 0 ? "" : String(format: " %+.1f°", straighten)
        return "\(degrees)°\(fine)\(flipped)"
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
        .font(.system(size: 11))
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

private extension TonalRange {
    var title: String {
        switch self {
        case .shadows: "阴影"
        case .midtones: "中间调"
        case .highlights: "高光"
        }
    }

    var shortTitle: String {
        switch self {
        case .shadows: "阴影"
        case .midtones: "中调"
        case .highlights: "高光"
        }
    }
}

private struct TonalColorWheel: View {
    @Environment(LibraryStore.self) private var store
    @GestureState private var drag: JNLStudio.DragSession<Void>?
    let title: String
    let adjustment: TonalColorAdjustment
    let isSelected: Bool
    let select: @MainActor @Sendable () -> Void
    let set: @MainActor @Sendable (TonalColorAdjustment) -> Void

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let diameter = min(proxy.size.width, proxy.size.height)
                let radius = diameter / 2
                let safe = adjustment.clamped
                let angle = safe.hueDegrees * .pi / 180
                let dotRadius = max(0, radius - 5) * safe.amount

                ZStack {
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                center: .center
                            )
                        )
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [.white, .white.opacity(0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: radius
                            )
                        )
                    Circle()
                        .fill(Color.black.opacity(0.16))
                    Circle()
                        .strokeBorder(
                            isSelected ? AppTheme.accent : Color.primary.opacity(0.20),
                            lineWidth: isSelected ? 2 : 0.7
                        )
                    Circle()
                        .fill(Color(hue: safe.hueDegrees / 360, saturation: safe.amount, brightness: 1))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.65), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 1, y: 1)
                        .offset(
                            x: cos(angle) * dotRadius,
                            y: sin(angle) * dotRadius
                        )
                }
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .editing($drag, in: store, startingAt: { _ in () }) { value, _ in
                            select()
                            let dx = value.location.x - radius
                            let dy = value.location.y - radius
                            let distance = sqrt(dx * dx + dy * dy)
                            var degrees = atan2(dy, dx) * 180 / .pi
                            if degrees < 0 { degrees += 360 }
                            set(
                                TonalColorAdjustment(
                                    hueDegrees: degrees,
                                    amount: min(1, max(0, distance / max(radius - 5, 1)))
                                )
                            )
                        }
                )
            }
            .aspectRatio(1, contentMode: .fit)

            Text(title)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.secondaryLabel)
        }
        .frame(maxWidth: .infinity)
        .onTapGesture(perform: select)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)调色轮")
        .accessibilityValue(
            "色相 \(Int(adjustment.clamped.hueDegrees.rounded())) 度，强度 \(Int((adjustment.clamped.amount * 100).rounded()))"
        )
        .accessibilityAdjustableAction { direction in
            var updated = adjustment.clamped
            switch direction {
            case .increment: updated.amount = min(1, updated.amount + 0.05)
            case .decrement: updated.amount = max(0, updated.amount - 0.05)
            @unknown default: break
            }
            select()
            set(updated)
        }
        .help("拖动选择 \(title)的色相与强度；也可使用下方滑杆精调")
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
                    .background(AppTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .font(.system(size: 11))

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
    /// Double-clicking the title restores this value, as in other photo apps.
    var defaultValue: Double?
    let onReset: (@MainActor @Sendable () -> Void)?
    let set: @MainActor @Sendable (Double) -> Void

    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        display: String,
        tint: S,
        defaultValue: Double? = nil,
        onReset: (@MainActor @Sendable () -> Void)? = nil,
        set: @escaping @MainActor @Sendable (Double) -> Void
    ) {
        self.title = title
        self.value = value
        self.range = range
        self.display = display
        self.tint = tint
        self.defaultValue = defaultValue
        self.onReset = onReset
        self.set = set
    }

    private var isModified: Bool {
        guard let defaultValue else { return false }
        return abs(value - defaultValue) > 0.0001
    }

    private func reset() {
        if let onReset { onReset() }
        else if let defaultValue { set(defaultValue) }
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                    .foregroundStyle(isModified ? AppTheme.label : AppTheme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: reset)
                    .help(defaultValue == nil ? title : "双击“\(title)”恢复默认值")
                Text(display)
                    .monospacedDigit()
                    .foregroundStyle(AppTheme.label)
                    .padding(.horizontal, 6)
                    .frame(minWidth: 54, minHeight: 18, alignment: .trailing)
                    .background(AppTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .onTapGesture(count: 2, perform: reset)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity)

            Slider(
                value: Binding(get: { value }, set: { newValue in set(newValue) }),
                in: range
            )
            .tint(tint)
            .controlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(display)
        }
    }
}

private extension AdjustmentSlider where S == Color {
    init(
        title: String,
        value: Double,
        range: ClosedRange<Double>,
        display: String,
        defaultValue: Double? = nil,
        onReset: (@MainActor @Sendable () -> Void)? = nil,
        set: @escaping @MainActor @Sendable (Double) -> Void
    ) {
        self.init(
            title: title,
            value: value,
            range: range,
            display: display,
            tint: Color.accentColor,
            defaultValue: defaultValue,
            onReset: onReset,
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
