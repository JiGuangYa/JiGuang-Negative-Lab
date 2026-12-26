import AppKit
import JNLCore
import JNLStudio
import SwiftUI

// MARK: - Window

/// Never takes the keys: the workspace keeps them while its photo is here.
private final class SecondDisplayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    /// AppKit would keep the window below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
private final class SecondDisplayController {
    private var panel: NSPanel?
    private var observers: [any NSObjectProtocol] = []

    func show(_ store: LibraryStore, on id: String) {
        guard let screen = NSScreen.screens.first(where: { $0.displayUUID == id }) else { return }
        if panel == nil { open(store) }
        // The system converts the colours for the display the window is on.
        panel?.setFrame(screen.frame, display: true)
        if AppKitPlatformServices.workspace?.isMiniaturized != true { panel?.orderFront(nil) }
    }

    /// The photo leaves and returns with the workspace. It is no child window
    /// of it: that would move along when the workspace is dragged.
    func hide(_ isHidden: Bool) {
        if isHidden { panel?.orderOut(nil) } else { panel?.orderFront(nil) }
    }

    private func open(_ store: LibraryStore) {
        let panel = SecondDisplayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.displaysWhenScreenProfileChanges = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.title = StudioMenu.Family.secondDisplay.title
        panel.contentView = NSHostingView(rootView: SecondDisplayView()
            .environment(store)
            .defaultAppStorage(AppDefaults.store))
        self.panel = panel
        if AppKitPlatformServices.isBackgroundDiagnostic {
            panel.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
            panel.ignoresMouseEvents = true
            return
        }
        raise(NSApp.isActive)
        // Above the menu bar of its display, unless another app is in use.
        observers = [(NSApplication.didBecomeActiveNotification, true), (NSApplication.didResignActiveNotification, false)].map { name, active in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.raise(active) }
            }
        }
    }

    private func raise(_ active: Bool) {
        panel?.level = active ? .init(rawValue: NSWindow.Level.mainMenu.rawValue + 1) : .normal
    }

    func close() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        panel?.close()
        panel = nil
    }
}

struct SecondDisplayPresenter: ViewModifier {
    @Environment(LibraryStore.self) private var store
    let workspace: NSWindow?
    @State private var controller = SecondDisplayController()
    /// Counts up when a display changed its size or its place.
    @State private var arrangement = 0

    private struct Place: Equatable {
        let id: String?
        let arrangement: Int
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: workspace, initial: true) { _, window in
                AppKitPlatformServices.workspace = window
                NotificationCenter.default.post(name: AppKitPlatformServices.workspaceMoved, object: nil)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in arrangement += 1 }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { note in
                if note.object as? NSWindow === workspace { controller.hide(true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { note in
                if note.object as? NSWindow === workspace { controller.hide(false) }
            }
            .onChange(of: Place(id: store.secondDisplay?.displayID, arrangement: arrangement)) { _, place in
                if let id = place.id { controller.show(store, on: id) } else { controller.close() }
            }
            .onDisappear {
                store.endSecondDisplay()
                controller.close()
            }
    }
}

extension NSScreen {
    /// The same when the display is connected again, unlike its number.
    var displayUUID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number.uint32Value)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}

// MARK: - Content

private struct SecondDisplayView: View {
    @Environment(LibraryStore.self) private var store
    @State private var showsControls = true
    @State private var activity = 0

    private var content: SecondDisplayContent { store.secondDisplaySettings.content }
    private var isGray: Bool { content == .lightbox && store.lightboxSettings.backdrop == .gray }

    var body: some View {
        let photos = store.secondDisplayPhotos.compactMap(store.asset(withID:))
        ZStack {
            // Middle grey, L* 50.
            isGray ? Color(.sRGB, white: 119.0 / 255) : .black
            if photos.isEmpty {
                Text(L10n.catalogueTitle("windows.secondDisplay.empty", fallback: "没有选中照片")).foregroundStyle(.secondary)
            } else if content == .comparison {
                comparison(photos[0])
            } else {
                grid(photos)
            }
        }
        .font(.system(size: 13))
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            if showsControls { controls.padding(.bottom, 56).transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: showsControls)
        .background(PointerWatch(isResting: !showsControls) {
            showsControls = true
            activity &+= 1
        })
        .task(id: activity) {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { showsControls = false }
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.catalogueTitle("windows.secondDisplay.photo", fallback: "第二显示器上的照片"))
    }

    // jnl-feature: second-display.photo
    // jnl-feature: second-display.lightbox
    private func grid(_ photos: [FilmAsset]) -> some View {
        let columns = photos.count < 2 ? 1 : photos.count <= 4 ? 2 : 3
        return VStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: photos.count, by: columns)), id: \.self) { start in
                HStack(spacing: 0) {
                    ForEach(start..<(start + columns), id: \.self) { index in
                        if photos.indices.contains(index) {
                            VStack(spacing: 12) {
                                SecondDisplayPhoto(asset: photos[index], reference: nil, isSmall: photos.count > 1)
                                if content == .lightbox { facts(photos[index], alone: photos.count == 1) }
                            }
                            .padding(content == .photo ? 0 : photos.count > 1 ? 12 : 24)
                        } else {
                            Color.clear
                        }
                    }
                }
            }
        }
    }

    private func facts(_ asset: FilmAsset, alone: Bool) -> some View {
        HStack(spacing: 14) {
            Text(asset.filename).fontWeight(.medium).foregroundStyle(.white)
            if asset.rating > 0 { Text(String(repeating: "★", count: asset.rating)).foregroundStyle(.yellow) }
            let label = FilmColorLabel(storedValue: asset.colorLabel)
            if label != .none { ColorLabelDot(label: label, size: 9) }
            if asset.isFavorite { Image(systemName: "heart.fill").foregroundStyle(.red) }
            if alone { Text(store.lightboxDetails(for: asset).joined(separator: "  ·  ")) }
        }
        .foregroundStyle(.white.opacity(isGray ? 0.92 : 0.66))
        .lineLimit(1)
        .frame(height: 20)
        .accessibilityElement(children: .combine)
    }

    // jnl-feature: second-display.comparison
    private func comparison(_ asset: FilmAsset) -> some View {
        let sides = store.secondDisplaySides
        var pairsPhotos = false
        for case .photo? in sides { pairsPhotos = true }
        return HStack(spacing: 0) {
            ForEach(sides.indices, id: \.self) { index in
                VStack(spacing: 12) {
                    SecondDisplayPhoto(asset: asset, reference: sides[index], isSmall: false)
                    Text(sides[index].map(store.title(for:))
                        ?? (pairsPhotos ? asset.filename : L10n.catalogueTitle("compare.current", fallback: "当前显影")))
                        .foregroundStyle(.white.opacity(0.66))
                        .lineLimit(1)
                        .frame(height: 20)
                }
                .padding(24)
            }
        }
    }

    private var controls: some View {
        HStack(spacing: 4) {
            ForEach(SecondDisplayContent.allCases, id: \.self) { item in
                button(item.title, isOn: content == item) { store.perform(.secondDisplayContent(item)) }
            }
            Divider().frame(height: 18).padding(.horizontal, 4)
            // jnl-feature: second-display.lock
            let isLocked = store.secondDisplayLock != nil
            button(isLocked ? L10n.catalogueTitle("windows.secondDisplay.locked", fallback: "已锁定") : store.title(for: .secondDisplayLock),
                   symbol: isLocked ? "lock.fill" : "lock.open", isOn: isLocked) { store.perform(.secondDisplayLock) }
                .disabled(!store.canPerform(.secondDisplayLock))
            Button { store.closeSecondDisplay() } label: {
                Image(systemName: "xmark").frame(width: 32, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(store.title(for: .secondDisplay))
            .accessibilityLabel(store.title(for: .secondDisplay))
        }
        .padding(.horizontal, 6)
        .frame(height: 40)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private func button(_ title: String, symbol: String? = nil, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol) }
                Text(title)
            }
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(.white.opacity(isOn ? 0.18 : 0), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct SecondDisplayPhoto: View {
    @Environment(LibraryStore.self) private var store
    let asset: FilmAsset
    let reference: ComparisonReference?
    let isSmall: Bool
    @State private var own: (render: ComparisonRender, image: StudioImage)?
    @State private var failed = false

    private var render: ComparisonRender? { store.comparisonRender(reference, for: asset) }
    private var ready: StudioImage? { reference == nil ? store.secondDisplayPicture(of: asset) : nil }

    /// While an edit settles, the last picture of this photo stays.
    private var picture: StudioImage? {
        if let ready { return ready }
        if let own, own.render.asset.id == render?.asset.id, own.render.isOriginal == render?.isOriginal { return own.image }
        return reference == nil ? store.thumbnails[asset.id] : nil
    }

    private struct Need: Equatable {
        let render: ComparisonRender?
        let isReady: Bool
    }

    var body: some View {
        ZStack {
            if store.isSourceMissing(asset) {
                ContentUnavailableView("原片已离线", systemImage: "externaldrive.badge.exclamationmark", description: Text(asset.filename))
            } else if let picture {
                Image(nsImage: picture.nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .accessibilityLabel(asset.filename)
            } else if failed {
                ContentUnavailableView(L10n.catalogueTitle("windows.unavailable", fallback: "无法载入预览"), systemImage: "photo.badge.exclamationmark")
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Need(render: render, isReady: ready != nil)) { await load() }
    }

    private func load() async {
        guard ready == nil, let render, own?.render != render, !store.isSourceMissing(asset) else { return }
        failed = false
        if reference == nil, store.selectedAssetID == asset.id {
            // The workspace is about to have the same picture.
            await store.awaitPreview()
        } else if own != nil {
            // Turning or cropping repeats quickly; draw the last state only.
            try? await Task.sleep(for: .milliseconds(80))
        }
        guard !Task.isCancelled, ready == nil else { return }
        let edge = isSmall ? 1600 : PreviewQuality.current(in: store.platform.defaults).maxDimension
        do {
            let image = try await store.comparisonImage(render, maxDimension: edge)
            if !Task.isCancelled { own = (render, image) }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

/// SwiftUI reports the pointer only to the window with the keys.
private struct PointerWatch: NSViewRepresentable {
    let isResting: Bool
    let moved: () -> Void

    final class View: NSView {
        var moved: () -> Void = {}
        var isResting = false {
            didSet {
                // Only the pointer on this display. The next movement brings it back.
                guard isResting, !oldValue, let window, window.frame.contains(NSEvent.mouseLocation) else { return }
                NSCursor.setHiddenUntilMouseMoves(true)
            }
        }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
        }
        override func mouseMoved(with event: NSEvent) { moved() }
    }

    func makeNSView(context: Context) -> View { View() }
    func updateNSView(_ view: View, context: Context) {
        view.moved = moved
        view.isResting = isResting
    }
}
