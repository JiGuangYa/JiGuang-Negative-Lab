import JNLCore
import SwiftUI

private enum FilmStripSplitMode: String, CaseIterable, Identifiable {
    case automatic
    case manual

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "自动识别"
        case .manual: "手动调整"
        }
    }
}

private extension FilmStripFrameEdge {
    var title: String {
        switch self {
        case .left: "左边界"
        case .top: "上边界"
        case .right: "右边界"
        case .bottom: "下边界"
        }
    }
}

@MainActor
@Observable
private final class FilmStripSplitState {
    var mode: FilmStripSplitMode
    var axis: FilmStripAxis
    var frameCount: Int
    var leadingInset = 0.02
    var trailingInset = 0.02
    var crossInset = 0.0
    var gap = 0.012
    var frames: [FilmStripFrame]
    var selectedFrameNumber = 1
    var activeTemplateID: UUID?
    // Keep the preview axes when an edge edit detaches the layout from its template.
    var layoutCoordinates: FilmStripRAWCoordinates?

    init(draft: FilmStripSplitDraft) {
        let segmentation = draft.automaticSegmentation
        mode = segmentation.hasUsableFrames ? .automatic : .manual
        axis = segmentation.axis
        frameCount = draft.suggestedFrameCount
        frames = segmentation.hasUsableFrames
            ? FilmStripLayout.reindexed(segmentation.frames, axis: segmentation.axis)
            : FilmStripLayout.equalFrames(axis: segmentation.axis, count: draft.suggestedFrameCount)
    }

    func selectMode(_ newMode: FilmStripSplitMode, draft: FilmStripSplitDraft) {
        guard mode != newMode else { return }
        mode = newMode
        activeTemplateID = nil
        if newMode == .automatic, draft.automaticSegmentation.hasUsableFrames {
            layoutCoordinates = nil
            axis = draft.automaticSegmentation.axis
            frames = FilmStripLayout.reindexed(
                draft.automaticSegmentation.frames,
                axis: axis
            )
            frameCount = frames.count
            selectedFrameNumber = min(selectedFrameNumber, frames.count)
        } else if frames.isEmpty {
            regenerateEqualFrames()
        }
    }

    func setAxis(_ value: FilmStripAxis) {
        guard axis != value else { return }
        axis = value
        mode = .manual
        activeTemplateID = nil
        regenerateEqualFrames()
    }

    func setFrameCount(_ value: Int) {
        frameCount = min(24, max(2, value))
        mode = .manual
        activeTemplateID = nil
        selectedFrameNumber = min(selectedFrameNumber, frameCount)
        regenerateEqualFrames()
    }

    func setEqualLayoutParameter(_ keyPath: ReferenceWritableKeyPath<FilmStripSplitState, Double>, to value: Double) {
        self[keyPath: keyPath] = value
        mode = .manual
        activeTemplateID = nil
        regenerateEqualFrames()
    }

    func apply(_ template: FilmStripTemplate, to draft: FilmStripSplitDraft) {
        guard template.hasUsableLayout else { return }
        mode = .manual
        axis = template.axis
        frameCount = template.frames.count
        frames = template.frames(for: draft.previewRAWCoordinates)
        layoutCoordinates = template.rawCoordinates.map { draft.previewRAWCoordinates ?? $0 }
        selectedFrameNumber = min(selectedFrameNumber, frames.count)
        activeTemplateID = template.id
    }

    func moveSelectedEdge(_ edge: FilmStripFrameEdge, to position: Double) {
        move(edge, of: selectedFrameNumber, to: position)
    }

    func move(_ edge: FilmStripFrameEdge, of frameNumber: Int, to position: Double) {
        selectedFrameNumber = min(frames.count, max(1, frameNumber))
        mode = .manual
        activeTemplateID = nil
        frames = FilmStripLayout.movingEdge(
            in: frames,
            axis: axis,
            frameNumber: selectedFrameNumber,
            edge: edge,
            to: position,
            minimumGap: 0.002
        )
    }

    func edgeValue(_ edge: FilmStripFrameEdge) -> Double {
        guard let frame = frames.first(where: { $0.index == selectedFrameNumber }) else { return 0 }
        return switch edge {
        case .left: frame.crop.x
        case .top: frame.crop.maxY
        case .right: frame.crop.maxX
        case .bottom: frame.crop.y
        }
    }

    private func regenerateEqualFrames() {
        layoutCoordinates = nil
        frames = FilmStripLayout.equalFrames(
            axis: axis,
            count: frameCount,
            leadingInset: leadingInset,
            trailingInset: trailingInset,
            crossInset: crossInset,
            gap: gap
        )
    }
}

struct FilmStripSplitView: View {
    @Environment(LibraryStore.self) private var store
    let draft: FilmStripSplitDraft
    @State private var state: FilmStripSplitState

    init(draft: FilmStripSplitDraft) {
        self.draft = draft
        state = FilmStripSplitState(draft: draft)
    }

    private var canCommit: Bool {
        FilmStripLayout.isUsable(state.frames, axis: state.axis)
    }

    private var activeTemplate: FilmStripTemplate? {
        guard let id = state.activeTemplateID else { return nil }
        return store.allFilmStripTemplates.first(where: { $0.id == id })
    }

    private var activeTemplateName: String? { activeTemplate?.name }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(AppTheme.divider)

            HStack(spacing: 0) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider().overlay(AppTheme.divider)

                controls
                    .frame(width: 304)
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
                    .accessibilityLabel("当前分帧布局将应用到所选 \(draft.targetCount) 张长条")
            }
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
                image: draft.previewImage,
                pixelSize: draft.previewPixelSize,
                axis: state.axis,
                frames: $state.frames,
                selectedFrameNumber: $state.selectedFrameNumber,
                onMoveEdge: { frameNumber, edge, position in
                    state.move(edge, of: frameNumber, to: position)
                }
            )
            .padding(20)

            Label("点选画格后可直接拖动四边；原片保持不变，导出时才全尺寸渲染。", systemImage: "lock.shield")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
                .accessibilityLabel("可拖动分帧边界，原片不会被修改")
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
            VStack(alignment: .leading, spacing: 15) {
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

                if state.mode == .automatic {
                    automaticSummary
                } else {
                    equalLayoutControls
                }

                Divider().overlay(AppTheme.divider)
                preciseFrameControls
            }
            .padding(16)
        }
        .background(.thinMaterial)
    }

    private var templateControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("分帧模板")
                .font(.system(size: 12, weight: .medium))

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
                                Menu(template.name) {
                                    Button("应用模板") { state.apply(template, to: draft) }
                                    Button("删除模板…", role: .destructive) {
                                        store.deleteFilmStripTemplateWithConfirmation(template.id)
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    Label(activeTemplateName ?? "选择模板", systemImage: "square.grid.3x3.square")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.glass)
                .frame(maxWidth: .infinity, minHeight: 32)
                .accessibilityLabel(activeTemplateName.map { "当前分帧模板，\($0)" } ?? "选择分帧模板")

                Button {
                    if let template = store.saveFilmStripTemplateWithPrompt(
                        axis: state.axis,
                        frames: state.frames
                    ) {
                        state.activeTemplateID = template.id
                        state.layoutCoordinates = template.rawCoordinates
                    }
                } label: {
                    Image(systemName: "plus.square.on.square")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .help("存储当前布局为模板")
                .accessibilityLabel("存储当前分帧布局为模板")
                .disabled(!canCommit)
            }

            if let activeTemplate, activeTemplate.rawCoordinates == nil, !draft.rawCoordinates.isEmpty {
                Text("此模板未记录 RAW 方向，首尾可能相反，请核对预览中的画格边界。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func templateButton(_ template: FilmStripTemplate) -> some View {
        Button {
            state.apply(template, to: draft)
        } label: {
            Label(
                template.name,
                systemImage: state.activeTemplateID == template.id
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
                    in: 2...24
                ) {
                    Text("\(state.frameCount)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                .labelsHidden()
                Text("\(state.frameCount) 格")
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(width: 38, alignment: .trailing)
            }

            equalLayoutSlider("起始留边", keyPath: \.leadingInset, range: 0...0.18)
            equalLayoutSlider("结尾留边", keyPath: \.trailingInset, range: 0...0.18)
            equalLayoutSlider("横向留边", keyPath: \.crossInset, range: 0...0.16)
            equalLayoutSlider("帧间隔", keyPath: \.gap, range: 0...0.08)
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
                Text(title)
                Spacer()
                Text(String(format: "%.1f%%", value * 100))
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
                .frame(width: 82)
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

    private func edgeSlider(_ edge: FilmStripFrameEdge) -> some View {
        let value = state.edgeValue(edge)
        return VStack(spacing: 4) {
            HStack {
                Text(edge.title)
                Spacer()
                Text(String(format: "%.1f%%", value * 100))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            .font(.system(size: 11, weight: .medium))
            Slider(
                value: Binding(
                    get: { state.edgeValue(edge) },
                    set: { state.moveSelectedEdge(edge, to: $0) }
                ),
                in: 0...1,
                step: 0.001
            )
            .tint(AppTheme.accent)
            .accessibilityLabel("第 \(state.selectedFrameNumber) 格\(edge.title)")
            .accessibilityValue(String(format: "%.1f%%", value * 100))
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if draft.replacingFrameCount > 0 {
                Label("将替换现有 \(draft.replacingFrameCount) 个画格", systemImage: "arrow.triangle.2.circlepath")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.orange)
            } else if draft.isBatch {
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
                // Map the original rectangles once per target in a mixed batch.
                let template = activeTemplate
                store.commitFilmStripFrames(
                    sourceAssetIDs: draft.targetSourceAssetIDs,
                    axis: state.axis,
                    frames: template?.frames ?? state.frames,
                    rawCoordinates: template?.rawCoordinates ?? state.layoutCoordinates
                )
            } label: {
                let total = state.frames.count * draft.targetCount
                Label(
                    draft.isBatch ? "创建 \(total) 个画格" : "创建 \(state.frames.count) 个画格",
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
                    let rect = displayRect(frame.crop, imageSize: imageSize, origin: origin)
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
                    let rect = displayRect(selected.crop, imageSize: imageSize, origin: origin)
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
                .onChanged { value in
                    let normalized: Double
                    switch edge {
                    case .left, .right:
                        normalized = (value.location.x - origin.x) / max(1, imageSize.width)
                    case .top, .bottom:
                        normalized = 1 - (value.location.y - origin.y) / max(1, imageSize.height)
                    }
                    onMoveEdge(frameNumber, edge, normalized)
                }
        )
        .help("拖动第 \(frameNumber) 格\(edge.title)")
        .accessibilityLabel("第 \(frameNumber) 格\(edge.title)拖动柄")
        .accessibilityHint("可拖动，也可使用右侧\(edge.title)滑杆精确调整")
    }

    private func displayRect(
        _ crop: NormalizedRect,
        imageSize: CGSize,
        origin: CGPoint
    ) -> CGRect {
        let displayCrop = crop.verticallyFlipped()
        return CGRect(
            x: origin.x + imageSize.width * displayCrop.x,
            y: origin.y + imageSize.height * displayCrop.y,
            width: imageSize.width * displayCrop.width,
            height: imageSize.height * displayCrop.height
        )
    }

    private func fittedSize(source: CGSize, inside available: CGSize) -> CGSize {
        guard source.width > 0, source.height > 0 else { return available }
        let scale = min(available.width / source.width, available.height / source.height)
        return CGSize(width: source.width * scale, height: source.height * scale)
    }
}
