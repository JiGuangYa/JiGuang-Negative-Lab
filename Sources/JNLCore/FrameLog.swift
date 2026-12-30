import Foundation

/// A table of exposure notes, as a notebook app or spreadsheet writes it.
public struct FrameLog: Equatable, Sendable {
    package static let importExtensions = ["csv", "tsv", "txt", "gpx"]
    package static let maximumBytes = 8 << 20
    package static let maximumRecords = 50_000

    public let records: [FrameRecord]
    /// Index before discarding bad rows. An invalid frame must never shift
    /// the next unnumbered exposure into its place.
    package let positions: [Int]
    /// The columns JNL understood, in the order of `FrameRecordField`.
    public let fields: [FrameRecordField]
    /// Cells that hold something other than their column promises.
    public let unreadable: Int

    public enum Failure: Error, Equatable, Sendable {
        /// No line names at least one known column besides the frame.
        case noColumns
        case noRows
        case malformed
        case tooLarge
    }

    private enum Column: Hashable {
        case field(FrameRecordField)
        case time
        case focalLength
    }

    private static let titles: [(Column, [String])] = [
        (.field(.number), ["frame", "frameno", "framenumber", "framenr", "no", "nr", "number", "exposure", "exposureno", "exposurenumber",
                           "shot", "shotno", "shotnumber", "picture", "photo", "帧", "帧号", "张", "张号", "张数", "序号", "编号", "格", "格号", "画格", "底片号", "№", "格號", "コマ番号"]),
        (.field(.date), ["date", "datetime", "dateandtime", "datetaken", "dateexposed", "taken", "takenat", "takenon", "timestamp", "captured", "capturedate", "capturetime",
                         "日期", "拍摄日期", "拍摄时间", "日期时间", "日期和时间", "拍攝日期", "撮影日", "exposedat", "datetimeoriginal"]),
        (.time, ["time", "timetaken", "时间", "时刻"]),
        (.field(.aperture), ["aperture", "f", "fstop", "fstops", "fnumber", "fno", "av", "光圈", "光圈值", "絞り"]),
        (.field(.shutter), ["shutter", "shutterspeed", "speed", "exposuretime", "tv", "快门", "快门速度", "曝光时间", "速度", "快門", "シャッター速度"]),
        (.field(.lens), ["lens", "lensname", "lensmodel", "objective", "镜头", "镜头型号", "鏡頭", "レンズ"]),
        (.focalLength, ["focallength", "focal", "焦距"]),
        (.field(.place), ["place", "location", "locationname", "address", "where", "spot", "地点", "位置", "拍摄地点", "地址", "地點", "場所"]),
        (.field(.note), ["note", "notes", "comment", "comments", "remark", "remarks", "description", "caption", "subject", "title", "memo",
                         "备注", "说明", "注释", "描述", "主题", "内容", "标题", "備註", "メモ"])
    ]

    private static func column(_ title: String) -> Column? {
        let key = String(title.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0) || $0 == "№"
        }.map(Character.init))
        if key.isEmpty { return title.trimmingCharacters(in: .whitespaces) == "#" ? .field(.number) : nil }
        return titles.first { $0.1.contains(key) }?.0
    }

    public init(text: String) throws {
        guard text.utf8.count <= Self.maximumBytes else { throw Failure.tooLarge }
        let table = try Self.cells(text)
        guard let (start, columns) = Self.header(of: table) else { throw Failure.noColumns }
        let body = table[(start + 1)...].filter { $0.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard !body.isEmpty else { throw Failure.noRows }
        guard body.count <= Self.maximumRecords else { throw Failure.tooLarge }
        let dayFirst = Self.isDayFirst(body, columns)
        var records = [FrameRecord](), unreadable = 0
        var positions = [Int]()
        for (position, cells) in body.enumerated() {
            try Task.checkCancellation()
            var invalidNumber = false
            var record = FrameRecord()
            var time = "", focalLength = ""
            for (column, cell) in zip(columns, cells) {
                let value = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let column, !value.isEmpty, !["-", "—", "n/a", "null"].contains(value.lowercased()) else { continue }
                switch column {
                case .time: time = value
                case .focalLength: focalLength = value
                case .field(.date): break
                case .field(let field):
                    if !record.set(field, value) {
                        unreadable += 1
                        if field == .number { invalidNumber = true }
                    }
                }
            }
            if let index = columns.firstIndex(of: .field(.date)), index < cells.count {
                let value = cells[index].trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty, !record.set(.date, value + (time.isEmpty ? "" : " " + time), dayFirst: dayFirst) { unreadable += 1 }
            }
            if record.lens == nil, !focalLength.isEmpty {
                record.set(.lens, focalLength.allSatisfy { $0.isNumber || $0 == "." } ? focalLength + "mm" : focalLength)
            }
            if !invalidNumber, !record.isEmpty {
                records.append(record)
                positions.append(position)
            }
        }
        guard !records.isEmpty else { throw Failure.noRows }
        self.records = records
        self.positions = positions
        self.unreadable = unreadable
        fields = FrameRecordField.allCases.filter { field in records.contains { !$0.text(field).isEmpty } }
    }

    /// Notebook apps put the camera and the film above the table.
    private static func header(of table: [[String]]) -> (Int, [Column?])? {
        for (index, row) in table.prefix(40).enumerated() {
            var seen = Set<Column>()
            var columns = [Column?]()
            for title in row {
                let column = Self.column(title)
                columns.append(column.flatMap { seen.insert($0).inserted ? $0 : nil })
            }
            // A number alone says nothing about an exposure.
            seen.remove(.field(.number))
            if !seen.isEmpty, row.count == 1 || columns.compactMap({ $0 }).count >= 2 { return (index, columns) }
        }
        return nil
    }

    /// 03/10/2026 alone could be either; 13/10/2026 in the same column cannot.
    private static func isDayFirst(_ rows: [[String]], _ columns: [Column?]) -> Bool {
        guard let index = columns.firstIndex(of: .field(.date)) else { return false }
        return rows.contains { row in
            guard index < row.count else { return false }
            let first = row[index].trimmingCharacters(in: .whitespaces).prefix { $0.isNumber }
            return first.count <= 2 && (Int(first) ?? 0) > 12
        }
    }

    /// The mark that divides the widest of the first lines.
    private static func separator(of text: String) -> Character {
        var counts: [Character: Int] = [:]
        var current: [Character: Int] = [:]
        var quoted = false, atStart = true, lines = 0
        for c in text {
            if c == "\"", quoted || atStart { quoted.toggle() }
            if quoted { continue }
            if c.isNewline {
                current.removeAll(keepingCapacity: true)
                lines += 1
                if lines == 20 { break }
                atStart = true
            } else if c == "," || c == ";" || c == "\t" {
                current[c, default: 0] += 1
                counts[c] = max(counts[c, default: 0], current[c, default: 0])
                atStart = true
            } else if !c.isWhitespace && c != "\"" { atStart = false }
        }
        var best: Character = ","
        for mark: Character in [";", "\t"] where (counts[mark] ?? 0) > (counts[best] ?? 0) { best = mark }
        return best
    }

    /// Splits a table with commas, semicolons or tabs, and quoted cells.
    static func cells(_ source: String) throws -> [[String]] {
        var text = source
        if text.first == "\u{feff}" { text.removeFirst() }
        let separator = Self.separator(of: text)
        var rows = [[String]](), row = [String](), cell = "", quoted = false
        var characters = text.makeIterator(), pending: Character?
        var cells = 0
        while let character = pending ?? characters.next() {
            pending = nil
            if quoted {
                if character == "\"" {
                    pending = characters.next()
                    if pending == "\"" {
                        cell.append("\"")
                        pending = nil
                    } else {
                        quoted = false
                    }
                } else {
                    cell.append(character)
                }
            } else if character == "\"", cell.allSatisfy(\.isWhitespace) {
                cell = ""
                quoted = true
            } else if character == separator {
                cells += 1
                guard cells <= 500_000, row.count < 256 else { throw Failure.tooLarge }
                row.append(cell)
                cell = ""
            } else if character.isNewline {
                try Task.checkCancellation()
                guard rows.count <= Self.maximumRecords + 40 else { throw Failure.tooLarge }
                row.append(cell)
                rows.append(row)
                row = []
                cell = ""
            } else {
                cell.append(character)
            }
        }
        guard !quoted else { throw Failure.malformed }
        if !cell.isEmpty || !row.isEmpty { rows.append(row + [cell]) }
        return rows
    }

    /// The same table again, for a spreadsheet or another app.
    public static func table(titles: [String], rows: [[String]]) -> String {
        func quote(_ cell: String) -> String {
            guard cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return cell }
            return "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        // Excel only recognises UTF-8 by its byte order mark.
        return "\u{feff}" + ([titles] + rows).map { $0.map(quote).joined(separator: ",") + "\r\n" }.joined()
    }
}
