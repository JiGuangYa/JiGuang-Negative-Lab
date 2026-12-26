import Foundation
import JNLCore

/// The menus of both platforms: SwiftUI builds the menu bar from them, the
/// web interface draws the generated copy.
///
/// A menu is named after what it works on. Everyday commands stay on its
/// first level, where their keys can be learned; relatives share one submenu,
/// which never opens another. Nothing disappears: a command that cannot run
/// now is dimmed in its place.
package struct StudioMenu: Identifiable, Sendable {
    package enum Title: String, CaseIterable, Sendable {
        case file, edit, view, roll, photo, develop, help
    }

    package enum Family: String, CaseIterable, Sendable {
        case backups, sources, albums, compare, copyStand, orientation, rollOutput, rating, label, presets, snapshots, ratio, guide, geometry, film, filmKind, rollFilmKind, evenness, move, fineTune, masks, correction, trash, rollList, photoAlbums, secondDisplay
=======
        case backups, sources, albums, compare, copyStand, orientation, rollOutput, rating, label, presets, snapshots, ratio, guide, geometry, film, filmKind, rollFilmKind, evenness, move, fineTune, masks, correction, trash, rollList, photoAlbums
>>>>>>> origin/claude/round-5
    }

    /// Rows that come from a list of options or from the library.
    package enum Choices: String, Sendable {
        case ratings, labels, ratios, guides, orientations, presets, customPresets, snapshots, photoAlbums, displays
    }

    package indirect enum Item: Hashable, Sendable {
        /// Works on the photo in view or on the selection.
        case command(StudioCommand)
        /// Works on the whole roll of the photo in view.
        case roll(StudioCommand)
        case choices(Choices)
        case submenu(Family, [[Item]])
    }

    package let id: Title
    /// Groups between separators.
    package let sections: [[Item]]

    package static let all: [Self] = [
        .init(id: .file, sections: [
            [.command(.importPhotos), .command(.cancelImport), .command(.tether)],
            [.submenu(.albums, [[.command(.newPhotoAlbum), .command(.newAlbum)], [.command(.renameAlbum), .command(.editAlbum), .command(.deleteAlbum)]])],
            [.command(.exportSelection), .command(.exportPrevious), .command(.reexportChanged), .command(.exportQueue)],
            [.command(.contactSheet), .command(.webAlbum), .command(.printPhotos)],
            [.command(.findOriginals), .command(.revealLibrary), .command(.recoverLibrary)],
            [.submenu(.backups, [[.command(.backupNow), .command(.restoreArchive)], [.command(.cancelArchive)]])],
            [.command(.settings)],
        ]),
        .init(id: .edit, sections: [
            [.command(.undo), .command(.redo)],
            [.command(.copyPhotos)],
            [.command(.copy), .command(.paste), .command(.selectivePaste), .command(.reuse)],
            [.command(.search), .submenu(.rollList, [[.command(.filterRolls)], RollGrouping.allCases.map { .command(.groupRolls($0)) }])],
        ]),
        .init(id: .view, sections: [
            [.command(.photoOnly), .command(.sidebar), .command(.inspector), .command(.filmstrip)],
            [.command(.zoom), .command(.actualPixels)],
            [.submenu(.compare, [[.command(.compare)], [.command(.compareWipe), .command(.compareSideBySide)], [.command(.survey)]])],
            [.command(.lightbox), .command(.slideshow),
             .submenu(.secondDisplay, [
                 [.command(.secondDisplay)], SecondDisplayContent.allCases.map { .command(.secondDisplayContent($0)) },
                 [.command(.secondDisplayLock)], [.choices(.displays)],
             ])],
            [.command(.histogram), .command(.clipping), .command(.castView)],
            [.command(.densitometer), .command(.negativeHealth), .submenu(.guide, [[.choices(.guides)]])],
        ]),
        .init(id: .roll, sections: [
            [.roll(.importRoll),
             .submenu(.copyStand, [[.roll(.tether), .command(.scanRigs)], [.command(.retakes), .command(.lightCheck), .command(.fixedDust)]]),
             .submenu(.orientation, [[.choices(.orientations)]]),
             .submenu(.rollFilmKind, [[.roll(.treatAsNegative), .roll(.treatAsBlackAndWhite), .roll(.treatAsSlide)], [.roll(.filmStock)]])],
            [.roll(.convertRoll), .command(.levelRoll),
             .submenu(.evenness, [[.command(.consistency), .command(.lightGroups)], [.command(.rollWhites), .command(.whiteSource), .command(.sharedRange)]])],
            [.submenu(.rollOutput, [[.roll(.exportRoll), .roll(.reexportChanged)], [.roll(.contactSheet), .roll(.webAlbum)]])],
            [.command(.frameLog), .command(.yearbook)],
            [.roll(.renameRoll), .roll(.findNewPhotos), .submenu(.sources, [[.roll(.relinkRoll), .roll(.revealRoll)]]), .roll(.rollHistory)],
            [.roll(.removeRoll)],
        ]),
        .init(id: .photo, sections: [
            [.command(.previous), .command(.next)],
            // Not in the edit menu: its Select All, which is for text, would
            // take the key on macOS.
            [.command(.selectAll), .command(.deselect)],
            [.submenu(.rating, [[.choices(.ratings)]]), .submenu(.label, [[.choices(.labels)]]), .command(.favorite),
             .submenu(.filmKind, [[.command(.treatAsNegative), .command(.treatAsBlackAndWhite), .command(.treatAsSlide)], [.command(.lock)]]),
             .submenu(.photoAlbums, [
                 [.command(.albumFromSelection)], [.choices(.photoAlbums)], [.command(.removeFromAlbum)],
                 AlbumStep.allCases.map { .command(.arrange($0)) },
             ])],
            [.command(.virtualCopy), .command(.split), .command(.externalEdit), .command(.reveal),
             .submenu(.move, [[.command(.goToRoll)], [.command(.moveToRoll), .command(.splitRoll)], [.command(.renameFiles)]])],
            [.command(.trash), .submenu(.trash, [[.command(.restore), .command(.restoreRoll)], [.command(.emptyTrash)]])],
        ]),
        .init(id: .develop, sections: [
            [.command(.convert), .command(.batch), .command(.cancelBatch), .command(.reset), .command(.finishEditing)],
            [
                .submenu(.presets, [
                    [.choices(.presets)], [.choices(.customPresets)],
                    [.command(.savePreset), .command(.renamePreset), .command(.deletePreset)],
                    [.command(.importPresets), .command(.exportPreset)],
                    [.command(.shareRecipe), .command(.importRecipe)],
                ]),
                .submenu(.snapshots, [[.command(.saveSnapshot)], [.choices(.snapshots)]]),
            ],
            [
                .command(.crop),
                .submenu(.ratio, [[.choices(.ratios)], [.command(.resetCrop)]]),
                .submenu(.geometry, [
                    [.command(.autoLevel), .command(.level)],
                    [.command(.rotateLeft), .command(.rotateRight), .command(.flip)],
                    [.command(.resetGeometry)],
                ]),
                .submenu(.film, [
                    [.command(.fitFrame), .command(.reanalyze)], [.command(.editAperture), .command(.automaticAperture), .command(.ownRange)], [.command(.overlay)],
                    [.command(.calibrate)],
                ]),
            ],
            [
                .submenu(.fineTune, [
                    [.command(.testStrip), .command(.printerKeys)],
                    StudioCommand.fineTuning.prefix(4).map(Item.command), StudioCommand.fineTuning.suffix(4).map(Item.command),
                ]),
                .submenu(.correction, [[.command(.autoBalance), .command(.neutralBalance), .command(.greyPair), .command(.restoreFade)], [.command(.rollHeadroom), .command(.matchReference)]]),
            ],
            [.submenu(.masks, [[.command(.addMask), .command(.burnEdges)], [.command(.printMap)]]), .command(.heal), .command(.detectDust)],
        ]),
        .init(id: .help, sections: [[.command(.shortcuts), .command(.palette)], [.command(.whatsNew), .command(.checkUpdates)], [.command(.revealLog)]]),
    ]

    package static func sections(_ id: Title) -> [[Item]] { all.first { $0.id == id }!.sections }
}

package extension StudioMenu.Title {
    var title: String {
        switch self {
        case .file: L10n.catalogueTitle("windows.menu.file", fallback: "文件")
        case .edit: L10n.catalogueTitle("windows.menu.edit", fallback: "编辑")
        case .view: L10n.catalogueTitle("windows.menu.view", fallback: "显示")
        case .roll: L10n.catalogueTitle("windows.menu.roll", fallback: "胶卷")
        case .photo: L10n.catalogueTitle("windows.menu.photo", fallback: "照片")
        case .develop: L10n.catalogueTitle("windows.menu.develop", fallback: "显影")
        case .help: L10n.catalogueTitle("windows.menu.help", fallback: "帮助")
        }
    }
}

package extension StudioMenu.Family {
    var title: String {
        switch self {
        case .backups: L10n.catalogueTitle("windows.menu.backups", fallback: "图库备份")
        case .sources: L10n.catalogueTitle("windows.menu.sources", fallback: "原片文件夹")
        case .albums: L10n.catalogueTitle("windows.menu.albums", fallback: "相簿")
        case .compare: L10n.catalogueTitle("windows.menu.compare", fallback: "对比")
        case .copyStand: L10n.catalogueTitle("windows.menu.copyStand", fallback: "翻拍台")
        case .orientation: L10n.catalogueTitle("windows.menu.orientation", fallback: "RAW 方向")
        case .rollOutput: L10n.catalogueTitle("windows.menu.rollOutput", fallback: "整卷输出")
        case .rating: L10n.catalogueTitle("windows.menu.rating", fallback: "评分")
        case .label: L10n.catalogueTitle("windows.menu.label", fallback: "色标")
        case .presets: L10n.catalogueTitle("windows.menu.presets", fallback: "预设与配方")
        case .snapshots: L10n.catalogueTitle("windows.menu.snapshots", fallback: "显影快照")
        case .ratio: L10n.catalogueTitle("windows.menu.ratio", fallback: "裁剪比例")
        case .guide: L10n.catalogueTitle("windows.menu.guide", fallback: "裁剪参考线")
        case .geometry: L10n.catalogueTitle("windows.menu.geometry", fallback: "拉直与旋转")
        case .film: L10n.catalogueTitle("windows.menu.film", fallback: "画幅与片基")
        case .filmKind: L10n.catalogueTitle("windows.menu.filmKind", fallback: "底片类型与锁定")
        case .rollFilmKind: L10n.catalogueTitle("windows.menu.rollFilmKind", fallback: "整卷胶片类型与型号")
        case .evenness: L10n.catalogueTitle("windows.menu.evenness", fallback: "统一整卷")
        case .move: L10n.catalogueTitle("windows.menu.move", fallback: "移动与拆分")
        case .fineTune: L10n.catalogueTitle("windows.menu.fineTune", fallback: "微调")
        case .masks: L10n.catalogueTitle("windows.menu.masks", fallback: "局部蒙版")
        case .correction: L10n.catalogueTitle("windows.menu.correction", fallback: "校正颜色与白点")
        case .trash: L10n.catalogueTitle("windows.menu.trash", fallback: "回收站")
        case .photoAlbums: L10n.catalogueTitle("windows.menu.photoAlbums", fallback: "相簿")
        case .secondDisplay: L10n.catalogueTitle("windows.menu.secondDisplay", fallback: "第二显示器")
        case .rollList: L10n.catalogueTitle("windows.menu.rollList", fallback: "胶卷列表")
        }
    }
}

package extension StudioCommand {
    /// AppKit and SwiftUI bring these along, each in its usual place.
    var comesWithMac: Bool {
        switch self {
        case .undo, .redo, .sidebar, .settings, .checkUpdates: true
        default: false
        }
    }

    var isDestructive: Bool {
        switch self {
        case .trash, .emptyTrash, .deletePreset, .deleteAlbum, .removeRoll, .deleteSnapshot, .deleteTemplate: true
        default: false
        }
    }
}

package extension LibraryStore {
    /// The roll of the previewed photo, otherwise the opened one.
    var rollInView: FilmRoll? {
        if let selectedAssetID, let place = location(of: selectedAssetID) { return rolls[place.roll] }
        return selectedSection == .roll ? activeRoll(selectedRollID) : nil
    }

    /// Lists are written out; a section without rows goes, separator and all.
    func rows(_ sections: [[StudioMenu.Item]]) -> [[StudioMenu.Item]] {
        sections.map { $0.flatMap(rows) }.filter { !$0.isEmpty }
    }

    private func rows(_ item: StudioMenu.Item) -> [StudioMenu.Item] {
        guard case .choices(let choices) = item else { return [item] }
        return switch choices {
        case .ratings: StudioOptions.ratings.map { .command(.rate($0)) }
        case .labels: StudioOptions.colorLabels.map { .command(.label($0)) }
        case .ratios: (filmRatios + StudioOptions.paperRatios).map { .command(.cropRatio($0)) }
        case .guides: CropGuide.allCases.map { .command(.cropGuide($0)) }
        case .orientations: StudioOptions.orientationPolicies.map { .roll(.rawPolicy($0)) }
        case .presets: builtInDevelopmentPresets.map { .command(.applyPreset($0.id)) }
        case .customPresets: customDevelopmentPresets.map { .command(.applyPreset($0.id)) }
        case .snapshots: selectedSnapshots.map { .command(.applySnapshot($0.id)) }
        // With a single one there is nothing to choose.
        case .displays: otherDisplays.count > 1 ? otherDisplays.map { .command(.secondDisplayOn($0.id)) } : []
        case .photoAlbums: photoAlbums.map { .command(.toggleAlbum($0.id)) }
        }
    }

    /// The check mark. Nil for a command that is not a state, or whose title
    /// already says so.
    func isOn(_ command: StudioCommand, source: StudioCommand.Source = .menu) -> Bool? {
        switch command {
        case .photoOnly: isPhotoOnly
        case .histogram: showHistogram
        case .clipping: showsClippingOverlay
        case .castView: isCastViewOn
        case .negativeHealth: showsNegativeHealth && canShowNegativeHealth
        case .densitometer: showsDensitometer
        case .secondDisplayOn(let id): (secondDisplay?.displayID ?? preferredDisplay?.id) == id
        case .secondDisplayContent(let content): secondDisplaySettings.content == content
        case .secondDisplayLock: secondDisplayLock != nil
        case .printerKeys: showsPrinterKeys
        case .testStrip: testStrip != nil
        case .consistency: showsConsistency
        case .lightGroups: showsLightGroups
        case .sharedRange: sharesRange(ofRoll: { if case .roll(let id) = source { id } else { nil } }())
        case .ownRange: ownRangeRefusal == nil && !leavesSharedRange
        case .overlay: showFilmAnalysisOverlay
        case .compareWipe: isComparing && comparison?.layout == .wipe
        case .compareSideBySide: isComparing && comparison?.layout == .sideBySide
        case .treatAsSlide, .treatAsNegative, .treatAsBlackAndWhite:
            if case .roll(let id) = source { rolls.first { $0.id == id }.map { $0.kind == command.filmKind } == true }
            else { selectedAsset.map { $0.filmKind == command.filmKind } == true }
        case .rate(let rating): selectedAsset?.rating == rating
        case .label(let label): selectedAsset?.colorLabel == label.rawValue
        case .cropRatio(let ratio): selectedAsset?.adjustments.crop?.preset == ratio
        case .cropGuide(let guide?): cropGuide == guide
        case .groupRolls(let grouping): rollGrouping == grouping
        case .toggleAlbum(let id): photoAlbums.first { $0.id == id }.map { album in
                if case .photo(let photo) = source, !selectedAssetIDs.contains(photo) { album.photos.contains(photo) } else { albumHoldsSelection(album) }
            } == true
        case .applyPreset(let id): activeDevelopmentPresetID == id
        case .applySnapshot(let id): activeSnapshotID == id
        case .rawPolicy(let policy):
            if case .roll(let id) = source { rolls.first { $0.id == id }?.resolvedRAWOrientationPolicy == policy } else { false }
        default: nil
        }
    }
}

package struct MenuAction {
    package let command: StudioCommand
    package let source: StudioCommand.Source
    package let title: String
    package let path: String
    package let shortcut: ShortcutSpec?
}

package extension LibraryStore {
    func menuActions(matching query: String, updatesEnabled: Bool = false,
                     inspector: Bool? = nil, filmstrip: Bool? = nil) -> [MenuAction] {
        var named: [MenuAction] = [], related: [MenuAction] = []
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let keys = menuShortcuts + workspaceShortcuts.filter { $0.scope == .workspace }
        func visit(_ sections: [[StudioMenu.Item]], path: String) {
            for item in rows(sections).joined() {
                let command: StudioCommand, source: StudioCommand.Source
                switch item {
                case .command(let action):
                    command = action
                    source = .menu
                case .roll(let action):
                    guard let roll = rollInView else { continue }
                    command = action
                    source = .roll(roll.id)
                case .submenu(let family, let children):
                    visit(children, path: path + " › " + family.title)
                    continue
                case .choices: continue
                }
                guard command != .palette, canPerform(command, source: source, updatesEnabled: updatesEnabled) else { continue }
                var name = title(for: command, source: source, inspectorVisible: inspector, filmstripVisible: filmstrip)
                if case .toggleAlbum = command { name = toggleAlbumTitle(command) }
                let shortcut = source == .menu ? keys.first { $0.command == command && $0.hasKey } : nil
                let row = MenuAction(command: command, source: source, title: name, path: path, shortcut: shortcut)
                if text.isEmpty || name.localizedCaseInsensitiveContains(text) { named.append(row) }
                else if path.localizedCaseInsensitiveContains(text) { related.append(row) }
            }
        }
        for menu in StudioMenu.all { visit(menu.sections, path: menu.id.title) }
        return named + related
    }

    /// Outside its submenu the name of an album does not say what happens.
    private func toggleAlbumTitle(_ command: StudioCommand) -> String {
        String(format: isOn(command) == true ? L10n.catalogueTitle("windows.album.take-from", fallback: "移出相簿“%@”")
            : L10n.catalogueTitle("windows.album.add-to", fallback: "加入相簿“%@”"), title(for: command))
    }
}
