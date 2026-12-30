import JNLStudio
import JNLCore
import SwiftUI

struct GrayscaleExportToggle: View {
    @Binding var recipe: ExportRecipe

    var body: some View {
        // jnl-feature: export.grayscale
        Toggle(isOn: Binding(
            get: { recipe.grayscale == true },
            set: { recipe.grayscale = $0 ? true : nil }
        )) {
            Text(L10n.catalogueTitle("export.grayscale", fallback: "黑白照片存为灰度"))
            if recipe.grayscale == true {
                Text(L10n.catalogueTitle("export.grayHint", fallback: "有调色、彩色边框或保留齿孔的照片仍存为 RGB。"))
            }
        }
    }
}

struct ExportPicturePicker: View {
    @Binding var recipe: ExportRecipe

    var body: some View {
        // jnl-feature: export.flat-master
        // jnl-feature: export.linear-dng
        Picker(L10n.catalogueTitle("windows.export.flat-master", fallback: "画面"), selection: $recipe.outputPicture) {
            ForEach(StudioOptions.exportPictures, id: \.self) { picture in
                Text(L10n.catalogueTitle("windows.export." + picture.rawValue, fallback: picture == .finished ? "成品" : "平光母片"))
                    .tag(picture)
            }
        }
        .pickerStyle(.segmented)
        if recipe.isLinearDNG {
            Text(L10n.catalogueTitle("windows.export.linear-dng", fallback: "已去色罩的负片可导出为 16 位线性扫描，保留负像、裁剪和除尘，略去反转、调色和边框。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if recipe.isFlatMaster {
            Text(L10n.catalogueTitle("windows.export.flatHint", fallback: "固定 16 位 TIFF，略去白平衡、影调、曲线、混色、调色、LUT、蒙版、黑白调色、锐化和留白。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct ExportEncodingPickers: View {
    @Binding var recipe: ExportRecipe

    var body: some View {
        // jnl-feature: export.format
        // jnl-feature: export.avif
        Picker("格式", selection: Binding(
            get: { recipe.format },
            set: { recipe.format = $0; recipe.applyFormatConstraints() }
        )) {
            if recipe.isLinearDNG {
                Text(verbatim: "DNG").tag(ExportFileFormat.tiff)
            } else {
                ForEach(StudioOptions.formats) { Text($0.title).tag($0) }
            }
        }
        .pickerStyle(.segmented)
        // jnl-feature: export.depth
        Picker("位深", selection: Binding(
            get: { recipe.format == .avif ? ExportBitDepth(rawValue: recipe.resolvedAVIFBitDepth) ?? .eight : recipe.bitDepth },
            set: { value in
                if recipe.format == .avif {
                    recipe.avifBitDepth = value.rawValue == 10 ? 10 : nil
                    recipe.bitDepth = .eight
                } else {
                    recipe.bitDepth = value
                }
            }
        )) {
            if recipe.format == .avif {
                ForEach(StudioOptions.avifBitDepths, id: \.self) { depth in
                    Text("\(depth)-bit").tag(ExportBitDepth(rawValue: depth) ?? .eight)
                }
            } else {
                ForEach(StudioOptions.bitDepths) { Text($0.title).tag($0) }
            }
        }
        .disabled(!recipe.allowsDepthSelection)
        // jnl-feature: export.colorspace
        Picker("输出色域", selection: $recipe.colorSpace) {
            if recipe.isLinearDNG {
                Text(L10n.catalogueTitle("windows.export.dngProfile", fallback: "线性 sRGB")).tag(ExportColorSpace.sRGB)
            } else if recipe.isFlatMaster {
                Text(L10n.catalogueTitle("windows.export.flatProfile", fallback: "JNL Flat Density")).tag(ExportColorSpace.sRGB)
            } else {
                ForEach(StudioOptions.colorSpaces) { Text($0.title).tag($0) }
            }
        }
        GrayscaleExportToggle(recipe: $recipe)
    }
}

// jnl-feature: export.setup
struct ExportSetupView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        VStack(spacing: 0) {
            header
            Divider()

            Form {
                if let reason = store.exportSetupReason {
                    Label(reason.text, systemImage: "info.circle")
                        .foregroundStyle(.secondary)
                }
                ExportPlanSection()

                Section("输出文件") {
                    ExportPicturePicker(recipe: $store.exportRecipe)
                    let flat = store.exportRecipe.isNegativeMaster
                    let encoding = flat ? Binding.constant(store.exportRecipe.normalized) : $store.exportRecipe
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
                        .textControlSize(.small)
                    }
                    .disabled(flat)

                    ExportEncodingPickers(recipe: encoding)
                        .disabled(flat)

                    if store.exportRecipe.usesQuality {
                        LabeledContent(store.exportRecipe.format == .avif
                                       ? L10n.catalogueTitle("windows.export.avifQuality", fallback: "AVIF 品质")
                                       : "JPEG 品质") {
                            HStack(spacing: 10) {
                                // jnl-feature: export.quality
                                Slider(value: $store.exportRecipe.jpegQuality, in: StudioOptions.quality, step: StudioOptions.qualityStep)
                                    .frame(width: 180)
                                Text(store.exportRecipe.qualityText)
                                    .font(.system(.body, design: .rounded))
                                    .monospacedDigit()
                                    .frame(width: CGFloat(42).withText, alignment: .trailing)
                            }
                        }
                        .disabled(flat)
                    }

                    ExportSizePickers(recipe: $store.exportRecipe, check: store.exportPreflight?.print, photos: store.exportDraftAssetCount)

                    // jnl-feature: export.sharpening
                    // jnl-feature: export.sharpening.strength
                    ExportSharpeningPickers(sharpening: encoding.sharpening)
                        .disabled(flat)

                    if store.exportRecipe.normalized.format == .jpeg, let sample = store.exportDraftAssets.first {
                        ExportProofView(asset: sample).id(sample.id)
                    }

                    TextField("文件名后缀", text: encoding.filenameSuffix)
                        .disabled(flat)
                        .accessibilityHint("添加在原文件名和扩展名之间")

                    // jnl-feature: export.suffix
                    // jnl-feature: export.xmp
                    // jnl-feature: export.xmp.words
                    Toggle(L10n.catalogueTitle("windows.export.xmp", fallback: "写入评分、色标、标题、说明、关键词和地点（XMP）"), isOn: Binding(
                        get: { store.exportRecipe.resolvedEmbedsMetadata },
                        set: { store.exportRecipe.embedsMetadata = $0 }
                    ))
                    Text(L10n.catalogueTitle("windows.export.xmpHint", fallback: "关键词可能包含私人信息；关闭后不写入这些目录信息。"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if store.exportRecipe.resolvedEmbedsMetadata {
                        // jnl-feature: export.exposure-date
                        Text(store.exportDateNotice.text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                ExportFrameSection()
                    .disabled(store.exportRecipe.isNegativeMaster)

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
                    .textControlSize(.small)
                    let example = store.exportFilenamePreview
                    if !example.isEmpty {
                        LabeledContent("示例") {
                            Text(example)
                                .font(.callout.monospaced())
                                .foregroundStyle(.secondary)
                                // jnl-feature: export.example
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }

                Section("保存位置") {
                    LabeledContent("文件夹") {
                        Button {
                            if store.chooseExportDestinationFolder() { store.checkExport() }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "folder")
                                Text(store.exportDestinationFolder?.path(percentEncoded: false) ?? L10n.text("选择文件夹"))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .frame(maxWidth: 320, alignment: .trailing)
                        // jnl-feature: export.folder
                        }
                        .buttonStyle(.glass)
                        .accessibilityLabel("选择导出文件夹")
                    }
                    // jnl-feature: export.roll-folders
                    Toggle(isOn: $store.usesRollFolders) {
                        Text(L10n.catalogueTitle("export.roll-folders", fallback: "每卷一个子文件夹"))
                        if store.usesRollFolders, let path = store.exportPreflight?.folderExample {
                            Text(path).lineLimit(1).truncationMode(.middle)
                        } else if !store.usesRollFolders && store.exportRollCount > 1 {
                            Text(L10n.catalogueTitle("export.roll-hint", fallback: "所选照片来自多卷，当前会存到一起。"))
                        }
                    }
                    // jnl-feature: export.same-name
                    Picker(L10n.catalogueTitle("windows.export.same-name", fallback: "同名文件"), selection: $store.exportSameName) {
                        ForEach(StudioOptions.sameNamePolicies) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if let check = store.exportPreflight {
                        // jnl-feature: export.same-name.effect
                        Text(check.effect)
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(check.replaced > 0 || check.writesNothing ? .primary : .secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Section {
                    let skipped = store.skippedMasterCount(for: store.exportRecipe)
                    LabeledContent("将加入队列") {
                        let outputs = 1 + store.exportPlans.active.count
                        if skipped > 0 {
                            Text(String(format: L10n.catalogueTitle("windows.export.fileCount", fallback: "共 %@ 个文件"),
                                        "\(store.exportDraftFileCount)"))
                        } else {
                            Text(outputs == 1 ? "\(store.exportDraftAssetCount) 张 · \(store.exportRecipe.summary)"
                                : "\(store.exportDraftAssetCount) 张 × \(outputs) 种规格 = \(store.exportDraftFileCount) 个文件")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                    if skipped > 0 {
                        Text(StudioMessage.skippedMasters(skipped, includesDNG: store.includesLinearDNG(store.exportRecipe)).text).foregroundStyle(.secondary)
                    }
                    if let check = store.exportPreflight, let gray = check.grayFiles {
                        Text(String(format: L10n.catalogueTitle("export.grayCount", fallback: "%@ 张灰度，%@ 张 RGB"),
                                    "\(gray)", "\(check.files - gray)"))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    if !store.exportDraftSkipped.ids.isEmpty { ExportSkippedRow() }
                    if let check = store.exportPreflight, let space = check.space {
                        // jnl-feature: export.space
                        Label(space, systemImage: check.isShortOfSpace ? "exclamationmark.triangle.fill" : "internaldrive")
                            .font(.callout)
                            .monospacedDigit()
                            .foregroundStyle(check.isShortOfSpace ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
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
                .help(store.exportPreflight?.writesNothing == true ? store.exportPreflight?.effect ?? "" : "")
            }
            .padding(16)
        }
        .frame(width: CGFloat(600).withText, height: store.exportRecipe.usesQuality ? 780 : 740)
        .background(.ultraThinMaterial)
        .onChange(of: CheckInput(
            recipe: store.exportRecipe, plans: store.exportPlans, folder: store.exportDestinationFolder,
            sameName: store.exportSameName, photos: store.exportDraftAssets.map(\.id)
        ), initial: true) { store.checkExport() }
    }

    /// What the counts in the panel depend on.
    private struct CheckInput: Equatable {
        let recipe: ExportRecipe
        let plans: ExportPlans
        let folder: URL?
        let sameName: SameNamePolicy
        let photos: [UUID]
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
                if let total = store.firstRollReviewCount {
                    FirstRollReview(total: total)
                } else {
                    Text("配置会随每个任务保存，可在后台连续输出。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            GuideButton("export")
        }
        .padding(18)
    }
}

/// Keep the scope and destination in view while the settings scroll.
private struct FirstRollReview: View {
    @Environment(LibraryStore.self) private var store
    let total: Int

    var body: some View {
        let recipe = store.exportRecipe.normalized
        let plans = store.exportPlans.active.count
        let scope = String(format: L10n.catalogueTitle("firstRoll.scope", fallback: "本次选中 %@ 张，整卷共 %@ 张"),
                           "\(store.exportDraftAssetCount)", "\(total)")
        let files = store.exportPreflight.map {
            String(format: L10n.catalogueTitle("windows.export.fileCount", fallback: "共 %@ 个文件"), "\($0.files)")
        }
        let destination = store.exportDestinationFolder?.path(percentEncoded: false) ?? L10n.text("选择文件夹")
        VStack(alignment: .leading, spacing: 2) {
            Text([scope, files].compactMap { $0 }.joined(separator: " · "))
                .monospacedDigit()
            Text([
                recipe.summary,
                recipe.usesQuality ? recipe.qualityText : nil,
                recipe.maxLongEdge == nil && recipe.printSize == nil ? L10n.catalogueTitle("windows.full", fallback: "原始尺寸") : nil,
                plans == 0 ? nil : String(format: L10n.catalogueTitle("firstRoll.additional", fallback: "附加方案 %@ 个"), "\(plans)"),
            ].compactMap { $0 }.joined(separator: " · "))
            Text(destination)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(destination)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// The photos that were asked for as well, and what to do about them.
private struct ExportSkippedRow: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        // jnl-feature: export.skipped
        VStack(alignment: .leading, spacing: 8) {
            Label(store.exportDraftSkipped.summary, systemImage: "exclamationmark.circle")
                .monospacedDigit()
            HStack(spacing: 8) {
                if !store.exportDraftSkipped.undeveloped.isEmpty {
                    // jnl-feature: export.skipped.convert
                    Button(L10n.catalogueTitle("windows.export.skipped.convert", fallback: "先去色罩")) {
                        store.convertSkippedForExport()
                    }
                }
                // jnl-feature: export.skipped.select
                Button(L10n.catalogueTitle("windows.export.skipped.select", fallback: "选中跳过的照片")) {
                    Task { await store.selectSkippedExports() }
                }
            }
            .buttonStyle(.glass)
            .textControlSize(.small)
        }
        .padding(.vertical, 2)
    }
}

/// Pixels for a screen, or paper and resolution for a print.
struct ExportSizePickers: View {
    @Binding var recipe: ExportRecipe
    var check: ExportPrintCheck?
    var photos = 0

    private enum Choice: Hashable { case full, edge(Int), print }

    var body: some View {
        // jnl-feature: export.size
        Picker("输出尺寸", selection: Binding(
            get: { recipe.printSize != nil ? .print : recipe.maxLongEdge.map(Choice.edge) ?? .full },
            set: { choice in
                switch choice {
                case .full: (recipe.maxLongEdge, recipe.printSize) = (nil, nil)
                case .edge(let edge): (recipe.maxLongEdge, recipe.printSize) = (edge, nil)
                case .print: (recipe.maxLongEdge, recipe.printSize) = (nil, recipe.printSize ?? ExportPrintSize())
                }
            }
        )) {
            Text("原始尺寸").tag(Choice.full)
            ForEach(StudioOptions.longEdges, id: \.self) { edge in
                Text("长边 \(edge) px").tag(Choice.edge(edge))
            }
            Divider()
            Text(text("option", "冲印尺寸")).tag(Choice.print)
        }
        if let print = recipe.printSize {
            let papers = ExportPrintSize.papers(print.unit)
            let current = [print.longSide, print.shortSide]
            // jnl-feature: export.print.paper
            Picker(selection: Binding(
                get: { papers.contains(current) ? current : [] },
                set: { paper in
                    guard paper.count == 2 else { return }
                    recipe.printSize?.longSide = paper[0]
                    recipe.printSize?.shortSide = paper[1]
                }
            )) {
                ForEach(papers, id: \.self) { paper in
                    Text("\(ExportPrintSize.text(paper[0])) × \(ExportPrintSize.text(paper[1])) \(print.unit.symbol)").tag(paper)
                }
                if !papers.contains(current) { Text(text("custom", "自定")).tag([Double]()) }
            } label: {
                Text(text("paper", "纸张"))
                Text(text("hint", "照片完整放进这张纸，不裁切，也不放大"))
            }
            LabeledContent(text("sides", "长边 × 短边")) {
                HStack(spacing: 6) {
                    // jnl-feature: export.print.sides
                    side(\.longSide, text("long", "长边"))
                    Text(verbatim: "×").foregroundStyle(.secondary)
                    side(\.shortSide, text("short-side", "短边"))
                    // jnl-feature: export.print.unit
                    Picker(text("unit", "单位"), selection: Binding(
                        get: { print.unit }, set: { recipe.printSize = recipe.printSize?.measured(in: $0) }
                    )) {
                        ForEach(StudioOptions.printUnits) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            // jnl-feature: export.print.resolution
            Picker(text("resolution", "分辨率"), selection: Binding(
                get: { print.pixelsPerInch }, set: { recipe.printSize?.pixelsPerInch = $0 }
            )) {
                ForEach(Set(StudioOptions.printResolutions + [print.pixelsPerInch]).sorted(), id: \.self) {
                    Text(verbatim: "\($0) dpi").tag($0)
                }
            }
            if let check, photos > 0 {
                // jnl-feature: export.print.result
                Label(check.text(photos: photos), systemImage: check.tooSmall > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(check.tooSmall > 0 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func side(_ path: WritableKeyPath<ExportPrintSize, Double>, _ label: String) -> some View {
        TextField(label, value: Binding(
            get: { recipe.printSize?[keyPath: path] ?? 0 },
            set: { recipe.printSize?[keyPath: path] = $0 }
        ), format: .number.precision(.fractionLength(0...2)))
            .labelsHidden()
            .multilineTextAlignment(.trailing)
            .monospacedDigit()
            .frame(width: 64)
    }

    private func text(_ key: String, _ fallback: String) -> String {
        L10n.catalogueTitle("windows.export.print." + key, fallback: fallback)
    }
}

/// Where the file will be looked at, and how much sharpening it gets for that.
struct ExportSharpeningPickers: View {
    @Binding var sharpening: ExportSharpening?

    var body: some View {
        Picker(selection: Binding(
            get: { sharpening?.target },
            set: { target in
                sharpening = target.map { ExportSharpening(target: $0, strength: sharpening?.strength ?? .standard) }
            }
        )) {
            Text(L10n.catalogueTitle("windows.sharpen.off", fallback: "关闭")).tag(SharpeningTarget?.none)
            ForEach(StudioOptions.sharpeningTargets) { target in
                Text(L10n.catalogueTitle("windows.sharpen." + target.rawValue, fallback: target.title))
                    .tag(SharpeningTarget?.some(target))
            }
        } label: {
            Text(L10n.catalogueTitle("windows.export.sharpening", fallback: "输出锐化"))
            Text(L10n.catalogueTitle("windows.sharpen.hint", fallback: "缩小后找回边缘清晰度，不放大颗粒"))
        }
        if let current = sharpening {
            Picker(L10n.catalogueTitle("windows.export.sharpening.strength", fallback: "锐化强度"), selection: Binding(
                get: { current.strength },
                set: { sharpening?.strength = $0 }
            )) {
                ForEach(StudioOptions.sharpeningStrengths) { strength in
                    Text(L10n.catalogueTitle("windows.sharpen." + strength.rawValue, fallback: strength.title)).tag(strength)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

/// Saved settings that are written along with the ones below.
private struct ExportPlanSection: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Section {
            // jnl-feature: export.plans
            ForEach(store.exportPlans.plans) { plan in
                HStack(spacing: 10) {
                    // jnl-feature: export.plan.select
                    Toggle(isOn: Binding(
                        get: { store.exportPlans.selected.contains(plan.id) },
                        set: { store.selectExportPlan(plan.id, $0) }
                    )) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(plan.name).lineLimit(1)
                            Text(plan.recipe.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .toggleStyle(.checkbox)
                    Spacer(minLength: 8)
                    // jnl-feature: export.plan.menu
                    Menu {
                        // jnl-feature: export.plan.apply
                        Button(text("windows.export.plan.apply", "载入到下方设置")) { store.exportRecipe = plan.recipe }
                        // jnl-feature: export.plan.update
                        Button(text("windows.export.plan.update", "用下方设置更新")) { store.updateExportPlan(plan.id, store.exportRecipe) }
                        Divider()
                        // jnl-feature: export.plan.rename
                        Button(text("windows.export.plan.rename", "重命名…")) { store.renameExportPlanWithPrompt(plan.id) }
                        // jnl-feature: export.plan.delete
                        Button(text("windows.export.plan.delete", "删除…"), role: .destructive) { store.deleteExportPlanWithConfirmation(plan.id) }
                    } label: {
                        Label(text("windows.export.plan.menu", "方案选项"), systemImage: "ellipsis")
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .buttonStyle(.borderless)
                    .fixedSize()
                }
            }
            if !store.exportPlans.active.isEmpty {
                // jnl-feature: export.plan.subfolders
                Toggle(text("windows.export.plan.subfolders", "每个方案存入同名子文件夹"), isOn: $store.exportPlans.usesSubfolders)
            }
            // jnl-feature: export.plan.save
            Button(text("windows.export.plan.save", "把下方设置存为方案…"), systemImage: "plus") {
                store.saveExportPlanWithPrompt(store.exportRecipe)
            }
            .buttonStyle(.borderless)
        } header: {
            Text(text("windows.export.plans", "同时按方案导出"))
        }
    }

    private func text(_ key: String, _ fallback: String) -> String { L10n.catalogueTitle(key, fallback: fallback) }
}

/// A gallery margin with a caption, next to a live preview of the sheet.
private struct ExportFrameSection: View {
    @Environment(LibraryStore.self) private var store
    /// Switching the margin off keeps its settings while the sheet is open.
    @State private var last = ExportFrame()

    var body: some View {
        Section("画廊留白") {
            // jnl-feature: export.frame
            Toggle("为照片加上留白和说明", isOn: Binding(
                get: { !store.exportRecipe.isNegativeMaster && store.exportRecipe.frame != nil },
                set: { store.exportRecipe.frame = $0 ? last : nil }
            ))
            if !store.exportRecipe.isNegativeMaster, let frame = store.exportRecipe.frame {
                HStack(alignment: .top, spacing: 18) {
                    if let asset = store.exportDraftAssets.first {
                        // jnl-feature: export.frame.preview
                        GalleryPreview(asset: asset, frame: frame)
                            .frame(width: 208, height: 208)
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        // jnl-feature: export.frame.shape
                        Picker("版式", selection: binding(\.shape)) {
                            ForEach(StudioOptions.frameShapes) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        // jnl-feature: export.frame.matte
                        Picker("底色", selection: binding(\.matte)) {
                            ForEach(StudioOptions.frameMattes) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        // jnl-feature: export.frame.margin
                        LabeledContent("留白宽度") {
                            Slider(value: binding(\.margin), in: StudioOptions.frameMargin)
                                .labelsHidden()
                            Text(frame.margin, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .frame(width: CGFloat(38).withText, alignment: .trailing)
                        }
                        .textControlSize(.small)
                        // jnl-feature: export.frame.caption
                        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)],
                                  spacing: 6) {
                            ForEach(StudioOptions.frameCaptions) { field in
                                Toggle(field.title, isOn: Binding(
                                    get: { frame.caption.contains(field) },
                                    set: { shown in
                                        change { $0.caption = $0.caption.filter { $0 != field } + (shown ? [field] : []) }
                                    }
                                ))
                                .toggleStyle(.checkbox)
                            }
                        }
                        let missing = store.missingCaptionFields
                        if !missing.isEmpty {
                            Text("部分照片没有\(missing.map(\.title).formatted(.list(type: .and)))，说明里会省略。可在“信息”中为胶卷补充。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .onAppear { if let frame = store.exportRecipe.frame { last = frame } }
    }

    private func change(_ edit: (inout ExportFrame) -> Void) {
        guard var frame = store.exportRecipe.frame else { return }
        edit(&frame)
        frame = frame.normalized
        store.exportRecipe.frame = frame
        last = frame
    }

    private func binding<Value>(_ path: WritableKeyPath<ExportFrame, Value>) -> Binding<Value> {
        Binding(get: { (store.exportRecipe.frame ?? last)[keyPath: path] }, set: { value in change { $0[keyPath: path] = value } })
    }
}

/// The shared sheet layout at view size, with the photo's current picture.
private struct GalleryPreview: View {
    @Environment(LibraryStore.self) private var store
    let asset: FilmAsset
    let frame: ExportFrame
    @State private var picture: StudioImage?

    var body: some View {
        GeometryReader { proxy in
            if let picture = picture ?? store.thumbnails[asset.id] {
                let lines = store.exportRecipe.captionLines(store.exportMetadata(for: asset))
                let layout = ExportFrameLayout(picture: picture.width, picture.height, frame: frame, lines: lines.count)
                let scale = min(proxy.size.width / CGFloat(layout.width), proxy.size.height / CGFloat(layout.height))
                let page = CGSize(width: CGFloat(layout.width) * scale, height: CGFloat(layout.height) * scale)
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(frame.matte.paper)))
                    context.draw(Image(nsImage: picture.nsImage), in: CGRect(
                        x: CGFloat(layout.pictureX) * scale, y: CGFloat(layout.pictureY) * scale,
                        width: CGFloat(layout.pictureWidth) * scale, height: CGFloat(layout.pictureHeight) * scale
                    ))
                    for (line, baseline) in zip(lines, layout.baselines) {
                        func text(_ size: CGFloat) -> GraphicsContext.ResolvedText {
                            context.resolve(Text(line.text)
                                .font(.system(size: size, weight: line.isTitle ? .semibold : .regular))
                                .foregroundStyle(Color(line.isTitle ? frame.matte.ink : frame.matte.secondaryInk)))
                        }
                        let fontSize = layout.fontSize * scale
                        let available = size.width - 2 * min(CGFloat(layout.pictureX) * scale, fontSize * 2)
                        let width = text(fontSize).measure(in: CGSize(width: CGFloat.infinity, height: .infinity)).width
                        let resolved = text(fontSize * min(1, available / max(1, width)))
                        context.draw(resolved, at: CGPoint(x: size.width / 2, y: baseline * scale), anchor: UnitPoint(
                            x: 0.5, y: resolved.firstBaseline(in: size) / max(1, resolved.measure(in: size).height)
                        ))
                    }
                }
                .frame(width: page.width, height: page.height)
                .shadow(color: .black.opacity(0.22), radius: 7, y: 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: asset) {
            picture = nil
            guard let render = store.comparisonRender(nil, for: asset) else { return }
            picture = try? await store.comparisonImage(render, maxDimension: 640, finished: true)
        }
        .accessibilityElement()
        .accessibilityLabel("留白效果预览")
    }
}

private extension Color {
    init(_ value: RGBValue) { self.init(.sRGB, red: value.red, green: value.green, blue: value.blue) }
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
                if store.retryableFailureCount > 1 && store.exportQueueWriteProtection == nil {
                    // jnl-feature: queue.retry-failed
                    Button(String(format: L10n.catalogueTitle("queue.retry-failed", fallback: "全部重试（%@）"),
                                  String(store.retryableFailureCount))) { store.retryFailedExports() }
                }
                if store.isExportQueuePaused && store.exportQueueWriteProtection == nil {
                    // jnl-feature: queue.paused
                    // jnl-feature: queue.resume
                    if store.pendingExportCount == 0 {
                        Button(L10n.catalogueTitle("queue.retrySave", fallback: "重试保存")) { store.resumeExportQueue() }
                    } else {
                        Button("继续导出") { store.resumeExportQueue() }
                    }
                }
                if store.canManagePendingExports {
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
                } else if let message = store.exportPauseNotice {
                    Text(message.text)
                        .font(.callout)
                        .foregroundStyle(.orange)
                    // jnl-feature: queue.move-waiting
                    Button(L10n.catalogueTitle("queue.move-waiting", fallback: "换个文件夹…")) { store.moveWaitingExports() }
                        .textControlSize(.small)
                } else if store.isExportQueuePausedForSave && store.pendingExportCount == 0 {
                    Text(L10n.catalogueTitle("studio.queueSavePending", fallback: "导出队列未保存，已完成的文件仍保留。请检查磁盘空间和写入权限后重试保存。"))
                        .font(.callout)
                        .foregroundStyle(.orange)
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
                    Text(job.recipe.summary(resolved: true))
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
                    .textControlSize(.small)
                    .disabled(!store.canCancelExport(job))
            case .failed, .cancelled:
                Button {
                    store.retryExportJob(job.id)
                } label: {
                    Label("重试", systemImage: "arrow.clockwise")
                }
                .disabled(!store.canRetryExport(job))
                .buttonStyle(.glass)
                .textControlSize(.small)
                Button {
                    store.revealExportJob(job.id)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .help("打开输出文件夹")
                .accessibilityLabel("打开输出文件夹")
            case .completed:
                Button {
                    store.revealExportJob(job.id)
                } label: {
                    Label("显示", systemImage: "magnifyingglass")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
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
        // jnl-feature: queue.skipped
        case .completed: job.skipped == true ? "minus.circle" : "checkmark.circle.fill"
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
        case .completed: job.skipped == true ? .secondary : .green
        case .failed: .red
        case .cancelled: .orange
        }
    }
}
