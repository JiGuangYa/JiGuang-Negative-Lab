import Testing
@testable import JNLCore

struct FrameRecordTests {
    private func parse(_ field: FrameRecordField, _ text: String, dayFirst: Bool = false) -> String? {
        var record = FrameRecord()
        return record.set(field, text, dayFirst: dayFirst) ? record.text(field) : nil
    }

    @Test(arguments: [
        ("125", "1/125"), ("1/125", "1/125"), ("1/125s", "1/125"), ("1/125 秒", "1/125"), ("1/12.5", "1/12.5"), ("1", "1 s"), ("2\"", "2 s"),
        ("2s", "2 s"), ("2 秒", "2 s"), ("0.5", "1/2"), ("0.004", "1/250"), ("0.8s", "0.8 s"), ("2.5", "2.5 s"), ("1m30s", "90 s"),
        ("1'30\"", "90 s"), ("２ｓ", "2 s"), ("b", "B"), ("Bulb", "B"), ("T", "T"), ("60", "1/60"), ("1/60 sec", "1/60")
    ])
    func shutterSpeedsReadLikeTheDial(text: String, expected: String) {
        #expect(parse(.shutter, text) == expected)
    }

    @Test(arguments: [
        ("2.8", "f/2.8"), ("f2.8", "f/2.8"), ("F/8", "f/8"), ("ƒ/1.4", "f/1.4"), ("1:3,5", "f/3.5"), ("f 5.6", "f/5.6"), ("ｆ１１", "f/11"), ("8.0", "f/8")
    ])
    func aperturesReadHoweverTheyAreWritten(text: String, expected: String) {
        #expect(parse(.aperture, text) == expected)
    }

    @Test(arguments: [
        ("2026-10-03", "2026-10-03"), ("2026/10/3", "2026-10-03"), ("2026.10.3 9:05", "2026-10-03 09:05"), ("2026年10月3日 14:20", "2026-10-03 14:20"),
        ("20261003", "2026-10-03"), ("2026:10:03 14:20:11", "2026-10-03 14:20"), ("2026-10-03T14:20:00.000Z", "2026-10-03 14:20"),
        ("10/3/2026", "2026-10-03"), ("23/10/2026", "2026-10-23"), ("10/3/26 2:05 PM", "2026-10-03 14:05"), ("3 Oct 2026", "2026-10-03"),
        ("Oct 3, 2026 12:10 am", "2026-10-03 00:10"), ("2026年10月3日 下午2:20", "2026-10-03 14:20")
    ])
    func datesReadInTheUsualOrders(text: String, expected: String) {
        #expect(parse(.date, text) == expected)
    }

    @Test func nonsenseIsRefusedAndKeepsTheOldValue() {
        var record = FrameRecord()
        record.set(.aperture, "4")
        record.set(.shutter, "250")
        let nonsense: [(FrameRecordField, String)] = [
            (.aperture, "wide open"), (.shutter, "fast"), (.date, "2026-02-30"), (.date, "yesterday"), (.number, "roll 2")
        ]
        for (field, text) in nonsense {
            let accepted = record.set(field, text)
            #expect(!accepted)
        }
        #expect(record.exposure == "f/4 · 1/250")
        record.set(.aperture, "  ")
        #expect(record.exposure == "1/250")
        record.set(.shutter, "")
        #expect(record.isEmpty)
    }

    @Test func frameNumbersFollowTheFilm() {
        #expect(["No. 12", "12a", "#7", "第3张", "00", "007", "12.0"].map { parse(.number, $0) } == ["12", "12A", "7", "3", "00", "7", "12"])
        let order = ["13", "12A", "0", "12", "00", "1"].sorted { FrameRecord.order($0)! < FrameRecord.order($1)! }
        #expect(order == ["00", "0", "1", "12", "12A", "13"])
        #expect(FrameNumbering(start: 0).numbers(count: 3) == ["0", "1", "2"])
        #expect(FrameNumbering(start: 1, isDescending: true).numbers(count: 4) == ["1", "0", "00", nil])
        #expect(FrameNumbering(start: 36, isDescending: true).numbers(count: 2) == ["36", "35"])
        #expect(FrameNumbering(start: -4).numbers(count: 1) == ["0"])
    }

    @Test func exposureValueFollowsSunnySixteen() throws {
        var record = FrameRecord()
        record.set(.aperture, "16")
        record.set(.shutter, "125")
        let sunny = try #require(record.exposureValue(iso: 100))
        #expect(abs(sunny - 14.97) < 0.02)
        let faster = try #require(record.exposureValue(iso: 400))
        #expect(abs(faster - 12.97) < 0.02)
        #expect(record.exposureValue(iso: nil) == nil)
        record.set(.shutter, "B")
        #expect(record.exposureValue(iso: 100) == nil)
    }

    @Test func readsTheTableOfANotebookApp() throws {
        let log = try FrameLog(text: #"""
        Camera;Leica M6
        Film;Kodak Portra 400

        Frame No.;Date;Time;Aperture;Shutter speed;Focal length;Location;Notes
        1;03/10/2026;14:20;f/2.8;1/125;35;"Kyoto; Gion";first frame
        2;13/10/2026;;f/8;fast;;;"said ""hello"""
        ;;;;;;;
        """#)
        #expect(log.fields == FrameRecordField.allCases)
        #expect(log.unreadable == 1)
        #expect(log.records.count == 2)
        let first = log.records[0]
        #expect(FrameRecordField.allCases.map(first.text) == ["1", "2026-10-03 14:20", "f/2.8", "1/125", "35mm", "Kyoto; Gion", "first frame"])
        let second = log.records[1]
        #expect(FrameRecordField.allCases.map(second.text) == ["2", "2026-10-13", "f/8", "", "", "", "said \"hello\""])
    }

    @Test func readsChineseTitlesAndRefusesOtherTables() throws {
        let log = try FrameLog(text: "帧号\t光圈\t快门\t地点\n3\t5.6\t60\t外滩\r\n4\t8\t125\t\n")
        #expect(log.records.map { $0.text(.shutter) } == ["1/60", "1/125"])
        #expect(log.records[0].text(.place) == "外滩")
        #expect(throws: FrameLog.Failure.noColumns) { try FrameLog(text: "name,price\nfilm,12") }
        #expect(throws: FrameLog.Failure.noColumns) { try FrameLog(text: "") }
        #expect(throws: FrameLog.Failure.noRows) { try FrameLog(text: "frame,aperture\n") }
    }

    @Test func writesATableItCanRead() throws {
        var record = FrameRecord()
        for (field, text) in [(FrameRecordField.number, "12A"), (.date, "2026-10-03 14:20"), (.aperture, "2"), (.shutter, "4s"),
                              (.lens, "Summicron 35"), (.place, "Kyoto, Gion"), (.note, "a \"b\"\nc")] {
            record.set(field, text)
        }
        let titles = ["帧号", "拍摄日期", "光圈", "快门", "镜头", "地点", "备注"]
        let text = FrameLog.table(titles: titles, rows: [FrameRecordField.allCases.map(record.text)])
        #expect(try FrameLog(text: text).records == [record])
    }
}
