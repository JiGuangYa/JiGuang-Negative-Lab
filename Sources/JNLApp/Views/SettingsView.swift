import JNLStudio
import AppKit
import JNLCore
import SwiftUI

/// The app's Settings window (⌘,).
// jnl-feature: shell.settings
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("通用", systemImage: "gearshape") {
                GeneralSettingsView()
            }
            Tab("导出", systemImage: "square.and.arrow.up") {
                ExportSettingsView()
            }
            Tab("快捷键", systemImage: "keyboard") {
                KeyboardShortcutsView()
            }
        }
        .frame(width: CGFloat(560).withText, height: 600)
        .scenePadding()
        .scalesText()
    }
}

// jnl-feature: settings.general
private struct GeneralSettingsView: View {
    @Environment(LibraryStore.self) private var store
    // jnl-feature: settings.appearance
    @AppStorage(AppAppearance.defaultsKey) private var appearance = AppAppearance.dark.rawValue
    // jnl-feature: settings.text-size
    @AppStorage(InterfaceTextSize.defaultsKey) private var textSize = InterfaceTextSize.standard
    // jnl-feature: settings.quality
    @AppStorage(PreviewQuality.defaultsKey) private var previewQuality = PreviewQuality.standard.rawValue
    @AppStorage("JNLShowsFilmstrip") private var showsFilmstrip = false
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = false
    // jnl-feature: settings.preset-preview
    @AppStorage(PresetHoverPreview.defaultsKey) private var presetPreview = true
    // jnl-feature: settings.convert-imports
    @AppStorage(ImportConversion.defaultsKey) private var convertsImports = false
    // jnl-feature: settings.auto-balance
    @AppStorage(AutomaticBalance.colourKey) private var balancesColour = true
    // jnl-feature: settings.auto-headroom
    @AppStorage(AutomaticBalance.toneKey) private var keepsQuietScenes = true
    // jnl-feature: settings.notify
    @AppStorage(LibraryStore.notifiesDefaultsKey) private var notifies = true
    // jnl-feature: settings.language
    @State private var language = AppLanguage.chosen
    @State private var restarts = false

    var body: some View {
        Form {
            Section {
                Picker(L10n.catalogueTitle("windows.settings.language", fallback: "界面语言"), selection: $language) {
                    ForEach(InterfaceLanguage.allCases, id: \.self) { language in
                        Text(L10n.catalogueTitle("language." + language.rawValue, fallback: language.nativeName ?? "跟随系统"))
                    }
                }
                if language != AppLanguage.atLaunch {
                    LabeledContent {
                        Button(restarts ? L10n.text("取消") : L10n.catalogueTitle("language.restartButton", fallback: "重新启动 JNL")) {
                            restarts.toggle()
                        }
                    } label: {
                        Text(restarts
                             ? L10n.catalogueTitle("language.restartBusy", fallback: "正在等待进行中的任务完成…")
                             : L10n.catalogueTitle("language.restart", fallback: "重新启动 JiGuang Negative Lab 后，语言设置才会生效。"))
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondaryLabel)
                    }
                }
            }
            .onChange(of: language) { _, value in
                AppLanguage.chosen = value
                if value == AppLanguage.atLaunch { restarts = false }
            }
            .onChange(of: restarts && !store.blocksUpdateRestart) { _, ready in
                guard ready else { return }
                restarts = false
                AppLanguage.restart()
            }

            Section {
                Picker("外观", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                Text("深色环境最适合判断负片转正后的影调；浅色与跟随系统同样使用原生 Liquid Glass。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
                Picker(L10n.catalogueTitle("windows.settings.text-size", fallback: "界面文字"), selection: $textSize) {
                    ForEach(InterfaceTextSize.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(L10n.catalogueTitle("windows.text.hint", fallback: "用于 JNL 的面板、列表和对话框，照片与导出不受影响。"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            Section("挑片") {
                // jnl-feature: settings.advance
                Toggle("用键盘评分、色标或收藏后自动前进到下一张", isOn: $autoAdvance)
                Text("适合快速整卷挑片；只在单选时生效，鼠标点按不会跳转。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            Section("预览") {
                Picker("大图预览质量", selection: $previewQuality) {
                    ForEach(PreviewQuality.allCases) { quality in
                        Text(quality.title).tag(quality.rawValue)
                    }
                }
                Text("更高质量在放大检查颗粒和对焦时更清晰，但 RAW 解码更慢、占用更多内存。缩略图与导出不受影响。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
                // jnl-feature: settings.strip
                Toggle("始终显示底部胶片条", isOn: $showsFilmstrip)
                Toggle(L10n.catalogueTitle("windows.settings.preset-preview", fallback: "指向预设时在照片上预览"), isOn: $presetPreview)
            }

            // jnl-feature: softproof.preview
            Section(L10n.catalogueTitle("softProof.title", fallback: "打印机与相纸软打样")) {
                Toggle(L10n.catalogueTitle("softProof.enable", fallback: "仅在预览中启用软打样"),
                       isOn: Binding(get: { store.softProofSettings.enabled },
                                     set: { store.setSoftProof(enabled: $0) }))
                    .disabled(store.softProofSettings.profileURL == nil)
                HStack {
                    Text(store.softProofSettings.profileURL?.lastPathComponent
                         ?? L10n.catalogueTitle("softProof.profile.none", fallback: "尚未选择 ICC 配置"))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button(L10n.catalogueTitle("softProof.choose", fallback: "选择 ICC 配置")) {
                        store.chooseSoftProofProfile()
                    }
                }
                Picker(L10n.catalogueTitle("softProof.intent", fallback: "渲染意图"),
                       selection: Binding(get: { store.softProofSettings.intent },
                                          set: { store.setSoftProof(intent: $0) })) {
                    ForEach(SoftProofIntent.allCases, id: \.self) { intent in
                        Text(L10n.catalogueTitle(intent.titleKey, fallback: intent == .perceptual ? "感知" : intent == .relativeColorimetric ? "相对色度" : intent == .saturation ? "饱和度" : "绝对色度"))
                            .tag(intent)
                    }
                }
                Toggle(L10n.catalogueTitle("softProof.gamutWarning", fallback: "标出超出色域的区域"),
                       isOn: Binding(get: { store.softProofSettings.gamutWarning },
                                     set: { store.setSoftProof(gamutWarning: $0) }))
                Text(L10n.catalogueTitle("softProof.gamutHint", fallback: "红色区域无法由所选打印机或相纸重现。"))
                    .font(.caption).foregroundStyle(AppTheme.secondaryLabel)
                if let error = store.softProofError {
                    Text(L10n.catalogueTitle(error.code, fallback: "软打样配置无法使用。"))
                        .font(.caption).foregroundStyle(.orange)
                }
            }

            Section(L10n.catalogueTitle("windows.settings.development", fallback: "去色罩")) {
                Toggle(L10n.catalogueTitle("windows.settings.auto-balance", fallback: "自动校正整卷共有的偏色"), isOn: $balancesColour)
                Toggle(L10n.catalogueTitle("windows.settings.auto-headroom", fallback: "不把灰蒙蒙的画面提到全白"), isOn: $keepsQuietScenes)
                Text(L10n.catalogueTitle("windows.settings.development.hint", fallback: "去色罩和重新分析时生效，结果可在检查器里调整或移除。以前处理过的照片不变。"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            Section {
                Toggle(L10n.catalogueTitle("windows.settings.notify", fallback: "后台完成时通知"), isOn: $notifies)
                Text(L10n.catalogueTitle("windows.settings.notify.hint", fallback: "去色罩、导出、印样、网页相册或打印超过 20 秒，而你在用其他软件时，系统会通知你。通知没有声音，也不显示照片和胶卷的名称。"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }

            Section("图库") {
                Toggle(L10n.catalogueTitle("windows.settings.convert-imports", fallback: "导入后自动去色罩"), isOn: $convertsImports)
                LabeledContent("图库位置") {
                    HStack {
                        Text(store.libraryFolderURL.path)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        // jnl-feature: settings.library
                        // jnl-feature: settings.backup
                        Button("显示") {
                            store.platform.reveal(store.libraryFolderURL)
                        }
                    }
                }
                LabeledContent("最近备份") {
                    Text(store.backupStatus.date?.formatted(date: .abbreviated, time: .shortened) ?? L10n.text("尚无备份"))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
                .onAppear { store.backupStatus.refresh() }
                if let roll = store.activeRoll(store.selectedRollID) ?? store.activeRolls.first {
                    LabeledContent(roll.name) {
                        Button(safetyText("library.history", "恢复到以前…")) {
                            store.openRollHistory(roll.id, fromSettings: true)
                        }
                        .disabled(!store.canPerform(.rollHistory, source: .roll(roll.id)))
                    }
                    .sheet(isPresented: Binding(get: { store.rollHistory?.fromSettings == true }, set: { if !$0 { store.closeRollHistory() } })) {
                        RollHistoryView()
                    }
                }
                Text(safetyText("history.keep", "按天保留最近一周的图库，再按周保留八周。空间不足时至少保留三份。备份不含原片。"))
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            ArchiveSettings()
            LibraryCheckSettings()
        }
        .formStyle(.grouped)
        .onChange(of: appearance) { _, value in AppAppearance.apply(value) }
        .onChange(of: textSize) { _, value in TextScale.apply(value) }
        .onChange(of: previewQuality) { _, _ in store.previewQualityDidChange() }
    }
}

// jnl-feature: settings.archive
private struct ArchiveSettings: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let state = store.archive
        Section(safetyText("settings.archive", "另外备份到硬盘")) {
            Text(safetyText("archive.help", "选择文件夹后，每天备份图库、预设、分帧模板、LUT、相簿、翻拍台设置和导出队列。不含原片。"))
                .font(.caption).foregroundStyle(.secondary)
            if let folder = state.folder {
                Text(folder).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                if let date = state.last {
                    LabeledContent(safetyText("settings.backup", "最近备份")) {
                        Text(date.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                if state.sameVolume {
                    Text(safetyText("archive.same", "与图库在同一磁盘上。建议选择另一块硬盘。")).foregroundStyle(.orange)
                }
                if state.overdue {
                    Text(safetyText("archive.overdue", "已一周未能备份，请连接备份硬盘并检查剩余空间。")).foregroundStyle(.orange)
                }
            }
            if state.busy || state.pending {
                HStack {
                    if state.busy {
                        ProgressView(safetyText("archive.busy", "正在核对备份…")).controlSize(.small)
                    } else {
                        Text(safetyText("archive.pending", "备份已核对。请退出并重新打开 JNL 以恢复图库。"))
                    }
                    Spacer()
                    Button(store.title(for: .cancelArchive)) { store.cancelArchive() }
                }
            } else {
                HStack {
                    Button(safetyText("archive.choose", "选择备份文件夹…")) { store.chooseBackupFolder() }
                        .disabled(!store.canPerform(.backupNow))
                    if state.folder != nil {
                        Button(store.title(for: .backupNow)) { store.perform(.backupNow) }
                            .disabled(!store.canPerform(.backupNow))
                        Button(safetyText("archive.stop", "停止每日备份")) { store.stopDailyBackup() }
                    }
                }
                if let reason = store.refusal(of: .backupNow) {
                    Text(reason.text).font(.caption).foregroundStyle(.secondary)
                }
                Button(store.title(for: .restoreArchive)) { store.perform(.restoreArchive) }
                    .disabled(!store.canPerform(.restoreArchive))
            }
        }
    }
}

// jnl-feature: settings.export
private struct ExportSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("默认导出配方") {
                ExportPicturePicker(recipe: $store.exportRecipe)
                let flat = store.exportRecipe.isNegativeMaster
                let encoding = flat ? Binding.constant(store.exportRecipe.normalized) : $store.exportRecipe
                ExportEncodingPickers(recipe: encoding)
                    .disabled(flat)
                ExportSizePickers(recipe: $store.exportRecipe)
                ExportSharpeningPickers(sharpening: encoding.sharpening)
                    .disabled(flat)
                Toggle("写入评分、色标与胶片信息（XMP）", isOn: Binding(
                    get: { store.exportRecipe.resolvedEmbedsMetadata },
                    set: { store.exportRecipe.embedsMetadata = $0 }
                ))
                TextField("命名模板", text: $store.exportRecipe.editableTemplate, prompt: Text("{name}"))
                LabeledContent("摘要", value: store.exportRecipe.summary)
                Text("模板可用 {name} {roll} {stock} {seq} {date} {rating}。导出设置会在下次导出时沿用，并随每个队列任务独立保存。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            Section {
                // jnl-feature: settings.author
                TextField(L10n.catalogueTitle("windows.settings.author", fallback: "作者"), text: $store.exportAuthor)
                // jnl-feature: settings.copyright
                TextField(
                    L10n.catalogueTitle("windows.settings.copyright", fallback: "版权声明"), text: $store.exportCopyright,
                    prompt: Text(verbatim: L10n.catalogueTitle("windows.settings.copyrightExample", fallback: "© {year} 你的名字"))
                )
            } header: {
                Text(L10n.catalogueTitle("windows.settings.signature", fallback: "署名"))
            } footer: {
                Text(verbatim: L10n.catalogueTitle(
                    "windows.settings.signatureHint",
                    fallback: "写入每个导出文件的 XMP 和 EXIF，与是否写入评分无关；留空则不写。{year} 会换成拍摄年份，没有记录时用导出当年。"
                ))
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryLabel)
            }
            Section {
                // jnl-feature: settings.drag-out
                Picker(L10n.catalogueTitle("windows.settings.drag-out", fallback: "拖出的照片"), selection: $store.dragOutFormat) {
                    ForEach(DragOutFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
            } footer: {
                Text(L10n.catalogueTitle(
                    "windows.settings.dragOutHint", fallback: "把缩略图拖到其他程序，得到成片的副本；一次最多 20 张，原片不会移动。"
                ))
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryLabel)
            }
            Section {
                LabeledContent(L10n.catalogueTitle("windows.settings.editor", fallback: "修图软件")) {
                    HStack {
                        Text(store.externalEditorName ?? L10n.catalogueTitle("windows.settings.editorNone", fallback: "尚未选择"))
                            .foregroundStyle(store.externalEditor == nil ? AppTheme.secondaryLabel : AppTheme.label)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("选择…") { store.chooseExternalEditor() }
                    }
                }
            } footer: {
                Text(L10n.catalogueTitle(
                    "windows.settings.editorHint",
                    fallback: "照片以全尺寸 16 位 TIFF（Adobe RGB）打开，并作为正片加入胶卷；在软件里存储后，这里会自动更新。文件放在导出文件夹旁的“JNL 修图”里。"
                ))
                .font(.caption)
                .foregroundStyle(AppTheme.secondaryLabel)
            }
            Section("默认导出文件夹") {
                LabeledContent("文件夹") {
                    HStack {
                        Text(store.exportDestinationFolder?.path ?? "~/Pictures/JNL Exports")
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("选择…") { store.chooseExportDestinationFolder() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// jnl-feature: shell.help
// jnl-feature: settings.help
// jnl-feature: settings.shortcuts
struct KeyboardShortcutsView: View {
    @Environment(LibraryStore.self) private var store
    @State private var recording: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(L10n.catalogueTitle("windows.settings.shortcuts", fallback: "自定快捷键")).font(.headline)
                Spacer()
                Button(L10n.catalogueTitle("shortcut.resetAll", fallback: "全部还原")) {
                    stop()
                    store.resetShortcuts()
                }
                .disabled(store.shortcutOverrides.isEmpty)
            }
            .padding([.top, .horizontal], 16)
            if let issue = store.shortcutIssue { Text(issue.text).foregroundStyle(.orange).padding(.horizontal, 16) }
            List {
                section(L10n.catalogueTitle("shortcut.menu", fallback: "菜单"), ShortcutSpec.menu)
                section(L10n.catalogueTitle("shortcut.workspace", fallback: "浏览"), ShortcutSpec.workspace.filter { $0.scope == .workspace })
                section(L10n.catalogueTitle("windows.edit.speed-edit", fallback: "按键调整"), ShortcutSpec.speedEdit)
                Text(L10n.catalogueTitle(
                    "help.speedEdit",
                    fallback: "按住字母，滚动滚轮、在照片上拖动或按方向键，所选照片一起改。加按 ⇧ 更细；连按两下字母，或按住时双击照片，恢复默认。"
                ))
                .foregroundStyle(.secondary)
                section(L10n.catalogueTitle("help.lightbox", fallback: "灯箱"), ShortcutSpec.workspace.filter { $0.scope == .lightbox })
                section(L10n.catalogueTitle("help.canvas", fallback: "画面工具"), ShortcutSpec.workspace.filter {
                    $0.scope == .crop || $0.scope == .heal
                })
                section(store.title(for: .printerKeys) + " · " + L10n.catalogueTitle("windows.printer.third", fallback: "⇧ 三分之一步"),
                        ShortcutSpec.workspace.filter { $0.scope == .printer })
                Text(L10n.catalogueTitle("help.space", fallback: "按住空格") + " · " + L10n.catalogueTitle("help.hand", fallback: "拖动画面"))
                Text(L10n.catalogueTitle("help.cropDrag", fallback: "裁剪保持形状或从中心缩放"))
                Text(L10n.catalogueTitle("help.surveyKeys", fallback: "放大后 ⌥ 拖动") + " · " + L10n.catalogueTitle("help.survey", fallback: "并排选片时单独移动一张"))
                Text(L10n.catalogueTitle("windows.help.dragOutKeys", fallback: "拖动缩略图") + " · " + L10n.catalogueTitle("windows.share.drag-out", fallback: "把成片拖到其他程序"))
            }
        }
        .frame(minHeight: 420, maxHeight: 540)
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func section(_ name: String, _ specs: [ShortcutSpec]) -> some View {
        Section(name) {
            ForEach(specs.indices, id: \.self) { index in
                let spec = specs[index]
                HStack {
                    Text(spec.speedEdit.map { store.control($0.id).title }
                         ?? store.title(for: spec.command)).lineLimit(1)
                    Spacer()
                    if let slot = spec.slot {
                        Button(recording == slot ? L10n.catalogueTitle("shortcut.record", fallback: "请按键…")
                               : spec.resolved(store.shortcutOverrides).display) {
                            record(slot)
                        }
                        .monospaced()
                        Button(L10n.catalogueTitle("shortcut.reset", fallback: "还原")) {
                            stop()
                            store.setShortcut(slot, binding: nil)
                        }
                        .disabled(store.shortcutOverrides[slot] == nil)
                    } else {
                        Text(spec.display).monospaced().foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }

    private func record(_ slot: String) {
        stop()
        recording = slot
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            nonisolated(unsafe) let event = event
            MainActor.assumeIsolated {
                stop()
                guard event.keyCode != 53 else { return }
                let flags = event.modifierFlags
                var modifiers: ShortcutSpec.Modifiers = []
                if flags.contains(.command) { modifiers.insert(.command) }
                if flags.contains(.shift) { modifiers.insert(.shift) }
                if flags.contains(.option) { modifiers.insert(.option) }
                if flags.contains(.control) { modifiers.insert(.control) }
                let key = event.characters(byApplyingModifiers: []) ?? ""
                store.setShortcut(slot, binding: .init(key: key, modifiers: modifiers.rawValue))
            }
            return nil
        }
    }
}
