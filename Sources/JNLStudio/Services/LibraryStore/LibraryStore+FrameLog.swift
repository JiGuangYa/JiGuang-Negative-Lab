import Foundation
import JNLCore

/// The table with the exposure notes of a roll. The notes themselves belong
/// to the photos and are saved with the library.
package struct FrameLogSession: Equatable, Sendable {
    package let rollID: UUID
    package fileprivate(set) var numbering: FrameNumbering
    /// Answers the last action. Other notices stay behind the panel.
    package fileprivate(set) var notice: StudioMessage?
    package fileprivate(set) var isWarning = false
}

/// One exposure with the texts of its notes, in the order of `FrameRecordField`.
package struct FrameLogRow: Codable, Equatable, Identifiable, Sendable {
    package let id: UUID
    package let position: Int
    package let filename: String
    package let values: [String]
}

package extension FrameRecordField {
    var title: String {
        let fallback = switch self {
        case .number: "帧号"
        case .date: "拍摄日期"
        case .aperture: "光圈"
        case .shutter: "快门"
        case .lens: "镜头"
        case .place: "地点"
        case .note: "备注"
        }
        return L10n.catalogueTitle("record." + rawValue, fallback: fallback)
    }

    /// Shows how little has to be typed.
    var example: String {
        let fallback = switch self {
        case .number: "12"
        case .date: "2026-10-03 14:20"
        case .aperture: "2.8"
        case .shutter: "125 或 2\""
        case .lens: "与本卷相同"
        case .place: "例如 京都 鸭川"
        case .note: "例如 逆光，加一档"
        }
        return L10n.catalogueTitle("record.\(rawValue).example", fallback: fallback)
    }
}

package extension LibraryStore {
    /// The number noted for the frame, else its place on the roll.
    func frameLabel(of asset: FilmAsset) -> String? {
        asset.record?.number ?? frameNumber(of: asset).map(String.init)
    }

    /// The light the selected photo was exposed for, at the speed of its roll.
    var selectedExposureValue: String? {
        guard let asset = selectedAsset, let value = asset.record?.exposureValue(iso: selectedAssetRoll?.ratedISO) else { return nil }
        let rounded = (value * 10).rounded() / 10
        return "EV " + (rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded))
    }

    var canEditRecords: Bool {
        !isLibraryWriteProtected && !isBatchRunning && selectedSection != .trash
    }

    /// Roll by roll, and along the film within a roll.
    func sortedByFrameNumber(_ assets: [FilmAsset]) -> [FilmAsset] {
        var places = [UUID: (roll: Int, order: Double, copy: Int)]()
        for (index, roll) in rolls.enumerated() {
            var positions = [UUID: Int]()
            for asset in roll.assets {
                let position = positions[asset.familyID] ?? positions.count + 1
                positions[asset.familyID] = position
                places[asset.id] = (index, asset.record?.numberOrder ?? Double(position), asset.copyIndex ?? 0)
            }
        }
        return assets.sorted { left, right in
            guard let a = places[left.id], let b = places[right.id] else { return false }
            return a == b ? filenameSortsBefore(left, right) : a < b
        }
    }

    // MARK: Table

    func canShowFrameLog(ofRoll id: UUID? = nil) -> Bool {
        let roll = id.map { id in rolls.first { $0.id == id } } ?? rollInView
        return selectedSection != .trash && roll?.assets.contains { $0.trashedAt == nil } == true
    }

    func showFrameLog(ofRoll id: UUID? = nil) {
        guard canShowFrameLog(ofRoll: id), let roll = id ?? rollInView?.id else { return }
        finishSpatialEditing(silent: true)
        frameLog = FrameLogSession(rollID: roll, numbering: FrameNumbering())
        // Continue the numbers the roll has.
        if let first = frameLogRows.first?.values.first.flatMap(FrameRecord.order), first >= 0 {
            let last = frameLogRows.last?.values.first.flatMap(FrameRecord.order)
            frameLog?.numbering = FrameNumbering(start: Int(first), isDescending: (last ?? first) < first)
        }
    }

    func endFrameLog() { frameLog = nil }

    /// One representative of every exposure, in the order of the roll.
    private func exposures(of rollID: UUID) -> [FilmAsset] {
        guard let roll = rolls.first(where: { $0.id == rollID }) else { return [] }
        var seen = Set<UUID>()
        return roll.assets.filter { $0.trashedAt == nil && seen.insert($0.familyID).inserted }
    }

    var frameLogRows: [FrameLogRow] {
        guard let frameLog else { return [] }
        return exposures(of: frameLog.rollID).enumerated().map { index, asset in
            FrameLogRow(id: asset.id, position: index + 1, filename: asset.filename, values: FrameRecordField.allCases.map { asset.record?.text($0) ?? "" })
        }
    }

    // MARK: Editing

    /// Writes one note of the photos and all of their virtual copies. Returns
    /// false, and changes nothing, if the text cannot be understood.
    @discardableResult
    func setRecord(_ field: FrameRecordField, _ text: String, for ids: Set<UUID>) -> Bool {
        guard canEditRecords else { return false }
        var parsed = FrameRecord()
        guard parsed.set(field, text) else {
            let shown = FrameRecord.clean(text, limit: 40)
            report(StudioMessage("record.unreadable", "看不懂“%@”，已保留原来的%@", shown, field.title, keys: ["1": "record." + field.rawValue]), isWarning: true)
            return false
        }
        change(ids) { $0.copy(field, from: parsed) }
        return true
    }

    /// The inspector writes to the whole selection. A frame number belongs to
    /// one frame only.
    func setSelectedRecord(_ field: FrameRecordField, _ text: String) {
        guard let selectedAssetID else { return }
        setRecord(field, text, for: field == .number ? [selectedAssetID] : effectiveSelectionIDs)
    }

    /// Keep individual exposure times and any other days already recorded.
    func fillMissingDates(_ text: String) {
        guard let frameLog, canEditRecords, activeRoll(frameLog.rollID) != nil else { return }
        var record = FrameRecord()
        guard record.set(.date, text), record.exposedAt?.count == 10 else {
            report(StudioMessage("record.dayOnly", "请输入日期，例如 2026-10-03。"), isWarning: true)
            return
        }
        let blank = exposures(of: frameLog.rollID).filter { $0.record?.exposedAt == nil }
        guard !blank.isEmpty else {
            report(StudioMessage("record.datesComplete", "本卷已填好所有拍摄日期"))
            return
        }
        change(Set(blank.map(\.id))) { $0.exposedAt = record.exposedAt }
    }

    /// Repeats a note on all frames behind this one. Frame numbers continue.
    func fillRecords(_ field: FrameRecordField, from id: UUID) {
        guard let frameLog else { return }
        let frames = exposures(of: frameLog.rollID)
        guard let index = frames.firstIndex(where: { $0.id == id }), index + 1 < frames.count else { return }
        let following = frames[(index + 1)...]
        if field == .number {
            guard let start = frames[index].record?.numberOrder, start >= 0 else { return }
            let numbering = FrameNumbering(start: Int(start), isDescending: frameLog.numbering.isDescending)
            write(numbering.numbers(count: following.count + 1).dropFirst(), to: Array(following))
        } else {
            let source = frames[index].record ?? FrameRecord()
            change(Set(following.map(\.id))) { $0.copy(field, from: source) }
        }
    }

    func numberFrames(_ numbering: FrameNumbering) {
        guard let frameLog else { return }
        self.frameLog?.numbering = numbering
        let frames = exposures(of: frameLog.rollID)
        write(numbering.numbers(count: frames.count)[...], to: frames)
    }

    private func write(_ numbers: ArraySlice<String?>, to frames: [FilmAsset]) {
        var records = [UUID: FrameRecord]()
        for (asset, number) in zip(frames, numbers) {
            var record = asset.record ?? FrameRecord()
            record.set(.number, number ?? "")
            records[asset.familyID] = record
        }
        save(records)
    }

    private func change(_ ids: Set<UUID>, _ mutation: (inout FrameRecord) -> Void) {
        var records = [UUID: FrameRecord]()
        for asset in ids.compactMap(asset(withID:)) {
            var record = asset.record ?? FrameRecord()
            mutation(&record)
            records[asset.familyID] = record
        }
        save(records)
    }

    /// Returns how many exposures changed.
    @discardableResult
    private func save(_ records: [UUID: FrameRecord], notice: StudioMessage? = nil) -> Int {
        func stored(_ record: FrameRecord) -> FrameRecord? { record.isEmpty ? nil : record }
        let affected = allAssets.filter { asset in
            records[asset.familyID].map { stored($0) != asset.record } == true
        }
        guard canEditRecords, !affected.isEmpty, libraryWriter.canWrite(),
              registerUndo(L10n.catalogueTitle("record.edit", fallback: "编辑拍摄记录")) else {
            if let notice { report(notice) }
            return 0
        }
        for asset in affected { mutateAsset(asset.id) { $0.record = records[$0.familyID].flatMap(stored) } }
        saveLibrary()
        let count = Set(affected.map(\.familyID)).count
        report(notice ?? (count == 1
            ? StudioMessage("record.saved", "已更新拍摄记录")
            : StudioMessage("record.savedMany", "已更新 %@ 格的拍摄记录", count)))
        return count
    }

    private func report(_ message: StudioMessage, isWarning: Bool = false) {
        if frameLog != nil {
            frameLog?.notice = message
            frameLog?.isWarning = isWarning
        } else {
            statusNotice = message
        }
    }

    // MARK: Tables from other apps

    func importFrameLog() {
        guard frameLog != nil, canEditRecords, let url = platform.choose(.importFrameLog).first else { return }
        importFrameLog(from: url)
    }

    /// Rows find their frame by its number. Rows without one follow the order
    /// of the film.
    func importFrameLog(from url: URL) {
        guard let frameLog else { return }
        let log: FrameLog
        do {
            log = try FrameLog(text: Self.tableText(url))
        } catch FrameLog.Failure.noColumns {
            return report(StudioMessage("record.noColumns", "表格里没有找到光圈、快门、日期等列。第一行需要写列名。"), isWarning: true)
        } catch FrameLog.Failure.noRows {
            return report(StudioMessage("record.noRows", "表格里没有拍摄记录"), isWarning: true)
        } catch {
            return report(StudioMessage("record.importFailed", "无法读取表格：") + .failure(error), isWarning: true)
        }
        let frames = exposures(of: frameLog.rollID)
        var byNumber = [String: FilmAsset]()
        for (index, asset) in frames.enumerated() {
            let number = asset.record?.number ?? String(index + 1)
            if byNumber[number] == nil { byNumber[number] = asset }
        }
        var records = [UUID: FrameRecord](), unmatched = 0
        for (index, row) in log.records.enumerated() {
            let asset = row.number.map { byNumber[$0] } ?? (index < frames.count ? frames[index] : nil)
            guard let asset else {
                unmatched += 1
                continue
            }
            var record = records[asset.familyID] ?? asset.record ?? FrameRecord()
            record.merge(row)
            records[asset.familyID] = record
        }
        var notice = StudioMessage("record.imported", "已读入 %@ 格的拍摄记录", records.count)
        if unmatched > 0 { notice += StudioMessage("record.unmatched", "，%@ 行在本卷找不到对应的帧号", unmatched) }
        if log.unreadable > 0 { notice += StudioMessage("record.skipped", "，%@ 个格子看不懂，已跳过", log.unreadable) }
        save(records, notice: notice)
        self.frameLog?.isWarning = unmatched > 0 || log.unreadable > 0
    }

    /// Spreadsheets also write UTF-16, and Chinese ones GB 18030.
    private static func tableText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        guard data.count <= 8 << 20 else { throw CocoaError(.fileReadTooLarge) }
        if data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff]), let text = String(data: data, encoding: .utf16) { return text }
        if let text = String(data: data, encoding: .utf8) { return text }
        #if canImport(Darwin)
        let chinese = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        if let text = String(data: data, encoding: chinese) { return text }
        #endif
        guard let text = String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        return text
    }

    func exportFrameLog() {
        guard let frameLog, let roll = rolls.first(where: { $0.id == frameLog.rollID }) else { return }
        let name = ExportFilenameTemplate.render("{roll}", values: ["roll": roll.name])
        guard let url = platform.choose(.exportFrameLog(name + ".csv")).first else { return }
        exportFrameLog(to: url)
    }

    func exportFrameLog(to url: URL) {
        let rows = frameLogRows
        let titles = FrameRecordField.allCases.map(\.title) + [L10n.catalogueTitle("record.file", fallback: "文件名")]
        // The table can be read again, so every frame needs its number.
        let table = rows.map { row in
            [row.values[0].isEmpty ? String(row.position) : row.values[0]] + row.values.dropFirst() + [row.filename]
        }
        do {
            try Data(FrameLog.table(titles: titles, rows: table).utf8).write(to: url, options: .atomic)
            report(StudioMessage("record.exported", "已导出 %@", url.lastPathComponent))
        } catch {
            report(StudioMessage("record.exportFailed", "无法写入表格：") + .failure(error), isWarning: true)
        }
    }
}
