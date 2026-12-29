import JNLStudio
import AppKit
import AppIntents
import JNLCore
import SwiftUI

@MainActor
final class JNLApplicationDelegate: NSObject, NSApplicationDelegate {
    /// Set by the app once the shared store exists.
    weak var store: LibraryStore?
    weak var updater: UpdateController?
    /// Opened files waiting to be imported together as one roll.
    private var pendingOpenURLs: [URL] = []
    private var isOpenedURLImportScheduled = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        _ = AppLanguage.atLaunch
        AppAppearance.apply(
            AppDefaults.store.string(forKey: AppAppearance.defaultsKey) ?? AppAppearance.dark.rawValue
        )
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if !AppKitPlatformServices.isBackgroundDiagnostic { NSApp.activate() }
    }

    /// Finder "Open With", Dock drops and `open -a` import the files as a roll.
    /// SwiftUI delivers part of an open event to the library window's
    /// `onOpenURL` and forwards the remaining files here.
    // jnl-feature: shell.open
    func application(_ application: NSApplication, open urls: [URL]) {
        receiveOpenedURLs(urls)
    }

    /// Both halves of an open event arrive back to back on the main actor;
    /// importing on the next turn keeps them in a single roll.
    func receiveOpenedURLs(_ urls: [URL]) {
        pendingOpenURLs.append(contentsOf: urls)
        scheduleOpenedURLImport()
    }

    func attach(_ store: LibraryStore) {
        guard self.store !== store else { return }
        self.store = store
        scheduleOpenedURLImport()
    }

    private func scheduleOpenedURLImport() {
        guard store != nil, !pendingOpenURLs.isEmpty, !isOpenedURLImportScheduled else { return }
        isOpenedURLImportScheduled = true
        Task { [weak self] in await self?.importPendingOpenedURLs() }
    }

    private func importPendingOpenedURLs() async {
        isOpenedURLImportScheduled = false
        guard let store, !pendingOpenURLs.isEmpty else { return }
        let urls = pendingOpenURLs
        pendingOpenURLs.removeAll()
        await store.importURLs(urls)
    }

    // jnl-feature: shell.quit
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        guard let prompt = store.terminationPrompt() else { return .terminateNow }
        return AppKitPlatformServices.runModal(prompt) == nil ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.endSecondDisplay()
        updater?.installReadyUpdateOnQuit()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}

@main
// jnl-feature: shell.about
struct JiGuangNegativeLabApp: App {
    @NSApplicationDelegateAdaptor(JNLApplicationDelegate.self) private var appDelegate
    @State private var store: LibraryStore
    @State private var updater = UpdateController()

    init() {
        let library = LibraryStore()
        _store = State(initialValue: library)
        AppDependencyManager.shared.add(dependency: library)
    }

    var body: some Scene {
        Window("JiGuang Negative Lab", id: "library") {
            AppShellView()
                .environment(store)
                .environment(store.thumbnailCache)
                .environment(updater)
                .defaultAppStorage(AppDefaults.store)
                .frame(minWidth: 1_080, minHeight: 680)
                .scalesText()
                // SwiftUI routes opened files to this scene. Without a handler it
                // re-presents the single window for every file, closing and
                // ordering it front once per file before it settles.
                .onOpenURL { url in
                    appDelegate.receiveOpenedURLs([url])
                }
                .onAppear {
                    appDelegate.attach(store)
                    if !AppKitPlatformServices.isBackgroundDiagnostic,
                       let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
                        store.configureRelease(version, changelog: Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"))
                    }
                    appDelegate.updater = updater
                    updater.isBusy = { [weak store = store] in store?.blocksUpdateRestart ?? false }
                    if !AppKitPlatformServices.isBackgroundDiagnostic {
                        updater.start()
                        store.startScanChecks()
                    }
                }
        }
        .defaultSize(width: 1_440, height: 900)
        .defaultLaunchBehavior(.presented)
        .windowToolbarStyle(.unified)
        .commands {
            UpdateCommands(updater: updater)
            LibraryCommands(store: store)
        }

        Window("JiGuang Negative Lab 快捷键", id: "shortcuts") {
            KeyboardShortcutsView()
                .environment(store)
                .padding(20)
                .frame(width: CGFloat(520).withText)
                .scalesText()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Window(L10n.catalogueTitle("command.guide", fallback: "使用手册"), id: "guide") {
            GuideView()
                .environment(store)
                .frame(minWidth: CGFloat(640).withText, minHeight: 420)
                .scalesText()
        }
        .defaultSize(width: 860, height: 640)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        Settings {
            SettingsView()
                .environment(store)
                .defaultAppStorage(AppDefaults.store)
        }
    }
}

/// 检查更新… right after About in the app menu.
// jnl-feature: update.check
private struct UpdateCommands: Commands {
    var updater: UpdateController

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button(L10n.string(.updateCheck)) {
                updater.checkForUpdates()
            }
            .disabled(!updater.canCheck)
        }
    }
}

/// The shared menus in the places macOS has for them. Single-key shortcuts
/// (ratings, labels, arrows) are listed in Settings › 快捷键 and handled by the
/// window's key monitor.
// jnl-feature: shell.menu
// jnl-feature: shell.import
// jnl-feature: shell.inspector
// jnl-feature: shell.histogram
// jnl-feature: tether.setup
// jnl-feature: album.new
// jnl-feature: album.create
// jnl-feature: album.collect
// jnl-feature: album.toggle
// jnl-feature: album.remove
// jnl-feature: album.earlier
// jnl-feature: album.later
// jnl-feature: album.first
// jnl-feature: album.last
// jnl-feature: yearbook.show
// jnl-feature: lightbox.open
// jnl-feature: second-display.window
// jnl-feature: edit.copy
// jnl-feature: edit.copy-photos
// jnl-feature: edit.external
// jnl-feature: photoprint.show
// jnl-feature: edit.paste
// jnl-feature: edit.selective
// jnl-feature: edit.reuse
// jnl-feature: edit.convert
// jnl-feature: edit.slide
// jnl-feature: edit.negative
// jnl-feature: edit.black-and-white
// jnl-feature: edit.lock
// jnl-feature: edit.reset
// jnl-feature: edit.batch
// jnl-feature: edit.cancel
// jnl-feature: edit.finish
private struct LibraryCommands: Commands {
    var store: LibraryStore
    @FocusedValue(\.workspaceLayout) private var layout

    var body: some Commands {
        // What comes in stands where the system has New, what goes out below
        // Save.
        CommandGroup(replacing: .newItem) { rows(StudioMenu.sections(.file).prefix(2)) }
        CommandGroup(after: .saveItem) {
            Divider()
            rows(StudioMenu.sections(.file).dropFirst(2))
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            rows(StudioMenu.sections(.edit))
        }

        SidebarCommands()

        CommandGroup(after: .sidebar) {
            Divider()
            rows(StudioMenu.sections(.view))
            Divider()
        }

        CommandMenu(StudioMenu.Title.roll.title) { rows(StudioMenu.sections(.roll)) }
        CommandMenu(StudioMenu.Title.photo.title) { rows(StudioMenu.sections(.photo)) }
        CommandMenu(StudioMenu.Title.develop.title) { rows(StudioMenu.sections(.develop)) }

        // jnl-feature: shell.reveal-log
        CommandGroup(replacing: .help) { rows(StudioMenu.sections(.help)) }
    }

    private func rows(_ sections: some Collection<[StudioMenu.Item]>) -> some View {
        MenuRows(store: store, layout: layout, sections: Array(sections))
    }
}

private struct MenuRows: View {
    let store: LibraryStore
    let layout: WorkspaceLayout?
    let sections: [[StudioMenu.Item]]

    var body: some View {
        let sections = store.rows(sections).map { $0.filter(\.isShown) }.filter { !$0.isEmpty }
        ForEach(sections.indices, id: \.self) { index in
            if index > 0 { Divider() }
            ForEach(sections[index], id: \.self) { item in
                switch item {
                case .command(let command):
                    MenuRow(store: store, layout: layout, command: command, source: .menu)
                case .roll(let command):
                    // Without a roll the row stays, dimmed.
                    MenuRow(store: store, layout: layout, command: command, source: .roll(store.rollInView?.id ?? UUID()))
                case .submenu(let family, let sections):
                    Menu(family.title) { MenuRows(store: store, layout: layout, sections: sections) }
                case .choices:
                    EmptyView()
                }
            }
        }
    }
}

private struct MenuRow: View {
    let store: LibraryStore
    let layout: WorkspaceLayout?
    let command: StudioCommand
    let source: StudioCommand.Source
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if store.isPartlyApplied(command) {
                Button(title, systemImage: "exclamationmark.triangle", action: perform)
            } else if let isOn = store.isOn(command, source: source) {
                Toggle(title, isOn: Binding(get: { isOn }, set: { _ in perform() }))
            } else {
                Button(title, role: command.isDestructive ? .destructive : nil, action: perform)
            }
        }
        .keyboardShortcut(shortcut)
        .disabled(!isEnabled)
        .help(isEnabled ? "" : store.refusal(of: command)?.text ?? "")
    }

    private var isEnabled: Bool { store.canPerform(command, source: source, hasLayout: layout != nil) }

    private var title: String {
        store.title(for: command, source: source, inspectorVisible: layout?.showsInspector.wrappedValue,
                    filmstripVisible: layout?.showsFilmstrip.wrappedValue)
    }

    /// The keys belong to the command itself, not to its variant for a roll.
    /// Esc and ⌘. are left to sheets and fields until there is something to
    /// end.
    private var shortcut: KeyboardShortcut? {
        guard source == .menu else { return nil }
        return switch command {
        case .finishEditing where !store.isSpatialEditing && !store.isComparing: nil
        case .cancelBatch where !store.isBatchRunning: nil
        default: store.menuShortcuts.first { $0.command == command }?.menuShortcut
        }
    }

    private func perform() {
        switch command {
        case .inspector: layout?.showsInspector.wrappedValue.toggle()
        case .filmstrip: layout?.showsFilmstrip.wrappedValue.toggle()
        case .shortcuts: openWindow(id: "shortcuts")
        default: store.perform(command, source: source)
        }
    }
}

private extension StudioMenu.Item {
    var isShown: Bool {
        guard case .command(let command) = self else { return true }
        return !command.comesWithMac
    }
}

private extension LibraryStore {
    func isPartlyApplied(_ command: StudioCommand) -> Bool {
        guard case .applyPreset(let id) = command else { return false }
        return partiallyAppliedPresetID == id && activeDevelopmentPresetID != id
    }
}

private extension ShortcutSpec {
    var menuShortcut: KeyboardShortcut? {
        guard hasKey else { return nil }
        let spec = self
        let key: KeyEquivalent
        switch spec.key {
        case "delete": key = .delete
        case "escape": key = .escape
        case "left": key = .leftArrow
        case "right": key = .rightArrow
        default: key = KeyEquivalent(Character(spec.key))
        }
        var modifiers: EventModifiers = []
        if spec.modifiers.contains(.command) { modifiers.insert(.command) }
        if spec.modifiers.contains(.shift) { modifiers.insert(.shift) }
        if spec.modifiers.contains(.option) { modifiers.insert(.option) }
        if spec.modifiers.contains(.control) { modifiers.insert(.control) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }
}
