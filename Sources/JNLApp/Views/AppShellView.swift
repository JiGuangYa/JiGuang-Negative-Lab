import JNLStudio
import AppKit
import JNLCore
import SwiftUI

// jnl-feature: shell.import-review
private struct ImportReview: View {
    @Environment(LibraryStore.self) private var store
    let request: InterruptedImport

    var body: some View {
        let title = String(format: safetyText("import.interrupted", "导入中断 · %@ 个文件 · %@ → %@"),
                           String(request.count), request.first,
                           request.separateRolls == true ? safetyText("studio.rollPerFolder", "每个文件夹一卷") : request.destination)
        HStack(spacing: 12) {
            Image(systemName: "arrow.clockwise.circle").foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(.headline).lineLimit(2).truncationMode(.middle).help(title)
                Text(verbatim: reason).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button(safetyText("import.resume", "继续导入")) {
                Task { await store.resolveImport(request.id, discard: false) }
            }
            .buttonStyle(.glassProminent)
            .disabled(!request.canResume || store.isBatchRunning)
            .accessibilityHint(reason)
            Button(safetyText("import.discard", "放弃导入")) {
                Task { await store.resolveImport(request.id, discard: true) }
            }
            .buttonStyle(.glass)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(safetyText("shell.import-review", "检查导入内容"))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var reason: String {
        if !request.canResume { return safetyText("import.changed", "图库已更改，请放弃这次导入后重新选择文件。") }
        if store.isBatchRunning { return safetyText("studio.converting", "请等批量去色罩完成后继续。") }
        return safetyText("import.detail", "继续时会重新核对原片。放弃导入会保留原片和已核对的副本。")
    }
}

/// The main window: a native three-column split view (source list, contact
/// sheet, preview) with a trailing inspector and a unified Liquid Glass toolbar.
struct AppShellView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.undoManager) private var undoManager
    @AppStorage("JNLShowsInspector") private var showsInspector = true
    @AppStorage("JNLShowsFilmstrip") private var showsFilmstrip = false
    // jnl-feature: shell.sidebar
    @State private var columnVisibility = NavigationSplitViewVisibility.all
    @State private var hostWindow: NSWindow?
    @Environment(UpdateController.self) private var updater
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @State private var pendingCommand: PaletteRow?
    @FocusState private var searching: Bool

    // jnl-feature: shell.photo-only
    /// The stored layout stays as it is while only the photo shows. A panel
    /// called back by its own command ends that and leaves the others hidden.
    private var inspectorShown: Binding<Bool> {
        Binding(get: { showsInspector && !store.isPhotoOnly }, set: { shown in
            guard store.isPhotoOnly else { return showsInspector = shown }
            if shown { leavePhotoOnly(inspector: true) }
        })
    }

    private var filmstripShown: Binding<Bool> {
        Binding(get: { showsFilmstrip && !store.isPhotoOnly }, set: { shown in
            guard store.isPhotoOnly else { return showsFilmstrip = shown }
            if shown { leavePhotoOnly(filmstrip: true) }
        })
    }

    private var columnsShown: Binding<NavigationSplitViewVisibility> {
        Binding(get: { store.isPhotoOnly ? .detailOnly : columnVisibility }, set: { columns in
            guard store.isPhotoOnly else { return columnVisibility = columns }
            if columns != .detailOnly { leavePhotoOnly(columns: .all) }
        })
    }

    /// The contact sheet has no switch of its own on Windows, so it returns
    /// with whichever panel is asked for.
    private func leavePhotoOnly(columns: NavigationSplitViewVisibility = .doubleColumn,
                                inspector: Bool = false, filmstrip: Bool = false) {
        columnVisibility = columns
        showsInspector = inspector
        showsFilmstrip = filmstrip
        store.endPhotoOnly()
    }

    private func runPendingCommand() {
        guard let chosen = pendingCommand else { return }
        pendingCommand = nil
        guard case .command(let row) = chosen.content else {
            if case .place(let place) = chosen.content { Task { await store.openPlace(place.target, id: place.id) } }
            return
        }
        store.rememberCommand(row.recentID)
        switch row.command {
        case .sidebar: columnsShown.wrappedValue = columnsShown.wrappedValue == .all ? .doubleColumn : .all
        case .inspector: inspectorShown.wrappedValue.toggle()
        case .filmstrip: filmstripShown.wrappedValue.toggle()
        case .shortcuts: openWindow(id: "shortcuts")
        case .settings: openSettings()
        case .checkUpdates: if updater.canCheck { updater.checkForUpdates() }
        default: store.perform(row.command, source: row.source)
        }
    }

    // jnl-feature: workspace.resize
    var body: some View {
        @Bindable var store = store
        NavigationSplitView(columnVisibility: columnsShown) {
            SidebarView()
        } content: {
            ContactSheetView()
        } detail: {
            DetailWorkspaceView(showsFilmstrip: filmstripShown.wrappedValue)
                .toolbar { detailToolbar }
                // jnl-feature: protection.readonly
                // jnl-feature: protection.recover
                // jnl-feature: protection.warning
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
                        // jnl-feature: protection.backup
                        Button("从 \(date.formatted(date: .abbreviated, time: .shortened)) 的备份恢复") {
                            store.restoreLibraryFromBackup()
                        }
                    }
                    // jnl-feature: protection.new
                    Button("开始新的空图库（保留原文件副本）") {
                        store.startNewLibraryAfterLoadFailure()
                    }
                    // jnl-feature: protection.later
                    Button("暂不处理（只读）", role: .cancel) {
                        store.keepLibraryReadOnly()
                    }
                } message: { failure in
                    Text(failure.message)
                }
                .inspector(isPresented: inspectorShown) {
                    InspectorView()
                }
        }
        .navigationSplitViewStyle(.balanced)
        .safeAreaInset(edge: .top) {
            if let request = store.interruptedImport, !store.isImporting, !store.isLibraryWriteProtected {
                ImportReview(request: request)
            }
        }
        // jnl-feature: workspace.search
        .searchable(text: $store.searchText, placement: .toolbar,
                    prompt: Text(L10n.catalogueTitle("windows.workspace.search", fallback: "搜索照片、胶卷或拍摄档案")))
        // jnl-feature: workspace.search-fields
        .searchSuggestions {
            ForEach(LibrarySearch.suggestions(store.searchText), id: \.self) { text in
                Text(text).searchCompletion(text)
            }
        }
        .searchFocused($searching)
        // Return goes on with the photos it found.
        .onSubmit(of: .search) { searching = false }
        .onChange(of: store.searchRequest) { _, _ in searching = true }
        .modifier(GuideLinks(window: hostWindow, inspector: inspectorShown))
        .onChange(of: store.wantsRollFilter) { _, wanted in
            if wanted, columnsShown.wrappedValue != .all { columnsShown.wrappedValue = .all }
        }
        // The key is released in another window then.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            if note.object as? NSWindow === hostWindow {
                store.isHandHeld = false
                store.printerHold = nil
                store.dropOriginalHold()
                store.dropCastHold()
                store.endSpeedEdit()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            // App deactivation does not always make the workspace window resign key first.
            store.dropOriginalHold()
            store.endSpeedEdit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            // An open menu keeps the release of the key to itself.
            store.dropOriginalHold()
            store.endSpeedEdit()
        }
        .background(WindowReader(window: $hostWindow))
        .onChange(of: hostWindow) { _, window in
            // Keep the isolated window below the desktop, without activating
            // the app. Stage Manager would otherwise capture a miniature.
            if AppKitPlatformServices.isBackgroundDiagnostic, let window {
                window.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
                window.collectionBehavior = [.canJoinAllApplications, .ignoresCycle]
                window.ignoresMouseEvents = true
                window.setContentSize(NSSize(width: 1440, height: 900))
                NSLog("JNL background window %d", window.windowNumber)
            }
        }
        .modifier(LibraryKeyboardShortcuts(window: hostWindow))
        .modifier(LightboxPresenter(parent: hostWindow))
        .modifier(SecondDisplayPresenter(workspace: hostWindow))
        .onAppear { store.undoManager = undoManager }
        // jnl-feature: edit.undo
        // jnl-feature: edit.redo
        .onChange(of: undoManager) { _, manager in store.undoManager = manager }
        .focusedSceneValue(\.workspaceLayout, WorkspaceLayout(
            showsInspector: inspectorShown,
            showsFilmstrip: filmstripShown,
            columnVisibility: columnsShown
        ))
        // One chain of all sheets is too much for the type checker.
        .modifier(RollSheets())
        .modifier(PhotoSheets())
        .modifier(ExportSheets())
        .modifier(ReleaseNotesSheet())
        .sheet(isPresented: $store.showsCommandPalette, onDismiss: runPendingCommand) {
            CommandPalette(inspector: inspectorShown.wrappedValue, filmstrip: filmstripShown.wrappedValue) { row in
                pendingCommand = row
                store.showsCommandPalette = false
            }
        }
        // jnl-feature: workspace.alert
        .workspaceAlert(store, in: .window)
        // jnl-feature: shell.drop
        .dropDestination(for: URL.self, isEnabled: !store.isBatchRunning) { urls, _ in
            Task { await store.importURLs(urls) }
        }
    }

    @ToolbarContentBuilder
    private var detailToolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Button(store.title(for: .convert)) { store.perform(.convert) }
                    .disabled(!store.canPerform(.convert))
                Button(store.title(for: .batch)) { store.perform(.batch) }
                    .disabled(!store.canPerform(.batch))
                Divider()
                Button("重新分析画幅与片基") { store.perform(.reanalyze) }
                    .disabled(!store.canPerform(.reanalyze))
            } label: {
                Label(store.title(for: .convert), systemImage: "wand.and.stars")
            } primaryAction: {
                store.perform(.convert)
            }
            .help(store.title(for: .convert) + "（⌘N）")
            .disabled(!store.showsConversionActions)

            Button {
                store.toggleOriginalPreview()
            } label: {
                Label(
                    store.isShowingOriginal ? "返回显影效果" : "对比未调整原片",
                    systemImage: store.isShowingOriginal ? "circle.lefthalf.filled.inverse" : "circle.lefthalf.filled"
                )
            }
            .help(store.isShowingOriginal ? "返回显影效果（\\）" : "对比未调整原片（\\）")
            .disabled(!store.canCompareSelected)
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
            .help(store.exportQueueHelp)

            // jnl-feature: export.previous
            Menu {
                Button(store.title(for: .exportPrevious)) { store.perform(.exportPrevious) }
                    .help(store.previousExportSummary ?? store.title(for: .exportPrevious))
                Button(store.title(for: .exportSelection)) { store.exportSelection() }
            } label: {
                Label("导出", systemImage: "square.and.arrow.up")
            } primaryAction: {
                store.exportSelection()
            }
            .help(store.previousExportSummary ?? store.title(for: .exportSelection))
            .disabled(!store.canPerform(.exportSelection))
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


}

/// Preview canvas plus the optional roll comparison and filmstrip.
private struct DetailWorkspaceView: View {
    @Environment(LibraryStore.self) private var store
    let showsFilmstrip: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let session = store.tether {
                TetherBar(session: session)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            FilmPreviewView()
            // jnl-feature: preview.first-roll
            // jnl-feature: preview.mask-hint
            if store.showsMaskHint {
                Label(L10n.catalogueTitle("windows.preview.mask-hint", fallback: "橙色是底片的色罩，去色罩后显示正常颜色"),
                      systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .lineLimit(2)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .transition(.opacity)
            } else if let hint = store.firstRollHint {
                FirstRollOptions(hint: hint)
                    .transition(.opacity)
            }
            if store.showsConsistency {
                ConsistencyView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if showsFilmstrip {
                BottomFilmstripView()
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showsFilmstrip)
        .animation(.snappy(duration: 0.25), value: store.showsConsistency)
        .animation(.snappy(duration: 0.25), value: store.showsMaskHint)
        .animation(.snappy(duration: 0.25), value: store.firstRollHint)
        .animation(.snappy(duration: 0.25), value: store.tether != nil)
        .background(AppTheme.canvas)
    }
}

/// Occupies the same space below the picture as the film mask explanation.
private struct FirstRollOptions: View {
    @Environment(LibraryStore.self) private var store
    let hint: FirstRollHint

    var body: some View {
        let dismiss = L10n.catalogueTitle("firstRoll.dismiss", fallback: "关闭导出提示")
        HStack(spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { choices }.fixedSize()
                VStack(spacing: 6) { choices }
            }
            Button { store.followFirstRoll(hint, .dismiss) } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel(dismiss)
            .help(dismiss)
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.catalogueTitle("preview.first-roll", fallback: "第一卷的导出选项"))
    }

    @ViewBuilder private var choices: some View {
        Button(L10n.catalogueTitle("firstRoll.photo", fallback: "导出这张照片…")) {
            store.followFirstRoll(hint, .photo)
        }
        if hint.total > 1 {
            let title = hint.remaining > 0
                ? String(format: L10n.catalogueTitle("firstRoll.develop", fallback: "再去色罩 %@ 张并导出整卷 %@ 张…"),
                         "\(hint.remaining)", "\(hint.total)")
                : String(format: L10n.catalogueTitle("firstRoll.roll", fallback: "导出整卷 %@ 张…"), "\(hint.total)")
            Button(title) { store.followFirstRoll(hint, .roll) }
        }
    }
}

/// SF Symbol with a small count badge, used inside toolbar buttons.
// jnl-feature: shell.badge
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
struct WindowReader: NSViewRepresentable {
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

struct LibraryKeyboardShortcuts: ViewModifier {
    @Environment(LibraryStore.self) private var store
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
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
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
              eventWindow === window else { return false }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        let key: String
        switch event.keyCode {
        case 123: key = "left"
        case 124: key = "right"
        case 115: key = "home"
        case 119: key = "end"
        case 51, 117: key = "delete"
        case 53: key = "escape"
        case 126: key = "up"
        case 125: key = "down"
        case 116: key = "pageup"
        case 121: key = "pagedown"
        case 49: key = "space"
        // Only the test strip waits for it.
        case 36, 76: key = "return"
        default:
            guard let character = event.charactersIgnoringModifiers?.lowercased().first else { return false }
            key = String(character)
        }
        // Focus can enter an editor between pressing a speed key and releasing
        // it. End the hold without firing its tap command in the new context.
        if eventWindow.attachedSheet != nil || isEditingText(in: eventWindow) {
            if store.speedEditHold != nil { store.endSpeedEdit() }
            if event.type == .keyUp { store.routeShortcutRelease(key) }
            return false
        }
        if event.type == .keyUp { return store.releaseSpeedEdit(key) || store.routeShortcutRelease(key) }
        guard flags.isEmpty || flags == .shift else {
            // ⌘S or ⌘X is a command, whatever letter is still down.
            store.endSpeedEdit()
            return false
        }
        // A second held letter is consumed by speed edit. It must not trigger
        // its tap command.
        if store.speedEditHold != nil, store.speedEditControl(for: key) != nil { return true }
        // While a letter is held down the arrows change its value.
        if store.speedEditHold != nil {
            if key == "delete" {
                if !event.isARepeat { store.resetHeldSpeedEdit() }
                return true
            }
            if ["left", "right", "up", "down"].contains(key) {
                store.turnSpeedEdit(bySteps: key == "right" || key == "up" ? 1 : -1, fine: flags == .shift)
                return true
            }
        }
        if flags.isEmpty, store.pressSpeedEdit(key, repeating: event.isARepeat) { return true }
        // The sidebar moves through its own rows while it has the focus.
        if key == "up" || key == "down", window.firstResponder is NSTableView { return false }
        // Delete removes the chosen point of the curve, not the photo.
        if store.isEditingCurve, ["up", "down", "left", "right", "delete", "escape"].contains(key) { return false }
        if key == "return", store.testStrip == nil { return false }
        // With full keyboard access Space presses the focused control.
        if key == "space", NSApp.isFullKeyboardAccessEnabled { return false }
        return store.routeShortcut(key, modifiers: flags == .shift ? .shift : [], repeating: event.isARepeat,
                                   adjustable: focusIsAdjustable(in: eventWindow))
    }

    static func isComposing(in window: NSWindow? = NSApp.keyWindow) -> Bool {
        (window?.firstResponder as? NSTextInputClient)?.hasMarkedText() == true
    }

    static func isEditingText(in window: NSWindow) -> Bool {
        let responder = window.firstResponder
        if isComposing(in: window) { return true }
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

/// Sheets that work on a whole roll.
private struct RollSheets: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { store.copyCheck != nil }, set: { if !$0 { store.closeCopyCheck() } })) {
                CopyCheckView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.lightCheck != nil }, set: { if !$0 { store.closeLightCheck() } })) {
                LightCheckView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.fixedDust != nil }, set: { if !$0 { store.endFixedDust() } })) {
                FixedDustView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.whiteSource != nil }, set: { if !$0 { store.endWhiteSource() } })) {
                WhiteSourceView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.retakes != nil }, set: { if !$0, store.retakes != nil { store.closeRetakes() } })) {
                RetakesView().environment(store.thumbnailCache).workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.stockDraft != nil }, set: { if !$0 { store.stockDraft = nil } })) {
                FilmStockView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.moveDraft != nil }, set: { if !$0 { store.closeMove() } })) {
                MoveRollView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(get: { store.rollHistory?.fromSettings == false }, set: { if !$0 { store.closeRollHistory() } })) {
                RollHistoryView()
            }
            .sheet(isPresented: Binding(get: { store.threeLightDraft != nil }, set: { if !$0 { store.closeThreeLight() } })) {
                if let draft = store.threeLightDraft {
                    ThreeLightView(draft: draft).id(draft.id).workspaceAlert(store, in: .sheet)
                }
            }
            .sheet(isPresented: Binding(get: { store.exposureBracketDraft != nil }, set: { if !$0 { store.closeExposureBracket() } })) {
                if let draft = store.exposureBracketDraft {
                    ExposureBracketView(draft: draft).id(draft.id).workspaceAlert(store, in: .sheet)
                }
            }
            .sheet(isPresented: Binding(get: { store.newPhotosDraft != nil }, set: { if !$0 { store.closeNewPhotos() } })) {
                NewPhotosView().workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.renameDraft != nil },
                set: { if !$0 { store.closeRename() } }
            )) {
                RenameFilesView()
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.contactSheet != nil },
                set: { if !$0 { store.endContactSheet() } }
            )) {
                PrintSheetView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.photoPrint != nil },
                set: { if !$0 { store.endPhotoPrint() } }
            )) {
                PhotoPrintView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.webAlbum != nil },
                set: { if !$0 { store.endWebAlbum() } }
            )) {
                WebAlbumView()
                    .environment(store)
                    .environment(store.thumbnailCache)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.scanRigPanel != nil },
                set: { if !$0 { store.closeScanRigs() } }
            )) {
                ScanRigView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.tetherDraft != nil },
                set: { if !$0 { store.endTetherSetup() } }
            )) {
                TetherView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.frameLog != nil },
                set: { if !$0 { store.endFrameLog() } }
            )) {
                FrameLogView()
                    .environment(store)
                    .environment(store.thumbnailCache)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.albumDraft != nil },
                set: { if !$0 { store.albumDraft = nil } }
            )) {
                SmartAlbumView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.yearbook != nil },
                set: { if !$0 { store.yearbook = nil } }
            )) {
                YearbookView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
    }
}

/// Sheets that work on the chosen photos.
private struct PhotoSheets: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var store = store
        content
            .sheet(item: $store.filmStripSplitDraft) { draft in
                FilmStripSplitView(draft: draft)
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.level != nil },
                set: { if !$0 { store.endLevel() } }
            )) {
                LevelView()
                    .environment(store)
                    .environment(store.thumbnailCache)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.match != nil },
                set: { if !$0 { store.endMatch() } }
            )) {
                MatchView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.printMap != nil },
                set: { if !$0 { store.endPrintMap() } }
            )) {
                PrintMapView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: Binding(
                get: { store.recipe != nil },
                set: { if !$0 { store.endRecipe() } }
            )) {
                RecipeView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: $store.isShowingSelectivePaste) {
                SelectivePasteView()
                    .environment(store)
            }
    }
}

/// Exports and what a batch left behind.
private struct ExportSheets: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        @Bindable var store = store
        content
            .sheet(isPresented: $store.isShowingExportSetup) {
                ExportSetupView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: $store.isShowingExportQueue) {
                ExportQueueView()
                    .environment(store)
                    .workspaceAlert(store, in: .sheet)
            }
            .sheet(isPresented: $store.isShowingBatchFailures) {
                BatchFailuresView()
                    .environment(store)
                    .environment(store.thumbnailCache)
                    .workspaceAlert(store, in: .sheet)
            }
    }
}

/// What a new version brings.
private struct ReleaseNotesSheet: ViewModifier {
    @Environment(LibraryStore.self) private var store

    func body(content: Content) -> some View {
        content
            // jnl-feature: shell.whats-new
            .sheet(isPresented: Binding(
                get: { store.releaseNotes != nil },
                set: { if !$0 { store.releaseNotes = nil } }
            )) {
                if let notes = store.releaseNotes {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(store.title(for: .whatsNew) + " · " + notes.version).font(.title2.bold())
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(notes.lines.indices, id: \.self) { i in
                                    let line = notes.lines[i], isItem = line.hasPrefix("- ")
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        if isItem { Text("•").foregroundStyle(.secondary) }
                                        Text(isItem ? String(line.dropFirst(2)) : line)
                                            .font(isItem || i == 0 ? .body : .headline)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .textSelection(.enabled)
                                    }
                                    .padding(.top, isItem || i == 0 ? 0 : 8)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: 440)
                        HStack {
                            Spacer()
                            Button(L10n.catalogueTitle("windows.done", fallback: "完成")) { store.releaseNotes = nil }
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                    .padding(24)
                    .frame(width: CGFloat(520).withText)
                }
            }
    }
}

/// Who presents an error. A window with an attached sheet cannot present
/// another one, and the lightbox covers the window.
enum AlertHost {
    case window, sheet, lightbox
}

extension View {
    /// Route file errors to the active presenter so they are immediately actionable.
    func workspaceAlert(_ store: LibraryStore, in host: AlertHost) -> some View {
        var active: AlertHost {
            if store.isShowingExportSetup || store.isShowingExportQueue { return .sheet }
            if store.moveDraft != nil || store.stockDraft != nil || store.newPhotosDraft != nil || store.threeLightDraft != nil || store.exposureBracketDraft != nil { return .sheet }
            if store.filmStripSplitDraft != nil || store.contactSheet != nil || store.photoPrint != nil || store.recipe != nil || store.printMap != nil || store.frameLog != nil
                || store.albumDraft != nil || store.yearbook != nil || store.webAlbum != nil || store.level != nil || store.match != nil
                || store.copyCheck != nil || store.lightCheck != nil || store.fixedDust != nil || store.whiteSource != nil || store.retakes != nil || store.scanRigPanel != nil || store.tetherDraft != nil || store.renameDraft != nil { return .sheet }
            return store.lightbox == nil ? .window : .lightbox
        }
        return alert(
            "JiGuang Negative Lab",
            isPresented: Binding(
                get: { store.showingError != nil && active == host },
                set: { if !$0 { store.showingError = nil } }
            )
        ) {
            Button("好") { store.showingError = nil }
        } message: {
            Text(store.showingError ?? "")
        }
    }
}
