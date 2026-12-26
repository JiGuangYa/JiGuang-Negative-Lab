import Foundation
import JNLCore

package extension ProcessingField {
    var title: String {
        let fallback = switch self {
        case .sleeve: L10n.text("底片编号")
        case .date: L10n.text("冲洗日期")
        case .process: L10n.text("冲洗工艺")
        case .developer: L10n.text("显影液与稀释")
        case .time: L10n.text("时间")
        case .temperature: L10n.text("温度")
        case .push: L10n.text("迫冲")
        case .lab: L10n.text("冲洗店")
        }
        return L10n.catalogueTitle("processing." + rawValue, fallback: fallback)
    }

    var example: String {
        let fallback = switch self {
        case .sleeve: "2026-014"
        case .date: "2026-10-03"
        case .process: "C-41"
        case .developer: "Rodinal 1+50"
        case .time: "9:30"
        case .temperature: "20"
        case .push: "+1 2/3"
        case .lab: L10n.text("店名或自己冲洗")
        }
        return L10n.catalogueTitle("processing.\(rawValue).example", fallback: fallback)
    }

    /// Shops and developers repeat from roll to roll.
    var offersEarlierEntries: Bool { self == .process || self == .developer || self == .lab }

    fileprivate func unreadable(_ text: String) -> StudioMessage {
        switch self {
        case .date: StudioMessage("processing.unreadable.date", "看不懂“%@”，已保留原来的冲洗日期。可以写 2026-10-03", text)
        case .time: StudioMessage("processing.unreadable.time", "看不懂“%@”，已保留原来的时间。可以写 9:30 或 9.5（分钟）", text)
        case .temperature: StudioMessage("processing.unreadable.temperature", "看不懂“%@”，已保留原来的温度。可以写 20 或 68F", text)
        default: StudioMessage("processing.unreadable.push", "看不懂“%@”，已保留原来的迫冲。可以写 -3 到 +5 档，以三分之一档为单位，例如 +1 2/3", text)
        }
    }
}

package extension LibraryStore {
    /// Writes one entry. Returns false, and changes nothing, if the text
    /// cannot be understood.
    @discardableResult
    func setProcessing(_ field: ProcessingField, _ text: String, for rollID: UUID) -> Bool {
        guard let roll = rolls.first(where: { $0.id == rollID }) else { return false }
        var record = roll.processing ?? ProcessingRecord()
        guard record.set(field, text) else {
            statusNotice = field.unreadable(FrameRecord.clean(text, limit: 40))
            return false
        }
        saveProcessing(record, for: rollID, notice: StudioMessage("processing.saved", "已更新冲洗记录"))
        return true
    }

    /// The roll before this one that has something to add to its record.
    func processingSource(for rollID: UUID) -> FilmRoll? {
        guard let index = rolls.firstIndex(where: { $0.id == rollID }) else { return nil }
        let roll = rolls[index], record = roll.processing ?? ProcessingRecord()
        // Rolls may have been moved about since they were imported.
        let earlier = rolls.enumerated().filter { $1.removedAt == nil && ($1.createdAt, $0) < (roll.createdAt, index) }
            .sorted { ($0.element.createdAt, $0.offset) > ($1.element.createdAt, $1.offset) }.map(\.element)
        guard let source = earlier.first(where: { $0.processing.map { ProcessingRecord().filled(from: $0).isEmpty } == false }),
              let known = source.processing, record.filled(from: known) != record else { return nil }
        return source
    }

    func repeatProcessing(for rollID: UUID) {
        guard let source = processingSource(for: rollID), let known = source.processing,
              let roll = rolls.first(where: { $0.id == rollID }) else { return }
        saveProcessing((roll.processing ?? ProcessingRecord()).filled(from: known), for: rollID,
                       notice: StudioMessage("processing.repeated", "已沿用“%@”的冲洗记录", source.name))
    }

    /// Earlier entries, the most frequent first.
    func processingEntries(_ field: ProcessingField) -> [String] {
        guard field.offersEarlierEntries else { return [] }
        let usual = field == .process ? ProcessingRecord.colourProcesses + [L10n.catalogueTitle("processing.process.blackAndWhite", fallback: "黑白")] : []
        return Dictionary(grouping: activeRolls.compactMap { $0.processing?[field] } + usual, by: { $0 })
            .sorted { $0.value.count != $1.value.count ? $0.value.count > $1.value.count : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map(\.key)
    }

    private func saveProcessing(_ record: ProcessingRecord, for rollID: UUID, notice: StudioMessage) {
        let stored = record.isEmpty ? nil : record
        guard canEditRecords, let index = rolls.firstIndex(where: { $0.id == rollID }), rolls[index].processing != stored,
              libraryWriter.canWrite(),
              registerUndo(L10n.catalogueTitle("processing.edit", fallback: "编辑冲洗记录")) else { return }
        rolls[index].processing = stored
        saveLibrary()
        statusNotice = notice
    }
}
