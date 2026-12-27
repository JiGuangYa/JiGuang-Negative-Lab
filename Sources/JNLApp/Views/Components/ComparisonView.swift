import AppKit
import JNLCore
import JNLStudio
import SwiftUI

/// The preview while the selected photo is compared with its original, a
/// snapshot, a preset or another photo.
// jnl-feature: compare.stage
struct ComparisonStage: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    @State private var current = PaneZoom()
    @State private var other = PaneZoom()
    @State private var divider: CGFloat = 0.5
    @State private var referenceImage: StudioImage?
    @State private var referenceID: UUID?
    @State private var isLoading = false
    @State private var failed = false
    @State private var stageSize = CGSize.zero
    @GestureState private var gestureStart: PaneZoom?
    @GestureState private var dividerStart: CGFloat?

    private var isLinked: Bool { store.comparison?.isLinked != false || store.comparisonLayout != .sideBySide }
    private var isSwapped: Bool { store.comparison?.isSwapped == true }
    private var layout: ComparisonLayout { store.comparisonLayout ?? .wipe }
    private var referenceFirst: Bool { store.comparisonShowsReferenceFirst }

    private var currentRender: ComparisonRender? {
        store.selectedAsset.flatMap { store.comparisonRender(nil, for: $0) }
    }

    private var referenceRender: ComparisonRender? {
        guard let asset = store.selectedAsset, let reference = store.comparisonReference else { return nil }
        return store.comparisonRender(reference, for: asset)
    }

    var body: some View {
        ZStack {
            GeometryReader { proxy in
                switch layout {
                case .sideBySide:
                    HStack(spacing: 1) {
                        pane(isReference: referenceFirst, size: CGSize(width: (proxy.size.width - 1) / 2, height: proxy.size.height))
                        pane(isReference: !referenceFirst, size: CGSize(width: (proxy.size.width - 1) / 2, height: proxy.size.height))
                    }
                case .wipe:
                    wipe(size: proxy.size)
                case .flip:
                    pane(isReference: isSwapped, size: proxy.size)
                        .onTapGesture { store.comparison?.isSwapped.toggle() }
                }
            }
            VStack {
                Spacer()
                bar
            }
            .padding(14)
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { stageSize = $0 }
        .task(id: referenceRender) { await loadReference() }
        .onChange(of: store.comparison?.reference) { _, _ in resetZoom() }
        .onChange(of: store.actualPixelsRequest) { _, _ in toggleZoom(actualPixels: true) }
        .onChange(of: store.zoomToggleRequest) { _, _ in toggleZoom(actualPixels: false) }
    }

    private func loadReference() async {
        guard let render = referenceRender else {
            referenceImage = nil
            return
        }
        if referenceID != render.asset.id { referenceImage = nil }
        isLoading = true
        defer { if !Task.isCancelled { isLoading = false } }
        do {
            // Turning or cropping repeats quickly; draw the last state only.
            if referenceImage != nil { try await Task.sleep(for: .milliseconds(80)) }
            let edge = PreviewQuality.current(in: store.platform.defaults).maxDimension
            let image = try await store.comparisonImage(render, maxDimension: edge)
            guard !Task.isCancelled else { return }
            referenceImage = image
            referenceID = render.asset.id
            failed = false
        } catch {
            guard !Task.isCancelled else { return }
            referenceImage = nil
            failed = true
        }
    }

    // MARK: Panes

    private func fitted(_ image: StudioImage?, in container: CGSize) -> CGSize {
        let horizontal = max(14, container.width * 0.035)
        let vertical = max(20, container.height * 0.08)
        let bounds = CGSize(width: max(1, container.width - horizontal * 2), height: max(1, container.height - vertical * 2))
        guard let image, image.width > 0, image.height > 0 else { return bounds }
        let scale = min(bounds.width / image.size.width, bounds.height / image.size.height)
        return CGSize(width: image.size.width * scale, height: image.size.height * scale)
    }

    private func zoom(isReference: Bool) -> Binding<PaneZoom> { isReference && !isLinked ? $other : $current }

    @ViewBuilder
    private func layer(isReference: Bool, size: CGSize) -> some View {
        let image = isReference ? referenceImage : store.previewImage
        let pane = zoom(isReference: isReference).wrappedValue
        if let image {
            ComparisonLayer(
                image: image, render: isReference ? referenceRender : currentRender,
                fitted: fitted(image, in: size), container: size, zoom: pane,
                mount: isReference ? nil : store.filmEdgePreviewMount
            )
        } else if isReference, failed {
            ContentUnavailableView("无法显示对比画面", systemImage: "photo.badge.exclamationmark")
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pane(isReference: Bool, size: CGSize) -> some View {
        ZStack {
            Color.black.opacity(0.36)
            layer(isReference: isReference, size: size)
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomLeading) { label(isReference: isReference).padding(.leading, 14).padding(.bottom, 60) }
        .clipped()
        .contentShape(Rectangle())
        .background(PreviewScrollMonitor { scroll($0, at: $1, isReference: isReference, size: size) })
        .gesture(magnify(isReference: isReference, size: size))
        .simultaneousGesture(pan(isReference: isReference, size: size))
        .gesture(doubleClick(isReference: isReference, size: size))
        .simultaneousGesture(TapGesture().onEnded {
            if isReference, layout == .sideBySide { store.activateComparisonPhoto() }
        })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name(isReference: isReference))
    }

    private func wipe(size: CGSize) -> some View {
        let line = size.width * divider
        return ZStack {
            Color.black.opacity(0.36)
            layer(isReference: !referenceFirst, size: size)
            layer(isReference: referenceFirst, size: size)
                .frame(width: size.width, height: size.height)
                .mask(alignment: .leading) { Rectangle().frame(width: max(0, line)) }
        }
        .frame(width: size.width, height: size.height)
        .overlay(alignment: .bottomLeading) { label(isReference: referenceFirst).padding(.leading, 14).padding(.bottom, 60) }
        .overlay(alignment: .bottomTrailing) { label(isReference: !referenceFirst).padding(.trailing, 14).padding(.bottom, 60) }
        .clipped()
        .contentShape(Rectangle())
        .background(PreviewScrollMonitor { scroll($0, at: $1, isReference: false, size: size) })
        .gesture(magnify(isReference: false, size: size))
        .simultaneousGesture(pan(isReference: false, size: size))
        .gesture(doubleClick(isReference: false, size: size))
        .overlay { wipeHandle(size: size) }
        .coordinateSpace(.named("wipe"))
    }

    // jnl-feature: compare.divider
    private func wipeHandle(size: CGSize) -> some View {
        ZStack {
            Rectangle()
                .fill(.white.opacity(0.92))
                .frame(width: 1.5, height: size.height)
                .shadow(color: .black.opacity(0.5), radius: 2)
            Image(systemName: "chevron.left.chevron.right")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 32, height: 32)
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .frame(width: 36, height: size.height)
        .contentShape(Rectangle())
        .pointerStyle(.columnResize)
        .gesture(moveDivider(size: size))
        .position(x: size.width * divider, y: size.height / 2)
        .accessibilityElement()
        .accessibilityLabel("对比分割线")
        .accessibilityValue("\(Int((divider * 100).rounded()))%")
        .accessibilityAdjustableAction { direction in
            divider = min(1, max(0, divider + (direction == .increment ? 0.05 : -0.05)))
        }
        .help("拖动查看两侧；双击画面放大")
    }

    private func moveDivider(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("wipe"))
            .updating($dividerStart) { value, start, _ in
                if start == nil { start = divider }
                guard let start, size.width > 0 else { return }
                divider = min(1, max(0, start + value.translation.width / size.width))
            }
    }

    // MARK: Labels and controls

    private func name(isReference: Bool) -> String {
        if isReference { return store.comparisonReference.map(store.title(for:)) ?? "" }
        if case .photo? = store.comparisonReference { return store.selectedAsset?.filename ?? "" }
        return L10n.catalogueTitle("compare.current", fallback: "当前显影")
    }

    private func label(isReference: Bool) -> some View {
        HStack(spacing: 6) {
            if isReference, isLoading { ProgressView().controlSize(.mini) }
            Text(name(isReference: isReference)).lineLimit(1).truncationMode(.middle)
            if layout == .sideBySide, case .photo(let id)? = store.comparisonReference,
               let asset = isReference ? store.asset(withID: id) : store.selectedAsset, asset.rating > 0 {
                Text(String(repeating: "★", count: asset.rating)).foregroundStyle(.yellow)
            }
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(isReference ? AppTheme.secondaryLabel : AppTheme.label)
        .padding(.horizontal, 10)
        .frame(height: 26)
        .frame(maxWidth: 260)
        .fixedSize(horizontal: true, vertical: false)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }

    private var bar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    symbol("chevron.left", help: "上一张（←）") { Task { await store.selectAdjacentAsset(offset: -1) } }
                        .disabled(!store.hasPreviousAsset)
                    symbol("chevron.right", help: "下一张（→）") { Task { await store.selectAdjacentAsset(offset: 1) } }
                        .disabled(!store.hasNextAsset)
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)

                HStack(spacing: 6) {
                    // jnl-feature: compare.layout
                    Picker("对比方式", selection: Binding(get: { layout }, set: { store.beginComparison($0) })) {
                        Label("A/B 切换", systemImage: "square.on.square").tag(ComparisonLayout.flip)
                        Label("拉帘", systemImage: "square.split.2x1.fill").tag(ComparisonLayout.wipe)
                            .disabled(store.comparisonReference.map(store.allowsOverlay) == false)
                        Label("并排", systemImage: "rectangle.split.2x1").tag(ComparisonLayout.sideBySide)
                    }
                    .pickerStyle(.segmented)
                    .labelStyle(.iconOnly)
                    .labelsHidden()
                    .fixedSize()
                    referenceMenu
                }
                .padding(.horizontal, 6)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)

                HStack(spacing: 2) {
                    // jnl-feature: compare.swap
                    symbol("arrow.left.arrow.right", help: layout == .flip ? "切换 A/B（\\）" : "交换两侧（\\）") {
                        store.comparison?.isSwapped.toggle()
                    }
                    if layout == .sideBySide {
                        // jnl-feature: compare.link
                        symbol(isLinked ? "link" : "link.badge.plus", help: isLinked ? "缩放与平移已联动" : "缩放与平移未联动") {
                            if isLinked { other = current }
                            store.comparison?.isLinked.toggle()
                        }
                        .foregroundStyle(isLinked ? AppTheme.accent : AppTheme.secondaryLabel)
                    }
                    symbol("plus.magnifyingglass", help: L10n.catalogueTitle("command.zoom", fallback: "适合窗口 / 实际像素") + "（Z）") { toggleZoom(actualPixels: false) }
                    Button("1:1") { toggleZoom(actualPixels: true) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .frame(width: 28, height: 26)
                        .help("实际像素（100%，⌥⌘0）")
                        .accessibilityLabel("实际像素（100%）")
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)

                // jnl-feature: compare.end
                Button(L10n.catalogueTitle("compare.done", fallback: "完成")) { store.endComparison() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    // jnl-feature: compare.reference
    private var referenceMenu: some View {
        Menu {
            referenceButton(.original)
            if !store.selectedSnapshots.isEmpty {
                Section("快照") { ForEach(store.selectedSnapshots) { referenceButton(.snapshot($0.id)) } }
            }
            Section("预设") { ForEach(store.allDevelopmentPresets) { referenceButton(.preset($0.id)) } }
            if !store.comparisonPhotos.isEmpty {
                Section("照片") { ForEach(store.comparisonPhotos) { referenceButton(.photo($0.id)) } }
            }
        } label: {
            Text(store.comparisonReference.map(store.title(for:)) ?? "")
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 170)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("选择对比对象")
        .accessibilityLabel("对比对象")
    }

    private func referenceButton(_ reference: ComparisonReference) -> some View {
        Button {
            store.setComparisonReference(reference)
        } label: {
            if store.comparisonReference == reference {
                Label(store.title(for: reference), systemImage: "checkmark")
            } else {
                Text(store.title(for: reference))
            }
        }
    }

    private func symbol(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(help))
        .accessibilityLabel(L10n.text(help))
    }

    // MARK: Zoom and pan

    private func limit(isReference: Bool, size: CGSize) -> CGFloat {
        let image = isReference ? referenceImage : store.previewImage
        let fit = fitted(image, in: size)
        let native = max(store.detailPixelSize.width, store.detailPixelSize.height)
        let shown = max(fit.width, fit.height) * displayScale
        return max(6, shown > 0 ? 2 * native / shown : 6)
    }

    private func resetZoom() {
        current = PaneZoom()
        other = PaneZoom()
    }

    private func toggleZoom(actualPixels: Bool, at anchor: CGSize = .zero) {
        withAnimation(.snappy(duration: 0.22)) {
            if !actualPixels, !current.isFit || !other.isFit { return resetZoom() }
            let native = max(store.detailPixelSize.width, store.detailPixelSize.height)
            let size = CGSize(width: layout == .sideBySide ? stageSize.width / 2 : stageSize.width, height: stageSize.height)
            let fit = fitted(store.previewImage, in: size)
            let shown = max(fit.width, fit.height) * displayScale
            let pixels = shown > 0 ? native / shown : 2
            // As in the preview: a picture already shown pixel for pixel doubles.
            let scale = actualPixels || pixels > 1.05 ? pixels : 2
            current.zoom(to: scale, limit: .infinity, at: anchor)
            other.zoom(to: scale, limit: .infinity, at: anchor)
        }
    }

    private func doubleClick(isReference: Bool, size: CGSize) -> some Gesture {
        SpatialTapGesture(count: 2).onEnded { value in
            toggleZoom(actualPixels: false, at: anchor(
                CGSize(width: value.location.x - size.width / 2, height: value.location.y - size.height / 2),
                isReference: isReference, size: size
            ))
        }
    }

    private func anchor(_ point: CGSize, isReference: Bool, size: CGSize) -> CGSize {
        let fit = fitted(isReference ? referenceImage : store.previewImage, in: size)
        return CGSize(width: point.width / max(1, fit.width), height: point.height / max(1, fit.height))
    }

    private func magnify(isReference: Bool, size: CGSize) -> some Gesture {
        MagnifyGesture().updating($gestureStart) { value, start, _ in
            let target = zoom(isReference: isReference)
            if start == nil { start = target.wrappedValue }
            guard let start else { return }
            var next = start
            next.zoom(to: start.scale * value.magnification, limit: limit(isReference: isReference, size: size), at: anchor(
                CGSize(width: value.startLocation.x - size.width / 2, height: value.startLocation.y - size.height / 2),
                isReference: isReference, size: size
            ))
            target.wrappedValue = next
        }
    }

    // jnl-feature: compare.pan
    private func pan(isReference: Bool, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 3).updating($gestureStart) { value, start, _ in
            let target = zoom(isReference: isReference)
            guard target.wrappedValue.scale > 1 else { return }
            if start == nil { start = target.wrappedValue }
            guard let start else { return }
            let fit = fitted(isReference ? referenceImage : store.previewImage, in: size)
            target.wrappedValue.move(to: CGSize(
                width: start.offset.width + value.translation.width / max(1, fit.width),
                height: start.offset.height + value.translation.height / max(1, fit.height)
            ))
        }
    }

    private func scroll(_ event: NSEvent, at point: CGSize, isReference: Bool, size: CGSize) -> Bool {
        let target = zoom(isReference: isReference)
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 120 : event.scrollingDeltaY / 12
            guard delta != 0 else { return true }
            target.wrappedValue.zoom(to: target.wrappedValue.scale * exp(delta), limit: limit(isReference: isReference, size: size),
                                     at: anchor(point, isReference: isReference, size: size))
            return true
        }
        guard target.wrappedValue.scale > 1 else { return false }
        let fit = fitted(isReference ? referenceImage : store.previewImage, in: size)
        target.wrappedValue.move(to: CGSize(
            width: target.wrappedValue.offset.width + event.scrollingDeltaX / max(1, fit.width),
            height: target.wrappedValue.offset.height + event.scrollingDeltaY / max(1, fit.height)
        ))
        return true
    }
}

/// One picture with its sharper tile for the visible part once zoomed in.
struct ComparisonLayer: View {
    enum Detail { case none, loading, shown, failed }

    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let image: StudioImage
    let render: ComparisonRender?
    let fitted: CGSize
    let container: CGSize
    let zoom: PaneZoom
    let mount: FilmEdgeMount?
    /// How the detail is fetched, and what has become of it.
    var load: ((ComparisonRender, DetailRegionPlan) async throws -> StudioDetailRegion<StudioImage>)?
    var report: (Detail) -> Void = { _ in }
    @State private var detail: (render: ComparisonRender, region: StudioDetailRegion<StudioImage>)?

    init(
        image: StudioImage, render: ComparisonRender?, fitted: CGSize, container: CGSize,
        zoom: PaneZoom, mount: FilmEdgeMount? = nil,
        load: ((ComparisonRender, DetailRegionPlan) async throws -> StudioDetailRegion<StudioImage>)? = nil,
        report: @escaping (Detail) -> Void = { _ in }
    ) {
        self.image = image
        self.render = render
        self.fitted = fitted
        self.container = container
        self.zoom = zoom
        self.mount = mount
        self.load = load
        self.report = report
    }

    private struct Request: Equatable {
        var render: ComparisonRender?
        var zoom: PaneZoom
        var fitted: CGSize
        var container: CGSize
    }

    var body: some View {
        let canvas = mount.map { CGSize(
            width: fitted.width / max(0.001, CGFloat($0.pictureFrame.width)),
            height: fitted.height / max(0.001, CGFloat($0.pictureFrame.height))
        ) } ?? fitted
        let pictureOffset = mount.map { m in
            CGSize(
                width: (CGFloat(m.pictureFrame.x + m.pictureFrame.width / 2) - 0.5) * canvas.width,
                height: (0.5 - CGFloat(m.pictureFrame.y + m.pictureFrame.height / 2)) * canvas.height
            )
        } ?? .zero
        ZStack {
            if let mount {
                FilmEdgeMountCanvas(mount: mount, tone: store.selectedAsset?.adjustments.borderTone ?? .warmWhite)
                    .frame(width: canvas.width, height: canvas.height)
                    .allowsHitTesting(false)
            }
            Image(nsImage: image.nsImage)
                .resizable()
                .interpolation(.high)
                .frame(width: fitted.width, height: fitted.height)
                .offset(pictureOffset)
            if let detail, detail.render == render, !zoom.isFit {
                let rect = detail.region.rect
                Image(decorative: detail.region.image.cgImage, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: rect.width * fitted.width, height: rect.height * fitted.height)
                    .offset(x: (rect.midX - 0.5) * fitted.width + pictureOffset.width,
                            y: (rect.midY - 0.5) * fitted.height + pictureOffset.height)
            }
            if store.showsClippingOverlay {
                ClippingOverlayImage(image: image)
                    .frame(width: fitted.width, height: fitted.height)
                    .offset(pictureOffset)
            }
        }
        .frame(width: canvas.width, height: canvas.height)
        .scaleEffect(zoom.scale)
        .offset(x: zoom.offset.width * fitted.width, y: zoom.offset.height * fitted.height)
        .shadow(color: .black.opacity(0.48), radius: 18, y: 7)
        .frame(width: container.width, height: container.height)
        .task(id: Request(render: render, zoom: zoom, fitted: fitted, container: container)) { await sharpen() }
    }

    private func sharpen() async {
        guard let render, !zoom.isFit else {
            detail = nil
            return report(.none)
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let size = await store.comparisonPixelSize(render)
        guard !Task.isCancelled else { return }
        let native = max(size.width, size.height)
        let target = min(native, max(fitted.width, fitted.height) * displayScale * zoom.scale)
        guard target > max(image.size.width, image.size.height) * 1.1 else {
            detail = nil
            return report(.none)
        }
        let visible = zoom.visibleRect(fitted: fitted, container: container)
        let plan = DetailRegionPlan(visible: visible, nativeSize: size, target: target)
        if let detail, detail.render == render,
           DetailRegionPlan(detail.region).covers(visible, required: plan.longEdge, native: native) { return report(.shown) }
        report(.loading)
        do {
            let region = if let load { try await load(render, plan) }
                else { try await store.comparisonDetail(render, targetLongEdge: plan.longEdge, rect: plan.rect) }
            guard !Task.isCancelled else { return }
            detail = (render, region)
            report(.shown)
        } catch {
            if !Task.isCancelled { report(.failed) }
        }
    }
}
