import JNLStudio
import JNLCore
import SwiftUI

// jnl-feature: export.setup
struct ExportSetupView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            header
            Divider()

            Form {
                Section("输出文件") {
                    LabeledContent("快速配方") {
                        HStack(spacing: 8) {
                            // jnl-feature: export.share
                            Button("分享 JPEG") {
                                store.exportRecipe = store.exportRecipe.adoptingEncoding(of: .standardJPEG)
                            }
                            // jnl-feature: export.archive
                            Button("归档 16-bit TIFF") {
                                store.exportRecipe = store.exportRecipe.adoptingEncoding(of: .archivalTIFF)
                            }
                        }
                        .buttonStyle(.glass)
                        .controlSize(.small)
                    }

                    // jnl-feature: export.format
                    Picker("格式", selection: $store.exportRecipe.format) {
                        ForEach(StudioOptions.formats) { format in
                            Text(format.title).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: store.exportRecipe.format) { _, _ in
                        store.exportRecipe.applyFormatConstraints()
                    }

                    // jnl-feature: export.depth
                    Picker("位深", selection: $store.exportRecipe.bitDepth) {
                        ForEach(StudioOptions.bitDepths) { depth in
                            Text(depth.title).tag(depth)
                        }
                    }
                    .disabled(!store.exportRecipe.allowsDepthSelection)

                    Picker("输出色域", selection: $store.exportRecipe.colorSpace) {
                        // jnl-feature: export.colorspace
                        ForEach(StudioOptions.colorSpaces) { colorSpace in
                            Text(colorSpace.title).tag(colorSpace)
                        }
                    }

                    if store.exportRecipe.usesJPEGQuality {
                        LabeledContent("JPEG 品质") {
                            HStack(spacing: 10) {
                                // jnl-feature: export.quality
                                Slider(value: $store.exportRecipe.jpegQuality, in: StudioOptions.quality, step: StudioOptions.qualityStep)
                                    .frame(width: 180)
                                Text(store.exportRecipe.qualityText)
                                    .font(.system(.body, design: .rounded))
                                    .monospacedDigit()
                                    .frame(width: 42, alignment: .trailing)
                            }
                        }
                    }

                    Picker("输出尺寸", selection: $store.exportRecipe.maxLongEdge) {
                        // jnl-feature: export.size
                        Text("原始尺寸").tag(Int?.none)
                        ForEach(StudioOptions.longEdges, id: \.self) { edge in
                            Text("长边 \(edge) px").tag(Int?.some(edge))
                        }
                    }

                    TextField("文件名后缀", text: $store.exportRecipe.filenameSuffix)
                        .accessibilityHint("添加在原文件名和扩展名之间")

                    // jnl-feature: export.suffix
                    // jnl-feature: export.xmp
                    Toggle("写入评分、色标与胶片信息（XMP）", isOn: Binding(
                        get: { store.exportRecipe.resolvedEmbedsMetadata },
                        set: { store.exportRecipe.embedsMetadata = $0 }
                    ))
                }

                Section("文件名") {
                    TextField("命名模板", text: $store.exportRecipe.editableTemplate, prompt: Text("留空则使用原文件名"))
                        .font(.body.monospaced())
                    // jnl-feature: export.template
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4), spacing: 6) {
                        ForEach(StudioOptions.namingTokens, id: \.key) { token in
                            Button(L10n.catalogueTitle("windows.token." + token.key, fallback: token.title)) {
                                store.exportRecipe.appendToken(token.key)
                            }
                            .help("{\(token.key)}")
                        // jnl-feature: export.tokens
                        }
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    LabeledContent("示例") {
                        Text(store.exportFilenamePreview)
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            // jnl-feature: export.example
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Section("保存位置") {
                    LabeledContent("文件夹") {
                        Button {
                            store.chooseExportDestinationFolder()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                Text(store.exportDestinationFolder?.path(percentEncoded: false) ?? "选择文件夹")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: 320, alignment: .trailing)
                        // jnl-feature: export.folder
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("选择导出文件夹")
                    }
                }

                Section {
                    LabeledContent("将加入队列") {
                        Text("\(store.exportDraftAssetCount) 张 · \(store.exportRecipe.summary)")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                // jnl-feature: export.enqueue
                Button("取消") { store.cancelExportSetup() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    store.enqueueExportDraft()
                } label: {
                    Label("加入导出队列", systemImage: "tray.and.arrow.down")
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!store.canEnqueueExportDraft)
            }
            .padding(16)
        }
        .frame(width: 600, height: store.exportRecipe.usesJPEGQuality ? 780 : 740)
        .background(.ultraThinMaterial)
    }

    // jnl-feature: export.summary
    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.and.arrow.up")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 38, height: 38)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("导出正片")
                    .font(.title3.weight(.semibold))
                Text("配置会随每个任务保存，可在后台连续输出。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
    }
}

// jnl-feature: queue.show
// jnl-feature: queue.empty
struct ExportQueueView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            if store.exportJobs.isEmpty {
                ContentUnavailableView {
                    Label("导出队列为空", systemImage: "tray")
                } description: {
                    if store.exportQueueWriteProtection == nil {
                        Text("在工具栏点按“导出”或按 ⇧⌘E 即可添加任务。")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(store.exportJobs) { job in
                            ExportJobRow(job: job)
                                .environment(store)
                        }
                    }
                    .padding(14)
                }
            }

            Divider()
            HStack {
                // jnl-feature: queue.clear
                Button("清除已结束项目") { store.clearFinishedExports() }
                    .disabled(!store.canClearFinishedExports)
                if store.canManagePendingExports {
                    if store.isExportQueuePausedForSave {
                        // jnl-feature: queue.paused
                        // jnl-feature: queue.resume
                        Button("继续导出") { store.resumeExportQueue() }
                    }
                    // jnl-feature: queue.all
                    Button("全部取消", role: .destructive) { store.cancelPendingExports() }
                }
                Spacer()
                Button("完成") { store.isShowingExportQueue = false }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 720, height: 570)
        .background(.ultraThinMaterial)
    }

    // jnl-feature: queue.progress
    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.full")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(.tint)
                .frame(width: 38, height: 38)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text("导出队列")
                    .font(.title3.weight(.semibold))
                if let reason = store.exportQueueWriteProtection {
                    Text(reason)
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else if let active = store.activeExportJob {
                    Text("正在输出 \(active.filename)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if store.isExportQueuePausedForSave {
                    Text("队列保存失败，已暂停。恢复可写后可继续导出。")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else {
                    Text(store.exportQueueSummary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if store.canManagePendingExports {
                ProgressView(value: store.exportQueueProgress)
                    .frame(width: 150)
                    .accessibilityLabel("导出队列进度")
                    .accessibilityValue("\(Int((store.exportQueueProgress * 100).rounded()))%")
            }
        }
        .padding(18)
    }

}

// jnl-feature: queue.snapshot
// jnl-feature: queue.failed
private struct ExportJobRow: View {
    @Environment(LibraryStore.self) private var store
    let job: ExportJob

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: statusSymbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(statusColor)
                .symbolEffect(.rotate, isActive: job.status == .running && !job.cancellationRequested && !store.isExportSnapshot(job))
                .frame(width: 30, height: 30)
                .background(statusColor.opacity(0.12), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(job.filename)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    Text(store.exportStatusTitle(job))
                        .foregroundStyle(statusColor)
                    Text("·")
                    Text(job.recipe.summary)
                    if let failure = job.failureMessage, !failure.isEmpty {
                        Text("· \(failure)")
                            .foregroundStyle(job.status == .failed ? .red : .orange)
                            .lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            switch job.status {
            case .queued, .running:
                // jnl-feature: queue.cancel
                // jnl-feature: queue.retry
                // jnl-feature: queue.folder
                // jnl-feature: queue.reveal
                Button("取消") { store.cancelExportJob(job.id) }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .disabled(!store.canCancelExport(job))
            case .failed, .cancelled:
                Button {
                    store.retryExportJob(job.id)
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .disabled(!store.canRetryExport(job))
                .buttonStyle(.glass)
                .controlSize(.small)
                Button {
                    store.revealExportJob(job.id)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
                .help("打开输出文件夹")
                .accessibilityLabel("打开输出文件夹")
            case .completed:
                Button {
                    store.revealExportJob(job.id)
                } label: {
                    Label("显示", systemImage: "magnifyingglass")
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(AppTheme.subtleFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        }
        .accessibilityElement(children: .combine)
    }

    private var statusSymbol: String {
        if store.isExportSnapshot(job) { return "lock" }
        if job.cancellationRequested { return "xmark.circle" }
        return switch job.status {
        case .queued: "clock"
        case .running: "arrow.trianglehead.2.clockwise.rotate.90"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .cancelled: "xmark.circle.fill"
        }
    }

    private var statusColor: Color {
        if store.isExportSnapshot(job) { return .secondary }
        if job.cancellationRequested { return .orange }
        return switch job.status {
        case .queued: .secondary
        case .running: .blue
        case .completed: .green
        case .failed: .red
        case .cancelled: .orange
        }
    }
}
