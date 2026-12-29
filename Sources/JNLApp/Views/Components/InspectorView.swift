import JNLStudio
import JNLCore
import SwiftUI

extension InspectorTab {
    var symbol: String {
        switch self {
        case .develop: "wand.and.stars"
        case .color: "paintpalette"
        case .local: "circle.dotted"
        case .frame: "crop"
        case .info: "info.circle"
        }
    }
}

// jnl-feature: inspector.pause
struct SectionEye: View {
    @Environment(LibraryStore.self) private var store
    let section: DevelopmentSection
    let heading: Text
    var size: CGFloat = 13

    var body: some View {
        let paused = store.selectedAsset?.adjustments.pausedSections?.contains(section) == true
        let title = paused ? L10n.catalogueTitle("windows.inspector.resume", fallback: "恢复这组调整")
            : L10n.catalogueTitle("windows.inspector.pause", fallback: "暂停这组调整")
        Button { store.toggleSection(section) } label: {
            Image(systemName: paused ? "eye.slash" : "eye")
                .foregroundStyle(paused ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)

        // jnl-feature: inspector.fold
        let folded = store.foldedSections.contains(section)
        Button {
            if folded { store.foldedSections.remove(section) }
            else { store.foldedSections.insert(section) }
        } label: {
            HStack(spacing: 4) {
                heading.font(.system(size: size, weight: .semibold))
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(folded ? L10n.catalogueTitle("windows.inspector.folded", fallback: "已收起")
            : L10n.catalogueTitle("windows.inspector.expanded", fallback: "已展开"))
        .help(L10n.catalogueTitle("windows.inspector.fold", fallback: "展开或收起调整组"))
    }
}

struct InspectorView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleBottom: CGFloat = 0
    @State private var amountDrag = UUID()
    @AppStorage("JNLInspectorTab") private var tab: InspectorTab = .develop
    @State private var revealed: GuideReveal?
    @State private var filmEdgePicker = false
    @State private var filmEdgeFormat = FilmEdgeFormat.perforated35

    var body: some View {
        VStack(spacing: 0) {
            // jnl-feature: inspector.histogram
            if store.showHistogram {
                HistogramView(data: store.shownHistogram)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if store.showsDensitometer {
                DensitometerPanel()
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let report = store.negativeReport {
                NegativeHealthPanel(report: report)
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
            }

            // jnl-feature: inspector.link-development
            if store.selectedAssetCount > 1, store.selectedSection != .trash {
                @Bindable var store = store
                Toggle(isOn: $store.linkDevelopment) {
                    Label(L10n.catalogueTitle("windows.inspector.link-development", fallback: "同步调整所选照片"),
                          systemImage: store.linkDevelopment ? "link" : "link.badge.plus")
                        .foregroundStyle(store.linkDevelopment ? Color.accentColor : Color.primary)
                }
                .toggleStyle(.switch)
                .textControlSize(.small)
                .font(.callout.weight(.medium))
                .padding(.horizontal, 14)
                .padding(.top, 8)
            }

            Picker("检查器分区", selection: $tab) {
                ForEach(InspectorTab.allCases) { tab in
                    Label(tab.title, systemImage: tab.symbol).tag(tab)
                }
            }
            .pickerStyle(.tabs)
            .labelsHidden()
            .textControlSize(.large)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if store.selectedAsset == nil {
                ContentUnavailableView {
                    Label("未选择照片", systemImage: "photo")
                } description: {
                    Text("在接触印样或胶片条中选择一张底片后即可显影、调色和检查元数据。")
                }
                .frame(maxHeight: .infinity)
                if tab == .develop, !store.editHistory.isEmpty {
                    historySection.padding(14)
                }
            } else {
                ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        tabContent
                    }
                    .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: store.foldedSections)
                    .padding(14)
                    // Keep the header in place when folding the last group at the bottom.
                    .frame(maxWidth: .infinity, minHeight: visibleBottom, alignment: .topLeading)
                }
                .onScrollGeometryChange(for: CGFloat.self) { min($0.contentSize.height, $0.visibleRect.maxY) } action: { _, bottom in
                    visibleBottom = bottom
                }
                .scrollEdgeEffectStyle(.soft, for: .vertical)
                .id(tab)
                // The page that was just opened has to be there first.
                .task(id: revealed) {
                    guard let panel = revealed?.panel, panel.tab == tab else { return }
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : .snappy) { reader.scrollTo(panel, anchor: .top) }
                }
                }
            }
        }
        .onChange(of: store.guideReveal, initial: true) { _, reveal in
            // The inspector may have opened just for it.
            guard let reveal else { return }
            store.guideReveal = nil
            tab = reveal.panel.tab
            revealed = reveal
        }
        .onChange(of: store.spatialEditingMode) { _, mode in
            if mode == .radialMask || mode == .neutralWhiteBalance || mode == .healSpots { tab = .local }
        }
        .animation(.snappy(duration: 0.2), value: store.showHistogram)
        .animation(.snappy(duration: 0.2), value: store.showsDensitometer)
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: store.showsNegativeHealth)
        .inspectorColumnWidth(min: CGFloat(280).withText, ideal: AppTheme.inspectorIdealWidth.withText, max: CGFloat(400).withText)
        // A tool brings the panel with its own controls, as on Windows.
        .onChange(of: store.spatialEditingMode) { _, tool in
            switch tool {
            case .none, .greyPair, .fade: break
            case .crop, .straightenLine: tab = .frame
            case .radialMask, .healSpots, .neutralWhiteBalance: tab = .local
            case .densityFilmBase, .densityMaximum, .colorChecker: tab = .develop
            }
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch tab {
        // jnl-feature: inspector.develop
        case .develop:
            sourceBanner
            conversionSection.guidePanel(.conversion, revealed)
            Divider()
            filmStockSection.disabled(store.inspectorEditingDisabled).guidePanel(.stock, revealed)
            Divider()
            developmentPresetSection.disabled(store.inspectorEditingDisabled).guidePanel(.preset, revealed)
            Divider()
            versionSection.disabled(store.snapshotEditingDisabled)
            snapshotSection.disabled(store.snapshotEditingDisabled).guidePanel(.snapshots, revealed)
            Divider()
            adjustmentSection.disabled(store.inspectorEditingDisabled).guidePanel(.tone, revealed)
            Divider()
            ToneCurveSection().disabled(store.inspectorEditingDisabled).guidePanel(.curve, revealed)
            Divider()
            // Last, because it grows with every edit.
            historySection
        // jnl-feature: inspector.color
        case .color:
            sourceBanner
            MixerSection().disabled(store.inspectorEditingDisabled).guidePanel(.mixer, revealed)
            Divider()
            colorLabSection.disabled(store.inspectorEditingDisabled).guidePanel(.grading, revealed)
            Divider()
            monochromeSection.disabled(store.inspectorEditingDisabled).guidePanel(.monochrome, revealed)
            Divider()
            skinProtectionSection.disabled(store.inspectorEditingDisabled).guidePanel(.skin, revealed)
        // jnl-feature: inspector.local
        case .local:
            sourceBanner
            localCorrectionSection.disabled(store.inspectorEditingDisabled).guidePanel(.local, revealed)
            Divider()
            dustSection.disabled(store.framingEditingDisabled).guidePanel(.dust, revealed)
        // jnl-feature: inspector.frame
        case .frame:
            sourceBanner
            filmAnalysisSection.disabled(store.framingEditingDisabled).guidePanel(.aperture, revealed)
            Divider()
            geometrySection.disabled(store.framingEditingDisabled).guidePanel(.geometry, revealed)
            Divider()
            cropSection.disabled(store.framingEditingDisabled).guidePanel(.crop, revealed)
            Divider()
            if store.selectedAsset?.isSlide != true {
                sprocketSection.disabled(store.inspectorEditingDisabled).guidePanel(.sprockets, revealed)
                Divider()
            }
            if store.selectedSection != .trash { CopyCheckButton().textControlSize(.small) }
            flatFieldSection.disabled(store.inspectorEditingDisabled || store.isBatchRunning).guidePanel(.flatField, revealed)
        // jnl-feature: inspector.info
        case .info:
            infoSection
        }
    }

    /// Explains why controls are unavailable instead of silently greying out.
    @ViewBuilder
    // jnl-feature: inspector.multi
    // jnl-feature: inspector.trash
    private var sourceBanner: some View {
        if store.selectedSourceMissing, let asset = store.selectedAsset {
            VStack(alignment: .leading, spacing: 8) {
                Label("原片已离线", systemImage: "externaldrive.badge.exclamationmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("连接外置硬盘，或重新定位胶卷文件夹后即可继续显影。")
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重新定位所在胶卷…") {
                    store.relinkRollContainingAsset(asset.id)
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .jnlPanel(cornerRadius: 11)
        } else if store.selectedSection == .trash {
            Label("回收站中的照片不可编辑，恢复后即可继续显影。", systemImage: "trash")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 11)
        } else if store.isPhotoWaiting {
            // jnl-feature: inspector.waiting
            Label(L10n.catalogueTitle("windows.inspector.waiting", fallback: "还在排队去色罩，稍后就可以调整"), systemImage: "hourglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 11)
        } else if store.isPhotoHeld(framing: tab == .frame || tab == .local) {
            lockBanner
        } else if store.selectedAssetCount > 1 && !store.linkDevelopment {
            Label("已选择 \(store.selectedAssetCount) 张：预设、型号建议、LUT、旋转和粘贴会应用到全部所选；滑杆只调整当前照片。", systemImage: "square.stack.3d.up.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.accent)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(AppTheme.selectedFill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    // jnl-feature: inspector.locked
    private var lockBanner: some View {
        let isOwn = store.selectedAsset?.isLocked == true
        return HStack(spacing: 8) {
            Label(isOwn ? L10n.catalogueTitle("windows.inspector.locked", fallback: "显影已锁定")
                : L10n.catalogueTitle("windows.inspector.versionLocked", fallback: "另一个版本已锁定，共用的画幅、裁剪和除尘不能改"),
                systemImage: "lock.fill")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isOwn, let id = store.selectedAssetID {
                Button(L10n.catalogueTitle("export.notice.unlock", fallback: "解锁")) { store.setLocked(false, [id]) }
                    .textControlSize(.small)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jnlPanel(cornerRadius: 11)
    }

    // jnl-feature: inspector.info.metadata
    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let asset = store.selectedAsset {
                VStack(alignment: .leading, spacing: 4) {
                    Text(asset.filename)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Text(developmentTitle(asset))
                        .font(.system(size: 12))
                        .foregroundStyle(asset.isDeveloped ? AppTheme.success : AppTheme.secondaryLabel)
                    // jnl-feature: inspector.info.virtual
                    if asset.isVirtualFrame {
                        Label("无损虚拟画格 \(asset.sourceFrameIndex ?? 0) · 来自 \(asset.sourceFilename)", systemImage: "rectangle.inset.filled")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.accent)
                    }
                }

                if store.selectedSection != .trash {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(store.control(.rating).title)
                                .foregroundStyle(AppTheme.secondaryLabel)
                                .frame(width: CGFloat(44).withText, alignment: .leading)
                            // jnl-feature: inspector.info.rating
                            StarRatingControl(rating: asset.rating, size: 13) { store.perform(.rate($0)) }
                            Spacer()
                            Button {
                                // jnl-feature: inspector.info.favorite
                                store.perform(.favorite)
                            } label: {
                                Image(systemName: store.selectionIsFavorite ? "heart.fill" : "heart")
                                    .foregroundStyle(store.selectionIsFavorite ? Color.red : AppTheme.secondaryLabel)
                            }
                            .buttonStyle(.plain)
                            .help(store.selectionIsFavorite ? "取消收藏（.）" : "收藏（.）")
                            .accessibilityLabel(store.title(for: .favorite))
                        }
                        HStack(spacing: 7) {
                            Text(store.control(.label).title)
                                .foregroundStyle(AppTheme.secondaryLabel)
                                .frame(width: CGFloat(44).withText, alignment: .leading)
                            ForEach(StudioOptions.colorLabels) { label in
                                let isCurrent = FilmColorLabel(storedValue: asset.colorLabel) == label
                                Button {
                                    // jnl-feature: inspector.info.label
                                    store.perform(.label(label))
                                } label: {
                                    ColorLabelDot(label: label, size: 15)
                                        .padding(2)
                                        .overlay {
                                            Circle().strokeBorder(isCurrent ? AppTheme.accent : Color.clear, lineWidth: 1.5)
                                        }
                                }
                                .buttonStyle(.plain)
                                .help(store.title(for: .label(label)))
                                .accessibilityLabel(label.title)
                                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                            }
                        }
                    }
                    .font(.system(size: 13))
                    .padding(10)
                    .jnlPanel(cornerRadius: 11)
                }

                if let roll = store.selectedAssetRoll {
                    // jnl-feature: inspector.info.roll-archive
                    VStack(alignment: .leading, spacing: 9) {
                        Label(L10n.catalogueTitle("windows.inspector.info.roll-archive", fallback: "胶片拍摄档案"),
                              systemImage: "camera")
                            .font(.system(size: 13, weight: .semibold))
                        HStack {
                            Text(roll.name)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button(store.title(for: .goToRoll), systemImage: "arrow.right.circle") { store.perform(.goToRoll) }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.plain)
                                .disabled(!store.canPerform(.goToRoll))
                                .help(store.canPerform(.goToRoll) ? store.title(for: .goToRoll) : store.refusal(of: .goToRoll)?.text ?? "")
                        }
                        Group {
                            ArchiveInput(rollID: roll.id, field: .filmCamera, value: roll.filmCamera,
                                         title: L10n.text("胶片机身"), example: "Leica M6 / Nikon FM2")
                            ArchiveInput(rollID: roll.id, field: .filmLens, value: roll.filmLens,
                                         title: L10n.text("胶片镜头"), example: "Summicron 35mm f/2")
                            ArchiveInput(rollID: roll.id, field: .ratedISO, value: roll.ratedISO.map(String.init),
                                         title: L10n.text("设定感光度"), example: "400")
                            ArchiveInput(rollID: roll.id, field: .rollNotes, value: roll.rollNotes,
                                         title: L10n.text("卷备注"), example: L10n.text("拍摄地点、日期或其他备忘"))
                        }
                        .disabled(store.isLibraryWriteProtected || store.isBatchRunning || store.selectedSection == .trash)
                    }
                    .id(roll.id)
                    .padding(11)
                    .jnlGlass(cornerRadius: 11)
                    ProcessingSection(roll: roll).id(roll.id)
                }

                FrameRecordSection(asset: asset).guidePanel(.record, revealed)
                WordsSection().guidePanel(.words, revealed)

                VStack(alignment: .leading, spacing: 7) {
                    ForEach(store.metadataLines(for: asset)) { line in
                        metadataLine(line.label, line.value)
                    }
                }
                .padding(10)
                .jnlPanel(cornerRadius: 11)

                exportRecord(of: asset)

                VStack(alignment: .leading, spacing: 6) {
                    Text("原片位置")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Text(asset.url.path)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(store.selectedSourceMissing ? Color.orange : AppTheme.secondaryLabel)
                        .lineLimit(4)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    HStack {
                        if store.selectedSourceMissing {
                            // jnl-feature: inspector.info.path
                            Button("重新定位所在胶卷…") {
                                store.relinkRollContainingAsset(asset.id)
                            }
                            .buttonStyle(.glassProminent)
                        } else {
                            Button {
                                store.revealSelectedOriginal()
                            } label: {
                                Label("在访达中显示", systemImage: "folder")
                            }
                            .buttonStyle(.glass)
                        }
                        Spacer()
                    }
                    .textControlSize(.small)
                }
            }
        }
    }

    // jnl-feature: inspector.info.exported
    private func exportRecord(of asset: FilmAsset) -> some View {
        let state = store.exportState(of: asset)
        return VStack(alignment: .leading, spacing: 6) {
            Text(L10n.catalogueTitle("windows.inspector.info.exported", fallback: "上次导出"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(AppTheme.secondaryLabel)
            if let record = asset.lastExport {
                Text(record.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 12))
                if state == .changed {
                    Label(state.title, systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.orange)
                }
                HStack {
                    // jnl-feature: inspector.info.exported-file
                    Button {
                        store.revealLastExport(of: asset.id)
                    } label: {
                        Label(L10n.catalogueTitle("windows.inspector.info.exported-file", fallback: "显示导出文件"), systemImage: "folder")
                    }
                    .buttonStyle(.glass)
                    .help(record.url.path)
                    Spacer()
                }
                .textControlSize(.small)
            } else {
                Text(state.title)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
    }

    /// Keep typing local. With no draft, the field follows undo, redo and roll changes.
    private struct ArchiveInput: View {
        @Environment(LibraryStore.self) private var store
        let rollID: UUID
        let field: RollArchiveField
        let value: String?
        let title: String
        let example: String
        @State private var draft: String?
        @FocusState private var focused: Bool

        var body: some View {
            let key = "archive." + field.rawValue
            let label = L10n.catalogueTitle(key, fallback: title)
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                TextField(label, text: Binding(get: { draft ?? value ?? "" }, set: { draft = $0 }),
                          prompt: Text(L10n.catalogueTitle(key + ".example", fallback: example)),
                          axis: field == .rollNotes ? .vertical : .horizontal)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(field == .rollNotes ? 4 : 1)
                    .focused($focused)
                    .onSubmit {
                        commit()
                        focused = false
                    }
                    .onChange(of: focused) { _, active in if !active { commit() } }
                    .onDisappear { commit() }
            }
        }

        private func commit() {
            guard let text = draft else { return }
            draft = nil
            switch field {
            case .filmCamera: store.updateRollArchive(for: rollID, filmCamera: text, field: field)
            case .filmLens: store.updateRollArchive(for: rollID, filmLens: text, field: field)
            case .ratedISO:
                let iso = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
                store.updateRollArchive(for: rollID, ratedISO: iso, field: field)
            case .rollNotes: store.updateRollArchive(for: rollID, rollNotes: text, field: field)
            }
        }
    }

    // jnl-feature: inspector.frame.flat
    // jnl-feature: inspector.frame.profile
    private var flatFieldSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("翻拍平场")
                    .font(.system(size: 13, weight: .semibold))
                    GuideButton("flat-field")
                Spacer()
                if let profile = store.activeFlatFieldProfile {
                    Label(
                        !profile.isValid ? "需重建" : (profile.isEnabled ? "已启用" : "已暂停"),
                        systemImage: !profile.isValid
                            ? "exclamationmark.triangle.fill"
                            : (profile.isEnabled ? "checkmark.circle.fill" : "pause.circle")
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(
                        !profile.isValid
                            ? Color.orange
                            : (profile.isEnabled ? AppTheme.success : AppTheme.secondaryLabel)
                    )
                } else {
                    Text("未设置")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
            }

            if let profile = store.activeFlatFieldProfile {
                Toggle(
                    // jnl-feature: inspector.frame.enable
                    store.control(.flatField).title,
                    isOn: Binding(
                        get: { profile.isEnabled },
                        set: store.setFlatFieldEnabled
                    )
                )
                .toggleStyle(.switch)
                .textControlSize(.small)
                .disabled(!store.control(.flatField).isEnabled(in: store))

                VStack(alignment: .leading, spacing: 4) {
                    Label(profile.sourceFilename, systemImage: "light.overhead.right")
                        .lineLimit(1)
                    Text(profile.gridDescription)
                    if let signature = profile.captureSignature {
                        Text(store.flatFieldRigDescription(signature))
                            .lineLimit(2)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)

                if store.densityReferencesNeedFlatFieldResampling
                    || store.neutralWhiteBalanceNeedsFlatFieldResampling {
                    Label(
                        store.flatFieldRowFixNeedsResampling
                            ? "旧版本的平场图上下颠倒，已自动更正；这张照片的旧取样无法自动重测，已暂停使用，请重新取样"
                            : "旧取样已保留，但在当前平场下暂停使用；请重新取样",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack(spacing: 6) {
                    // jnl-feature: inspector.frame.replace
                    Button("替换…") {
                        store.importFlatFieldWithPanel()
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)

                    // jnl-feature: inspector.frame.remove
                    Button("移除", role: .destructive) {
                        store.removeFlatFieldWithConfirmation()
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)

                    Spacer()

                    if store.isImportingFlatField {
                        ProgressView()
                            .controlSize(.mini)
                    }
                }
            } else {
                Text("修正灯箱不均和镜头暗角，在密度显影之前应用，不改变全局色偏。")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.importFlatFieldWithPanel()
                } label: {
                    Label("导入空白灯箱图…", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canImportFlatField)
            }

            HStack {
                Button(store.title(for: .scanRigs)) { store.perform(.scanRigs) }
                if store.activeFlatFieldProfile != nil {
                    Button(L10n.catalogueTitle("light.show", fallback: "查看体检")) { store.perform(.lightCheck) }
                        .disabled(!store.canPerform(.lightCheck))
                }
            }.buttonStyle(.glass).textControlSize(.small)

            Text("请保持相机位置、镜头、光圈、焦距、灯箱和片夹不变，拍摄参考图时取下胶片。")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }



    private func developmentTitle(_ asset: FilmAsset) -> String {
        asset.isSlide == true ? asset.positiveTitle
            : asset.isConverted ? L10n.text("已去色罩") : L10n.text("原始负片")
    }

    private func treatButton(_ command: StudioCommand) -> some View {
        Button {
            store.perform(command)
        } label: {
            Text(store.title(for: command)).frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .disabled(!store.canPerform(command))
    }

    @ViewBuilder
    private var conversionSection: some View {
        if let asset = store.selectedAsset, asset.isSlide == true {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("转换")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text(asset.positiveTitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                Text(asset.positiveHint)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
                if !asset.isRetouched { treatButton(.treatAsNegative) }
            }
        } else {
            negativeConversionSection
        }
    }

    private var negativeConversionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("转换")
                    .font(.system(size: 13, weight: .semibold))
                    GuideButton("base")
                Spacer()
                Text(store.selectedAsset?.isConverted == true ? "正片" : "负片")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            Button {
                store.perform(.convert)
            } label: {
                Text(!store.hasMultipleSelection && store.selectedAsset?.isConverted == true ? L10n.text("重新分析色罩") : store.title(for: .convert))
                .font(.system(size: 12.5, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: CGFloat(28).withText)
            }
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .disabled(!store.canPerform(.convert))

            if store.selectedAsset?.isConverted == false {
                treatButton(store.selectedAsset?.isBlackAndWhite == true ? .treatAsNegative : .treatAsBlackAndWhite)
                treatButton(.treatAsSlide)
            }

            HStack {
                Text("状态")
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                Label(
                    store.selectedAsset?.isConverted == true ? "已去色罩" : "原始负片",
                    systemImage: store.selectedAsset?.isConverted == true ? "checkmark.circle.fill" : "circle"
                )
                .foregroundStyle(store.selectedAsset?.isConverted == true ? AppTheme.success : AppTheme.secondaryLabel)
            }
            .font(.system(size: 12, weight: .medium))

            VStack(alignment: .leading, spacing: 6) {
                // jnl-feature: inspector.develop.method
                Text(store.control(.negativeMethod).title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)

                Picker(
                    store.control(.negativeMethod).title,
                    selection: Binding(
                        get: {
                            store.selectedAsset?.adjustments.resolvedNegativeConversionMethod
                                ?? .densityV1
                        },
                        set: store.setNegativeConversionMethod
                    )
                ) {
                    ForEach(StudioOptions.conversionMethods) { method in
                        Text(method.title).tag(method)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .textControlSize(.small)
                .disabled(!store.control(.negativeMethod).isEnabled(in: store))
            }

            if store.selectedAsset?.adjustments.resolvedNegativeConversionMethod == .densityV1 {
                densityCalibrationPanel
            }
        }
    }

    // jnl-feature: inspector.develop.dmin
    // jnl-feature: inspector.develop.fallback
    // jnl-feature: inspector.develop.stale
    private var densityCalibrationPanel: some View {
        let calibration = store.selectedAsset?.adjustments.densityCalibration
        let density = store.densityInspector
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Button {
                    store.beginDensityFilmBaseSampling()
                } label: {
                    Label("Dmin 片基", systemImage: "eyedropper.halffull")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)
                .help("点选未曝光、均匀的橙色透明片基")

                Button {
                    store.beginDensityMaximumSampling()
                } label: {
                    Label("Dmax 片头", systemImage: "eyedropper")
                        .frame(maxWidth: .infinity)
                // jnl-feature: inspector.develop.dmax
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .help("点选充分曝光的最深色片头；没有时可保持自动")
            }
            .disabled(!store.canSampleConvertedFrame)

            if store.spatialEditingMode == .densityFilmBase
                || store.spatialEditingMode == .densityMaximum {
                Label(
                    store.spatialEditingMode == .densityFilmBase
                        ? "请在大图点选橙色透明片基"
                        : "请在大图点选最深色片头",
                    systemImage: "scope"
                )
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.accent)
            // jnl-feature: inspector.develop.range
            }

            HStack(spacing: 8) {
                densityBaseStatus(density)
                Label(density.maximumTitle, systemImage: density.manualMaximum ? "checkmark.circle.fill" : "wand.and.stars")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(density.manualMaximum ? AppTheme.success : AppTheme.secondaryLabel)
                    .help(density.maximumHelp)
                Spacer()
                Text(density.anchorTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(
                        density.twoPoint
                            ? AppTheme.success
                            : AppTheme.tertiaryLabel
                    )
            }

            if let warning = density.baseWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
            }
            ForEach(density.notes, id: \.self) { note in
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if density.sharedRange == .shared || density.sharedRange == .alone {
                // jnl-feature: inspector.develop.own-range
                Button(density.sharedRange == .shared
                    ? L10n.catalogueTitle("windows.inspector.develop.own-range", fallback: "本张单独计算")
                    : L10n.catalogueTitle("ownRange.join", fallback: "与整卷共用")) { store.toggleOwnRange() }
                    .buttonStyle(.glass)
                    .controlSize(.mini)
            }

            if let range = density.rangeDescription {
                Text(range)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            } else if density.usesCompatibilityFallback {
                Label("动态范围不足 · 已回退兼容显影", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.orange)
                Text("请重新分析或取样，也可切换到 0.14 兼容模式")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            } else {
                Text(store.isRendering ? "正在分析 Float32 线性密度…" : "转换后会自动估计有效 ΔD")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            if density.canSynchronize {
                HStack(spacing: 6) {
                    // jnl-feature: inspector.develop.sync
                    Button("同步到本卷 \(store.selectedAssetRoll?.assets.count ?? 0) 张") {
                        store.synchronizeDensityCalibrationToCurrentRoll()
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)
                    .help("仅用于同一灯源、相机和固定曝光的整卷翻拍")

                    Spacer()

                    // jnl-feature: inspector.develop.auto
                    Button("恢复自动") {
                        store.clearDensityCalibration()
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)
                }
            }

            if calibration?.hasColorChartCalibration != true {
                HStack(spacing: 6) {
                    // jnl-feature: inspector.develop.headroom
                    AdjustmentSlider(store.control(.whiteHeadroom), value: calibration?.resolvedHeadroom ?? 1, store: store)
                        .help(L10n.catalogueTitle("windows.inspector.develop.headroom.hint",
                                                  fallback: "大于 1 时，画面最亮处不提到全白，保留底片上的暗调"))
                    // jnl-feature: inspector.develop.roll-headroom
                    Button(L10n.catalogueTitle("windows.inspector.develop.roll-headroom", fallback: "按本卷")) {
                        store.perform(.rollHeadroom)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)
                    .disabled(!store.canPerform(.rollHeadroom))
                    .help(store.canPerform(.rollHeadroom) ? store.title(for: .rollHeadroom) : store.refusal(of: .rollHeadroom)?.text ?? "")
                    .accessibilityLabel(store.title(for: .rollHeadroom))
                }
            }

            colorChartSection(calibration)

            // jnl-feature: inspector.paper-response
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.catalogueTitle("windows.paperResponse.title", fallback: "相纸响应"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Picker(
                    L10n.catalogueTitle("windows.paperResponse.title", fallback: "相纸响应"),
                    selection: Binding(
                        get: { store.selectedAsset?.adjustments.paperResponse ?? .neutral },
                        set: store.setPaperResponse
                    )
                ) {
                    ForEach(ColorPaperResponse.allCases) { response in
                        Text(response.title).tag(response)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .controlSize(.small)
                .help(L10n.catalogueTitle("windows.paperResponse.help", fallback: "在去色罩后模拟彩色相纸的柔和或反差响应"))
            }

            if let warning = density.resamplingWarning {
                Label(warning, systemImage: "arrow.clockwise.circle")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.orange)
            }

            Text("整卷同步要求同一灯源与固定相机曝光")
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
        }
        .padding(8)
        .jnlPanel(cornerRadius: 9)
    }

    /// ColorChecker calibration: fits channel crosstalk and per-channel
    /// contrast from a chart shot on the same roll.
    @ViewBuilder
    // jnl-feature: inspector.develop.chart
    // jnl-feature: inspector.develop.calibrate
    // jnl-feature: inspector.develop.rotate
    // jnl-feature: inspector.develop.delta
    private func colorChartSection(_ calibration: DensityCalibration?) -> some View {
        let calibrated = calibration?.hasColorChartCalibration == true
        Divider()
            .padding(.vertical, 2)
        Button {
            store.beginColorCheckerCalibration()
        } label: {
            Label(calibrated ? "重新校准色卡" : "色卡校准…", systemImage: "checkerboard.rectangle")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .disabled(!store.canStartChartCalibration)
        .help("用本卷上拍摄的 24 色 ColorChecker 色卡，校准串色与三通道反差；结果可同步到整卷")

        if let calibration, calibrated {
            if let fit = calibration.colorChart {
                Label(
                    fit.meanErrorDescription,
                    systemImage: "checkmark.seal.fill"
                )
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(AppTheme.success)
                .help(fit.maximumErrorDescription)
            }
            AdjustmentSlider(
                // jnl-feature: inspector.develop.strength
                store.control(.chartStrength), value: (calibration.crosstalkStrength ?? 1) * 100,
                tint: AppTheme.accent, store: store
            )
            HStack(spacing: 6) {
                // jnl-feature: inspector.develop.apply
                Button("同步到本卷 \(store.selectedAssetRoll?.assets.count ?? 0) 张") {
                    store.synchronizeColorChartToCurrentRoll()
                }
                .buttonStyle(.glass)
                .textControlSize(.mini)
                .help("只复制色卡校准并切换到 JNL 密度显影，各帧保留自己的 Dmin/Dmax")
                Spacer()
                // jnl-feature: inspector.develop.clear
                Button("清除") {
                    store.clearColorChartCalibration()
                }
                .buttonStyle(.glass)
                .textControlSize(.mini)
            }
        } else {
            Text(L10n.catalogueTitle("windows.colorChart.hint", fallback: "在本卷某一帧拍下色卡，即可校准胶片与相机的串色，让整卷颜色更准"))
                .font(.system(size: 10))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: inspector.develop.origin
    // jnl-feature: inspector.develop.estimate
    private func densityBaseStatus(_ density: DensityInspectorState) -> some View {
        let (symbol, color): (String, Color) = switch density.profile?.filmBaseOrigin {
        case .manual: ("checkmark.circle.fill", AppTheme.success)
        case .filmBorder, nil: ("wand.and.stars", AppTheme.secondaryLabel)
        case .roll: ("film.stack", AppTheme.accent)
        case .frameHighlight: ("exclamationmark.triangle.fill", .orange)
        }
        return Label(density.baseTitle, systemImage: symbol)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(color)
    }

    // jnl-feature: inspector.develop.stock
    private var filmStockSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.control(.stock).title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityHidden(true)
            }

            Menu {
                FilmStockMenu(selected: store.selectedAssetRoll?.filmStock) { name in
                    if let roll = store.selectedAssetRoll { store.setFilmStock(name, for: roll.id) }
                }
                Divider()
                Button(L10n.catalogueTitle("windows.film.other", fallback: "其他型号…")) {
                    if let roll = store.selectedAssetRoll { store.perform(.filmStock, source: .roll(roll.id)) }
                }
                Button {
                    store.perform(.chooseStock(nil))
                } label: {
                    Label(
                        "未指定",
                        systemImage: store.selectedAssetRoll?.filmStock.isEmpty == true ? "checkmark.circle.fill" : "circle"
                    )
                }
                .help("不在文件名模板和导出的 XMP 中写入胶片型号")
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "film.stack")
                        .foregroundStyle(AppTheme.accent)
                    Text(store.filmStockTitle)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(AppTheme.label)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 32)
                .jnlGlass(cornerRadius: 9, interactive: true)
            }
            .menuStyle(.borderlessButton)
            // jnl-feature: inspector.develop.recommend
            .disabled(!store.control(.stock).isEnabled(in: store))
            .accessibilityLabel("当前胶片型号：\(store.filmStockTitle)")

            if let summary = store.filmStockSummary {
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    store.applySelectedFilmStockRecommendation()
                } label: {
                    Label(
                        store.stockRecommendationTitle,
                        systemImage: "wand.and.stars"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)
                .disabled(store.selectedAsset == nil)
                .help("应用为该胶片准备的明暗、白平衡与三向调色起点")
            }
        }
    }

    // jnl-feature: inspector.frame.line
    // jnl-feature: inspector.frame.reset
    private var geometrySection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("方向与预览")
                    .font(.system(size: 13, weight: .semibold))
                    GuideButton("straighten")
                Spacer()
                Text(store.rotationDescription)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }

            HStack(spacing: 7) {
                geometryButton("rotate.left", help: "逆时针旋转") {
                    store.rotateSelection(clockwise: false)
                }
                geometryButton("rotate.right", help: "顺时针旋转") {
                    store.rotateSelection(clockwise: true)
                }
                geometryButton("arrow.left.and.right.righttriangle.left.righttriangle.right", help: "水平翻转") {
                    store.flipSelectionHorizontally()
                }
                geometryButton(
                    store.isShowingOriginal ? "eye.slash" : "eye",
                    help: store.isShowingOriginal ? L10n.text("返回显影效果") : L10n.text("对比未调整原片")
                ) {
                    store.toggleOriginalPreview()
                }
                .disabled(!store.canCompareSelected)
            }

            if let adjustments = store.selectedAsset?.adjustments {
                HStack(alignment: .bottom, spacing: 8) {
                    AdjustmentSlider(
                        // jnl-feature: inspector.frame.straighten
                        store.control(.straighten), value: adjustments.resolvedStraightenDegrees, store: store
                    )
                    Button {
                        store.perform(.autoLevel)
                    } label: {
                        // jnl-feature: inspector.frame.level
                        Image(systemName: "wand.and.sparkles")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(!store.canPerform(.autoLevel))
                    .help(store.title(for: .autoLevel) + "（⌘L）")
                    .accessibilityLabel(store.title(for: .autoLevel))
                    Button {
                        store.beginStraightenLine()
                    } label: {
                        Image(systemName: "level")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(!store.canDrawStraightenLine)
                    .help("沿地平线或垂直边缘画线自动拉直")
                    .accessibilityLabel("画线拉直")
                }
                AdjustmentSlider(
                    // jnl-feature: inspector.frame.vertical
                    store.control(.keystoneVertical), value: adjustments.resolvedKeystoneVertical, store: store
                )
                .help("正值加宽顶部，校正向上汇聚的竖线（相机未与底片平行）")
                AdjustmentSlider(
                    // jnl-feature: inspector.frame.horizontal
                    store.control(.keystoneHorizontal), value: adjustments.resolvedKeystoneHorizontal, store: store
                )
                .help("正值加高左侧，校正左右两边高度不一")
                Text("拉直顺时针为正；梯形校正修正翻拍时相机与底片不平行。校正作用于整张扫描，画幅和裁剪随后在摆正的画面上进行。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                // jnl-feature: inspector.frame.split
                store.beginFilmStripSplit()
            } label: {
                HStack(spacing: 7) {
                    if store.isAnalyzingFilmStrip {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "rectangle.split.3x1")
                    }
                    Text(
                        store.isAnalyzingFilmStrip
                            ? "正在识别画格…"
                            : store.filmStripSplitCandidates.count > 1
                                ? "批量分割 \(store.filmStripSplitCandidates.count) 张长条…"
                                : "分割长条底片…"
                    )
                    Spacer()
                }
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .disabled(!store.canSplitSelectedFilmStrip)
            .help(
                store.filmStripSplitCandidates.count > 1
                    ? "使用同一可编辑布局批量分割所选长条"
                    : "自动识别长条扫描中的画格，并以无损虚拟切片加入图库"
            )
            .accessibilityLabel(
                store.isAnalyzingFilmStrip
                    ? "正在识别长条底片画格"
                    : store.filmStripSplitCandidates.count > 1
                        ? "批量分割所选 \(store.filmStripSplitCandidates.count) 张长条底片"
                        : "分割长条底片"
            )

            Text("双击预览可在适合窗口与 2 倍放大之间切换，按 ⌥⌘0 查看实际像素。")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: preset.choose
    // jnl-feature: preset.import
    // jnl-feature: preset.export
    // jnl-feature: preset.missing
    private var developmentPresetSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.control(.preset).title)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if store.selectedAssetCount > 1 {
                    Label("\(store.selectedAssetCount) 张", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                        .accessibilityLabel("将批量应用到 \(store.selectedAssetCount) 张照片")
                }
            }

            PresetPicker()

            // jnl-feature: inspector.preset-amount
            if let amount = store.presetAmount {
                let label = L10n.catalogueTitle("windows.inspector.preset-amount", fallback: "预设强度")
                HStack {
                    Text(label)
                    Slider(value: Binding(get: { amount }, set: { value in
                        store.withBridgeGesture(amountDrag.uuidString) { store.setPresetAmount(value) }
                    }), in: FilmAdjustments.presetAmounts, step: 1) { active in
                        if !active { amountDrag = UUID() }
                    }
                    .accessibilityLabel(label)
                    Text("\(Int(amount))%").monospacedDigit()
                }
                .font(.caption)
            }

            HStack(spacing: 7) {
                Button {
                    // jnl-feature: preset.save
                    // jnl-feature: preset.update
                    store.saveCurrentDevelopmentPresetWithPrompt()
                } label: {
                    Label("存储当前", systemImage: "plus")
                        .frame(maxWidth: .infinity)
                }
                .help("将当前显影参数存为自定义预设")

                Button {
                    store.importDevelopmentPresetWithPanel()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 22)
                }
                .help("导入 JNL 显影预设")
                .accessibilityLabel("导入显影预设")

                Button {
                    store.exportActiveDevelopmentPresetWithPanel()
                } label: {
                    Image(systemName: "square.and.arrow.up")
                        .frame(width: 22)
                }
                .disabled(!store.canExportActiveDevelopmentPreset)
                .help("导出当前显影预设")
                .accessibilityLabel("导出当前显影预设")

                Button {
                    // jnl-feature: preset.rename
                    store.perform(.renamePreset)
                } label: {
                    Image(systemName: "pencil")
                        .frame(width: 22)
                }
                .disabled(!store.canDeleteActiveDevelopmentPreset)
                .help("重命名当前自定义预设…")
                .accessibilityLabel("重命名当前自定义预设…")

                Button(role: .destructive) {
                    // jnl-feature: preset.delete
                    store.deleteActiveDevelopmentPresetWithConfirmation()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 22)
                }
                .disabled(!store.canDeleteActiveDevelopmentPreset)
                .help("删除当前自定义预设")
                .accessibilityLabel("删除当前自定义预设")
            }
            .buttonStyle(.glass)
            .textControlSize(.small)

            HStack(spacing: 7) {
                Button { store.perform(.shareRecipe) } label: {
                    Label("分享配方", systemImage: "qrcode").frame(maxWidth: .infinity)
                }
                .disabled(!store.canPerform(.shareRecipe))
                .help("把当前显影做成配方卡或链接")
                Button { store.perform(.importRecipe) } label: {
                    Label("导入配方", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                }
                .disabled(!store.canPerform(.importRecipe))
                .help("预览并使用别人分享的配方")
            }
            .buttonStyle(.glass)
            .textControlSize(.small)

            Text(store.selectedAssetCount > 1
                 ? "应用后会更新所选 \(store.selectedAssetCount) 张；各自方向保持不变。"
                 : "预设不会改变照片的旋转和翻转。")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: version.list
    private var versionSection: some View {
        let versions = store.selectedVersions
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.catalogueTitle("version.title", fallback: "版本"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    // jnl-feature: version.create
                    store.perform(.virtualCopy)
                } label: {
                    Label("创建虚拟副本", systemImage: "plus.square.on.square")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.virtualCopy))
                .help("为所选照片创建虚拟副本（⌘'）")
            }
            if versions.count < 2 {
                Text(L10n.catalogueTitle("version.empty", fallback: "创建虚拟副本，为同一底片保留多种显影。原片、画幅和除尘点共用。"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
                    ForEach(versions) { versionRow($0) }
                }
            }
        }
    }

    private func versionRow(_ version: FilmAsset) -> some View {
        let isActive = version.id == store.selectedAssetID
        let title = store.versionTitle(version)
        return HStack(spacing: 6) {
            Button {
                // jnl-feature: version.select
                store.selectAssetWithoutWaiting(version.id)
            } label: {
                HStack(spacing: 8) {
                    ThumbnailImageView(asset: version, sourceMissing: store.isSourceMissing(version))
                        .frame(width: 44, height: 30)
                        .clipShape(.rect(cornerRadius: 4))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.label)
                        Text(developmentTitle(version))
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!store.filteredAssets.contains { $0.id == version.id })
            .accessibilityAddTraits(isActive ? .isSelected : [])

            if !isActive {
                Button {
                    // jnl-feature: version.compare
                    store.beginComparison(.wipe, with: .photo(version.id))
                } label: {
                    Image(systemName: "square.split.2x1").frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(store.isComparing && store.comparisonReference == .photo(version.id)
                    ? AppTheme.accent : AppTheme.secondaryLabel)
                .disabled(!store.canCompare)
                .help("与当前版本拉帘对比")
                .accessibilityLabel("对比\(title)")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(isActive ? AppTheme.accent.opacity(0.10) : .clear, in: .rect(cornerRadius: 7))
    }

    // jnl-feature: snapshot.list
    private var snapshotSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.catalogueTitle("snapshot.title", fallback: "显影快照"))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button {
                    // jnl-feature: snapshot.save
                    store.perform(.saveSnapshot)
                } label: {
                    Label("存储快照", systemImage: "plus")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.saveSnapshot))
                .help("记录当前显影，随时恢复或对比（⌘S）")
            }
            if store.selectedSnapshots.isEmpty {
                Text(L10n.catalogueTitle("snapshot.empty", fallback: "为这张照片保留多个显影阶段，退出后仍可恢复。"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: 2) {
                    ForEach(store.selectedSnapshots) { snapshotRow($0) }
                }
            }
        }
    }

    private func snapshotRow(_ snapshot: DevelopmentSnapshot) -> some View {
        let isActive = store.activeSnapshotID == snapshot.id
        return HStack(spacing: 6) {
            Button {
                // jnl-feature: snapshot.apply
                store.perform(.applySnapshot(snapshot.id))
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                        .foregroundStyle(isActive ? AppTheme.accent : AppTheme.tertiaryLabel)
                        .frame(width: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(snapshot.name)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(AppTheme.label)
                            .lineLimit(1)
                        Text((snapshot.updatedAt ?? snapshot.createdAt).formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(store.isPhotoHeld())
            .help(isActive ? "当前显影与此快照一致" : "恢复到此快照")

            Button {
                // jnl-feature: snapshot.compare
                store.perform(.compareSnapshot(snapshot.id))
            } label: {
                Image(systemName: "square.split.2x1").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(store.isComparing && store.comparisonReference == .snapshot(snapshot.id)
                ? AppTheme.accent : AppTheme.secondaryLabel)
            .help("与当前显影拉帘对比")
            .accessibilityLabel("对比“\(snapshot.name)”")

            Menu {
                snapshotCommands(snapshot)
            } label: {
                Image(systemName: "ellipsis").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("快照“\(snapshot.name)”的更多操作")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(isActive ? AppTheme.accent.opacity(0.10) : .clear, in: .rect(cornerRadius: 7))
        .contextMenu { snapshotCommands(snapshot) }
    }

    // jnl-feature: snapshot.update
    // jnl-feature: snapshot.rename
    // jnl-feature: snapshot.delete
    @ViewBuilder
    private func snapshotCommands(_ snapshot: DevelopmentSnapshot) -> some View {
        ForEach([StudioCommand.updateSnapshot(snapshot.id), .renameSnapshot(snapshot.id)], id: \.self) { command in
            Button(store.title(for: command)) { store.perform(command) }
                .disabled(!store.canPerform(command))
        }
        Divider()
        Button(store.title(for: .deleteSnapshot(snapshot.id)), role: .destructive) {
            store.perform(.deleteSnapshot(snapshot.id))
        }
    }

    // jnl-feature: inspector.frame.analysis
    // jnl-feature: inspector.frame.confidence
    @ViewBuilder
    private var filmAnalysisSection: some View {
        if store.selectedAsset?.isSlide == true {
            VStack(alignment: .leading, spacing: 9) {
                Text("片基与画幅")
                    .font(.system(size: 13, weight: .semibold))
                Text(L10n.catalogueTitle("windows.slide.frame", fallback: "反转片显示整张扫描，不识别片基与画幅；边缘请用裁剪去掉。"))
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            negativeAnalysisSection
        }
    }

    private var negativeAnalysisSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("片基与画幅")
                    .font(.system(size: 13, weight: .semibold))
                    GuideButton("frame")
                Spacer()
                if let analysis = store.shownFilmAnalysis {
                    Label(
                        analysis.isManuallyAdjusted ? L10n.text("手动画幅") : store.analysisHealth(analysis),
                        systemImage: analysis.isManuallyAdjusted ? "hand.draw.fill" : analysisHealthSymbol(analysis)
                    )
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(analysis.isManuallyAdjusted ? AppTheme.accent : analysisHealthColor(analysis))
                }
            }

            if let analysis = store.shownFilmAnalysis {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(
                            Color(
                                red: analysis.filmBase.red,
                                green: analysis.filmBase.green,
                                blue: analysis.filmBase.blue
                            )
                        )
                        .frame(width: 28, height: 22)
                        .overlay {
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.20), lineWidth: 0.7)
                        }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动片基色")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(AppTheme.label)
                        Text("采样 \(analysis.filmBaseSampleCount) 点")
                            .font(.system(size: 10.5))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                    }
                    Spacer()
                    let insets = store.shownApertureInsets ?? FilmApertureInsets(aperture: analysis.effectiveAperture)
                    Text("\(Int(((1 - insets.left - insets.right) * 100).rounded())) × \(Int(((1 - insets.top - insets.bottom) * 100).rounded()))%")
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(AppTheme.secondaryLabel)
                }

                HStack {
                    Text("兼容信号端点")
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Text(
                        String(
                            format: L10n.text("低 %.3f · 高 %.3f"),
                            analysis.low.average,
                            analysis.high.average
                        )
                    )
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                }
                .font(.system(size: 11))

                if store.isEditingFilmAperture {
                    manualApertureControls(analysis)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack(spacing: 7) {
                        Button {
                            // jnl-feature: inspector.frame.fit
                            store.perform(.fitFrame)
                        } label: {
                            Label(store.title(for: .fitFrame), systemImage: "viewfinder.rectangular")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .textControlSize(.small)
                        .disabled(!store.canPerform(.fitFrame))
                        .help(L10n.catalogueTitle("help.fitFrame", fallback: "框到画格：按画格边缘扶正并裁好") + "（⇧⌘F）")

                        // jnl-feature: inspector.frame.manual
                        Button(analysis.isManuallyAdjusted ? "继续微调" : "手动微调") {
                            store.beginManualApertureEditing()
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .disabled(!store.canPerform(.editAperture))
                    }

                    HStack(spacing: 7) {
                        Button {
                            // jnl-feature: inspector.frame.bounds
                            store.showFilmAnalysisOverlay.toggle()
                        } label: {
                            Image(systemName: store.showFilmAnalysisOverlay ? "eye.slash" : "rectangle.dashed")
                                .frame(width: 24, height: 16)
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .disabled(!store.canPerform(.overlay))
                        .help(store.showFilmAnalysisOverlay ? "隐藏边界" : "检查边界")
                        .accessibilityLabel(store.showFilmAnalysisOverlay ? "隐藏边界" : "检查边界")

                        // jnl-feature: inspector.frame.auto
                        Button("恢复自动") {
                            store.restoreAutomaticAperture()
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .disabled(!store.canPerform(.automaticAperture))

                        // jnl-feature: inspector.frame.reanalyze
                        Button("重新分析") {
                            store.reanalyzeSelectedFilm()
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                    }
                }
            } else {
                Text(store.selectedAsset?.isConverted == true ? "正在生成画幅与片基分析…" : "去色罩后会自动识别主体边界、片基色与信号端点。")
                    .font(.system(size: 11))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func manualApertureControls(_ analysis: FilmAnalysis) -> some View {
        let insets = store.shownApertureInsets ?? FilmApertureInsets(aperture: analysis.effectiveAperture)
        VStack(alignment: .leading, spacing: 5) {
            Text("可直接拖动大图上的四条边；滑杆用于精确调整。")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            // jnl-feature: inspector.frame.left
            ApertureInsetSlider(spec: store.control(.insetLeft, insets: insets), value: insets.left, store: store)
            // jnl-feature: inspector.frame.top
            ApertureInsetSlider(spec: store.control(.insetTop, insets: insets), value: insets.top, store: store)
            // jnl-feature: inspector.frame.right
            ApertureInsetSlider(spec: store.control(.insetRight, insets: insets), value: insets.right, store: store)
            // jnl-feature: inspector.frame.bottom
            ApertureInsetSlider(spec: store.control(.insetBottom, insets: insets), value: insets.bottom, store: store)

            HStack(spacing: 7) {
                Button("完成") {
                    store.finishManualApertureEditing()
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)

                Button("恢复自动") {
                    store.restoreAutomaticAperture()
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.automaticAperture))
            }
        }
        .padding(8)
        .background(AppTheme.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // jnl-feature: inspector.history
    private var historySection: some View {
        DisclosureGroup(L10n.catalogueTitle("windows.inspector.history", fallback: "历史记录")) {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(store.editHistory.reversed()) { step in
                        Button { store.jumpToStep(step.id) } label: {
                            HStack {
                                Image(systemName: "checkmark").opacity(step.position == store.editPosition ? 1 : 0)
                                    .accessibilityHidden(true)
                                Text(verbatim: step.name).lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text(step.date, format: .dateTime.hour().minute().second()).monospacedDigit()
                            }
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .opacity(step.position > store.editPosition ? 0.5 : 1)
                        .accessibilityAddTraits(step.position == store.editPosition ? .isSelected : [])
                        .accessibilityValue(Text(step.position > store.editPosition
                            ? L10n.catalogueTitle("history.future", fallback: "可重做") : ""))
                        .help(Text(verbatim: step.name))
                    }
                }
            }
            .frame(maxHeight: 200)
            .font(.caption)
        }
        .disabled(store.editHistory.isEmpty || store.isBatchRunning)
        .help(store.isBatchRunning ? L10n.catalogueTitle("windows.studio.waitForBatch", fallback: "批量去色罩完成后再试") : "")
    }

    private var adjustmentSection: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                SectionEye(section: .tone, heading: Text("基础调整"))
                Spacer()
                Button("自动") { store.perform(.convert) }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(!store.canPerform(.convert))
                Button {
                    store.resetSelected()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.reset))
            }

            if !store.foldedSections.contains(.tone), let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.exposure
                    store.control(.exposure), value: adjustments.exposure, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.contrast
                    store.control(.contrast), value: adjustments.contrast, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.highlights
                    store.control(.highlights), value: adjustments.highlights, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.shadows
                    store.control(.shadows), value: adjustments.shadows, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.whites
                    store.control(.whites), value: adjustments.whites, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.blacks
                    store.control(.blacks), value: adjustments.blacks, store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.saturation
                    store.control(.saturation), value: adjustments.saturation, store: store
                )

                // jnl-feature: inspector.highlight-roll-off
                AdjustmentSlider(store.control(.highlightRollOff), value: adjustments.highlightRollOff ?? 0, store: store)
                // jnl-feature: inspector.shadow-roll-off
                AdjustmentSlider(store.control(.shadowRollOff), value: adjustments.shadowRollOff ?? 0, store: store)
            }
            HStack {
                SectionEye(section: .whiteBalance, heading: Text("白平衡"), size: 12.5)
                GuideButton("grey")
                Spacer()
                Button(store.title(for: .testStrip)) { store.perform(.testStrip) }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(!store.canPerform(.testStrip))
                    .help(store.refusal(of: .testStrip).flatMap { store.canPerform(.testStrip) ? nil : $0.text }
                        ?? L10n.catalogueTitle("windows.testStrip.hint",
                                               fallback: "点选更好的一格，它会移到中间。方向键移动，⏎ 选用，Esc 放弃。"))
            }
            .padding(.top, 10)
            .guidePanel(.whiteBalance, revealed)

            if !store.foldedSections.contains(.whiteBalance), let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.temperature
                    store.control(.temperature), value: store.control(.temperature).shown(adjustments.temperature),
                    tint: LinearGradient(colors: [.blue, .white, .orange], startPoint: .leading, endPoint: .trailing), store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.develop.tint
                    store.control(.tint), value: store.control(.tint).shown(adjustments.tint),
                    tint: LinearGradient(colors: [.green, .white, .pink], startPoint: .leading, endPoint: .trailing), store: store
                )
                automaticBalance(adjustments.neutralWhiteBalance)
            }
        }
    }

    // jnl-feature: inspector.develop.auto-balance
    @ViewBuilder
    private func automaticBalance(_ balance: NeutralWhiteBalance?) -> some View {
        if let balance, balance.isAutomatic == true {
            HStack {
                Label(L10n.catalogueTitle("windows.inspector.develop.balanced", fallback: "已自动校正整卷偏色"), systemImage: "wand.and.stars")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                // jnl-feature: inspector.develop.remove-balance
                Button {
                    store.clearNeutralWhiteBalance()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .help(L10n.catalogueTitle("windows.inspector.develop.remove-balance", fallback: "移除自动白平衡"))
                .accessibilityLabel(L10n.catalogueTitle("windows.inspector.develop.remove-balance", fallback: "移除自动白平衡"))
            }
            // jnl-feature: inspector.develop.balance-strength
            AdjustmentSlider(store.control(.neutralStrength), value: balance.strength, store: store)
        } else if balance == nil {
            Button {
                store.perform(.autoBalance)
            } label: {
                Label(store.title(for: .autoBalance), systemImage: "wand.and.stars")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .disabled(!store.canPerform(.autoBalance))
            .help(store.canPerform(.autoBalance)
                ? L10n.catalogueTitle("windows.inspector.develop.auto-balance.hint", fallback: "比较同卷的画面，去掉它们共有的偏色")
                : store.refusal(of: .autoBalance)?.text ?? "")
        }
    }

    // jnl-feature: inspector.color.shadows
    // jnl-feature: inspector.color.midtones
    // jnl-feature: inspector.color.highlights
    // jnl-feature: inspector.color.reset
    private var colorLabSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionEye(section: .grading, heading: Text("色彩实验室"))
                Spacer()
                Button {
                    store.resetColorGrading()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canResetColorGrading)
                .help("重置三向调色")
                .accessibilityLabel("重置三向调色")
            }

            if !store.foldedSections.contains(.grading), let adjustments = store.selectedAsset?.adjustments {
                let grading = adjustments.resolvedColorGrading
                HStack(spacing: 8) {
                    ForEach(StudioOptions.tonalRanges) { range in
                        TonalColorWheel(
                            range: range,
                            title: range.title,
                            adjustment: grading[range],
                            isSelected: store.activeColorGradeRange == range,
                            select: { store.activeColorGradeRange = range },
                            set: { value in
                                store.activeColorGradeRange = range
                                store.setColorGrade(value, range: range)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity)

                Picker(
                    "精调范围",
                    selection: Binding(
                        get: { store.activeColorGradeRange },
                        set: { store.activeColorGradeRange = $0 }
                    )
                ) {
                    ForEach(StudioOptions.tonalRanges) { range in
                        Text(range.shortTitle).tag(range)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .textControlSize(.small)
                // jnl-feature: inspector.color.range
                .accessibilityLabel(store.control(.gradeRange).title)

                AdjustmentSlider(
                    // jnl-feature: inspector.color.hue
                    store.control(.gradeHue), value: grading[store.activeColorGradeRange].hueDegrees,
                    tint: LinearGradient(
                        colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                        startPoint: .leading,
                        endPoint: .trailing
                    ), store: store
                )
                AdjustmentSlider(
                    // jnl-feature: inspector.color.amount
                    store.control(.gradeAmount), value: grading[store.activeColorGradeRange].amount, store: store
                )
            }

            Divider().overlay(AppTheme.divider)

            let look = store.activeColorLook
            let unavailable = store.selectedColorLookUnavailable
            HStack {
                // jnl-feature: inspector.color.lut
                SectionEye(section: .lut, heading: Text(store.control(.lut).title), size: 12)
                    .guidePanel(.lut, revealed)
                Spacer()
                Text(look.map { "\($0.cube.size)³" } ?? (unavailable ? "不可用" : "关闭"))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
            }
            if !store.foldedSections.contains(.lut) { lookControls }
        }
    }

    private var lookControls: some View {
        let look = store.activeColorLook
        let unavailable = store.selectedColorLookUnavailable
        let lookName = look?.name ?? (unavailable ? L10n.text("LUT 不可用") : L10n.text("无 LUT"))
        return VStack(alignment: .leading, spacing: 8) {
            Menu {
                Button {
                    store.perform(.applyLook(nil))
                } label: {
                    Label(
                        "无 LUT",
                        systemImage: store.selectedAsset?.adjustments.colorLookID == nil ? "checkmark.circle.fill" : "circle"
                    )
                }
                Divider()
                if store.customColorLooks.isEmpty {
                    Text("尚未导入 Cube LUT")
                } else {
                    ForEach(store.customColorLooks) { look in
                        Button {
                            store.perform(.applyLook(look.id))
                        } label: {
                            Label(
                                look.name,
                                systemImage: store.activeColorLook?.id == look.id
                                    ? "checkmark.circle.fill"
                                    : "circle"
                            )
                        }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "cube.transparent")
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(lookName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(AppTheme.label)
                            .lineLimit(1)
                        Text(look?.sourceFilename ?? (unavailable ? L10n.text("此图库中找不到所需的 LUT") : L10n.text("导入标准 .cube 文件")))
                            .font(.system(size: 10))
                            .foregroundStyle(AppTheme.tertiaryLabel)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                .padding(.horizontal, 9)
                .frame(maxWidth: .infinity, minHeight: 38)
                .jnlGlass(cornerRadius: 9, interactive: true)
            }
            .menuStyle(.borderlessButton)
            // jnl-feature: inspector.color.import
            .disabled(!store.control(.lut).isEnabled(in: store))
            .accessibilityLabel("3D LUT：\(lookName)")

            if unavailable {
                // jnl-feature: inspector.color.unlink
                Button("移除当前照片的失效引用") { store.removeUnavailableColorLook() }
                    .textControlSize(.small)
                    .disabled(store.selectedSection == .trash)
            }

            HStack(spacing: 7) {
                Button {
                    store.importColorLookWithPanel()
                } label: {
                    Label("导入 .cube", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity)
                }
                .help("导入 2 到 65 网格的 3D Cube LUT")

                Button(role: .destructive) {
                    // jnl-feature: inspector.color.delete
                    store.deleteActiveColorLookWithConfirmation()
                } label: {
                    Image(systemName: "trash")
                        .frame(width: 22)
                }
                .disabled(store.activeColorLook == nil)
                .help("删除当前 LUT")
                .accessibilityLabel("删除当前 LUT")
            }
            .buttonStyle(.glass)
            .textControlSize(.small)

            Text("调色与 LUT 只作用于主体画幅；保留齿孔时不会改变边框与齿孔颜色。")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: inspector.local.sample
    // jnl-feature: inspector.local.gains
    // jnl-feature: inspector.local.clear
    private var localCorrectionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionEye(section: .local, heading: Text("局部校正"))
                GuideButton("burning")
                Spacer()
                if store.spatialEditingMode == .neutralWhiteBalance || store.spatialEditingMode == .radialMask {
                    Button("完成") { store.finishSpatialEditing() }
                        .buttonStyle(.glassProminent)
                        .textControlSize(.small)
                }
            }
            if !store.foldedSections.contains(.local) { localControls }
        }
    }

    private func maskAction(_ command: StudioCommand, _ symbol: String) -> some View {
        Button { store.perform(command) } label: {
            Label(store.title(for: command), systemImage: symbol)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .disabled(!store.canPerform(command))
        .help(store.canPerform(command) ? store.title(for: command) : store.refusal(of: command)?.text ?? "")
    }

    private var localControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Button {
                    store.beginNeutralWhiteBalanceSampling()
                } label: {
                    Label("取样白平衡", systemImage: "eyedropper")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canSampleConvertedFrame)
                .help("在大图主体画幅中点选有细节的中性灰或白色区域")

                // jnl-feature: inspector.local.grey-pair
                Button { store.perform(.greyPair) } label: {
                    Label(store.title(for: .greyPair), systemImage: "circle.lefthalf.filled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(store.greyPair == nil ? nil : Color.accentColor)
                .textControlSize(.small)
                .disabled(!store.canPerform(.greyPair))
                .help(store.refusal(of: .greyPair)?.text ?? L10n.catalogueTitle("grey.help", fallback: "各点一处暗的和亮的灰色，分别去掉暗部和亮部的偏色"))
            }
            Button {
                store.addRadialLocalAdjustment()
            } label: {
                Label("径向", systemImage: "circle.dotted")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glassProminent)
            .textControlSize(.small)
            .disabled(!store.canPerform(.addMask))
            .help("添加一个可羽化的椭圆局部蒙版")

            HStack(spacing: 7) {
                // jnl-feature: inspector.local.edges
                maskAction(.burnEdges, "square.dashed.inset.filled")
                // jnl-feature: inspector.local.print-map
                maskAction(.printMap, "map")
            }

            let sampled = store.selectedAsset?.adjustments.neutralWhiteBalance.flatMap { $0.isAutomatic == true ? nil : $0 }
            if let correction = sampled {
                VStack(alignment: .leading, spacing: 6) {
                    if store.neutralWhiteBalanceNeedsFlatFieldResampling {
                        Label(
                            store.flatFieldRowFixNeedsResampling
                                ? "平场方向已更正，这个白平衡取样需要重新取样，当前暂停使用"
                                : "这个白平衡取样属于其他平场状态，当前暂停使用；请重新取样",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Label("中性点已取样", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(AppTheme.success)
                        Spacer()
                        Button {
                            store.clearNeutralWhiteBalance()
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                        .help("移除区域白平衡")
                        .accessibilityLabel("移除区域白平衡")
                    }
                    .font(.system(size: 11, weight: .medium))

                    AdjustmentSlider(
                        // jnl-feature: inspector.local.wb
                        store.control(.neutralStrength), value: correction.strength, store: store
                    )

                    Text(
                        String(
                            format: L10n.text("位置 X %.1f%% · Y %.1f%% · 增益 %.2f / %.2f / %.2f"),
                            correction.point.x * 100,
                            correction.point.y * 100,
                            correction.gains.red,
                            correction.gains.green,
                            correction.gains.blue
                        )
                    )
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .lineLimit(2)
                }
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            } else if store.spatialEditingMode == .neutralWhiteBalance {
                HStack(spacing: 7) {
                    Image(systemName: "scope")
                    Text("请在中央大图内点选中性区域")
                    Spacer()
                    // jnl-feature: inspector.local.center
                    Button("用画幅中心") {
                        store.sampleNeutralWhiteBalanceAtApertureCenter()
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.mini)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.secondaryLabel)
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            }

            let entries = store.selectedAsset?.adjustments.resolvedLocalAdjustments ?? []
            if entries.isEmpty,
               // jnl-feature: inspector.local.add
               sampled == nil,
               store.spatialEditingMode == .none {
                VStack(alignment: .leading, spacing: 8) {
                    Label("区域白平衡", systemImage: "eyedropper")
                        .font(.system(size: 12, weight: .semibold))
                    Text("在主体画幅内点选一块有细节的中性灰或白色区域，JNL 会计算 RGB 增益并可调整强度。")
                    Label(L10n.catalogueTitle("windows.mask.title", fallback: "局部蒙版"), systemImage: "circle.dotted")
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.top, 4)
                    Text(L10n.catalogueTitle("windows.mask.hint", fallback: "叠加或减去不同区域，单独调整曝光和颜色。"))
                    if store.selectedAsset?.isDeveloped != true {
                        Label("请先去色罩，再进行局部校正。", systemImage: "info.circle")
                            .foregroundStyle(.orange)
                            .padding(.top, 4)
                    }
                }
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 11)
            }
            if !entries.isEmpty {
                VStack(spacing: 5) {
                    ForEach(entries) { entry in
                        Button {
                            store.selectLocalAdjustment(entry.id)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: entry.isEnabled ? "circle.dotted" : "circle.slash")
                                    .foregroundStyle(
                                        store.selectedLocalAdjustmentID == entry.id
                                            ? AppTheme.accent
                                            : AppTheme.tertiaryLabel
                                    )
                                Text(entry.name)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(
                                    // jnl-feature: inspector.local.select
                                    format: entry.tone.resolvedExposureModel == .linearV1 ? "%+.2f EV" : L10n.text("旧版 %+.2f"),
                                    entry.tone.exposure
                                ))
                                    .fontDesign(.monospaced)
                                    .foregroundStyle(AppTheme.tertiaryLabel)
                            }
                            .font(.system(size: 11, weight: .medium))
                            .padding(.horizontal, 8)
                            .frame(height: 28)
                            .background(
                                store.selectedLocalAdjustmentID == entry.id
                                    ? AppTheme.accent.opacity(0.14)
                                    : AppTheme.subtleFill,
                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(store.isAwaitingRelinkPreview)
                        .accessibilityLabel("编辑\(entry.name)")
                    }
                }
            }

            if let entry = store.selectedLocalAdjustment {
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        // jnl-feature: inspector.local.enable
                        // jnl-feature: inspector.local.delete
                        Toggle(store.control(.maskEnabled).title, isOn: Binding(
                            get: { entry.isEnabled },
                            set: store.setLocalAdjustmentEnabled
                        ))
                        .toggleStyle(.switch)
                        .textControlSize(.small)
                        Spacer()
                        Button(role: .destructive) {
                            store.removeSelectedLocalAdjustment()
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .buttonStyle(.glass)
                        .textControlSize(.small)
                    }
                    .font(.system(size: 11, weight: .medium))

                    MaskControls(entry: entry)
                    if let part = store.selectedPart, part.kind == .radial {
                        AdjustmentSlider(
                            // jnl-feature: inspector.local.x
                            store.control(.centerX), value: part.shape.center.x, store: store
                        )
                        AdjustmentSlider(
                            // jnl-feature: inspector.local.y
                            store.control(.centerY), value: part.shape.center.y, store: store
                        )
                        AdjustmentSlider(
                            // jnl-feature: inspector.local.rx
                            store.control(.radiusX), value: part.shape.radiusX, store: store
                        )
                        AdjustmentSlider(
                            // jnl-feature: inspector.local.ry
                            store.control(.radiusY), value: part.shape.radiusY, store: store
                        )
                        AdjustmentSlider(
                            // jnl-feature: inspector.local.feather
                            store.control(.maskFeather), value: part.shape.feather, store: store
                        )
                    }

                    HStack {
                        Text("蒙版内调整")
                            .font(.system(size: 12, weight: .semibold))
                        Spacer()
                        // jnl-feature: inspector.local.reset
                        Button("重置", action: store.resetLocalTone)
                            .textControlSize(.small)
                            .disabled(!store.canResetLocalTone)
                            .help("恢复默认影调并使用线性曝光，保留蒙版形状和位置")
                    }
                    AdjustmentSlider(
                        // jnl-feature: inspector.local.exposure
                        store.control(.localExposure), value: entry.tone.exposure, store: store
                    )
                    AdjustmentSlider(
                        // jnl-feature: inspector.local.contrast
                        store.control(.localContrast), value: entry.tone.contrast, store: store
                    )
                    AdjustmentSlider(
                        // jnl-feature: inspector.local.saturation
                        store.control(.localSaturation), value: entry.tone.saturation, store: store
                    )
                    AdjustmentSlider(
                        // jnl-feature: inspector.local.temperature
                        store.control(.localTemperature), value: entry.tone.temperature,
                        tint: LinearGradient(colors: [.blue, .white, .orange], startPoint: .leading, endPoint: .trailing), store: store
                    )
                    AdjustmentSlider(
                        // jnl-feature: inspector.local.tint
                        store.control(.localTint), value: entry.tone.tint,
                        tint: LinearGradient(colors: [.green, .white, .pink], startPoint: .leading, endPoint: .trailing), store: store
                    )
                }
                .padding(8)
                .jnlPanel(cornerRadius: 9)
            }

        }
    }

    // MARK: - Crop

    // jnl-feature: inspector.frame.crop
    // jnl-feature: inspector.frame.orientation
    // jnl-feature: inspector.frame.clear
    private var cropSection: some View {
        let crop = store.selectedAsset?.adjustments.crop
        let isEditing = store.spatialEditingMode == .crop
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("裁剪")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(store.cropSummary)
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(store.selectedCropIsEffective ? AppTheme.accent : AppTheme.tertiaryLabel)
            }

            // jnl-feature: inspector.frame.formats
            ForEach([true, false], id: \.self) { film in
                HStack {
                    Text(film ? L10n.catalogueTitle("windows.crop.film", fallback: "底片画幅")
                              : L10n.catalogueTitle("windows.crop.paper", fallback: "相纸与屏幕"))
                    Spacer()
                    if film, let near = store.nearCropFormat {
                        Text(near.shortTitle + " · " + L10n.catalogueTitle("windows.crop.near", fallback: "接近当前画幅"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
                    ForEach(film ? store.filmRatios : StudioOptions.paperRatios) { preset in
                        let isSelected = crop?.preset == preset
                        Button {
                            // jnl-feature: inspector.frame.ratio
                            store.perform(.cropRatio(preset))
                        } label: {
                            Text(preset.shortTitle)
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 22)
                        }
                        .buttonStyle(.glass)
                        .tint(isSelected ? AppTheme.accent : nil)
                        .textControlSize(.small)
                        .disabled(!store.control(.ratio).isEnabled(in: store))
                        .help(preset.menuTitle(near: store.nearCropFormat))
                        .accessibilityLabel(store.title(for: .cropRatio(preset)))
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            HStack(spacing: 7) {
                Button {
                    store.toggleCropEditing()
                } label: {
                    Label(isEditing ? "完成裁剪" : "编辑裁剪", systemImage: isEditing ? "checkmark" : "crop")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)
                .disabled(!store.canPerform(.crop))
                .help("在预览上拖动裁剪框（R）")

                Button {
                    store.toggleCropOrientation()
                } label: {
                    Image(systemName: crop?.orientation == .portrait ? "rectangle.portrait" : "rectangle")
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canToggleCropOrientation)
                .help("切换横向 / 竖向（X）")
                .accessibilityLabel("切换裁剪方向")

                Button {
                    store.resetCrop()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.resetCrop))
                .help("清除裁剪")
                .accessibilityLabel("清除裁剪")
            }

            Text(store.cropNote)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Dust removal

    // jnl-feature: heal.brush
    // jnl-feature: heal.detect
    // jnl-feature: heal.infrared
    private var dustSection: some View {
        let spots = store.selectedAsset?.adjustments.resolvedHealSpots ?? []
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                SectionEye(section: .dust, heading: Text("除尘"))
                GuideButton("dust")
                Spacer()
                if !spots.isEmpty {
                    Label("\(spots.count) 处", systemImage: "bandage")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                }
            }
            if !store.foldedSections.contains(.dust) { dustControls }
        }
    }

    private var dustControls: some View {
        @Bindable var store = store
        let spots = store.selectedAsset?.adjustments.resolvedHealSpots ?? []
        let isEditing = store.spatialEditingMode == .healSpots
        let hasInfrared = store.metadata.mayHaveInfraredChannel
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Button {
                    store.toggleHealSpotEditing()
                } label: {
                    Label(isEditing ? "完成除尘" : "除尘画笔", systemImage: isEditing ? "checkmark" : "bandage")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .textControlSize(.small)
                .disabled(!store.canPerform(.heal))
                .help("点按灰尘或拖动涂抹划痕（Q）")

                Button {
                    store.detectDust()
                } label: {
                    HStack(spacing: 5) {
                        if store.isDetectingDust {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: hasInfrared ? "rays" : "sparkle.magnifyingglass")
                        }
                        Text(hasInfrared ? "红外除尘" : "自动检测")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .disabled(!store.canPerform(.detectDust))
                .help(hasInfrared
                    ? "用扫描文件的红外通道定位灰尘与划痕（类似 ICE），逐个修复为可编辑的除尘点"
                    : "在负片上检测明显的灰尘斑点；没有红外通道时较保守，请检查结果")
            }

            AdjustmentSlider(
                // jnl-feature: heal.size
                store.control(.brushRadius), value: log(store.healBrushRadius), shortSide: store.shortSide, store: store
            )
            .help("新除尘点的大小；除尘时按 [ 或 ] 调整")

            // jnl-feature: heal.mode
            HealModePicker(title: store.control(.brushMode).title, selection: $store.healSpotMode, showsTitle: true)
                .help("修复会匹配周围的明暗与颜色；仿制原样复制取样区域")

            AdjustmentSlider(
                // jnl-feature: heal.sensitivity
                store.control(.dustSensitivity), value: store.dustDetectionSensitivity, store: store
            )

            AdjustmentSlider(
                // jnl-feature: heal.chroma-noise
                store.control(.chromaNoiseReduction),
                value: store.selectedAsset?.adjustments.chromaNoiseReduction ?? 0,
                store: store
            )

            // jnl-feature: heal.contrast
            if isEditing {
                Toggle(L10n.catalogueTitle("windows.heal.contrast", fallback: "突出灰尘与划痕"), isOn: $store.showsDustView)
                    .toggleStyle(.switch)
                    .textControlSize(.small)
            }

            if store.healProposalCount > 0 {
                VStack(alignment: .leading, spacing: 7) {
                    Label("\(store.healProposalCount) 处候选尚未修复", systemImage: "sparkle.magnifyingglass")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.orange)
                    // jnl-feature: heal.strokes
                    if spots.contains(where: { $0.needsReview && $0.points.count > 1 }) {
                        Text(L10n.catalogueTitle("windows.heal.strokes", fallback: "橙色虚线标出疑似毛发和划痕，确认后才会修复。"))
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("可见光检测分不清灰尘与细小高光。大图中橙色虚线圈是待审候选，点选可单独应用或删除。白色虚线圈标记已停用的修复点。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 7) {
                        // jnl-feature: heal.accept
                        Button("应用候选") { store.acceptHealProposals() }
                            .buttonStyle(.glassProminent)
                            .textControlSize(.small)
                        // jnl-feature: heal.discard
                        Button("丢弃候选") { store.discardHealProposals() }
                            .buttonStyle(.glass)
                            .textControlSize(.small)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jnlPanel(cornerRadius: 9)
            }

            if let spot = store.selectedHealSpot {
                selectedHealSpotPanel(spot)
            }

            if !spots.isEmpty {
                HStack(spacing: 7) {
                    // jnl-feature: heal.automatic
                    Button("清除自动检测") {
                        store.removeHealSpots(detectedOnly: true)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                    .disabled(store.detectedSpotCount == 0)
                    // jnl-feature: heal.all
                    Button("清除全部", role: .destructive) {
                        store.removeHealSpots(detectedOnly: false)
                    }
                    .buttonStyle(.glass)
                    .textControlSize(.small)
                }
            }

            Text("点按灰尘自动寻找附近相似区域取样，拖动可涂抹划痕或发丝；拖动虚线圈手动选源。修复在负片线性数据上完成，随旋转、拉直、梯形与裁剪一起变换，预览、缩略图与导出一致。除尘点只属于当前画格，不进入预设和常规粘贴。")
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // jnl-feature: heal.delete
    // jnl-feature: heal.source
    private func selectedHealSpotPanel(_ spot: HealSpot) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label(
                    spot.isStroke ? "笔刷 · \(spot.points.count) 点" : "除尘点",
                    systemImage: spot.origin == .infrared ? "rays" : (spot.isStroke ? "scribble" : "circle.dashed")
                )
                .font(.system(size: 11, weight: .semibold))
                Spacer()
                Text(spot.needsReview ? "候选" : !spot.isEnabled ? "已停用"
                     : spot.isSourceManual ? "手动取样" : spot.origin.isDetected ? "自动检测" : "自动取样")
                    .font(.system(size: 10))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                Button(role: .destructive) {
                    store.removeSelectedHealSpot()
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.glass)
                .textControlSize(.small)
                .help("删除所选除尘点（⌫）")
                .accessibilityLabel("删除所选除尘点")
            }

            // jnl-feature: heal.enable
            Toggle(store.control(.spotEnabled).title, isOn: Binding(
                get: { spot.isEnabled },
                set: { store.setSelectedHealSpotEnabled($0) }
            ))
            .toggleStyle(.switch)
            .textControlSize(.small)
            .font(.system(size: 11, weight: .medium))

            // jnl-feature: heal.method
            HealModePicker(title: store.control(.spotMode).title, selection: Binding(
                get: { spot.mode },
                set: { store.setSelectedHealSpotMode($0) }
            ))

            AdjustmentSlider(
                // jnl-feature: heal.radius
                store.control(.spotRadius), value: log(spot.radius), shortSide: store.shortSide, store: store
            )
            AdjustmentSlider(
                // jnl-feature: heal.feather
                store.control(.spotFeather), value: spot.feather, store: store
            )
            AdjustmentSlider(
                // jnl-feature: heal.opacity
                store.control(.spotOpacity), value: spot.opacity, store: store
            )
            Button {
                store.repickSelectedHealSource()
            } label: {
                Label("自动选源", systemImage: "wand.and.rays")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .textControlSize(.small)
            .help("重新自动寻找最相似的取样区域")
        }
        .padding(8)
        .jnlPanel(cornerRadius: 9)
    }

    private var monochromeSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            let settings = store.monochromeSettings
            HStack {
                // jnl-feature: inspector.color.mono
                SectionEye(section: .monochrome, heading: Text(store.control(.monochrome).title))
                GuideButton("grades")
                Spacer()
                Toggle(
                    store.control(.monochrome).title,
                    isOn: Binding(get: { settings.isEnabled }, set: store.setMonochrome)
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .textControlSize(.small)
            }

            if !store.foldedSections.contains(.monochrome), settings.isEnabled {
                // jnl-feature: inspector.color.filter
                choice(.filter, StudioOptions.monochromeFilters, settings.filter, detail: settings.filter.detail,
                       title: \.title, set: store.setMonochromeFilter)
                if settings.filter != .none {
                    // jnl-feature: inspector.color.filter-strength
                    AdjustmentSlider(store.control(.filterStrength), value: settings.filterStrength, store: store)
                }
                paperGrade(settings)
                // jnl-feature: inspector.color.toning
                choice(.toning, StudioOptions.monochromeTonings, settings.toning, detail: settings.toning.detail,
                       title: \.title, set: store.setMonochromeToning)
                if settings.toning != .none {
                    // jnl-feature: inspector.color.toning-strength
                    AdjustmentSlider(store.control(.toningStrength), value: settings.toningStrength, store: store)
                }
                AdjustmentSlider(
                    // jnl-feature: inspector.color.paper
                    store.control(.paperWarmth), value: settings.paperWarmth,
                    tint: LinearGradient(
                        colors: [Color(red: 0.72, green: 0.84, blue: 0.96), Color(red: 0.95, green: 0.82, blue: 0.6)],
                        startPoint: .leading, endPoint: .trailing
                    ), store: store
                )
                Text("滤镜按扫描里的颜色改变反差，适合把彩色负片或反转片转成黑白。黑白底片的扫描几乎不带颜色，滤镜对它作用很小。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func paperGrade(_ settings: MonochromeSettings) -> some View {
        let shadows = Double(PaperGrade.index(of: settings.shadowPaperGrade))
        if settings.isSplitGrade {
            // jnl-feature: inspector.color.highlight-grade
            AdjustmentSlider(store.control(.highlightGrade), value: Double(PaperGrade.index(of: settings.highlightPaperGrade)),
                             store: store)
            // jnl-feature: inspector.color.shadow-grade
            AdjustmentSlider(store.control(.shadowGrade), value: shadows, store: store)
        } else {
            // jnl-feature: inspector.color.grade
            AdjustmentSlider(store.control(.paperGrade), value: shadows, store: store)
        }
        // jnl-feature: inspector.color.split-grade
        Toggle(store.control(.splitGrade).title, isOn: Binding(get: { settings.isSplitGrade }, set: store.setSplitGrade))
            .toggleStyle(.checkbox)
            .font(.system(size: 12))
            .foregroundStyle(AppTheme.secondaryLabel)
        if let advice = store.paperAdvice {
            // jnl-feature: inspector.color.grade-advice
            Text(advice.text)
                .font(.system(size: 10.5))
                .foregroundStyle(AppTheme.secondaryLabel)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text(L10n.catalogueTitle("windows.mono.gradeHint",
            fallback: "2 号与原来的反差相同，号数越大反差越强。按 ILFORD MULTIGRADE IV RC 的 ISO R 值换算。"))
            .font(.system(size: 10.5))
            .foregroundStyle(AppTheme.tertiaryLabel)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func choice<Value: Hashable & Identifiable>(
        _ id: AdjustmentControlSpec.ID, _ options: [Value], _ value: Value, detail: String,
        title: KeyPath<Value, String>, set: @escaping @MainActor (Value) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            let spec = store.control(id)
            HStack(alignment: .firstTextBaseline) {
                Text(spec.title)
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer(minLength: 8)
                Text(detail)
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.system(size: 12))
            Picker(spec.title, selection: Binding(get: { value }, set: { set($0) })) {
                ForEach(options) { Text($0[keyPath: title]).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .textControlSize(.small)
        }
    }

    // jnl-feature: inspector.color.skin
    private var skinProtectionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("肤色保护")
                .font(.system(size: 13, weight: .semibold))
            if let adjustments = store.selectedAsset?.adjustments {
                AdjustmentSlider(
                    store.control(.skinProtection), value: adjustments.resolvedSkinProtection, store: store
                )
                Text("肤色保护只在本机按像素色域判断，不做人脸识别；它保护局部色彩、三向调色和 LUT，不削弱局部曝光与对比度。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(AppTheme.tertiaryLabel)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var sprocketSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            // jnl-feature: inspector.frame.sprockets
            let choice = store.selectedAsset?.adjustments.resolvedFilmEdgeChoice ?? .none
            Text(L10n.catalogueTitle("filmEdge.choice", fallback: "片边"))
                .font(.system(size: 13, weight: .semibold))
            Picker(L10n.catalogueTitle("filmEdge.choice", fallback: "片边"), selection: Binding(
                get: { choice }, set: { store.setFilmEdgeChoice($0) }
            )) {
                Text(L10n.catalogueTitle("filmEdge.choice.none", fallback: "无")).tag(FilmEdgeChoice.none)
                Text(L10n.catalogueTitle("filmEdge.choice.own", fallback: "原片")).tag(FilmEdgeChoice.own)
                Text(L10n.catalogueTitle("filmEdge.choice.roll", fallback: "本卷")).tag(FilmEdgeChoice.roll)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("inspector.frame.edge")
            .disabled(store.filmEdgeBlock != nil)

            Text(L10n.catalogueTitle("filmEdge.hint.\(choice.rawValue)", fallback: ""))
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.tertiaryLabel)
                .fixedSize(horizontal: false, vertical: true)

            if choice == .roll {
                filmEdgeSourceControls
            } else if let reason = store.filmEdgeBlock {
                Text(L10n.catalogueTitle("filmEdge.reason.\(reason.rawValue)", fallback: ""))
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                // jnl-feature: inspector.frame.border
                Text(store.control(.border).title)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.secondaryLabel)
                Spacer()
                ForEach(StudioOptions.borderTones) { tone in
                    Button {
                        store.setBorderTone(tone)
                    } label: {
                        Circle()
                            .fill(borderColor(tone))
                            .frame(width: 18, height: 18)
                            .overlay {
                                Circle().strokeBorder(
                                    store.selectedAsset?.adjustments.borderTone == tone ? AppTheme.accent : Color.primary.opacity(0.18),
                                    lineWidth: store.selectedAsset?.adjustments.borderTone == tone ? 2 : 0.5
                                )
                            }
                    }
                    .buttonStyle(.plain)
                    .help(tone.title)
                    .accessibilityLabel("齿孔边框：\(tone.title)")
                }
            }
        }
        .sheet(isPresented: $filmEdgePicker) {
            FilmEdgeSourcePicker(isPresented: $filmEdgePicker, format: filmEdgeFormat)
                .environment(store)
        }
    }

    // jnl-feature: frame.roll-edge
    private var filmEdgeSourceControls: some View {
        let measurement = store.filmEdgeMeasurement
        let roll = store.selectedAssetRoll
        let source = roll?.filmEdgeSource
        let blocked = store.filmEdgeBlock
        return VStack(alignment: .leading, spacing: 8) {
            // jnl-feature: frame.roll-edge-format
            Picker(L10n.catalogueTitle("frame.roll-edge-format", fallback: "片边格式"), selection: $filmEdgeFormat) {
                ForEach(FilmEdgeFormat.allCases, id: \.self) { format in
                    Text(L10n.catalogueTitle("filmEdge.format.\(format.rawValue)", fallback: "")).tag(format)
                }
            }
            .accessibilityIdentifier("film-edge-format")
            .disabled(blocked != nil || measurement.phase == .measuring)
            .onChange(of: roll?.id, initial: true) {
                filmEdgeFormat = source?.format ?? .perforated35
                filmEdgePicker = false
            }
            .onChange(of: source?.format) { filmEdgeFormat = source?.format ?? .perforated35 }
            if measurement.phase == .measuring {
                HStack(spacing: 8) {
                    ProgressView(value: measurement.progress == 0 ? nil : measurement.progress)
                        .progressViewStyle(.circular)
                        .accessibilityLabel(L10n.catalogueTitle("filmEdge.measuring", fallback: "正在读取片边…"))
                    Text(L10n.catalogueTitle("filmEdge.measuring", fallback: "正在读取片边…"))
                        .font(.system(size: 11))
                        .foregroundStyle(AppTheme.secondaryLabel)
                    Spacer()
                    Button(L10n.catalogueTitle("filmEdge.cancel", fallback: "取消")) { store.cancelFilmEdgeMeasurement() }
                }
            } else {
                if let source {
                    HStack(spacing: 8) {
                        if let asset = roll?.assets.first(where: { $0.id == source.assetID }) {
                            ThumbnailImageView(asset: asset, sourceMissing: store.isSourceMissing(asset), inset: 2)
                                .frame(width: 46, height: 38)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            VStack(alignment: .leading) {
                                Text(L10n.catalogueTitle("filmEdge.format.\(source.format.rawValue)", fallback: ""))
                                Text(asset.filename).lineLimit(1).truncationMode(.middle)
                            }
                            .font(.system(size: 11))
                        }
                        Spacer(minLength: 0)
                        Button(L10n.catalogueTitle("filmEdge.change", fallback: "更换…")) { filmEdgePicker = true }
                        Button(L10n.catalogueTitle("filmEdge.remove", fallback: "移除")) { store.removeFilmEdgeSource() }
                            .buttonStyle(.borderless)
                    }
                    .disabled(blocked != nil)
                } else {
                    Button(filmEdgeFormat == .unperforated120
                           ? L10n.catalogueTitle("filmEdge.pick120", fallback: "选择 120 画格…")
                           : L10n.catalogueTitle("filmEdge.pick", fallback: "选一张带齿孔的画格…")) { filmEdgePicker = true }
                        .disabled(blocked != nil)
                }
                if let note = filmEdgeNote(measurement, hasSource: source != nil) {
                    Text(note)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func filmEdgeNote(_ measurement: FilmEdgeMeasurementStatus, hasSource: Bool) -> String? {
        if let reason = store.filmEdgeBlock { return L10n.catalogueTitle("filmEdge.reason.\(reason.rawValue)", fallback: "") }
        if measurement.phase == .refused {
            return measurement.reason.map { L10n.catalogueTitle("filmEdge.reason.\($0)", fallback: $0) } ?? measurement.warning
        }
        return hasSource && !store.filmEdgeSourceAvailable
            ? L10n.catalogueTitle("filmEdge.sourceMissing", fallback: "这张画格已离线或已改变，照片仍用之前读取的片边。") : nil
    }

    private func geometryButton(
        _ symbol: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .frame(width: 24, height: 22)
        }
        .buttonStyle(.glass)
        .textControlSize(.small)
        .help(L10n.text(help))
        .accessibilityLabel(L10n.text(help))
    }

    private func metadataLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .foregroundStyle(AppTheme.tertiaryLabel)
                .frame(width: CGFloat(28).withText, alignment: .leading)
            Text(value)
                .foregroundStyle(AppTheme.secondaryLabel)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 11))
    }

    private func borderColor(_ tone: BorderTone) -> Color {
        switch tone {
        case .warmWhite: AppTheme.warmWhite
        case .charcoal: .black
        case .transparent: .gray.opacity(0.4)
        }
    }

    private func analysisHealthSymbol(_ analysis: FilmAnalysis) -> String {
        store.analysisIsReliable(analysis) ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
    }

    private func analysisHealthColor(_ analysis: FilmAnalysis) -> Color {
        store.analysisIsReliable(analysis) ? AppTheme.success : .orange
    }
}

// jnl-feature: inspector.info.words
// jnl-feature: inspector.info.keyword-chips
// jnl-feature: inspector.info.keyword-rename-delete
// jnl-feature: inspector.info.sidecar
private struct WordsSection: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        let ids = store.effectiveSelectionIDs, words = store.words(of: ids)
        VStack(alignment: .leading, spacing: 9) {
            Label(L10n.catalogueTitle("words.group", fallback: "标题、说明和关键词"), systemImage: "text.badge.plus")
                .font(.system(size: 13, weight: .semibold))
            Group {
                WordInput(key: "words.title", title: "标题", value: words.title, isMixed: words.mixesTitles) {
                    store.setWords(title: $0, for: ids)
                }
                WordInput(key: "words.caption", title: "说明", value: words.caption, isMixed: words.mixesCaptions, lines: 4) {
                    store.setWords(caption: $0, for: ids)
                }
                WordInput(key: "words.keywords", title: "关键词", value: words.keywords.joined(separator: ", "), isMixed: words.mixesKeywords) {
                    store.setSharedKeywords(from: $0, for: ids)
                }
            }
            // A new selection starts with fields of its own.
            .id(ids)
            keywordChips(words.keywords, of: ids)
            Text(L10n.catalogueTitle("words.hint", fallback: "多个关键词用逗号分开，可用 地点/京都 这样的层级。"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.catalogueTitle("words.readSidecar", fallback: "读取旁边的 XMP")) {
                store.readWordsFromSidecars(for: ids)
            }
            .buttonStyle(.glass)
            .textControlSize(.small)
        }
        .disabled(!store.canEditRecords)
        .padding(11)
        .jnlGlass(cornerRadius: 11)
    }

    /// The keywords of the photos, then others of the library to add.
    @ViewBuilder
    private func keywordChips(_ keywords: [String], of ids: some Sequence<UUID>) -> some View {
        let ids = Array(ids)
        let others = store.usedKeywords.filter { used in !keywords.contains { LibraryStore.isSameKeyword($0, used) } }.prefix(8)
        if !keywords.isEmpty || !others.isEmpty {
            ChipRows(spacing: 5) {
                ForEach(keywords, id: \.self) { keyword in
                    chip(keyword, symbol: "xmark", tip: L10n.catalogueTitle("words.removeOne", fallback: "移除这个关键词")) {
                        store.setWords(removeKeywords: [keyword], for: ids)
                    }
                }
                ForEach(others, id: \.self) { keyword in
                    chip(keyword, symbol: "plus", tip: L10n.catalogueTitle("words.addOne", fallback: "加入这个关键词")) {
                        store.setWords(addKeywords: [keyword], for: ids)
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func chip(_ keyword: String, symbol: String, tip: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(keyword).lineLimit(1)
                Image(systemName: symbol).imageScale(.small)
            }
            .font(.system(size: 11))
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .textControlSize(.small)
        .help(tip)
        .accessibilityLabel(keyword + "，" + tip)
        .contextMenu {
            Button(L10n.catalogueTitle("words.renameEverywhere", fallback: "在整个图库中重命名…")) { store.renameKeywordWithPrompt(keyword) }
            Button(L10n.catalogueTitle("words.deleteEverywhere", fallback: "从整个图库中删除"), role: .destructive) { store.deleteKeyword(keyword) }
        }
    }
}

/// Keeps what is typed until the field is left, also by choosing another photo.
private struct WordInput: View {
    let key: String
    let title: String
    let value: String
    let isMixed: Bool
    var lines = 1
    let save: (String) -> Void
    @State private var draft: String?
    @FocusState private var focused: Bool

    var body: some View {
        let label = L10n.catalogueTitle(key, fallback: title)
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: Binding(get: { draft ?? value }, set: { draft = $0 }),
                      prompt: Text(isMixed ? L10n.catalogueTitle("words.mixed", fallback: "所选照片不一致") : ""),
                      axis: lines > 1 ? .vertical : .horizontal)
                .textFieldStyle(.roundedBorder)
                .lineLimit(lines)
                .focused($focused)
                .onSubmit { commit(); focused = false }
                .onChange(of: focused) { _, active in if !active { commit() } }
                .onDisappear { commit() }
        }
    }

    private func commit() {
        guard let text = draft else { return }
        draft = nil
        if text != value { save(text) }
    }
}

/// Lets small buttons run on to the next line.
private struct ChipRows: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = place(subviews, in: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, in: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: .init(frame.size))
        }
    }

    private func place(_ subviews: Subviews, in width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += height + spacing; height = 0 }
            defer { x += size.width + spacing; height = max(height, size.height) }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

private struct TonalColorWheel: View {
    @Environment(LibraryStore.self) private var store
    @GestureState private var drag: JNLStudio.DragSession<Void>?
    @FocusState private var focused: Bool
    let range: TonalRange
    let title: String
    let adjustment: TonalColorAdjustment
    let isSelected: Bool
    let select: @MainActor @Sendable () -> Void
    let set: @MainActor @Sendable (TonalColorAdjustment) -> Void

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { proxy in
                let diameter = min(proxy.size.width, proxy.size.height)
                let radius = diameter / 2
                let safe = adjustment.clamped
                let angle = safe.hueDegrees * .pi / 180
                let dotRadius = max(0, radius - 5) * safe.amount

                ZStack {
                    Circle()
                        .fill(
                            AngularGradient(
                                colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                center: .center
                            )
                        )
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [.white, .white.opacity(0)],
                                center: .center,
                                startRadius: 0,
                                endRadius: radius
                            )
                        )
                    Circle()
                        .fill(Color.black.opacity(0.16))
                    Circle()
                        .strokeBorder(
                            isSelected ? AppTheme.accent : Color.primary.opacity(0.20),
                            lineWidth: isSelected ? 2 : 0.7
                        )
                    Circle()
                        .fill(Color(hue: safe.hueDegrees / 360, saturation: safe.amount, brightness: 1))
                        .frame(width: 8, height: 8)
                        .overlay(Circle().stroke(Color.black.opacity(0.65), lineWidth: 1))
                        .shadow(color: .black.opacity(0.45), radius: 1, y: 1)
                        .offset(
                            x: cos(angle) * dotRadius,
                            y: sin(angle) * dotRadius
                        )
                }
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .editing($drag, in: store, startingAt: { _ in () }) { value, _ in
                            select()
                            let dx = value.location.x - radius
                            let dy = value.location.y - radius
                            set(.wheelValue(dx: dx, dy: dy, radius: radius - 5))
                        }
                )
            }
            .aspectRatio(1, contentMode: .fit)

            Text(title)
                .font(.system(size: 10.5, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? AppTheme.accent : AppTheme.secondaryLabel)
        }
        .frame(maxWidth: .infinity)
        .onTapGesture(perform: select)
        .focusable(interactions: .edit)
        .focused($focused)
        .onChange(of: focused) {
            if focused { store.focusedColorWheel = range }
            else if store.focusedColorWheel == range { store.focusedColorWheel = nil }
        }
        .onDisappear {
            if store.focusedColorWheel == range { store.focusedColorWheel = nil }
        }
        .onKeyPress(keys: [.return, .space]) { _ in
            select()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title)调色轮")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(
            adjustment.wheelDescription
        )
        .accessibilityAdjustableAction { direction in
            let updated: TonalColorAdjustment
            switch direction {
            case .increment: updated = adjustment.steppingAmount(increasing: true)
            case .decrement: updated = adjustment.steppingAmount(increasing: false)
            @unknown default: return
            }
            select()
            set(updated)
        }
        .help("拖动选择 \(title)的色相与强度；也可使用下方滑杆精调")
    }
}

private struct ApertureInsetSlider: View {
    let spec: AdjustmentControlSpec
    let value: Double
    let store: LibraryStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(spec.title)
                    .foregroundStyle(AppTheme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(spec.format.display(value))
                    .fontDesign(.monospaced)
                    .foregroundStyle(AppTheme.label)
                    .padding(.horizontal, 6)
                    .frame(width: CGFloat(52).withText, height: CGFloat(16).withText, alignment: .trailing)
                    .background(AppTheme.subtleFill, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .font(.system(size: 11))

            Slider(
                value: Binding(get: { value }, set: { spec.set($0, in: store) }),
                in: spec.sliderRange
            )
            .tint(AppTheme.accent.opacity(0.78))
            .textControlSize(.mini)
            .frame(height: 14)
        }
    }
}

/// The look of AdjustmentSlider for values that have no control spec.
private struct PlainSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let display: String
    let initial: Double
    let change: (Double) -> Void
    var finished: () -> Void = {}

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                    .foregroundStyle(value == initial ? AppTheme.secondaryLabel : AppTheme.label)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { change(initial); finished() }
                    .help("双击“\(title)”恢复默认值")
                Text(display).monospacedDigit()
            }
            .font(.system(size: 12))
            Slider(value: Binding(get: { value }, set: { change(($0 * 100).rounded() / 100) }), in: range) { active in
                if !active { finished() }
            }
            .textControlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(display)
        }
    }
}

private struct AdjustmentSlider<S: ShapeStyle>: View {
    let spec: AdjustmentControlSpec
    let value: Double
    let tint: S
    let shortSide: Int
    let store: LibraryStore

    init(_ spec: AdjustmentControlSpec, value: Double, tint: S, shortSide: Int = 0, store: LibraryStore) {
        self.spec = spec
        self.value = value
        self.tint = tint
        self.shortSide = shortSide
        self.store = store
    }

    private var title: String { spec.title }
    private var display: String { spec.format.display(value, shortSide: shortSide) }
    private var isModified: Bool { spec.isModified(value) }
    private func reset() { spec.reset(in: store) }

    var body: some View {
        VStack(spacing: 1) {
            HStack {
                Text(title)
                    .foregroundStyle(isModified ? AppTheme.label : AppTheme.secondaryLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: reset)
                    .help(!spec.resetsOnDoubleClick ? title : "双击“\(title)”恢复默认值")
                AdjustmentValueField(spec: spec, value: value, shortSide: shortSide, store: store)
            }
            .font(.system(size: 12))
            .frame(maxWidth: .infinity)

            Slider(
                value: Binding(get: { value }, set: { spec.set($0, in: store) }),
                in: spec.sliderRange
            )
            .tint(tint)
            .textControlSize(.small)
            .accessibilityLabel(title)
            .accessibilityValue(display)
        }
    }
}

/// The value beside a slider. A click types an exact number over it; Return or
/// leaving the field applies it, Esc puts the old value back, and the up and
/// down keys nudge it (⇧ ten times as far, ⌥ a tenth).
// jnl-feature: inspector.value
private struct AdjustmentValueField: View {
    let spec: AdjustmentControlSpec
    let value: Double
    let shortSide: Int
    let store: LibraryStore

    @State private var text = ""
    @State private var before: Double?
    @FocusState private var focused: Bool

    private var display: String { spec.format.display(value, shortSide: shortSide) }

    var body: some View {
        ZStack(alignment: .trailing) {
            if before != nil {
                TextField(spec.title, text: $text)
                    .textFieldStyle(.plain)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: CGFloat(42).withText)
                    .focused($focused)
                    .onSubmit(finish)
                    .onExitCommand(perform: cancel)
                    .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat], action: nudge)
                    .onAppear { focused = true }
                    .onChange(of: focused) { _, focused in if !focused { finish() } }
            } else {
                Button(action: begin) {
                    Text(display)
                        .frame(minWidth: 42, minHeight: 18, alignment: .trailing)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .pointerStyle(.horizontalText)
                .accessibilityLabel(spec.title)
                .accessibilityValue(display)
            }
        }
        .monospacedDigit()
        .foregroundStyle(AppTheme.label)
        .padding(.horizontal, 6)
        .frame(minWidth: 54, minHeight: 18, alignment: .trailing)
        .background(AppTheme.subtleFill, in: .rect(cornerRadius: 5, style: .continuous))
        .overlay {
            if before != nil {
                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 1.5)
            }
        }
        .help(L10n.catalogueTitle("preview.valueHelp", fallback: "点按输入数值；↑ / ↓ 微调，按住 ⇧ 加快、⌥ 放慢"))
    }

    private func begin() {
        guard spec.isEnabled(in: store) else { return }
        text = spec.format.entry(value, shortSide: shortSide)
        before = value
    }

    /// Applies only what was typed: the label rounds, the value does not.
    private func finish() {
        guard before != nil else { return }
        before = nil
        if text != spec.format.entry(value, shortSide: shortSide),
           let typed = spec.format.value(typed: text, shortSide: shortSide) {
            spec.set(typed, in: store)
        }
    }

    private func cancel() {
        guard let old = before else { return }
        before = nil
        if value != old { spec.set(old, in: store) }
    }

    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        if LibraryKeyboardShortcuts.isComposing() { return .ignored }
        let count = press.modifiers.contains(.shift) ? 10 : press.modifiers.contains(.option) ? 0.1 : 1
        let base = text == spec.format.entry(value, shortSide: shortSide) ? value
            : spec.format.value(typed: text, shortSide: shortSide) ?? value
        let next = spec.stepped(base, by: press.key == .upArrow ? count : -count)
        spec.set(next, in: store)
        text = spec.format.entry(next, shortSide: shortSide)
        return .handled
    }
}

private extension AdjustmentSlider where S == Color {
    init(_ spec: AdjustmentControlSpec, value: Double, shortSide: Int = 0, store: LibraryStore) {
        self.init(spec, value: value, tint: Color.accentColor, shortSide: shortSide, store: store)
    }
}

private struct HistogramView: View {
    @Environment(LibraryStore.self) private var store
    let data: HistogramData
    @State private var plot: CGImage?
    private struct Request: Equatable {
        let image: ObjectIdentifier?
        let scope: PhotoScope
    }

    // jnl-feature: inspector.scopes
    var body: some View {
        @Bindable var store = store
        let scope = store.photoScope
        let image = store.stagePicture
        VStack(spacing: 4) {
            Picker(L10n.catalogueTitle("windows.inspector.scopes", fallback: "示波器"), selection: $store.photoScope) {
                ForEach(PhotoScope.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
            .textControlSize(.small)
            .pickerStyle(.menu)

            ZStack {
                if scope == .histogram {
                    histogram
                } else if let plot {
                    Image(decorative: plot, scale: 1).resizable().interpolation(.high)
                        .aspectRatio(scope == .vectorscope ? 3 : nil, contentMode: .fit)
                        .accessibilityLabel(scope.title)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            .background(Color.black.opacity(0.18))
            .overlay(alignment: .top) { warnings }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .task(id: Request(image: image.map(ObjectIdentifier.init), scope: scope)) {
            guard scope != .histogram, let source = image?.cgImage else { plot = nil; return }
            let result = await Task.detached(priority: .utility) { () -> CGImage? in
                guard source.bitsPerPixel == 32, source.bitsPerComponent == 8,
                      source.alphaInfo == .premultipliedLast, let bytes = source.dataProvider?.data as Data? else { return nil }
                let pixels = bytes.withUnsafeBytes {
                    scope.plot(rgba: $0, width: source.width, height: source.height, rowBytes: source.bytesPerRow)
                }
                return pixels.isEmpty ? nil : CGImage.overlay(pixels, width: PhotoScope.width, height: PhotoScope.height)
            }.value
            if !Task.isCancelled { plot = result }
        }
    }

    private var histogram: some View {
        Canvas { context, size in
            draw(data.red, color: .red.opacity(0.72), in: context, size: size)
            draw(data.green, color: .green.opacity(0.68), in: context, size: size)
            draw(data.blue, color: .blue.opacity(0.78), in: context, size: size)
        }
        .accessibilityLabel("RGB 直方图")
    }

    // jnl-feature: inspector.clipping
    private var warnings: some View {
        let clipping = data.clipping ?? .none
        return HStack {
            warning(clipping.shadows, blocked: clipping.blockedShadows, color: .blue,
                    title: L10n.catalogueTitle("windows.clipping.shadows", fallback: "暗部溢出"))
            Spacer()
            castButton
            Spacer()
            warning(clipping.highlights, blocked: clipping.blownHighlights, color: .red,
                    title: L10n.catalogueTitle("windows.clipping.highlights", fallback: "高光溢出"))
        }
        .padding(5)
    }

    // jnl-feature: preview.cast
    private var castButton: some View {
        let title = store.title(for: .castView)
        return Button { store.perform(.castView) } label: {
            Image(systemName: store.isCastViewOn ? "drop.fill" : "drop")
                .font(.system(size: 9, weight: .semibold))
                .padding(.horizontal, 6)
                .frame(height: 16)
                .background(store.isCastViewOn ? .white.opacity(0.28) : .black.opacity(0.22), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .disabled(!store.canPerform(.castView))
        .help("\(title)（G）")
        .accessibilityLabel(title)
        .accessibilityAddTraits(store.isCastViewOn ? .isSelected : [])
    }

    private func warning(_ any: Double, blocked: Double, color: Color, title: String) -> some View {
        let value = ClippingSummary.percentage(any)
        let detail = "\(title) \(value) · \(L10n.catalogueTitle("windows.clipping.full", fallback: "三通道")) \(ClippingSummary.percentage(blocked))"
        return Button { store.perform(.clipping) } label: {
            HStack(spacing: 3) {
                Image(systemName: any > 0 ? "triangle.fill" : "triangle")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundStyle(any > 0 ? color : .secondary)
                if any > 0 {
                    Text(value).font(.system(size: 9, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            }
            .padding(.horizontal, 5)
            .frame(height: CGFloat(16).withText)
            .background(store.showsClippingOverlay ? color.opacity(0.28) : .black.opacity(0.22), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .help("\(detail)（J）")
        .accessibilityLabel(detail)
        .accessibilityAddTraits(store.showsClippingOverlay ? .isSelected : [])
    }

    private func draw(
        _ values: [Double],
        color: Color,
        in context: GraphicsContext,
        size: CGSize
    ) {
        guard values.count > 1 else { return }
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for (index, value) in values.enumerated() {
            let x = CGFloat(index) / CGFloat(values.count - 1) * size.width
            let y = size.height - CGFloat(value) * size.height * 0.94
            path.addLine(to: CGPoint(x: x, y: y))
        }
        context.stroke(path, with: .color(color), lineWidth: 1.25)
    }
}

// jnl-feature: inspector.mixer
private struct MixerSection: View {
    @Environment(LibraryStore.self) private var store
    @State private var selected = 0
    @State private var drag = UUID()
    private let colors: [Color] = [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink]

    var body: some View {
        let bands = store.selectedAsset?.adjustments.mixerBands ?? FilmAdjustments.neutral.mixerBands
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionEye(section: .mixer, heading: Text(L10n.catalogueTitle("windows.inspector.mixer", fallback: "混色器")))
                Spacer()
                Button { store.setMixer([]) } label: { Image(systemName: "arrow.counterclockwise") }
                    .buttonStyle(.glass)
                    .disabled(bands.allSatisfy { $0 == MixerBand() })
                    .help(L10n.catalogueTitle("windows.mixer.reset", fallback: "重置混色器"))
            }
            if !store.foldedSections.contains(.mixer) { mixerControls(bands) }
        }
        .textControlSize(.small)
    }

    private func mixerControls(_ bands: [MixerBand]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ForEach(MixerHue.allCases.indices, id: \.self) { i in
                    let name = L10n.catalogueTitle("windows.mixer." + MixerHue.allCases[i].rawValue, fallback: "")
                    Button { selected = i } label: {
                        Circle().fill(colors[i]).frame(width: 16, height: 16).padding(3)
                            .overlay(Circle().strokeBorder(i == selected ? Color.primary : Color.clear, lineWidth: 1.5))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .help(name)
                    .accessibilityLabel(name)
                    .accessibilityAddTraits(selected == i ? .isSelected : [])
                }
            }
            control(\.hue, L10n.catalogueTitle("windows.mixer.hue", fallback: "色相"), bands)
            control(\.saturation, L10n.catalogueTitle("windows.mixer.saturation", fallback: "饱和度"), bands)
            control(\.luminance, L10n.catalogueTitle("windows.mixer.luminance", fallback: "明度"), bands)
        }
    }

    private func control(_ key: WritableKeyPath<MixerBand, Double>, _ title: String, _ bands: [MixerBand]) -> some View {
        PlainSlider(title: title, value: bands[selected][keyPath: key], range: MixerBand.limits,
                    display: AdjustmentControlSpec.Format.signedScaled.display(bands[selected][keyPath: key], shortSide: 0), initial: 0) { next in
            var updated = store.selectedAsset?.adjustments.mixerBands ?? bands
            updated[selected][keyPath: key] = next
            store.withBridgeGesture(drag.uuidString) { store.setMixer(updated) }
        } finished: { drag = UUID() }
    }
}

private struct MaskControls: View {
    @Environment(LibraryStore.self) private var store
    let entry: RadialLocalAdjustment

    @State private var hovered: Int?

    private func symbol(_ kind: MaskKind) -> String {
        switch kind {
        case .radial: "circle.dotted"
        case .linear: "rectangle.lefthalf.filled"
        case .luminance: "sun.max"
        case .color: "eyedropper"
        }
    }

    private func areaMenu(subtract: Bool) -> some View {
        Menu {
            ForEach(MaskKind.allCases, id: \.self) { kind in
                Button { store.addMaskPart(kind: kind, subtract: subtract) } label: {
                    Label(kind.title, systemImage: symbol(kind))
                }
            }
        } label: {
            Text(subtract
                ? L10n.catalogueTitle("windows.mask.subtract", fallback: "减去区域")
                : L10n.catalogueTitle("windows.mask.add", fallback: "添加区域"))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
        }
        .menuStyle(.button)
        .buttonStyle(.glass)
    }

    private func areaRow(_ part: MaskComponent, at index: Int, selected: Bool) -> some View {
        let action = index == 0 ? L10n.catalogueTitle("windows.mask.first", fallback: "首个区域始终相加")
            : part.subtract ? L10n.catalogueTitle("windows.mask.toAdd", fallback: "改为相加")
            : L10n.catalogueTitle("windows.mask.toSubtract", fallback: "改为相减")
        let showDelete = selected || hovered == index
        return HStack(spacing: 3) {
            Button { store.toggleMaskPart(at: index) } label: {
                Image(systemName: part.subtract ? "minus" : "plus")
                    .frame(width: 22, height: 24)
                    .contentShape(Rectangle())
            }
            .disabled(index == 0)
            .help(action)
            .accessibilityLabel(action)
            Button { store.selectMaskPart(index) } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol(part.kind)).frame(width: 15)
                    Text("\(part.kind.title) \(index + 1)").lineLimit(1)
                }
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(role: .destructive) { store.removeMaskPart(at: index) } label: {
                Image(systemName: "trash").frame(width: 22, height: 24).contentShape(Rectangle())
            }
            .help(L10n.catalogueTitle("windows.mask.remove", fallback: "删除区域"))
            .accessibilityLabel(L10n.catalogueTitle("windows.mask.remove", fallback: "删除区域"))
            .disabled(entry.parts.count == 1)
            .opacity(showDelete ? 1 : 0)
            .allowsHitTesting(showDelete)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 4)
        .foregroundStyle(selected ? AppTheme.accent : AppTheme.label)
        .background(selected ? AppTheme.accent.opacity(0.14) : AppTheme.subtleFill, in: .rect(cornerRadius: 7))
        .onHover { inside in hovered = inside ? index : nil }
    }

    // jnl-feature: inspector.local.components
    // jnl-feature: inspector.local.overlay
    var body: some View {
        @Bindable var store = store
        let parts = entry.parts
        let index = min(store.maskPartIndex, parts.count - 1)
        let part = parts[index]
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Toggle(L10n.catalogueTitle("windows.inspector.local.overlay", fallback: "显示蒙版"), isOn: Binding(
                    get: { store.showsMaskOverlay && store.spatialEditingMode == .radialMask },
                    set: { store.selectLocalAdjustment(entry.id); store.showsMaskOverlay = $0 }
                ))
                Spacer()
                Toggle(L10n.catalogueTitle("windows.mask.invert", fallback: "反选"), isOn: Binding(
                    get: { entry.inverted == true }, set: store.invertMask
                ))
            }
            maskSlider(L10n.catalogueTitle("windows.mask.amount", fallback: "蒙版强度"), entry.amount ?? 1, initial: 1, store.setMaskAmount)
            VStack(spacing: 3) {
                ForEach(parts.indices, id: \.self) { i in
                    areaRow(parts[i], at: i, selected: i == index)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.catalogueTitle("windows.inspector.local.components", fallback: "蒙版区域"))
            .disabled(store.isAwaitingRelinkPreview)
            HStack(spacing: 6) {
                areaMenu(subtract: false)
                areaMenu(subtract: true)
            }
            .disabled(parts.count >= MaskComponent.limit || store.isAwaitingRelinkPreview)
            if part.kind == .color || part.kind == .luminance {
                HStack {
                    Circle().fill(Color(red: part.sample.red, green: part.sample.green, blue: part.sample.blue))
                        .frame(width: 14, height: 14)
                    Text(L10n.catalogueTitle("windows.mask.pick", fallback: "点按照片取样"))
                }
                maskSlider(L10n.catalogueTitle("windows.mask.range", fallback: "范围"), part.tolerance, initial: 0.25) { value in
                    store.editMaskPart { $0.tolerance = max(0.01, value) }
                }
            }
        }
        .font(.system(size: 11))
        .textControlSize(.small)
    }

    private func maskSlider(_ title: String, _ value: Double, initial: Double,
                            _ change: @escaping @MainActor @Sendable (Double) -> Void) -> some View {
        PlainSlider(title: title, value: value, range: 0...1,
                    display: value.formatted(.percent.precision(.fractionLength(0))), initial: initial, change: change)
    }
}

private struct FilmEdgeSourcePicker: View {
    @Environment(LibraryStore.self) private var store
    @Binding var isPresented: Bool
    let format: FilmEdgeFormat

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.catalogueTitle(format == .unperforated120 ? "filmEdge.picker.hint120" : "filmEdge.picker.hint", fallback: ""))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    let candidates = store.filmEdgeCandidates
                    if candidates.isEmpty { Text(L10n.catalogueTitle("filmEdge.reason.noCandidate", fallback: "")) }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
                        ForEach(candidates) { asset in
                            Button {
                                store.measureFilmEdgeSource(asset.id, format: format)
                                isPresented = false
                            } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    ThumbnailImageView(asset: asset, sourceMissing: store.isSourceMissing(asset), inset: 2)
                                        .frame(height: 92)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                    Text(asset.filename)
                                        .font(.system(size: 11))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    if store.isSourceMissing(asset) {
                                        Text(L10n.catalogueTitle("filmEdge.reason.offline", fallback: "")).font(.caption)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(store.isSourceMissing(asset))
                            .accessibilityIdentifier("film-edge-source-\(asset.id.uuidString)")
                        }
                    }
                }
                .padding(18)
            }
            .navigationTitle(L10n.catalogueTitle("filmEdge.picker.title", fallback: "选择本卷的片边"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.catalogueTitle("filmEdge.cancel", fallback: "取消")) { isPresented = false }
                }
            }
        }
        .frame(minWidth: 520, minHeight: 400)
    }
}
