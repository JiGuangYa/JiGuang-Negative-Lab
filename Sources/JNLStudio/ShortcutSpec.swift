import Foundation

package struct ShortcutSpec: Sendable {
    package struct Modifiers: OptionSet, Sendable {
        package let rawValue: Int
        package init(rawValue: Int) { self.rawValue = rawValue }
        package static let command = Self(rawValue: 1)
        package static let shift = Self(rawValue: 2)
        package static let option = Self(rawValue: 4)
        package static let control = Self(rawValue: 8)
    }
    package enum Scope: Sendable { 
        case menu, workspace, crop, heal
        /// While the lightbox is open, before the workspace keys.
        case lightbox
    }
    package let command: StudioCommand
    package let key: String
    package let modifiers: Modifiers
    package let scope: Scope

    private init(_ command: StudioCommand, _ key: String, _ modifiers: Modifiers = [], scope: Scope = .menu) {
        self.command = command
        self.key = key
        self.modifiers = modifiers
        self.scope = scope
    }

    package static let menu: [Self] = [
        .init(.importPhotos, "i", [.command]),
        .init(.exportSelection, "e", [.command, .shift]),
        .init(.exportQueue, "j", [.command, .shift]),
        .init(.contactSheet, "p", [.command]),
        .init(.copy, "c", [.command, .shift]),
        .init(.paste, "v", [.command, .shift]),
        .init(.selectivePaste, "v", [.command, .shift, .option]),
        .init(.inspector, "i", [.command, .option]),
        .init(.filmstrip, "f", [.command, .option]),
        .init(.actualPixels, "0", [.option, .command]),
        .init(.selectAll, "a", [.command]),
        .init(.deselect, "a", [.command, .shift]),
        .init(.reveal, "r", [.command, .shift]),
        .init(.trash, "delete", [.command]),
        .init(.convert, "n", [.command]),
        .init(.neutralBalance, "w", [.command, .control]),
        .init(.addMask, "m", [.command, .control]),
        .init(.finishEditing, "escape", []),
        .init(.savePreset, "s", [.command, .shift]),
        .init(.saveSnapshot, "s", [.command]),
        .init(.virtualCopy, "'", [.command]),
        .init(.batch, "n", [.command, .shift]),
        .init(.cancelBatch, ".", [.command]),
        .init(.compare, "\\", [.command]),
        .init(.rotateLeft, "[", [.command]),
        .init(.rotateRight, "]", [.command]),
        .init(.level, "l", [.command, .option]),
        .init(.shortcuts, "/", [.command]),
        .init(.histogram, "h", [.command, .shift]),
        .init(.consistency, "k", [.command, .shift]),
        .init(.undo, "z", [.command]),
        .init(.redo, "z", [.command, .shift]),
        .init(.sidebar, "s", [.command, .control]),
        .init(.settings, ",", [.command]),
    ]

    package static let workspace: [Self] = {
        var keys: [Self] = [
            .init(.previous, "left", scope: .workspace), .init(.next, "right", scope: .workspace),
            .init(.previous, "left", .shift, scope: .workspace), .init(.next, "right", .shift, scope: .workspace),
            .init(.first, "home", scope: .workspace), .init(.last, "end", scope: .workspace),
            .init(.first, "home", .shift, scope: .workspace), .init(.last, "end", .shift, scope: .workspace),
            .init(.favorite, ".", scope: .workspace), .init(.favorite, "p", scope: .workspace),
            .init(.compare, "\\", scope: .workspace), .init(.zoom, "z", scope: .workspace),
            .init(.clipping, "j", scope: .workspace), .init(.compareWipe, "y", scope: .workspace),
            .init(.compareSideBySide, "c", scope: .workspace), .init(.lightbox, "f", scope: .workspace),
            .init(.crop, "r", scope: .workspace), .init(.heal, "q", scope: .workspace),
            .init(.cropOrientation, "x", scope: .crop), .init(.finishEditing, "return", scope: .crop),
            .init(.brushSmaller, "[", scope: .heal), .init(.brushLarger, "]", scope: .heal),
            .init(.removeSpot, "delete", scope: .heal), .init(.trash, "delete", scope: .workspace)
        ]
        keys += StudioOptions.ratings.map { .init(.rate($0), String($0), scope: .workspace) }
        for label in StudioOptions.colorLabels {
            if let digit = label.keyboardDigit {
                keys.append(.init(.label(label), String(digit), scope: .workspace))
            }
        }
        // The left hand alone reaches everything next to the ratings, and a
        // presenter's remote sends the page keys.
        keys += [
            .init(.previous, "a", scope: .lightbox), .init(.next, "d", scope: .lightbox),
            .init(.previous, "up", scope: .lightbox), .init(.next, "down", scope: .lightbox),
            .init(.previous, "pageup", scope: .lightbox), .init(.next, "pagedown", scope: .lightbox),
            .init(.favorite, "w", scope: .lightbox), .init(.slideshow, "s", scope: .lightbox),
            .init(.lightboxBackdrop, "b", scope: .lightbox), .init(.lightboxDetails, "i", scope: .lightbox),
            .init(.loupeScale, "z", scope: .lightbox), .init(.lightbox, "escape", scope: .lightbox),
        ]
        return keys
    }()
}

package extension AssetSelectionMode {
    static func resolve(shift: Bool, command: Bool) -> Self {
        if shift { return .range }
        return command ? .toggle : .single
    }
}

package extension LibraryStore {
    /// Return true only for events the host should consume, including repeats
    /// of a destructive action. Text fields and native slider arrows win.
    @discardableResult
    func routeShortcut(_ key: String, modifiers: ShortcutSpec.Modifiers = [], repeating: Bool = false,
                       editingText: Bool = false, adjustable: Bool = false, sheet: Bool = false) -> Bool {
        guard !editingText, !sheet, modifiers.isEmpty || modifiers == .shift else { return false }
        if lightbox != nil { return routeLightboxKey(key, repeating: repeating) }
        if adjustable && (key == "left" || key == "right") { return false }
        if key == "delete" {
            if repeating { return true }
            if spatialEditingMode == .healSpots {
                if modifiers.isEmpty { perform(.removeSpot, source: .keyboard) }
                return true
            }
            guard !isSpatialEditing, !isEditingFilmAperture else { return false }
        }
        guard let spec = ShortcutSpec.workspace.first(where: { spec in
            guard spec.key == key, spec.modifiers == modifiers else { return false }
            switch spec.scope {
            case .crop: return spatialEditingMode == .crop
            case .heal: return spatialEditingMode == .healSpots
            case .workspace: return true
            case .menu, .lightbox: return false
            }
        }) else { return false }
        switch spec.command {
        case .rate, .label, .favorite:
            guard canPerform(spec.command, source: .keyboard) else { return false }
            return repeating || mark(with: [spec.command])
        default:
            return perform(spec.command, source: .keyboard, extending: modifiers == .shift)
        }
    }

    /// Keys of the hidden workspace are swallowed, so nothing happens out of
    /// sight and the lightbox does not end by accident.
    private func routeLightboxKey(_ key: String, repeating: Bool) -> Bool {
        let keys = ShortcutSpec.workspace.filter { $0.key == key }
        guard let command = (keys.first { $0.scope == .lightbox } ?? keys.first { $0.scope == .workspace })?.command
        else { return !keys.isEmpty }
        switch command {
        case .previous, .next: perform(command, source: .keyboard)
        case _ where repeating || !command.staysInLightbox: break
        case .rate, .label, .favorite: mark(with: [command])
        default: perform(command, source: .keyboard)
        }
        return true
    }
}

package extension ShortcutSpec {
    static let helpGroups: [(String, [(String, String)])] = [
        ("浏览", [
            ("← / →", "上一张 / 下一张"),
            ("⇧← / ⇧→", "扩展选择"),
            ("Home / End", "第一张 / 最后一张"),
            ("⌘A / ⇧⌘A", "全选 / 取消选择"),
            ("Z 或双击", "适合窗口 / 2× 放大"),
            ("⌥⌘0", "实际像素（100%）"),
            ("\\ 或 ⌘\\", "对比未调整原片"),
            ("Y / C", L10n.catalogueTitle("help.compare", fallback: "拉帘对比 / 并排对比")),
            ("J", L10n.catalogueTitle("help.clipping", fallback: "高光 / 暗部溢出警告"))
        ]),
        (L10n.catalogueTitle("help.lightbox", fallback: "灯箱"), [
            ("F", L10n.catalogueTitle("help.lightboxOpen", fallback: "打开或退出灯箱（所选多张时只看所选）")),
            ("A / D", L10n.catalogueTitle("help.lightboxBrowse", fallback: "上一张 / 下一张（左手单手浏览）")),
            (L10n.catalogueTitle("help.lightboxHold", fallback: "按住空格或照片"), L10n.catalogueTitle("help.loupe", fallback: "放大镜检焦，跟随指针")),
            ("Z", L10n.catalogueTitle("command.loupeScale", fallback: "切换放大镜倍率")),
            ("S", L10n.catalogueTitle("help.slideshow", fallback: "放映 / 暂停")),
            ("W", "收藏 / 取消收藏"),
            ("B / I", L10n.catalogueTitle("help.lightboxLook", fallback: "切换底色 / 显示照片信息"))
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
            ("⌘S", L10n.catalogueTitle("help.snapshot", fallback: "存储显影快照")),
            ("⌘'", L10n.catalogueTitle("command.virtualCopy", fallback: "创建虚拟副本")),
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
            ("⌘P", L10n.catalogueTitle("help.contactSheet", fallback: "导出接触印样")),
            ("⌃⌘S / ⌥⌘I", "边栏 / 检查器"),
            ("⌥⌘F / ⇧⌘H", "胶片条 / 直方图"),
            ("⇧⌘K", L10n.catalogueTitle("command.consistency", fallback: "整卷一致性")),
            ("⌘,", "设置")
        ])
    ]
}
