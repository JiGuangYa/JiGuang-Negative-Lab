import AppKit
import JNLStudio
import SwiftUI

/// A borderless presentation surface for a second monitor.  It deliberately
/// has no editing controls so the main window remains the source of truth.
struct SecondDisplayView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismissWindow) private var dismissWindow
    @State private var window: NSWindow?
    @State private var lockedImage: StudioImage?

    private var state: SecondDisplayState? { store.secondDisplay }
    private var asset: FilmAsset? { state.flatMap { store.asset(withID: $0.assetID) } }

    private var image: StudioImage? {
        guard let state else { return nil }
        if state.mode == .locked { return lockedImage ?? store.thumbnails[state.assetID] }
        if store.previewAssetID == state.assetID, let preview = store.previewImage { return preview }
        if let asset, let page = store.previewPage(for: asset) { return page }
        return store.thumbnails[state.assetID]
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(nsImage: image.nsImage)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .padding(28)
                    .accessibilityLabel(asset?.filename ?? L10n.catalogueTitle("windows.secondDisplay.photo", fallback: "照片"))
            } else if let asset {
                ContentUnavailableView(
                    L10n.catalogueTitle("windows.secondDisplay.loading", fallback: "正在载入照片"),
                    systemImage: "photo",
                    description: Text(asset.filename)
                )
                .foregroundStyle(.white)
            } else {
                ContentUnavailableView(
                    L10n.catalogueTitle("windows.secondDisplay.unavailable", fallback: "第二显示器已断开"),
                    systemImage: "display.2",
                    description: Text(L10n.catalogueTitle("windows.secondDisplay.closeHint", fallback: "返回主窗口继续操作"))
                )
                .foregroundStyle(.white)
            }
            VStack {
                HStack {
                    if state?.showsOriginal == true {
                        Label(L10n.catalogueTitle("windows.secondDisplay.original", fallback: "未调整原片"), systemImage: "eye")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 12)
                            .frame(height: 30)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer()
                    Button {
                        store.closeSecondDisplay()
                        dismissWindow(id: "second-display")
                    } label: {
                        Label(L10n.catalogueTitle("windows.secondDisplay.close", fallback: "关闭第二显示器"), systemImage: "xmark")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.black.opacity(0.55))
                    .foregroundStyle(.white)
                    .accessibilityLabel(L10n.catalogueTitle("windows.secondDisplay.close", fallback: "关闭第二显示器"))
                }
                Spacer()
                if let asset, state?.mode == .locked {
                    Text(asset.filename)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.82))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(24)
        }
        .background(WindowReader(window: $window))
        .onAppear {
            configureWindow(window)
            captureLockedImage()
        }
        .onChange(of: window) { _, value in configureWindow(value) }
        .onChange(of: store.secondDisplay?.assetID) { _, _ in captureLockedImage() }
        .onChange(of: store.previewAssetID) { _, _ in captureLockedImage() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            guard let display = state?.displayID else { return }
            let present = NSScreen.screens.contains { screenID($0) == display }
            if !present {
                store.secondDisplayDidRemove(displayID: display)
                dismissWindow(id: "second-display")
            }
        }
        .onDisappear {
            if store.secondDisplay != nil { store.closeSecondDisplay() }
        }
        .preferredColorScheme(.dark)
    }

    private func captureLockedImage() {
        guard let state, state.mode == .locked else {
            lockedImage = nil
            return
        }
        if store.previewAssetID == state.assetID, let preview = store.previewImage {
            lockedImage = preview
        } else if let asset, let page = store.previewPage(for: asset) {
            lockedImage = page
        } else {
            lockedImage = store.thumbnails[state.assetID]
        }
    }

    private func configureWindow(_ window: NSWindow?) {
        guard let window else { return }
        window.level = .floating
        window.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        window.title = L10n.catalogueTitle("windows.secondDisplay.title", fallback: "第二显示器")
        let screens = NSScreen.screens
        let target = state?.displayID.flatMap { id in screens.first { screenID($0) == id } }
            ?? screens.dropFirst().first
            ?? screens.first
        if let target { window.setFrame(target.visibleFrame, display: true) }
    }

    private func screenID(_ screen: NSScreen) -> String? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map(String.init)
    }
}
