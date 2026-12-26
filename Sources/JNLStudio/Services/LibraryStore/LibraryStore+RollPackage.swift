import Foundation

package extension LibraryStore {
    /// Writes one package beside the user's chosen export folder. The create
    /// operation is exclusive, so an existing archive is never replaced.
    func exportRollPackage(_ rollID: UUID) {
        guard let roll = activeRoll(rollID), !isBatchRunning,
              let folder = platform.choose(.exportFolder(nil)).first else { return }
        let name = roll.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "roll" : roll.name
        let filename = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "\\", with: "-") + ".jnlroll"
        let destination = folder.appendingPathComponent(filename)
        let looks = customColorLooks
        Task { [weak self] in
            do {
                try RollPackage.write(roll: roll, looks: looks, to: destination)
                self?.statusNotice = StudioMessage("studio.rollPackageExported", "已导出胶卷档案“%@”", destination.lastPathComponent)
            } catch {
                self?.alert = .failure(error)
            }
        }
    }
}
