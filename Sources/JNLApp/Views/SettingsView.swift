import AppKit
import JNLCore
import SwiftUI

/// The app's Settings window (⌘,).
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
        .frame(width: 560, height: 600)
        .scenePadding()
    }
}

private struct GeneralSettingsView: View {
    @Environment(LibraryStore.self) private var store
    @AppStorage(AppAppearance.defaultsKey) private var appearance = AppAppearance.dark.rawValue
    @AppStorage(PreviewQuality.defaultsKey) private var previewQuality = PreviewQuality.standard.rawValue
    @AppStorage("JNLShowsFilmstrip") private var showsFilmstrip = false
    @AppStorage(AutoAdvance.defaultsKey) private var autoAdvance = false

    var body: some View {
        Form {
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
            }

            Section("挑片") {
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
                Toggle("始终显示底部胶片条", isOn: $showsFilmstrip)
            }

            Section("图库") {
                LabeledContent("图库位置") {
                    HStack {
                        Text(store.libraryFolderURL.path)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Button("显示") {
                            NSWorkspace.shared.activateFileViewerSelecting([store.libraryFolderURL])
                        }
                    }
                }
                LabeledContent("最近备份") {
                    Text(store.backupStatus.date?.formatted(date: .abbreviated, time: .shortened) ?? "尚无备份")
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
                .onAppear { store.backupStatus.refresh() }
                Text("JNL 只保存链接与非破坏参数，不复制、不修改原片。每天自动保留一份最近可读的图库备份 \(store.backupStatus.filename)。若图库无法读取，JNL 不会覆盖它，并可从备份恢复。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
        }
        .formStyle(.grouped)
        .onChange(of: appearance) { _, value in AppAppearance.apply(value) }
        .onChange(of: previewQuality) { _, _ in store.previewQualityDidChange() }
    }
}

private struct ExportSettingsView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        @Bindable var store = store
        Form {
            Section("默认导出配方") {
                Picker("格式", selection: Binding(
                    get: { store.exportRecipe.format },
                    set: { store.exportRecipe.format = $0; store.exportRecipe = store.exportRecipe.normalized }
                )) {
                    ForEach(ExportFileFormat.allCases) { format in
                        Text(format.title).tag(format)
                    }
                }
                .pickerStyle(.segmented)
                Picker("位深", selection: $store.exportRecipe.bitDepth) {
                    ForEach(ExportBitDepth.allCases) { depth in
                        Text(depth.title).tag(depth)
                    }
                }
                .disabled(store.exportRecipe.format == .jpeg)
                Picker("输出色域", selection: $store.exportRecipe.colorSpace) {
                    ForEach(ExportColorSpace.allCases) { space in
                        Text(space.title).tag(space)
                    }
                }
                Picker("输出尺寸", selection: $store.exportRecipe.maxLongEdge) {
                    Text("原始尺寸").tag(Int?.none)
                    ForEach(ExportRecipe.longEdgePresets, id: \.self) { edge in
                        Text("长边 \(edge) px").tag(Int?.some(edge))
                    }
                }
                Toggle("写入评分、色标与胶片信息（XMP）", isOn: Binding(
                    get: { store.exportRecipe.resolvedEmbedsMetadata },
                    set: { store.exportRecipe.embedsMetadata = $0 }
                ))
                TextField("命名模板", text: Binding(
                    get: { store.exportRecipe.filenameTemplate ?? "" },
                    set: { store.exportRecipe.filenameTemplate = $0.isEmpty ? nil : $0 }
                ), prompt: Text("{name}"))
                LabeledContent("摘要", value: store.exportRecipe.summary)
                Text("模板可用 {name} {roll} {stock} {seq} {date} {rating}。导出设置会在下次导出时沿用，并随每个队列任务独立保存。")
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

struct KeyboardShortcutsView: View {
    private let groups: [(String, [(String, String)])] = [
        ("浏览", [
            ("← / →", "上一张 / 下一张"),
            ("⇧← / ⇧→", "扩展选择"),
            ("Home / End", "第一张 / 最后一张"),
            ("⌘A / ⇧⌘A", "全选 / 取消选择"),
            ("Z 或双击", "适合窗口 / 2× 放大"),
            ("⌥⌘0", "实际像素（100%）"),
            ("\\ 或 ⌘\\", "对比未调整原片")
        ]),
        ("标记", [
            ("1 – 5 / 0", "评分 / 清除评分（可在设置中开启自动前进）"),
            ("6 / 7 / 8 / 9", "红 / 黄 / 绿 / 蓝色标（再按清除）"),
            (". 或 P", "收藏 / 取消收藏"),
            ("⌫ 或 ⌘⌫", "移到回收站（可撤销，不删除原片）")
        ]),
        ("显影", [
            ("⌘N / ⇧⌘N", "一键去色罩 / 批量去色罩"),
            ("⇧⌘C / ⇧⌘V", "拷贝 / 粘贴显影设置"),
            ("⌥⇧⌘V", "选择性粘贴"),
            ("⌘Z / ⇧⌘Z", "撤销 / 重做"),
            ("⌘[ / ⌘]", "逆时针 / 顺时针旋转"),
            ("⌥⌘L", "画线拉直"),
            ("⌃⌘W / ⌃⌘M", "取样白平衡 / 添加径向蒙版"),
            ("R / Q", "裁剪 / 除尘画笔"),
            ("X / ⏎", "裁剪时切换横竖 / 完成裁剪"),
            ("[ / ]", "除尘时缩小 / 放大画笔"),
            ("⌫", "除尘时删除所选除尘点"),
            ("Esc", "完成局部编辑")
        ]),
        ("窗口", [
            ("⌘I", "导入胶片"),
            ("⇧⌘E / ⇧⌘J", "导出 / 导出队列"),
            ("⌃⌘S / ⌥⌘I", "边栏 / 检查器"),
            ("⌥⌘F / ⇧⌘H", "胶片条 / 直方图"),
            ("⌘,", "设置")
        ])
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(groups, id: \.0) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.0)
                            .font(.headline)
                        ForEach(group.1, id: \.0) { item in
                            HStack {
                                Text(item.0)
                                    .font(.system(.body, design: .rounded).weight(.medium))
                                    .frame(width: 130, alignment: .leading)
                                Text(item.1)
                                    .foregroundStyle(AppTheme.secondaryLabel)
                                Spacer()
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .jnlPanel(cornerRadius: 12)
                }
                Text("单键快捷键只在主窗口且未输入文字时生效，不会干扰搜索框和重命名。")
                    .font(.caption)
                    .foregroundStyle(AppTheme.secondaryLabel)
            }
            .padding(4)
        }
        .frame(minHeight: 420)
    }
}
