import JNLStudio
import AppKit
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
    @State private var store = LibraryStore()
    @State private var updater = UpdateController()

    var body: some Scene {
        Window("JiGuang Negative Lab", id: "library") {
            AppShellView()
                .environment(store)
                .environment(store.thumbnailCache)
                .environment(updater)
                .defaultAppStorage(AppDefaults.store)
                .frame(minWidth: 1_080, minHeight: 680)
                // SwiftUI routes opened files to this scene. Without a handler it
                // re-presents the single window for every file, closing and
                // ordering it front once per file before it settles.
                .onOpenURL { url in
                    appDelegate.receiveOpenedURLs([url])
                }
                .onAppear {
                    appDelegate.attach(store)
                    appDelegate.updater = updater
                    updater.isBusy = { [weak store = store] in store?.blocksUpdateRestart ?? false }
                    if !AppKitPlatformServices.isBackgroundDiagnostic { updater.start() }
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
                .padding(20)
                .frame(width: 520)
        }
        .windowResizability(.contentSize)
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

/// Every menu command. Single-key shortcuts (ratings, labels, arrows) are
/// listed in Settings › 快捷键 and handled by the window's key monitor.
// jnl-feature: shell.menu
private struct LibraryCommands: Commands {
    @Bindable var store: LibraryStore
    @FocusedValue(\.workspaceLayout) private var layout
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // jnl-feature: shell.import
            command(.importPhotos)

            // jnl-feature: tether.setup
            command(.tether)

            // jnl-feature: album.new
            command(.newAlbum)
        }

        CommandGroup(after: .saveItem) {
            command(.exportSelection)

            command(.contactSheet)

            command(.webAlbum)

            command(.frameLog)

            // jnl-feature: yearbook.show
            command(.yearbook)

            command(.exportQueue)

            if store.canRecoverLibrary {
                Divider()
                command(.recoverLibrary)
            }
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            // jnl-feature: edit.copy
            command(.copy)

            // jnl-feature: edit.paste
            command(.paste)

            // jnl-feature: edit.selective
            command(.selectivePaste)
        }

        SidebarCommands()

        CommandGroup(after: .sidebar) {
            Divider()

            // jnl-feature: shell.inspector
            command(.inspector)

            command(.filmstrip)

            command(.actualPixels)

            // jnl-feature: lightbox.open
            command(.lightbox)

            command(.slideshow)

            // jnl-feature: shell.histogram
            Toggle(store.title(for: .histogram), isOn: $store.showHistogram)
                .keyboardShortcut(StudioCommand.histogram.menuShortcut)

            Toggle(store.title(for: .clipping), isOn: Binding(
                get: { store.showsClippingOverlay },
                set: { _ in store.perform(.clipping) }
            ))

            Toggle(store.title(for: .densitometer), isOn: Binding(
                get: { store.showsDensitometer },
                set: { _ in store.perform(.densitometer) }
            ))
            .disabled(!store.canPerform(.densitometer))

            Toggle(store.title(for: .consistency), isOn: Binding(
                get: { store.showsConsistency },
                set: { _ in store.perform(.consistency) }
            ))
            .keyboardShortcut(StudioCommand.consistency.menuShortcut)
            .disabled(!store.canPerform(.consistency))

            Divider()
        }

        CommandMenu("照片") {
            command(.previous)

            command(.next)

            Divider()

            command(.selectAll)

            command(.deselect)

            command(.search)

            Divider()

            Menu("评分") {
                ForEach(StudioOptions.ratings, id: \.self) { value in
                    command(.rate(value))
                }
            }
            .disabled(!store.canPerform(.favorite))

            Menu("色标") {
                ForEach(StudioOptions.colorLabels) { label in
                    command(.label(label))
                }
            }
            .disabled(!store.canPerform(.favorite))

            command(.favorite)

            Divider()

            command(.split)

            command(.virtualCopy)

            command(.reveal)

            Divider()

            if store.selectedSection == .trash {
                command(.restore)

                command(.emptyTrash, role: .destructive)
            } else {
                command(.trash, role: .destructive)
            }
        }

        CommandMenu("显影") {
            // jnl-feature: edit.convert
            command(.convert)

            // jnl-feature: edit.reset
            command(.reset)

            Divider()

            command(.neutralBalance)

            command(.addMask)

            command(.heal)

            command(.detectDust)

            if store.isSpatialEditing || store.isComparing {
                // jnl-feature: edit.finish
                command(.finishEditing)
            }

            Menu("应用显影预设") {
                Section("内置外观") {
                    ForEach(store.builtInDevelopmentPresets) { preset in
                        presetButton(preset)
                    }
                }

                if !store.customDevelopmentPresets.isEmpty {
                    Section("自定义") {
                        ForEach(store.customDevelopmentPresets) { preset in
                            presetButton(preset)
                        }
                    }
                }
            }
            .disabled(!store.canPerform(.savePreset))

            command(.savePreset)

            command(.importPresets)

            command(.exportPreset)

            command(.shareRecipe)

            command(.importRecipe)

            command(.renamePreset)

            command(.deletePreset, role: .destructive)

            Divider()

            command(.saveSnapshot)

            Menu(L10n.catalogueTitle("snapshot.apply", fallback: "恢复快照")) {
                ForEach(store.selectedSnapshots) { command(.applySnapshot($0.id)) }
            }
            .disabled(store.selectedSnapshots.isEmpty)

            Divider()

            command(.reanalyze)

            Toggle(store.title(for: .overlay), isOn: $store.showFilmAnalysisOverlay)
                .disabled(!store.canPerform(.overlay))

            command(.editAperture)

            command(.automaticAperture)

            Divider()

            // jnl-feature: edit.batch
            command(.batch)

            if store.isBatchRunning {
                // jnl-feature: edit.cancel
                command(.cancelBatch)
            }

            Divider()

            command(.compare)

            command(.compareWipe)

            command(.compareSideBySide)

            command(.rotateLeft)

            command(.rotateRight)

            command(.flip)

            command(.autoLevel)

            command(.levelRoll)

            command(.level)

            command(.resetGeometry)

            command(.crop)

            Menu("裁剪比例") {
                ForEach(StudioOptions.cropRatios) { preset in
                    command(.cropRatio(preset))
                }
            }
            .disabled(!store.canPerform(.cropRatio(.free)))

            command(.resetCrop)

            Divider()

            command(.calibrate)
        }

        CommandGroup(replacing: .help) {
            command(.shortcuts)

            command(.revealLibrary)
        }
    }

    private func command(_ command: StudioCommand, role: ButtonRole? = nil) -> some View {
        let title = store.title(for: command, inspectorVisible: layout?.showsInspector.wrappedValue,
                                filmstripVisible: layout?.showsFilmstrip.wrappedValue)
        return Button(title, role: role) {
            switch command {
            case .inspector: layout?.showsInspector.wrappedValue.toggle()
            case .filmstrip: layout?.showsFilmstrip.wrappedValue.toggle()
            case .shortcuts: openWindow(id: "shortcuts")
            default: store.perform(command)
            }
        }
        .keyboardShortcut(command.menuShortcut)
        .disabled(!store.canPerform(command, hasLayout: layout != nil))
    }

    private func presetButton(_ preset: DevelopmentPreset) -> some View {
        Button {
            store.perform(.applyPreset(preset.id))
        } label: {
            if store.activeDevelopmentPresetID == preset.id {
                Label(preset.name, systemImage: "checkmark")
            } else if store.partiallyAppliedPresetID == preset.id {
                Label(preset.name, systemImage: "exclamationmark.triangle")
            } else {
                Text(preset.name)
            }
        }
    }
}

private extension StudioCommand {
    var menuShortcut: KeyboardShortcut? {
        guard let spec = ShortcutSpec.menu.first(where: { $0.command == self }) else { return nil }
        let key: KeyEquivalent
        switch spec.key {
        case "delete": key = .delete
        case "escape": key = .escape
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
