import AppKit
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ value: Any? = nil) -> String {
    L10n.catalogueTitle(key, fallback: fallback).replacingOccurrences(of: "%@", with: value.map { "\($0)" } ?? "")
}

/// Where the camera's software saves to, and what happens to each photo.
// jnl-feature: tether.setup
struct TetherView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let draft = store.tetherDraft {
            @Bindable var store = store
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("tether.title", "联机翻拍")).font(.headline)
                    Text(text("tether.subtitle", "相机每拍一张，照片就自动进入 JNL。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) { GuideButton("tether") }
                .padding(EdgeInsets(top: 16, leading: 20, bottom: 4, trailing: 20))

                Form {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(text("tether.copyingChecklist", "开始前：整卷固定曝光和白平衡；在片基上看绿色直方图；每格留片边或间隙；用 RAW 和均匀光；拍一张空白灯箱图作平场。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button(text("tether.copyingGuide", "查看完整翻拍要点")) { store.openGuide("copying") }
                                .buttonStyle(.link)
                                .font(.caption)
                        }
                        folderRow(draft)
                        if draft.existing > 0 {
                            // jnl-feature: tether.existing
                            Toggle(text("tether.existingCount", "同时导入文件夹里已有的 %@ 张", draft.existing), isOn: Binding(
                                get: { store.tetherDraft?.includesExisting == true },
                                set: { store.tetherDraft?.includesExisting = $0 }
                            ))
                        }
                    } footer: {
                        Text(text("tether.hint", "在相机的联机软件里把保存位置设为这个文件夹。RAW 和 JPEG 一起保存时，只导入 RAW。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Section {
                        if let roll = draft.roll {
                            // jnl-feature: tether.target
                            Picker(text("windows.tether.target", "存入"), selection: Binding(
                                get: { store.tetherDraft?.usesRoll == true },
                                set: { store.tetherDraft?.usesRoll = $0 }
                            )) {
                                Text(text("tether.newRoll", "新建胶卷")).tag(false)
                                Text(roll.name).tag(true)
                            }
                        }
                        if !draft.usesRoll {
                            if let rig = store.scanRigs.current {
                                Text(text("rig.default", "翻拍台 · %@", rig.name)).foregroundStyle(.secondary)
                            }
                            // jnl-feature: tether.name
                            TextField(text("windows.tether.name", "胶卷名称"), text: Binding(
                                get: { store.tetherDraft?.name ?? "" },
                                set: { store.tetherDraft?.name = $0 }
                            ))
                        }
                    }
                    Section(text("tether.each", "每收到一张")) {
                        TetherOptions(settings: $store.tetherSettings)
                    }
                    Section { TetherExportOptions() }
                }
                .formStyle(.grouped)
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: CGFloat(560).withText)

                HStack {
                    Spacer()
                    Button("取消") { store.endTetherSetup() }
                        .keyboardShortcut(.cancelAction)
                    // jnl-feature: tether.start
                    Button(text("windows.tether.start", "开始")) { store.startTether() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.canStart)
                }
                .padding(EdgeInsets(top: 4, leading: 20, bottom: 16, trailing: 20))
            }
            .frame(width: CGFloat(520).withText)
            .background(.ultraThinMaterial)
        }
    }

    // jnl-feature: tether.folder
    private func folderRow(_ draft: TetherDraft) -> some View {
        LabeledContent {
            Button(text(draft.folder == nil ? "tether.choose" : "tether.change", draft.folder == nil ? "选择…" : "更改…")) {
                store.chooseTetherFolder()
            }
        } label: {
            Text(text("windows.tether.folder", "监视的文件夹"))
            if let problem = draft.problem {
                Label(
                    problem == .missing
                        ? text("tether.problem.missing", "这个文件夹打不开，请另选一个")
                        : TetherExportProblem.overlap.title,
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            } else if let folder = draft.folder {
                Text((folder.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path)
            } else {
                Text(text("tether.noFolder", "尚未选择"))
            }
        }
    }
}

private struct TetherOptions: View {
    @Binding var settings: TetherSettings

    var body: some View {
        // jnl-feature: tether.convert
        Toggle(text("windows.tether.convert", "自动去色罩"), isOn: $settings.converts)
        // jnl-feature: tether.carry
        Toggle(text("windows.tether.carry", "沿用上一张的显影设置"), isOn: $settings.carriesSettings)
            .disabled(!settings.converts)
        // jnl-feature: tether.follow
        Toggle(text("windows.tether.follow", "显示最新的照片"), isOn: $settings.followsNewest)
        // jnl-feature: tether.sound
        Toggle(text("windows.tether.sound", "播放提示音"), isOn: $settings.playsSound)
    }
}

// jnl-feature: tether.export
private struct TetherExportOptions: View {
    @Environment(LibraryStore.self) private var store
    var menu = false

    var body: some View {
        @Bindable var store = store
        let problem = store.tetherExportProblem
        Toggle(text("tether.export", "自动导出"), isOn: Binding(
            get: { store.tetherAutoExports }, set: { store.setTetherAutoExport($0) }
        ))
        .disabled(problem != nil)
        if let problem {
            Text(problem.title).font(.caption).foregroundStyle(.secondary)
        }
        Picker(text("tether.plan", "导出方案"), selection: $store.tetherSettings.exportChoice) {
            Text(text("tether.currentRecipe", "当前设置 · %@", ExportPlan.suggestedName(for: store.exportRecipe)))
                .tag("")
            if store.exportPlans.plans.isEmpty || store.tetherSettings.exportFormat != nil {
                ForEach(StudioOptions.formats) { format in
                    Text(format == .jpeg ? text("windows.export.share", "分享 JPEG") : text("windows.export.archive", "归档 16 位 TIFF"))
                        .tag(format.rawValue)
                }
            }
            ForEach(store.exportPlans.plans) { plan in
                Text(verbatim: plan.name).tag(plan.id.uuidString)
            }
        }
        Picker(text("windows.export.same-name", "同名文件"), selection: $store.exportSameName) {
            ForEach(StudioOptions.sameNamePolicies) { Text($0.title).tag($0) }
        }
        let folder = store.exportDestinationFolder
        let path = folder.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? text("tether.noFolder", "尚未选择")
        if menu {
            Button(text("windows.export.folder", "保存位置") + " · " + path + "…") { store.chooseExportDestinationFolder() }
        } else {
            LabeledContent {
                Button(text(folder == nil ? "tether.choose" : "tether.change", folder == nil ? "选择…" : "更改…")) {
                    store.chooseExportDestinationFolder()
                }
            } label: {
                Text(text("windows.export.folder", "保存位置"))
                Text(verbatim: path).lineLimit(1).truncationMode(.middle).help(path)
            }
        }
    }
}

private struct TetherExportBar: View {
    @Environment(LibraryStore.self) private var store
    let progress: TetherExports

    var body: some View {
        let changed = store.staleTetherExports.count
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(text("tether.exported", "已导出 %@ 张", progress.exported))
                Text(text("tether.exportFailed", "失败 %@ 张", progress.failed))
                    .foregroundStyle(progress.failed > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                Spacer(minLength: 0)
                if changed > 0 {
                    Text(text("tether.outdated", "%@ 张待更新", changed))
                    Button(text("tether.reexport", "重新导出")) { store.reexportTetherChanges() }
                        .buttonStyle(.glass)
                        .disabled(store.tetherExportProblem != nil)
                        .help(store.tetherExportProblem?.title ?? text("tether.reexport", "重新导出"))
                }
            }
            .monospacedDigit()
            if let problem = progress.stopped {
                let reason = store.tetherExportProblem?.title ?? (problem == .plan ? problem.title : text("tether.restart", "可在联机翻拍选项中重新打开"))
                Label(text("tether.exportStopped", "自动导出已停止") + " · " + reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .padding(.bottom, 7)
    }
}

/// Above the photo for as long as photos may come in.
struct TetherBar: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: TetherSession

    var body: some View {
        VStack(spacing: 0) {
            receiving.frame(height: 40)
            if store.tetherAutoExports || session.exports.hasActivity {
                TetherExportBar(progress: session.exports)
            }
        }
        .textControlSize(.small)
        .font(.callout)
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .background(AppTheme.canvas)
        .overlay(alignment: .bottom) { Divider() }
        .onChange(of: session.received) { old, new in
            if new > old, store.tetherSettings.playsSound { NSSound(named: "Tink")?.play() }
        }
        .task {
            // The camera software is in front; the folder is looked at anyway.
            let activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Receiving photos"
            )
            defer { ProcessInfo.processInfo.endActivity(activity) }
            while !Task.isCancelled { try? await Task.sleep(for: .seconds(3_600)) }
        }
    }

    private var receiving: some View {
        @Bindable var store = store
        return HStack(spacing: 10) {
            // jnl-feature: tether.status
            HStack(spacing: 8) {
                Image(systemName: session.isOffline ? "exclamationmark.triangle.fill" : "circle.fill")
                    .font(.system(size: session.isOffline ? 12 : 8))
                    .foregroundStyle(session.isOffline ? AnyShapeStyle(.orange) : AnyShapeStyle(.green))
                    .symbolEffect(.pulse, options: .repeating, isActive: !session.isOffline && !reduceMotion)
                    .frame(width: 14)
                Text(verbatim: store.tetherRollName)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(status)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .help(session.folder.path)
            .accessibilityElement(children: .combine)
            if !session.failures.isEmpty {
                // jnl-feature: tether.failures
                Label(text("tether.failed", "%@ 张没有导入", session.failures.count), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .help(failures)
            }
            if !store.tetheredWarnings.isEmpty {
                // jnl-feature: tether.scan-warning
                Label(store.tetheredWarnings.map(\.brief).joined(separator: " · "), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .help((store.tetheredWarnings.map(\.title) + [text("tether.scanHint", "刚收到的照片。底片还在翻拍台上，可以现在重拍。")]).joined(separator: "\n"))
            }
            Spacer(minLength: 8)
            if session.latestID != nil {
                // jnl-feature: tether.newest
                Button(session.unseen > 0
                    ? text("tether.unseen", "查看 %@ 张新照片", session.unseen) : text("windows.tether.newest", "最新一张")) {
                    store.showNewestTethered()
                }
                .buttonStyle(.glass)
                .tint(session.unseen > 0 ? .accentColor : nil)
            }
            // jnl-feature: tether.options
            Menu {
                TetherOptions(settings: $store.tetherSettings)
                Divider()
                if session.latestID != nil {
                    CopyCheckButton(tethered: true)
                    Divider()
                }
                TetherExportOptions(menu: true)
                Divider()
                Button(text("tether.reveal", "在访达中显示文件夹")) { store.platform.reveal(session.folder) }
            } label: {
                Label(text("windows.tether.options", "联机翻拍选项"), systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
            }
            .menuIndicator(.hidden)
            .buttonStyle(.glass)
            .fixedSize()
            .help(text("windows.tether.options", "联机翻拍选项"))
            // jnl-feature: tether.stop
            Button(text("windows.tether.stop", "结束")) { store.stopTether() }
                .buttonStyle(.glass)
                .help(text("tether.stopHelp", "结束联机翻拍（⌘T）"))
        }
    }

    private var status: String {
        switch session.status {
        case .offline: text("tether.offline", "文件夹不在线，重新连接后会继续")
        case .receiving: text("tether.receiving", "正在接收…")
        case .waiting:
            session.received == 0 ? text("tether.waiting", "等待第一张照片") : text("tether.received", "已收到 %@ 张", session.received)
        }
    }

    private var failures: String {
        session.failures.suffix(8).map { failure in
            failure.filename + " · " + (failure.reason == .unreadable
                ? text("tether.failure.unreadable", "无法读取") : text("tether.failure.flatField", "与胶卷的平场不兼容"))
        }.joined(separator: "\n")
    }
}
