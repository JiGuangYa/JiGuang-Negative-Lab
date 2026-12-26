import JNLStudio
import JNLCore
import SwiftUI

struct FilmStripSplitView: View {
    @Environment(LibraryStore.self) private var store
    let draft: FilmStripSplitDraft
    @State private var state: FilmStripSplitState

    init(draft: FilmStripSplitDraft) {
        self.draft = draft
        state = FilmStripSplitState(draft: draft)
    }

    private var canCommit: Bool {
        state.canCommit
    }

    private var perStrip: Bool { state.batchMode == .automaticPerStrip }

    private var batchHint: String {
        L10n.catalogueTitle("split.batchAutoHint", fallback: "每张长条单独识别画格。未识别到稳定画格的长条将保留原样。")
    }

    private var activeTemplate: FilmStripTemplate? {
        state.activeTemplate(in: store.allFilmStripTemplates)
    }

    private var activeTemplateName: String? { activeTemplate.map { L10n.text($0.name) } }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.divider)

            HStack(spacing: 0) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider().overlay(AppTheme.divider)

                controls
                    .frame(width: CGFloat(304).withText)
            }

            Divider().overlay(AppTheme.divider)
            footer
        }
        .frame(width: 980, height: 680)
        .background(AppTheme.canvas)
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
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .lineLimit(1)
            }

            Spacer()
            if draft.isBatch {
                Label("批量 \(draft.targetCount) 张", systemImage: "square.stack.3d.up.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .jnlGlass(cornerRadius: 14)
                    .accessibilityLabel(perStrip ? Text(state.commitTitle(for: draft))
                                                 : Text("当前分帧布局将应用到所选 \(draft.targetCount) 张长条"))
            }
            detectionBadge
            GuideButton("strips")
        }
        .padding(.horizontal, 18)
        .frame(height: 66)
        .background(.ultraThinMaterial)
    }

    // jnl-feature: split.confidence
    private var detectionBadge: some View {
        let usable = draft.automaticSegmentation.hasUsableFrames
        let confidence = Int((draft.automaticSegmentation.confidence * 100).rounded())
        return Label(
            usable ? L10n.text("识别 %@ 格 · %@%", draft.automaticSegmentation.frames.count, confidence) : L10n.text("未稳定识别 · 需检查"),
            systemImage: usable ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
        )
        .font(.system(size: 12, weight: .semibold))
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
                image: draft.previewImage.nsImage,
                pixelSize: draft.previewPixelSize,
                axis: state.axis,
                frames: $state.frames,
                selectedFrameNumber: $state.selectedFrameNumber,
                onMoveEdge: { frameNumber, edge, position in
                    state.move(edge, of: frameNumber, to: position)
                }
            )
            .padding(20)

            Label(perStrip ? batchHint : L10n.text("点选画格后可直接拖动四边；原片保持不变，导出时才全尺寸渲染。"), systemImage: "lock.shield")
                .font(.system(size: 11))
                .foregroundStyle(perStrip ? AppTheme.secondaryLabel : AppTheme.tertiaryLabel)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityLabel(perStrip ? batchHint : L10n.text("可拖动分帧边界，原片不会被修改"))
        }
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.30), AppTheme.canvas.opacity(0.94)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    // jnl-feature: split.mode
    private var controls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 15) {
                // jnl-feature: split.batch-auto
                if draft.isBatch {
                    let title = L10n.catalogueTitle("split.batch-auto", fallback: "批量分割方式")
                    VStack(alignment: .leading, spacing: 7) {
                        Text(title)
                            .font(.system(size: 12, weight: .semibold))
                        Picker(title, selection: Binding(
                            get: { state.batchMode },
                            set: { state.setBatchMode($0, draft: draft) }
                        )) {
                            ForEach(FilmStripBatchMode.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                    }
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("分割方式")
                        .font(.system(size: 12, weight: .semibold))
                    Picker(
                        "分割方式",
                        selection: Binding(
                            get: { state.mode },
                            set: { state.selectMode($0, draft: draft) }
                        )
                    ) {
                        ForEach(FilmStripSplitMode.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                templateControls

                if perStrip {
                    Text(L10n.catalogueTitle("split.batchAutoEdit", fallback: "调整边界或应用模板会切换回共用当前布局。"))
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state.mode == .automatic {
                    automaticSummary
                } else {
                    equalLayoutControls
                }

                if !state.frames.isEmpty {
                    Divider().overlay(AppTheme.divider)
                    preciseFrameControls
                }
            }
            .padding(16)
        }
        .background(.thinMaterial)
    }

    // jnl-feature: split.templates
    // jnl-feature: split.save
    private var templateControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("分帧模板")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                // jnl-feature: split.import-templates
                Button {
                    store.perform(.importTemplates)
                } label: {
                    Label(L10n.catalogueTitle("split.import", fallback: "导入"), systemImage: "square.and.arrow.down")
                }
                .disabled(!store.canPerform(.importTemplates))
                .help(L10n.catalogueTitle("command.importTemplates", fallback: "导入分帧模板…"))
                // jnl-feature: split.export-template
                Button {
                    if let template = activeTemplate { store.perform(.exportTemplate(template.id)) }
                } label: {
                    Label(L10n.catalogueTitle("split.export", fallback: "导出"), systemImage: "square.and.arrow.up")
                }
                .disabled(activeTemplate.map { !store.canPerform(.exportTemplate($0.id)) } ?? true)
                .help(L10n.catalogueTitle("command.exportTemplate", fallback: "导出分帧模板…"))
            }
            .buttonStyle(.glass)
            .textControlSize(.small)

            HStack(spacing: 8) {
                Menu {
                    Section("内置") {
                        ForEach(store.builtInFilmStripTemplates) { template in
                            templateButton(template)
                        }
                    }
                    Section("我的模板") {
                        if store.customFilmStripTemplates.isEmpty {
                            Text("尚无自定义模板")
                        } else {
                            ForEach(store.customFilmStripTemplates) { template in
                                Menu(L10n.text(template.name)) {
                                    Button("应用模板") { store.perform(.applyTemplate(template.id), stripState: state) }
                                    // jnl-feature: split.delete
                                    Button("删除模板…", role: .destructive) {
                                        store.perform(.deleteTemplate(template.id))
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Label(activeTemplateName ?? L10n.text("选择模板"), systemImage: "square.grid.3x3.square")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity, minHeight: 32)
                .accessibilityLabel(activeTemplateName.map { "当前分帧模板，\($0)" } ?? "选择分帧模板")

                Button {
                    state.saveTemplate(in: store)
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .help("存储当前布局为模板")
                .accessibilityLabel("存储当前分帧布局为模板")
                .disabled(!canCommit || state.frames.isEmpty)
            }

            // jnl-feature: split.recommend-template
            if let suggestion = store.recommendedFilmStripTemplate(for: draft), suggestion.id != activeTemplate?.id {
                HStack(spacing: 6) {
                    Text(verbatim: String(format: L10n.catalogueTitle("split.recommended", fallback: "推荐：%@"), suggestion.name))
                        .font(.callout)
                        .lineLimit(1)
                        .help(suggestion.name)
                    Spacer(minLength: 0)
                    Button(L10n.catalogueTitle("split.apply", fallback: "应用")) {
                        store.perform(.applyTemplate(suggestion.id), stripState: state)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .fixedSize()
                }
                .padding(.leading, 10)
                .padding([.vertical, .trailing], 5)
                .jnlPanel(cornerRadius: 10)
            }

            if state.needsOrientationWarning(for: draft, in: store.allFilmStripTemplates) {
                Text("此模板未记录 RAW 方向，首尾可能相反，请核对预览中的画格边界。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func templateButton(_ template: FilmStripTemplate) -> some View {
        Button {
            store.perform(.applyTemplate(template.id), stripState: state)
        } label: {
            Label(
                L10n.text(template.name),
                systemImage: activeTemplate?.id == template.id
                    ? "checkmark.circle.fill"
                    : "circle"
            )
        }
    }

    private var automaticSummary: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(
                draft.automaticSegmentation.hasUsableFrames
                    ? "可直接拖动蓝色边界校正"
                    : "请切换到手动调整",
                systemImage: draft.automaticSegmentation.hasUsableFrames
                    ? "viewfinder"
                    : "slider.horizontal.3"
            )
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(
                draft.automaticSegmentation.hasUsableFrames
                    ? AppTheme.secondaryLabel
                    : Color.orange
            )

            Text("识别结果是起点；拖动任意一边后会自动转为手动调整，并保留其他画格不变。")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(11)
        .jnlPanel(cornerRadius: 10)
    }

    // jnl-feature: split.axis
    // jnl-feature: split.count
    // jnl-feature: split.leading
    // jnl-feature: split.trailing
    // jnl-feature: split.cross
    // jnl-feature: split.gap
    private var equalLayoutControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 7) {
                Text("长条方向")
                    .font(.system(size: 12, weight: .medium))
                Picker(
                    "长条方向",
                    selection: Binding(get: { state.axis }, set: { state.setAxis($0) })
                ) {
                    Text("横向").tag(FilmStripAxis.horizontal)
                    Text("竖向").tag(FilmStripAxis.vertical)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
            }

            HStack {
                Text("画格数量")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Stepper(
                    value: Binding(get: { state.frameCount }, set: { state.setFrameCount($0) }),
                    in: StudioOptions.stripCounts
                ) {
                    Text("\(state.frameCount)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .labelsHidden()
                Text("\(state.frameCount) 格")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(width: CGFloat(38).withText, alignment: .trailing)
            }

            equalLayoutSlider("起始留边", keyPath: \.leadingInset, range: StudioOptions.stripInsets)
            equalLayoutSlider("结尾留边", keyPath: \.trailingInset, range: StudioOptions.stripInsets)
            equalLayoutSlider("横向留边", keyPath: \.crossInset, range: StudioOptions.stripCrossInsets)
            equalLayoutSlider("帧间隔", keyPath: \.gap, range: StudioOptions.stripGaps)
        }
    }

    private func equalLayoutSlider(
        _ title: String,
        keyPath: ReferenceWritableKeyPath<FilmStripSplitState, Double>,
        range: ClosedRange<Double>
    ) -> some View {
        let value = state[keyPath: keyPath]
        return VStack(spacing: 4) {
            HStack {
                Text(L10n.text(title))
                Spacer()
                Text(AdjustmentControlSpec.Format.fraction.display(value))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            .font(.system(size: 11, weight: .medium))
            Slider(
                value: Binding(
                    get: { state[keyPath: keyPath] },
                    set: { state.setEqualLayoutParameter(keyPath, to: $0) }
                ),
                in: range
            )
            .tint(AppTheme.accent)
        }
    }

    // jnl-feature: split.select
    private var preciseFrameControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("画格精细边界", systemImage: "rectangle.dashed")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Picker(
                    "正在调整的画格",
                    selection: $state.selectedFrameNumber
                ) {
                    ForEach(state.frames) { frame in
                        Text("第 \(frame.index) 格").tag(frame.index)
                    }
                }
                .labelsHidden()
                .frame(width: CGFloat(82).withText)
            }

            ForEach(FilmStripFrameEdge.allCases) { edge in
                edgeSlider(edge)
            }

            Text("边界滑杆是拖动操作的键盘与 VoiceOver 替代方式；相邻画格不会交叉。")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: split.left
    // jnl-feature: split.top
    // jnl-feature: split.right
    // jnl-feature: split.bottom
    private func edgeSlider(_ edge: FilmStripFrameEdge) -> some View {
        let value = state.edgeValue(edge)
        return VStack(spacing: 4) {
            HStack {
                Text(edge.title)
                Spacer()
                Text(AdjustmentControlSpec.Format.fraction.display(value))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            .font(.system(size: 11, weight: .medium))
            Slider(
                value: Binding(
                    get: { state.edgeValue(edge) },
                    set: { state.moveSelectedEdge(edge, to: $0) }
                ),
                in: StudioOptions.stripEdges,
                step: StudioOptions.stripEdgeStep
            )
            .tint(AppTheme.accent)
            .accessibilityLabel("第 \(state.selectedFrameNumber) 格\(edge.title)")
            .accessibilityValue(AdjustmentControlSpec.Format.fraction.display(value))
        }
    }

    // jnl-feature: split.replace
    // jnl-feature: split.batch
    // jnl-feature: split.create
    private var footer: some View {
        HStack(spacing: 10) {
            if perStrip && draft.replacingFrameCount > 0 {
                Label(L10n.catalogueTitle("split.batchAutoReplace", fallback: "仅替换识别成功的长条的现有画格"),
                      systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.orange)
            } else if draft.replacingFrameCount > 0 {
                Label("将替换现有 \(draft.replacingFrameCount) 个画格", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.orange)
            } else if draft.isBatch && !perStrip {
                Label("同一布局应用到 \(draft.targetCount) 张长条", systemImage: "square.stack.3d.up")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Spacer()
            Button("取消") {
                store.cancelFilmStripSplit()
            }
            .buttonStyle(.glass)
            .keyboardShortcut(.cancelAction)

            Button {
                state.commit(draft, in: store)
            } label: {
                Label(
                    state.commitTitle(for: draft),
                    systemImage: "rectangle.stack.badge.plus"
                )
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
    @GestureState private var grab: CGSize?
    private static let coordinateSpaceName = "JNLFilmStripSplitPreview"

    let image: NSImage
    let pixelSize: CGSize
    let axis: FilmStripAxis
    @Binding var frames: [FilmStripFrame]
    @Binding var selectedFrameNumber: Int
    let onMoveEdge: (Int, FilmStripFrameEdge, Double) -> Void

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
                    .accessibilityLabel("长条底片分帧预览")

                ForEach(frames) { frame in
                    let rect = FilmStripSplitState.displayRect(frame.crop, imageSize: imageSize, origin: origin)
                    Button {
                        selectedFrameNumber = frame.index
                    } label: {
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(AppTheme.accent.opacity(frame.index == selectedFrameNumber ? 0.12 : 0.055))
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(
                                    frame.index == selectedFrameNumber ? Color.white : AppTheme.accent,
                                    lineWidth: frame.index == selectedFrameNumber ? 2.5 : 1.5
                                )
                            if rect.width >= 30, rect.height >= 30 {
                                Text("\(frame.index)")
                                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                                    .frame(minWidth: 22, minHeight: 22)
                                    .background(AppTheme.accent, in: Circle())
                                    .padding(6)
                            }
                        }
                        .frame(width: rect.width, height: rect.height)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .offset(x: rect.minX, y: rect.minY)
                    .accessibilityLabel("第 \(frame.index) 个画格")
                    .accessibilityAddTraits(frame.index == selectedFrameNumber ? .isSelected : [])
                }

                if let selected = frames.first(where: { $0.index == selectedFrameNumber }) {
                    let rect = FilmStripSplitState.displayRect(selected.crop, imageSize: imageSize, origin: origin)
                    ForEach(FilmStripFrameEdge.allCases) { edge in
                        resizeHandle(
                            edge: edge,
                            frameNumber: selected.index,
                            rect: rect,
                            imageSize: imageSize,
                            origin: origin
                        )
                    }
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .coordinateSpace(.named(Self.coordinateSpaceName))
        }
    }

    // jnl-feature: split.drag
    private func resizeHandle(
        edge: FilmStripFrameEdge,
        frameNumber: Int,
        rect: CGRect,
        imageSize: CGSize,
        origin: CGPoint
    ) -> some View {
        let verticalEdge = edge == .left || edge == .right
        let center: CGPoint = switch edge {
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        }

        return ZStack {
            Color.clear
            Capsule()
                .fill(.white)
                .overlay(Capsule().strokeBorder(AppTheme.accent, lineWidth: 2))
                .frame(width: verticalEdge ? 8 : 34, height: verticalEdge ? 34 : 8)
                .shadow(color: .black.opacity(0.38), radius: 3, y: 1)
        }
        .frame(width: verticalEdge ? 24 : 44, height: verticalEdge ? 44 : 24)
        .contentShape(Rectangle())
        .position(center)
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.coordinateSpaceName))
                .updating($grab) { value, grab, _ in
                    // The edge keeps its distance to the pointer.
                    let offset = grab ?? CGSize(width: center.x - value.startLocation.x, height: center.y - value.startLocation.y)
                    grab = offset
                    let point = CGPoint(x: value.location.x + offset.width, y: value.location.y + offset.height)
                    onMoveEdge(frameNumber, edge, edge.position(at: point, imageSize: imageSize, origin: origin))
                }
        )
        .help("拖动第 \(frameNumber) 格\(edge.title)")
        .accessibilityLabel("第 \(frameNumber) 格\(edge.title)拖动柄")
        .accessibilityHint("可拖动，也可使用右侧\(edge.title)滑杆精确调整")
    }

    private func fittedSize(source: CGSize, inside available: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return available }
        let scale = min(available.width / source.width, available.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}
