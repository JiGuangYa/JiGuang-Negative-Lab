import Foundation
import JNLCore

/// Export settings with a name, to be used again.
package struct ExportPlan: Codable, Equatable, Identifiable, Sendable {
    package var id: UUID
    package var name: String
    package var recipe: ExportRecipe

    package init(id: UUID = UUID(), name: String, recipe: ExportRecipe) {
        self.id = id
        self.name = name
        self.recipe = recipe
    }

    package static let nameLimit = 60

    /// Reads the same in every language.
    package static func suggestedName(for recipe: ExportRecipe) -> String {
        let recipe = recipe.normalized
        var parts = [recipe.isLinearDNG ? "DNG" : recipe.format.rawValue.uppercased()]
        if recipe.isFlatMaster { parts.insert(L10n.catalogueTitle("windows.export.flatMaster", fallback: "平光母片"), at: 0) }
        if recipe.format == .tiff { parts.append("\(recipe.bitDepth.rawValue)-bit") }
        if let edge = recipe.maxLongEdge { parts.append("\(edge) px") }
        if let print = recipe.printSize { parts.append(print.title) }
        return parts.joined(separator: " ")
    }
}

package struct ExportPlans: Codable, Equatable, Sendable {
    package var plans: [ExportPlan]
    /// Plans that go along with the settings in the export panel.
    package var selected: [UUID]
    /// Every plan writes into a folder with its name.
    package var usesSubfolders: Bool
    package var usesRollFolders: Bool?

    package static let limit = 24

    package init(plans: [ExportPlan], selected: [UUID] = [], usesSubfolders: Bool = true) {
        self.plans = plans
        self.selected = selected
        self.usesSubfolders = usesSubfolders
    }

    /// Two that almost everybody needs, to show what a plan is.
    package static var starters: ExportPlans {
        var sharing = ExportRecipe.standardJPEG
        sharing.maxLongEdge = 2_048
        return ExportPlans(plans: [.archivalTIFF, sharing].map { ExportPlan(name: ExportPlan.suggestedName(for: $0), recipe: $0) })
    }

    package var active: [ExportPlan] { plans.filter { selected.contains($0.id) } }

    package var normalized: ExportPlans {
        var value = self, seen = Set<UUID>()
        value.plans = plans.filter { seen.insert($0.id).inserted }.prefix(Self.limit).map {
            ExportPlan(id: $0.id, name: String($0.name.prefix(ExportPlan.nameLimit)), recipe: $0.recipe.normalizedDraft)
        }
        value.selected = value.plans.map(\.id).filter(selected.contains)
        return value
    }
}

package extension LibraryStore {
    static let exportPlansDefaultsKey = "JNLExportPlans"

    internal static func storedExportPlans(_ defaults: UserDefaults) -> ExportPlans {
        defaults.data(forKey: exportPlansDefaultsKey)
            .flatMap { try? JSONDecoder().decode(ExportPlans.self, from: $0).normalized } ?? .starters
    }

    var usesRollFolders: Bool {
        get { exportPlans.usesRollFolders == true }
        set { exportPlans.usesRollFolders = newValue ? true : nil }
    }

    var exportRollCount: Int {
        Set(exportDraftAssets.compactMap { location(of: $0.id)?.roll }).count
    }

    /// Resolve names in sidebar order, independently of the selected subset or sort.
    /// Reserve names used by earlier exports first, including those of a plan.
    internal func rollFolderNames(in root: URL) -> [UUID: String] {
        var names = [UUID: String](), used = Set<String>()
        let components = root.standardizedFileURL.pathComponents
        let rolls = activeRolls
        func base(_ roll: FilmRoll) -> String {
            let clean = ExportFilenameTemplate.sanitizedComponent(roll.name)
            return clean.isEmpty ? "JNL" : clean
        }
        for roll in rolls {
            let stem = base(roll)
            for asset in roll.assets {
                guard let url = asset.lastExport?.url else { continue }
                let path = url.standardizedFileURL.pathComponents
                guard path.starts(with: components), path.count >= components.count + 2 else { continue }
                let name = path[components.count]
                let suffix = name.dropFirst(stem.count + 2).dropLast()
                guard name == stem || (name.hasPrefix(stem + " (") && name.hasSuffix(")") && (Int(suffix) ?? 0) > 1),
                      used.insert(name.lowercased()).inserted else { continue }
                names[roll.id] = name
                break
            }
        }
        for roll in rolls where names[roll.id] == nil {
            let stem = base(roll)
            var name = stem, n = 2
            while !used.insert(name.lowercased()).inserted { name = "\(stem) (\(n))"; n += 1 }
            names[roll.id] = name
        }
        return names
    }

    /// Files the export panel will write.
    var exportDraftFileCount: Int {
        let count = 1 + exportPlans.active.count
        return exportDraftAssets.count * count - skippedMasterCount(for: exportRecipe) * masterPlanCount(for: exportRecipe)
    }

    internal func masterPlanCount(for recipe: ExportRecipe) -> Int {
        (recipe.isNegativeMaster ? 1 : 0) + exportPlans.active.filter { $0.recipe.isNegativeMaster }.count
    }

    /// Count each photo once, even if several plans request a master.
    func skippedMasterCount(for recipe: ExportRecipe, in photos: [FilmAsset]? = nil) -> Int {
        guard masterPlanCount(for: recipe) > 0 else { return 0 }
        return (photos ?? exportDraftAssets).count { !$0.canExportMaster }
    }

    func selectExportPlan(_ id: UUID, _ isSelected: Bool) {
        guard exportPlans.plans.contains(where: { $0.id == id }) else { return }
        var plans = exportPlans
        plans.selected = plans.selected.filter { $0 != id } + (isSelected ? [id] : [])
        exportPlans = plans.normalized
    }

    func saveExportPlanWithPrompt(_ recipe: ExportRecipe) {
        guard exportPlans.plans.count < ExportPlans.limit else {
            alert = StudioMessage("studio.planLimit", "最多可以保存 %@ 个导出方案。", ExportPlans.limit)
            return
        }
        platform.prompt(.init(
            kind: .saveExportPlan,
            title: StudioMessage("studio.savePlan", "存储导出方案"),
            message: StudioMessage("studio.savePlanHint", "格式、尺寸、色域、文件名、留白和元数据都会一并记住。"),
            accept: StudioMessage("studio.save", "存储"),
            initialText: .literal(uniquePlanName(ExportPlan.suggestedName(for: recipe)))
        )) { [weak self] input in
            guard let self, let input else { return }
            saveExportPlan(input, recipe)
        }
    }

    func saveExportPlan(_ name: String, _ recipe: ExportRecipe) {
        let name = Self.planName(name)
        guard !name.isEmpty, exportPlans.plans.count < ExportPlans.limit else { return }
        let plan = ExportPlan(name: uniquePlanName(name), recipe: recipe.normalizedDraft)
        exportPlans.plans.append(plan)
        statusNotice = StudioMessage("studio.savedPlan", "已存储导出方案“%@”", plan.name)
    }

    /// Gives a plan the settings that are in the panel now.
    func updateExportPlan(_ id: UUID, _ recipe: ExportRecipe) {
        guard let index = exportPlans.plans.firstIndex(where: { $0.id == id }) else { return }
        exportPlans.plans[index].recipe = recipe.normalizedDraft
        statusNotice = StudioMessage("studio.updatedPlan", "已更新导出方案“%@”", exportPlans.plans[index].name)
    }

    func renameExportPlanWithPrompt(_ id: UUID) {
        guard let plan = exportPlans.plans.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .renameExportPlan,
            title: StudioMessage("studio.renamePlan", "重命名导出方案"),
            accept: StudioMessage("studio.rename", "重命名"),
            initialText: .literal(plan.name)
        )) { [weak self] input in
            guard let self, let input else { return }
            let name = Self.planName(input)
            guard !name.isEmpty, let index = exportPlans.plans.firstIndex(where: { $0.id == id }) else { return }
            exportPlans.plans[index].name = uniquePlanName(name, except: id)
        }
    }

    func deleteExportPlanWithConfirmation(_ id: UUID) {
        guard let plan = exportPlans.plans.first(where: { $0.id == id }) else { return }
        platform.prompt(.init(
            kind: .deleteExportPlan,
            title: StudioMessage("studio.deletePlan", "删除导出方案“%@”？", plan.name),
            message: StudioMessage("studio.deletePlanHint", "已经导出的文件不受影响。"),
            accept: StudioMessage("studio.delete", "删除"),
            warning: true
        )) { [weak self] input in
            guard let self, input != nil else { return }
            var plans = exportPlans
            plans.plans.removeAll { $0.id == id }
            exportPlans = plans.normalized
        }
    }

    private static func planName(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(ExportPlan.nameLimit))
    }

    /// The names become folders, so two plans never share one.
    private func uniquePlanName(_ base: String, except id: UUID? = nil) -> String {
        func folder(_ name: String) -> String { ExportFilenameTemplate.sanitizedComponent(name).lowercased() }
        let taken = Set(exportPlans.plans.filter { $0.id != id }.map { folder($0.name) })
        var name = base, number = 2
        while taken.contains(folder(name)) {
            name = "\(base) \(number)"
            number += 1
        }
        return name
    }

    /// Where the files of a plan go. nil stands for the settings of the panel.
    internal func exportFolder(for plan: ExportPlan?, in folder: URL) -> URL {
        guard let plan, exportPlans.usesSubfolders else { return folder }
        let name = ExportFilenameTemplate.sanitizedComponent(plan.name)
        return name.isEmpty ? folder : folder.appendingPathComponent(name, isDirectory: true)
    }
}
