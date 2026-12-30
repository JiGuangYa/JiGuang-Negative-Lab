import AppKit
import JNLCore
import JNLStudio
import SwiftUI

// MARK: - Window

/// Covers the whole screen without a new Space, so the workspace is there
/// again the moment the lightbox closes.
private final class LightboxWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
private final class LightboxWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var parent: NSWindow?
    private weak var store: LibraryStore?
    private var presentation: NSApplication.PresentationOptions?
    private var screenObserver: (any NSObjectProtocol)?

    func open(_ store: LibraryStore, over parent: NSWindow?) {
        guard window == nil, let screen = parent?.screen ?? NSScreen.main else { return }
        self.store = store
        self.parent = parent
        let window = LightboxWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.backgroundColor = .black
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.title = L10n.catalogueTitle("command.lightbox", fallback: "灯箱看片")
        window.delegate = self
        window.acceptsMouseMovedEvents = true
        window.contentView = NSHostingView(rootView: LightboxView()
            .environment(store)
            .defaultAppStorage(AppDefaults.store))
        window.setFrame(screen.frame, display: true)
        self.window = window
        if AppKitPlatformServices.isBackgroundDiagnostic {
            window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            window.collectionBehavior = [.canJoinAllApplications, .ignoresCycle]
            window.ignoresMouseEvents = true
            window.orderFront(nil)
            return
        }
        // A window in its own full-screen Space has no menu bar to hide, and
        // the system owns the options there.
        if !NSApp.presentationOptions.contains(.fullScreen) {
            presentation = NSApp.presentationOptions
            NSApp.presentationOptions = [.autoHideDock, .autoHideMenuBar]
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let window = self?.window, let screen = window.screen ?? NSScreen.main else { return }
                window.setFrame(screen.frame, display: true)
            }
        }
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        fade(window, to: 1)
    }

    func close() {
        guard let window else { return }
        self.window = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let presentation { NSApp.presentationOptions = presentation }
        presentation = nil
        window.delegate = nil
        let hadFocus = window.isKeyWindow
        if hadFocus, !AppKitPlatformServices.isBackgroundDiagnostic { parent?.makeKeyAndOrderFront(nil) }
        window.orderFront(nil)
        fade(window, to: 0) { window.close() }
    }

    private func fade(_ window: NSWindow, to alpha: CGFloat, completion: @escaping @MainActor () -> Void = {}) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.alphaValue = alpha
            return completion()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            window.animator().alphaValue = alpha
        } completionHandler: {
            MainActor.assumeIsolated { completion() }
        }
    }

    /// ⌘Z takes back marks made here and edits made before.
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { store?.undoManager as? UndoManager }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        store?.closeLightbox()
        return false
    }
}

struct LightboxPresenter: ViewModifier {
    @Environment(LibraryStore.self) private var store
    let parent: NSWindow?
    @State private var controller = LightboxWindowController()

    func body(content: Content) -> some View {
        content
            .onChange(of: store.lightbox != nil) { _, isOpen in
                if isOpen { controller.open(store, over: parent) } else { controller.close() }
            }
            .onDisappear {
                store.closeLightbox()
                controller.close()
            }
    }
}

// MARK: - Content

private struct LightboxControlsKey: FocusedValueKey {
    typealias Value = Bool
}

private extension FocusedValues {
    var inLightboxControls: Bool? {
        get { self[LightboxControlsKey.self] }
        set { self[LightboxControlsKey.self] = newValue }
    }
}

/// The photo on a black or grey backdrop. Controls appear with the pointer
/// and leave it alone afterwards.
struct LightboxView: View {
    @Environment(LibraryStore.self) private var store
    @FocusedValue(\.inLightboxControls) private var controlsFocused
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = false
    @State private var window: NSWindow?
    @State private var pointer: CGPoint?
    @State private var isPressing = false
    @State private var holdsSpace = false
    @State private var showsControls = true
    @State private var overControls = false
    @State private var activity = 0
    @State private var original: (render: ComparisonRender, image: StudioImage)?
    @State private var shownMark: LightboxMark?
    @State private var videoDuration = 3.0
    @State private var videoTransition: SlideshowVideoTransition = .crossfade
    @State private var videoTitle = ""

    private var settings: LightboxSettings { store.lightboxSettings }
    private var showsOriginal: Bool { store.lightbox?.showsOriginal == true }
    private var isPlaying: Bool { store.lightbox?.isPlaying == true }

    private var image: StudioImage? {
        if showsOriginal { return original?.render == store.lightboxRender ? original?.image : nil }
        return store.lightboxImage
    }

    var body: some View {
        if store.lightbox?.isSurvey == true {
            SurveyView()
                .background(WindowReader(window: $window))
                .modifier(LibraryKeyboardShortcuts(window: window))
                .workspaceAlert(store, in: .lightbox)
        } else {
            singlePhoto
        }
    }

    private var singlePhoto: some View {
        GeometryReader { proxy in
            let frame = photoFrame(in: proxy.size)
            ZStack {
                // A clear view takes the pointer beside the photo.
                Color.clear
                photo(frame)
                if isPressing || holdsSpace, let image, let render = store.lightboxRender {
                    LoupeLens(image: image, render: render, frame: frame, pointer: pointer ?? CGPoint(x: frame.midX, y: frame.midY),
                              scale: settings.loupeScale, backdrop: settings.backdrop.color,
                              diameter: min(440, max(240, proxy.size.height * 0.46)))
                        .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .contentShape(Rectangle())
            // jnl-feature: lightbox.loupe
            .gesture(press)
            .onContinuousHover(coordinateSpace: .local) { phase in
                guard case .active(let location) = phase else { return }
                if let pointer, hypot(pointer.x - location.x, pointer.y - location.y) < 1 { return }
                pointer = location
                wake()
            }
            .animation(.snappy(duration: 0.16), value: isPressing || holdsSpace)
        }
        .background { settings.backdrop.color.ignoresSafeArea() }
        .overlay(alignment: .bottom) { chrome }
        .overlay(alignment: .topLeading) {
            if showsOriginal {
                Label("未调整原片", systemImage: "eye")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .glassEffect(.regular, in: .capsule)
                    .padding(20)
            }
        }
        .pointerVisibility(isPressing || holdsSpace || !showsControls ? .hidden : .automatic)
        .environment(\.colorScheme, .dark)
        .background(WindowReader(window: $window))
        .modifier(LibraryKeyboardShortcuts(window: window))
        .modifier(SpaceHold(window: window, isHeld: $holdsSpace, controlsFocused: controlsFocused == true, wake: wake))
        .onChange(of: controlsFocused) { wake() }
        .workspaceAlert(store, in: .lightbox)
        .task(id: activity) {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, !overControls else { return }
            showsControls = false
        }
        .task(id: showsOriginal ? store.lightboxRender : nil) { await loadOriginal() }
        // jnl-feature: lightbox.marked
        .task(id: store.lightbox?.mark) {
            guard let mark = store.lightbox?.mark else { return }
            shownMark = mark
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { shownMark = nil }
        }
        .onChange(of: isPlaying, initial: true) { _, playing in ScreenAwake.shared.isNeeded = playing }
        .onDisappear { ScreenAwake.shared.isNeeded = false }
    }

    private func wake() {
        showsControls = true
        activity &+= 1
    }

    private func loadOriginal() async {
        guard showsOriginal, let render = store.lightboxRender else {
            original = nil
            return
        }
        let edge = PreviewQuality.current(in: store.platform.defaults).maxDimension
        guard let image = try? await store.comparisonImage(render, maxDimension: edge), !Task.isCancelled else { return }
        original = (render, image)
    }

    // MARK: Photo

    private func photoFrame(in size: CGSize) -> CGRect {
        let margin = max(20, min(size.width, size.height) * 0.03)
        let bottom = settings.showsDetails ? margin + 30 : margin
        let area = CGRect(x: margin, y: margin, width: max(1, size.width - margin * 2), height: max(1, size.height - margin - bottom))
        let picture = image?.size ?? store.selectedAsset.flatMap { store.thumbnails[$0.id]?.size } ?? CGSize(width: 3, height: 2)
        let scale = min(area.width / max(1, picture.width), area.height / max(1, picture.height))
        let fitted = CGSize(width: picture.width * scale, height: picture.height * scale)
        return CGRect(x: area.midX - fitted.width / 2, y: area.midY - fitted.height / 2, width: fitted.width, height: fitted.height)
    }

    // jnl-feature: lightbox.photo
    @ViewBuilder
    private func photo(_ frame: CGRect) -> some View {
        ZStack {
            if let asset = store.selectedAsset {
                if store.isSourceMissing(asset) {
                    ContentUnavailableView("原片已离线", systemImage: "externaldrive.badge.exclamationmark",
                                           description: Text(asset.filename))
                } else {
                    ZStack {
                        // Until a photo that was not rendered ahead is there,
                        // its own thumbnail rather than the previous photo.
                        if let picture = image ?? store.lightboxImage ?? store.thumbnails[asset.id] {
                            Image(nsImage: picture.nsImage)
                                .resizable()
                                .interpolation(.high)
                                .accessibilityLabel(asset.filename)
                                .accessibilityHint(L10n.catalogueTitle("windows.lightbox.hint", fallback: "按住照片或空格键，用放大镜检查对焦"))
                            if store.showsClippingOverlay { ClippingOverlayImage(image: picture) }
                        }
                        if image == nil { LateProgress() }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .id(asset.id)
                    .transition(.opacity)
                }
            }
        }
        .animation(isPlaying && !reduceMotion ? .easeInOut(duration: 0.7) : nil, value: store.selectedAssetID)
    }

    /// A click only wakes the controls; the loupe takes a moment of holding.
    private var press: some Gesture {
        LongPressGesture(minimumDuration: 0.12, maximumDistance: 40)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
            .onChanged { value in
                guard case .second(true, let drag) = value else { return }
                if let drag { pointer = drag.location }
                if !isPressing { isPressing = true }
            }
            .onEnded { _ in
                isPressing = false
                wake()
            }
    }

    // MARK: Controls

    private var chrome: some View {
        VStack(spacing: 12) {
            if let mark = shownMark {
                MarkBadge(mark: mark).transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            if showsControls || overControls || controlsFocused == true {
                controls
                    .focusedValue(\.inLightboxControls, true)
                    .onHover { overControls = $0; if !$0 { wake() } }
                    .transition(.opacity)
            }
            if settings.showsDetails { details }
        }
        .padding(.bottom, 16)
        .animation(.easeOut(duration: 0.2), value: showsControls || overControls)
        .animation(.snappy(duration: 0.18), value: shownMark)
    }

    // jnl-feature: lightbox.details
    @ViewBuilder
    private var details: some View {
        if let asset = store.selectedAsset, let position = store.lightboxPosition {
            HStack(spacing: 14) {
                Text(asset.filename).fontWeight(.medium).foregroundStyle(.white)
                Text("\(position) / \(store.lightboxPhotos.count)").monospacedDigit()
                if asset.rating > 0 { Text(String(repeating: "★", count: asset.rating)).foregroundStyle(.yellow) }
                let label = FilmColorLabel(storedValue: asset.colorLabel)
                if label != .none { ColorLabelDot(label: label, size: 9) }
                if asset.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
                Text(store.lightboxDetails(for: asset).joined(separator: "  ·  ")).truncationMode(.tail)
            }
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(settings.backdrop == .black ? 0.66 : 0.92))
            .lineLimit(1)
            .padding(.horizontal, 24)
            .frame(height: 18)
            .accessibilityElement(children: .combine)
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    // jnl-feature: lightbox.previous
                    button("chevron.left", help: "上一张（← 或 A）") { store.perform(.previous) }
                        .disabled(!store.canPerform(.previous))
                    // jnl-feature: lightbox.play
                    button(isPlaying ? "pause.fill" : "play.fill", help: store.title(for: .slideshow) + "（S）") {
                        store.perform(.slideshow)
                    }
                    .disabled(!store.canPerform(.slideshow))
                    // jnl-feature: lightbox.next
                    button("chevron.right", help: "下一张（→ 或 D）") { store.perform(.next) }
                        .disabled(!store.canPerform(.next))
                }
                .modifier(Capsule34())
                if store.canPerform(.favorite) { marks }
                HStack(spacing: 2) {
                    // jnl-feature: lightbox.backdrop
                    let backdrop = L10n.catalogueTitle("windows.lightbox.backdrop", fallback: "灯箱底色") + "：\(settings.backdrop.title)（B）"
                    Button { store.perform(.lightboxBackdrop) } label: {
                        Circle()
                            .fill(settings.backdrop.color)
                            .strokeBorder(.white.opacity(0.9), lineWidth: 1.5)
                            .frame(width: 15, height: 15)
                            .frame(width: 32, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(backdrop)
                    .accessibilityLabel(backdrop)
                    button(settings.showsDetails ? "info.circle.fill" : "info.circle", help: L10n.text("照片信息（I）")) {
                        store.perform(.lightboxDetails)
                    }
                    button("circle.lefthalf.filled", help: "对比未调整原片（\\）") { store.perform(.compare) }
                        .disabled(!store.canPerform(.compare))
                    options
                }
                .modifier(Capsule34())
                // jnl-feature: lightbox.close
                button("xmark", help: L10n.catalogueTitle("windows.lightbox.close", fallback: "退出灯箱") + "（Esc）") {
                    store.closeLightbox()
                }
                .modifier(Capsule34())
            }
        }
    }

    // jnl-feature: lightbox.mark
    private var marks: some View {
        HStack(spacing: 8) {
            StarRatingControl(rating: store.selectedAsset?.rating ?? 0, size: 12.5) { store.mark(with: [.rate($0)]) }
            let current = store.selectionColorLabel ?? .none
            Menu {
                ForEach(StudioOptions.colorLabels) { label in
                    Button(store.title(for: .label(label))) { store.mark(with: [.label(label)]) }
                }
            } label: {
                ColorLabelDot(label: current, size: 12).frame(width: 24, height: 28).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("色标：\(current.title)")
            .accessibilityLabel("色标：\(current.title)")
            button(store.selectionIsFavorite ? "heart.fill" : "heart", help: (store.selectionIsFavorite ? L10n.text("取消收藏") : L10n.text("收藏")) + "（W）") {
                store.mark(with: [.favorite])
            }
            .foregroundStyle(store.selectionIsFavorite ? Color.red : .primary)
        }
        .padding(.leading, 8)
        .modifier(Capsule34())
    }

    private var options: some View {
        @Bindable var store = store
        return Menu {
            // jnl-feature: lightbox.interval
            Picker(L10n.catalogueTitle("windows.lightbox.interval", fallback: "每张停留"), selection: $store.lightboxSettings.interval) {
                ForEach(LightboxSettings.intervals, id: \.self) { seconds in
                    Text(L10n.catalogueTitle("windows.lightbox.seconds", fallback: "%@ 秒").replacingOccurrences(of: "%@", with: "\(Int(seconds))"))
                }
            }
            // jnl-feature: lightbox.loop
            Toggle(L10n.catalogueTitle("windows.lightbox.loop", fallback: "循环放映"), isOn: $store.lightboxSettings.loops)
            Divider()
            // jnl-feature: lightbox.advance
            Toggle(L10n.catalogueTitle("windows.lightbox.advance", fallback: "标记后自动前进"), isOn: $autoAdvance)
            // jnl-feature: lightbox.zoom
            Picker(L10n.catalogueTitle("windows.lightbox.zoom", fallback: "放大镜倍率"), selection: $store.lightboxSettings.loupeScale) {
                ForEach(LightboxSettings.loupeScales, id: \.self) { Text("\($0 * 100)%") }
            }
            Divider()
            Picker(L10n.catalogueTitle("windows.video.duration", fallback: "每张时长"), selection: $videoDuration) {
                ForEach(SlideshowVideoSettings.durations, id: \.self) { seconds in
                    Text(L10n.catalogueTitle("windows.video.seconds", fallback: "%@ 秒").replacingOccurrences(of: "%@", with: "\(Int(seconds))"))
                }
            }
            Picker(L10n.catalogueTitle("windows.video.transition", fallback: "转场"), selection: $videoTransition) {
                ForEach(SlideshowVideoTransition.allCases, id: \.self) { Text($0.title) }
            }
            TextField(L10n.catalogueTitle("windows.video.title", fallback: "片头标题（可选）"), text: $videoTitle)
            // jnl-feature: lightbox.video
            Button {
                if store.videoExport?.phase == .running { store.cancelSlideshowVideo() }
                else {
                    var settings = store.videoExport?.settings ?? .init()
                    settings.secondsPerFrame = videoDuration
                    settings.transition = videoTransition
                    settings.title = videoTitle
                    store.startSlideshowVideo(settings: settings)
                }
            } label: {
                Label(store.videoExport?.phase == .running
                      ? L10n.catalogueTitle("windows.video.cancel", fallback: "取消视频导出")
                      : L10n.catalogueTitle("windows.video.export", fallback: "导出无声视频"),
                      systemImage: store.videoExport?.phase == .running ? "stop.circle" : "film")
            }
            .disabled(store.videoExport?.phase != .running && !store.canStartSlideshowVideo)
            if let video = store.videoExport, video.phase == .running {
                Text("\(Int((video.progress * 100).rounded()))%")
                    .monospacedDigit()
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 13, weight: .medium)).frame(width: 32, height: 28).contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        // jnl-feature: lightbox.options
        .help(L10n.catalogueTitle("windows.lightbox.options", fallback: "放映与看片选项"))
        .accessibilityLabel(L10n.catalogueTitle("windows.lightbox.options", fallback: "放映与看片选项"))
    }

    private func button(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 32, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L10n.text(help))
        .accessibilityLabel(L10n.text(help))
    }
}

private extension LightboxBackdrop {
    var color: Color {
        switch self {
        case .black: .black
        // Middle grey, L* 50.
        case .gray: Color(.sRGB, white: 119.0 / 255)
        }
    }
}

private struct Capsule34: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 5)
            .frame(height: 38)
            .glassEffect(.regular.interactive(), in: .capsule)
    }
}

/// Only if a picture takes long enough to wonder about.
private struct LateProgress: View {
    @State private var isVisible = false

    var body: some View {
        ProgressView()
            .controlSize(.small)
            .opacity(isVisible ? 1 : 0)
            .task {
                try? await Task.sleep(for: .milliseconds(400))
                isVisible = !Task.isCancelled
            }
    }
}

private struct MarkBadge: View {
    let mark: LightboxMark

    var body: some View {
        HStack(spacing: 10) {
            Text(mark.filename).lineLimit(1)
            if mark.rating > 0 {
                Text(String(repeating: "★", count: mark.rating)).foregroundStyle(.yellow)
            } else {
                Text(L10n.catalogueTitle("windows.lightbox.cleared", fallback: "无评分"))
            }
            let label = FilmColorLabel(storedValue: mark.colorLabel)
            if label != .none { ColorLabelDot(label: label, size: 12) }
            if mark.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
        }
        .font(.system(size: 15, weight: .medium))
        .padding(.horizontal, 18)
        .frame(height: 42)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Loupe

/// The part of the photo under the pointer, pixel for pixel or enlarged.
struct LoupeLens: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let image: StudioImage
    let render: ComparisonRender
    let frame: CGRect
    let pointer: CGPoint
    let scale: Int
    let backdrop: Color
    let diameter: CGFloat
    @State private var native = CGSize.zero
    @State private var region: StudioDetailRegion<StudioImage>?
    /// Read by the loading loop, so moving the pointer does not restart it.
    @State private var wanted = Wanted()

    private final class Wanted { var rect = CGRect.zero }

    private var pixels: CGSize { native.width > 0 ? native : image.size }

    private var magnification: Int {
        LightboxSettings.magnification(scale, fitted: frame.width * displayScale / max(1, pixels.width))
    }

    /// The photo at the magnification of the loupe, in points.
    private var full: CGSize {
        let size = pixels, scale = magnification
        return CGSize(width: size.width / displayScale * CGFloat(scale), height: size.height / displayScale * CGFloat(scale))
    }

    private var focus: CGPoint {
        CGPoint(x: min(1, max(0, (pointer.x - frame.minX) / frame.width)), y: min(1, max(0, (pointer.y - frame.minY) / frame.height)))
    }

    private var visible: CGRect {
        CGRect(x: focus.x - diameter / full.width / 2, y: focus.y - diameter / full.height / 2,
               width: diameter / full.width, height: diameter / full.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    var body: some View {
        let visible = visible
        ZStack {
            backdrop
            layer(image.nsImage, rect: CGRect(x: 0, y: 0, width: 1, height: 1))
            if let region { layer(NSImage(cgImage: region.image.cgImage, size: region.image.size), rect: region.rect) }
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(.white.opacity(0.5), lineWidth: 1))
        .overlay(alignment: .bottom) {
            Text("\(magnification * 100)%")
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .frame(height: CGFloat(20).withText)
                .glassEffect(.regular, in: .capsule)
                .padding(.bottom, 12)
        }
        .shadow(color: .black.opacity(0.55), radius: 22, y: 8)
        .position(x: frame.minX + focus.x * frame.width, y: frame.minY + focus.y * frame.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: visible, initial: true) { _, rect in wanted.rect = rect }
        .task(id: render) { await load() }
    }

    /// Whole pixels, or the sharpest part of the photo would be resampled.
    private func aligned(_ value: CGFloat) -> CGFloat { (value * displayScale).rounded() / displayScale }

    private func layer(_ picture: NSImage, rect: CGRect) -> some View {
        let width = aligned(rect.width * full.width), height = aligned(rect.height * full.height)
        let left = aligned(diameter / 2 + (rect.minX - focus.x) * full.width)
        let top = aligned(diameter / 2 + (rect.minY - focus.y) * full.height)
        return Image(nsImage: picture)
            .resizable()
            .interpolation(magnification > 1 && (region == nil ? native.width <= image.size.width : rect.width < 1) ? .none : .high)
            .frame(width: width, height: height)
            .offset(x: left + (width - diameter) / 2, y: top + (height - diameter) / 2)
    }

    /// A tile around the pointer that is large enough to move about in.
    private func load() async {
        region = nil
        native = await store.comparisonPixelSize(render)
        let long = max(native.width, native.height)
        guard long > max(image.size.width, image.size.height) else { return }
        while !Task.isCancelled {
            let rect = wanted.rect
            // The pixel budget can stay below 100% of an enormous scan.
            let plan = DetailRegionPlan(visible: rect.insetBy(dx: -rect.width, dy: -rect.height)
                .intersection(CGRect(x: 0, y: 0, width: 1, height: 1)), nativeSize: native, target: long)
            if rect.isEmpty || region.map({ DetailRegionPlan($0).covers(rect, required: plan.longEdge, native: long) }) == true {
                try? await Task.sleep(for: .milliseconds(30))
                continue
            }
            let tile = try? await store.comparisonDetail(render, targetLongEdge: plan.longEdge, rect: plan.rect)
            guard !Task.isCancelled else { return }
            if let tile { region = tile } else { try? await Task.sleep(for: .milliseconds(300)) }
        }
    }
}

/// Space held down is the loupe at the pointer.
private struct SpaceHold: ViewModifier {
    let window: NSWindow?
    @Binding var isHeld: Bool
    let controlsFocused: Bool
    let wake: @MainActor () -> Void
    @State private var monitor: Any?
    @State private var box = Box()

    private final class Box {
        weak var window: NSWindow?
        var controlsFocused = false
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: window, initial: true) { _, window in box.window = window }
            .onChange(of: controlsFocused, initial: true) { _, value in box.controlsFocused = value }
            .onAppear {
                guard monitor == nil else { return }
                let box = box
                let isHeld = $isHeld
                let wake = wake
                monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
                    nonisolated(unsafe) let event = event
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard let window = box.window, event.window === window else { return false }
                        if event.keyCode == 48, event.type == .keyDown { wake(); return false }
                        guard event.keyCode == 49 else { return false }
                        if event.type == .keyUp {
                            guard isHeld.wrappedValue else { return false }
                            isHeld.wrappedValue = false
                        } else if event.modifierFlags.isDisjoint(with: [.command, .option, .control]) {
                            // As in the workspace, let Space activate the
                            // focused control during full keyboard access.
                            guard window.attachedSheet == nil, !LibraryKeyboardShortcuts.isEditingText(in: window),
                                  !box.controlsFocused, !(NSApp.isFullKeyboardAccessEnabled && window.firstResponder is NSControl)
                            else { return false }
                            isHeld.wrappedValue = true
                        } else {
                            return false
                        }
                        return true
                    }
                    return handled ? nil : event
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                // The key is released in another window then.
                if note.object as? NSWindow === box.window { isHeld = false }
            }
            .onDisappear {
                if let monitor { NSEvent.removeMonitor(monitor) }
                monitor = nil
            }
    }
}

/// A slideshow is watched without touching anything.
@MainActor
private final class ScreenAwake {
    static let shared = ScreenAwake()
    private var activity: (any NSObjectProtocol)?

    var isNeeded = false {
        didSet {
            if isNeeded, activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: .idleDisplaySleepDisabled, reason: "Slideshow")
            } else if !isNeeded, let current = activity {
                ProcessInfo.processInfo.endActivity(current)
                activity = nil
            }
        }
    }
}

// jnl-feature: lightbox.survey
private struct SurveyView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    @State private var zoom = SurveyZoom()
    /// The size of each cell's picture as a whole, and of the finished photo.
    @State private var fitted: [UUID: CGSize] = [:]
    @State private var native: [UUID: CGSize] = [:]

    private var focus: UUID? { store.selectedAssetID.flatMap { store.lightboxPhotos.contains($0) ? $0 : nil } ?? store.lightboxPhotos.first }

    /// The scale at which this photo shows its own pixels.
    private func actual(_ id: UUID?) -> CGFloat {
        guard let id, let fitted = fitted[id], let native = native[id] else { return 1 }
        return PreviewZoom(fittedSize: fitted, displayScale: displayScale, nativeSize: native).actualPixels
    }

    var body: some View {
        let ids = store.lightboxPhotos
        let columns = ids.count <= 4 ? 2 : 3
        let rows = max(1, (ids.count + columns - 1) / columns)
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Text(L10n.catalogueTitle("command.survey", fallback: "并排选片")).font(.headline)
                Spacer()
                controls
                Button { store.closeLightbox() } label: { Image(systemName: "xmark") }
                    .help(L10n.catalogueTitle("windows.lightbox.close", fallback: "关闭灯箱"))
                    .buttonStyle(.glass)
            }
            GeometryReader { proxy in
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columns), spacing: 10) {
                    ForEach(ids, id: \.self) { id in
                        if let asset = store.asset(id: id) {
                            SurveyPhoto(asset: asset, zoom: $zoom, actual: actual(id),
                                        fitted: { fitted[id] = $0 }, native: { native[id] = $0 })
                                .frame(height: (proxy.size.height + 10) / CGFloat(rows) - 10)
                        }
                    }
                }
            }
        }
        .padding(20)
        .background(store.lightboxSettings.backdrop.color)
        .environment(\.colorScheme, .dark)
        .onChange(of: store.surveyZoomRequest.number) { _, _ in
            guard let focus else { return }
            withAnimation(.snappy(duration: 0.22)) {
                if store.surveyZoomRequest.toActualPixels {
                    zoom.zoom(to: actual(focus), actual: actual(focus), in: focus)
                } else {
                    zoom.toggle(actual: actual(focus), in: focus)
                }
            }
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                // jnl-feature: survey.zoom
                HStack(spacing: 2) {
                    step("minus.magnifyingglass", L10n.catalogueTitle("windows.preview.hud.minus", fallback: "缩小"), by: 1 / 1.3)
                        .disabled(zoom.isFit)
                    Button { store.perform(.zoom) } label: {
                        Text(zoom.isFit ? L10n.catalogueTitle("windows.fit", fallback: "适合")
                            : String(format: "%.0f%%", zoom.shared.scale / actual(focus) * 100))
                            .monospacedDigit()
                            .frame(minWidth: CGFloat(52).withText, minHeight: CGFloat(26).withText)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help(store.title(for: .zoom))
                    .accessibilityLabel(L10n.catalogueTitle("windows.survey.zoom", fallback: "所有照片的缩放"))
                    .accessibilityValue(zoom.isFit ? L10n.catalogueTitle("windows.fit", fallback: "适合")
                        : String(format: "%.0f%%", zoom.shared.scale / actual(focus) * 100))
                    step("plus.magnifyingglass", L10n.catalogueTitle("windows.preview.hud.plus", fallback: "放大"), by: 1.3)
                }
                .padding(.horizontal, 4)
                .frame(height: 34)
                .glassEffect(.regular.interactive(), in: .capsule)
                // jnl-feature: survey.realign
                Button(L10n.catalogueTitle("windows.survey.realign", fallback: "重新对齐")) {
                    withAnimation(.snappy(duration: 0.22)) { zoom.realign() }
                }
                .buttonStyle(.glass)
                .disabled(zoom.isAligned)
                .help(String(format: L10n.catalogueTitle("windows.survey.realignHint", fallback: "放大后按住 %@ 拖动，可单独移动一张；这里让它们重新对齐"), "⌥"))
            }
        }
    }

    private func step(_ symbol: String, _ title: String, by factor: CGFloat) -> some View {
        Button {
            guard let focus else { return }
            withAnimation(.snappy(duration: 0.22)) { zoom.zoom(to: zoom.shared.scale * factor, actual: actual(focus), in: focus) }
        } label: {
            Image(systemName: symbol).frame(width: 28, height: 26).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct SurveyPhoto: View {
    @Environment(LibraryStore.self) private var store
    @State private var image: StudioImage?
    @State private var detail = ComparisonLayer.Detail.none
    @GestureState private var start: (pane: PaneZoom, alone: Bool)?
    let asset: FilmAsset
    @Binding var zoom: SurveyZoom
    let actual: CGFloat
    let fitted: (CGSize) -> Void
    let native: (CGSize) -> Void

    private func fit(_ image: StudioImage?, in container: CGSize) -> CGSize {
        guard let image, image.width > 0, image.height > 0 else { return container }
        let scale = min(container.width / image.size.width, container.height / image.size.height)
        return CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
    }

    var body: some View {
        let render = store.comparisonRender(nil, for: asset)
        VStack(spacing: 6) {
            GeometryReader { proxy in picture(render, size: proxy.size) }
            HStack {
                Text(asset.filename).lineLimit(1).truncationMode(.middle)
                Spacer()
                if asset.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
                Text(String(repeating: "★", count: max(0, min(5, asset.rating))))
                if asset.colorLabel > 0 { ColorLabelDot(label: .init(storedValue: asset.colorLabel), size: 10) }
                Button { store.removeSurveyPhoto(asset.id) } label: { Image(systemName: "minus.circle") }
                    .help(L10n.catalogueTitle("windows.survey.remove", fallback: "移出并排选片"))
                    .buttonStyle(.glass)
            }
        }
        .padding(10)
        .overlay {
            RoundedRectangle(cornerRadius: 12).strokeBorder(
                store.selectedAssetID == asset.id ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: 2
            ).allowsHitTesting(false)
        }
        .task(id: render) {
            guard let render, !store.isSourceMissing(asset) else { image = nil; return }
            let picture = try? await store.comparisonImage(render, maxDimension: 1600)
            if !Task.isCancelled { image = picture }
            let size = await store.comparisonPixelSize(render)
            if !Task.isCancelled { native(size) }
        }
    }

    private func picture(_ render: ComparisonRender?, size: CGSize) -> some View {
        let shown = image ?? store.thumbnails[asset.id]
        let whole = fit(shown, in: size)
        return ZStack {
            if store.isSourceMissing(asset) {
                Image(systemName: "externaldrive.badge.exclamationmark")
            } else if let shown {
                ComparisonLayer(
                    image: shown, render: image == nil ? nil : render, fitted: whole, container: size, zoom: zoom.pane(asset.id),
                    load: { try await store.surveyDetail($0, targetLongEdge: $1.longEdge, rect: $1.rect) },
                    report: { detail = $0 }
                )
            } else {
                Image(systemName: "photo")
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .overlay(alignment: .bottom) { status }
        .contentShape(.rect)
        .pointerStyle(zoom.isFit ? nil : start == nil ? .grabIdle : .grabActive)
        .onChange(of: whole, initial: true) { _, size in fitted(size) }
        .background(PreviewScrollMonitor { scroll($0, at: $1, whole: whole) })
        .gesture(MagnifyGesture().updating($start) { value, start, _ in
            if start == nil { start = (zoom.pane(asset.id), false) }
            guard let start else { return }
            zoom.zoom(to: start.pane.scale * value.magnification, actual: actual, at: anchor(value.startLocation, whole, size), in: asset.id)
        })
        .simultaneousGesture(DragGesture(minimumDistance: 3).updating($start) { value, start, _ in
            guard !zoom.isFit else { return }
            if start == nil { start = (zoom.pane(asset.id), NSEvent.modifierFlags.contains(.option)) }
            guard let start else { return }
            zoom.move(asset.id, to: CGSize(width: start.pane.offset.width + value.translation.width / whole.width,
                                           height: start.pane.offset.height + value.translation.height / whole.height), alone: start.alone)
        })
        .gesture(SpatialTapGesture(count: 2).onEnded { value in
            withAnimation(.snappy(duration: 0.22)) { zoom.toggle(actual: actual, at: anchor(value.location, whole, size), in: asset.id) }
        })
        .simultaneousGesture(TapGesture().onEnded { store.selectSurveyPhoto(asset.id) })
        .accessibilityElement(children: .combine)
        .accessibilityLabel(asset.filename)
        .accessibilityAddTraits(store.selectedAssetID == asset.id ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.selectSurveyPhoto(asset.id) }
    }

    /// A soft picture is not to be taken for a blurred photo.
    // jnl-feature: survey.detail
    @ViewBuilder private var status: some View {
        let text: String? = switch detail {
        case .loading: L10n.catalogueTitle("windows.survey.detail", fallback: "正在载入细节")
        case .failed: L10n.catalogueTitle("windows.survey.detailFailed", fallback: "细节载入失败，画面偏软")
        case .none, .shown: nil
        }
        if let text {
            HStack(spacing: 6) {
                if detail == .loading { ProgressView().controlSize(.mini) }
                Text(text)
            }
            .font(.system(size: 11, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: CGFloat(26).withText)
            .glassEffect(.regular, in: .capsule)
            .padding(8)
            .allowsHitTesting(false)
        }
    }

    private func anchor(_ point: CGPoint, _ whole: CGSize, _ size: CGSize) -> CGSize {
        CGSize(width: (point.x - size.width / 2) / whole.width, height: (point.y - size.height / 2) / whole.height)
    }

    private func scroll(_ event: NSEvent, at point: CGSize, whole: CGSize) -> Bool {
        if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
            let delta = event.scrollingDeltaY / (event.hasPreciseScrollingDeltas ? 120 : 12)
            zoom.zoom(to: zoom.shared.scale * exp(delta), actual: actual,
                      at: CGSize(width: point.width / whole.width, height: point.height / whole.height), in: asset.id)
            return true
        }
        guard !zoom.isFit else { return false }
        let pane = zoom.pane(asset.id)
        zoom.move(asset.id, to: CGSize(width: pane.offset.width + event.scrollingDeltaX / whole.width,
                                       height: pane.offset.height + event.scrollingDeltaY / whole.height),
                  alone: event.modifierFlags.contains(.option))
        return true
    }
}
