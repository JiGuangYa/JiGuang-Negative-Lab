import AppKit
import JNLCore
import SwiftUI

/// The main window: a native three-column split view (source list, contact
/// sheet, preview) with a trailing inspector and a unified Liquid Glass toolbar.
struct AppShellView: View {
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.undoManager) private var undoManager
    @AppStorage("JNLShowsInspector") private var showsInspector = true
    @AppStorage("JNLShowsFilmstrip") private var showsFilmstrip = false
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var hostWindow: NSWindow?

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView()
        } content: {
            ContactSheetView()
        } detail: {
            DetailWorkspaceView(showsFilmstrip: showsFilmstrip)
                .toolbar { detailToolbar }
                .alert(
                    "无法读取图库",
                    isPresented: Binding(
                        get: { store.libraryLoadFailure != nil },
                        // Dismissal only hides the alert; recovery actions do
                        // not depend on it and the banner can reopen it.
                        set: { if !$0 { store.libraryLoadFailure = nil } }
                    ),
                    presenting: store.libraryLoadFailure
                ) { failure in
                    if let date = failure.backupDate {
                        Button("从 \(date.formatted(date: .abbreviated, time: .shortened)) 的备份恢复") {
                            store.restoreLibraryFromBackup()
                        }
                    }
                    Button("开始新的空图库（保留原文件副本）") {
                        store.startNewLibraryAfterLoadFailure()
                    }
                    Button("暂不处理（只读）", role: .cancel) {
                        store.keepLibraryReadOnly()
                    }
                } message: { failure in
                    Text(failure.message)
                }
                .inspector(isPresented: $showsInspector) {
                    InspectorView()
                }
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: "搜索文件名、胶卷或型号")
        .background(WindowReader(window: $hostWindow))
        .modifier(LibraryKeyboardShortcuts(window: hostWindow))
        .onAppear { store.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .focusedSceneValue(\.workspaceLayout, WorkspaceLayout(
            showsInspector: $showsInspector,
            showsFilmstrip: $showsFilmstrip,
            columnVisibility: $columnVisibility
        ))
        .sheet(item: $store.filmStripSplitDraft) { draft in
            FilmStripSplitView(draft: draft)
                .environmentObject(store)
        }
        .sheet(isPresented: $store.isShowingExportSetup) {
            ExportSetupView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.isShowingExportQueue) {
            ExportQueueView()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.isShowingSelectivePaste) {
            SelectivePasteView()
                .environmentObject(store)
        }
        .alert(
            "JiGuang Negative Lab",
            isPresented: Binding(
                get: { store.showingError != nil },
                set: { if !$0 { store.showingError = nil } }
            )
        ) {
            Button("好") { store.showingError = nil }
        } message: {
            Text(store.showingError ?? "")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !store.isBatchRunning else { return false }
            Task { await store.importURLs(urls) }
            return true
        }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button("一键去色罩当前照片") { store.convertSelected() }
                    .disabled(!store.canDevelopSelection || store.isBatchRunning)
                Button(batchConversionTitle) { store.startBatchConversion() }
                    .disabled(store.batchConversionCandidates.isEmpty || store.isBatchRunning)
                Divider()
                Button("重新分析画幅与片基") { store.reanalyzeSelectedFilm() }
                    .disabled(!store.canDevelopSelection || store.selectedAsset?.isConverted != true || store.isBatchRunning)
            } label: {
                Label("去色罩", systemImage: "wand.and.stars")
            } primaryAction: {
                store.convertSelected()
            }
            .help("一键去色罩（⌘N）；展开可批量处理")
            .disabled(store.selectedAsset == nil && store.batchConversionCandidates.isEmpty)

            Button {
                store.toggleOriginalPreview()
            } label: {
                Label(
                    store.isShowingOriginal ? "返回显影效果" : "对比未调整原片",
                    systemImage: store.isShowingOriginal ? "circle.lefthalf.filled.inverse" : "circle.lefthalf.filled"
                )
            }
            .help(store.isShowingOriginal ? "返回显影效果（\\）" : "对比未调整原片（\\）")
            .disabled(store.selectedAsset == nil || store.isRendering)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                store.isShowingExportQueue = true
            } label: {
                Label {
                    Text("导出队列")
                } icon: {
                    BadgedSymbol(
                        systemName: "tray.full",
                        count: store.pendingExportCount + store.failedExportCount,
                        isAlert: store.failedExportCount > 0
                    )
                }
            }
            .help(exportQueueHelp)

            Button {
                store.exportSelection()
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            }
            .help(store.selectedAssetCount > 1 ? "导出所选 \(store.selectedAssetCount) 张（⇧⌘E）" : "导出（⇧⌘E）")
            .disabled(!store.canExportSelection || store.isBatchRunning)
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { showsInspector.toggle() }
            } label: {
                Label(showsInspector ? "隐藏检查器" : "显示检查器", systemImage: "sidebar.right")
            }
            .help(showsInspector ? "隐藏检查器（⌥⌘I）" : "显示检查器（⌥⌘I）")
        }
    }

    private var batchConversionTitle: String {
        if store.hasMultipleSelection { return "批量去色罩所选 \(store.batchConversionCandidates.count) 张" }
        return store.selectedSection == .roll
            ? "批量去色罩本卷 \(store.batchConversionCandidates.count) 张"
            : "批量去色罩当前相簿 \(store.batchConversionCandidates.count) 张"
    }

    private var exportQueueHelp: String {
        let pending = store.pendingExportCount
        let failed = store.failedExportCount
        if failed > 0 { return "导出队列：\(failed) 项失败（⇧⌘J）" }
        if pending > 0 { return "导出队列：\(pending) 项进行中（⇧⌘J）" }
        return "导出队列（⇧⌘J）"
    }
}

/// Preview canvas plus the optional filmstrip.
private struct DetailWorkspaceView: View {
    let showsFilmstrip: Bool

    var body: some View {
        VStack(spacing: 0) {
            FilmPreviewView()
            if showsFilmstrip {
                BottomFilmstripView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showsFilmstrip)
        .background(AppTheme.canvas)
    }
}

/// SF Symbol with a small count badge, used inside toolbar buttons.
private struct BadgedSymbol: View {
    let systemName: String
    let count: Int
    var isAlert = false

    var body: some View {
        Image(systemName: systemName)
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 3)
                        .frame(minWidth: 13, minHeight: 13)
                        .background(isAlert ? Color.red : Color.accentColor, in: Capsule())
                        .offset(x: 8, y: -6)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(count > 0 ? "\(count) 项待关注" : "")
    }
}

// MARK: - Layout state shared with menu commands

struct WorkspaceLayout {
    var showsInspector: Binding<Bool>
    var showsFilmstrip: Binding<Bool>
    var columnVisibility: Binding<NavigationSplitViewVisibility>
}

private struct WorkspaceLayoutKey: FocusedValueKey {
    typealias Value = WorkspaceLayout
}

extension FocusedValues {
    var workspaceLayout: WorkspaceLayout? {
        get { self[WorkspaceLayoutKey.self] }
        set { self[WorkspaceLayoutKey.self] = newValue }
    }
}

// MARK: - Window access and single-key shortcuts

/// Captures the hosting NSWindow so keyboard handling can be scoped to it.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if nsView.window !== window {
            DispatchQueue.main.async { window = nsView.window }
        }
    }
}

/// Lightroom-style bare-key shortcuts (arrows, 0–5, 6–9, ., P, \, Z, R, Q). They are
/// handled by a window-scoped event monitor instead of menu key equivalents so
/// typing in the search field, rename fields or numeric controls is never
/// intercepted.
private final class WindowBox {
    weak var window: NSWindow?
}

private struct LibraryKeyboardShortcuts: ViewModifier {
    @EnvironmentObject private var store: LibraryStore
    let window: NSWindow?
    @State private var monitor: Any?
    @State private var box = WindowBox()

    func body(content: Content) -> some View {
        content
            .onAppear {
                box.window = window
                install()
            }
            .onChange(of: window) { _, window in box.window = window }
            .onDisappear(perform: uninstall)
    }

    private func install() {
        guard monitor == nil else { return }
        let store = store
        let box = box
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Local monitors run on the main thread with the event that is
            // being dispatched; it never escapes this call.
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated {
                Self.handle(event, store: store, window: box.window)
            }
            return handled ? nil : event
        }
    }

    private func uninstall() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    @MainActor
    private static func handle(_ event: NSEvent, store: LibraryStore, window: NSWindow?) -> Bool {
        guard let window,
              let eventWindow = event.window,
              eventWindow === window,
              eventWindow.attachedSheet == nil,
              !Self.isEditingText(in: eventWindow)
        else { return false }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        guard modifiers.isEmpty || modifiers == .shift else { return false }
        let extending = modifiers == .shift

        switch event.keyCode {
        case 123: // ←
            guard !Self.focusIsAdjustable(in: eventWindow) else { return false }
            Task { await store.selectAdjacentAsset(offset: -1, extendingSelection: extending) }
            return true
        case 124: // →
            guard !Self.focusIsAdjustable(in: eventWindow) else { return false }
            Task { await store.selectAdjacentAsset(offset: 1, extendingSelection: extending) }
            return true
        case 115: // Home
            Task { await store.selectBoundaryAsset(last: false) }
            return true
        case 119: // End
            Task { await store.selectBoundaryAsset(last: true) }
            return true
        case 51, 117: // ⌫ / ⌦ — soft delete; undoable and never touches the original
            // While removing dust it deletes the selected spot instead.
            if store.spatialEditingMode == .healSpots {
                if !event.isARepeat, !extending, store.selectedHealSpotID != nil {
                    store.removeSelectedHealSpot()
                }
                return true
            }
            // Holding the key must not walk through the roll trashing photos.
            if event.isARepeat { return true }
            guard !extending, store.selectedSection != .trash, store.selectedAssetCount > 0,
                  !store.isBatchRunning, !store.isSpatialEditing, !store.isEditingFilmAperture
            else { return false }
            store.moveSelectionToTrash()
            return true
        default:
            break
        }

        guard !extending, let key = event.charactersIgnoringModifiers?.lowercased().first else { return false }
        // Marks have field-scoped undo, so culling continues during a batch.
        let canMark = store.selectedAsset != nil && store.selectedSection != .trash
        // Labels and favorites toggle, and auto-advance would walk the roll:
        // a held mark key acts once.
        let isMarkKey = "0123456789.p".contains(key)
        if isMarkKey, canMark, event.isARepeat { return true }
        let next = isMarkKey && canMark ? Self.autoAdvanceTarget(store) : nil
        switch key {
        case "0", "1", "2", "3", "4", "5":
            guard canMark, let value = key.wholeNumberValue else { return false }
            store.setRating(value)
            Self.advance(to: next, store)
            return true
        case "6", "7", "8", "9":
            guard canMark,
                  let label = FilmColorLabel.allCases.first(where: { $0.keyboardDigit == key })
            else { return false }
            store.setColorLabel(label)
            Self.advance(to: next, store)
            return true
        case ".", "p":
            guard canMark else { return false }
            store.toggleFavoriteForSelection()
            Self.advance(to: next, store)
            return true
        case "\\":
            guard store.selectedAsset != nil, !store.isRendering else { return false }
            store.toggleOriginalPreview()
            return true
        case "z":
            guard store.previewImage != nil else { return false }
            store.zoomToggleRequest &+= 1
            return true
        case "r":
            // Lightroom's crop key.
            guard store.canEditCrop || store.spatialEditingMode == .crop, !store.isBatchRunning else { return false }
            store.toggleCropEditing()
            return true
        case "q":
            // Lightroom's spot-removal key.
            guard store.canEditHealSpots || store.spatialEditingMode == .healSpots, !store.isBatchRunning else { return false }
            store.toggleHealSpotEditing()
            return true
        case "x":
            guard store.spatialEditingMode == .crop else { return false }
            store.toggleCropOrientation()
            return true
        case "[", "]":
            guard store.spatialEditingMode == .healSpots else { return false }
            store.stepHealBrushRadius(larger: key == "]")
            return true
        default:
            return false
        }
    }

    /// Culling mode (Settings › 通用 › 标记后自动前进): the photo after a
    /// single marked one, captured before the mark so a rating sort or
    /// filter that moves or hides the marked photo cannot skip frames.
    @MainActor
    private static func autoAdvanceTarget(_ store: LibraryStore) -> FilmAsset.ID? {
        guard AppDefaults.store.bool(forKey: AutoAdvance.defaultsKey),
              store.selectedAssetCount == 1
        else { return nil }
        return store.nextVisibleAssetID
    }

    @MainActor
    private static func advance(to next: FilmAsset.ID?, _ store: LibraryStore) {
        guard let next, store.filteredAssets.contains(where: { $0.id == next }) else { return }
        Task { await store.selectAsset(next) }
    }

    private static func isEditingText(in window: NSWindow) -> Bool {
        let responder = window.firstResponder
        if responder is NSText || responder is NSTextView { return true }
        if let field = responder as? NSTextField, field.isEditable { return true }
        return false
    }

    /// Arrow keys keep their native meaning for sliders, steppers and pickers.
    private static func focusIsAdjustable(in window: NSWindow) -> Bool {
        let responder = window.firstResponder
        return responder is NSSlider
            || responder is NSStepper
            || responder is NSSegmentedControl
            || responder is NSPopUpButton
            || responder is NSDatePicker
    }
}
