import Testing
import JNLCore

struct FrameLogFormatTests {
    @Test(arguments: [
        "Frame,Date,Aperture,Shutter,Lens,Place,Notes",
        "帧号,拍摄日期,光圈,快门,镜头,地点,备注",
        "格號,拍攝日期,光圈,快門,鏡頭,地點,備註",
        "コマ番号,撮影日,絞り,シャッター速度,レンズ,場所,メモ",
        "number,exposedAt,aperture,shutter,lens,place,note",
        "Frame No.,Date/Time,F-Stop,Shutter Speed,Lens Model,Location,Comments",
        "Exposure Number,DateTimeOriginal,FNumber,ExposureTime,LensName,Location Name,Description"
    ])
    func readsWrittenAndNotebookHeaders(_ header: String) throws {
        let log = try FrameLog(text: header + "\n12A,2096-02-29 04:00,2,125,Test 13mm,\"試験, A\",%1$@")
        #expect(log.fields == FrameRecordField.allCases)
        #expect(FrameRecordField.allCases.map(log.records[0].text) == [
            "12A", "2096-02-29 04:00", "f/2", "1/125", "Test 13mm", "試験, A", "%1$@"
        ])
    }

    @Test func punctuationIsNotAColumnSeparatorInsideQuotes() throws {
        for delimiter in ["\t", ";"] {
            let log = try FrameLog(text: "Shot\(delimiter)Notes\n01\(delimiter)\"試験, , , ,\"")
            #expect(log.records[0].note == "試験, , , ,")
        }
    }

    @Test func aCorruptRowCannotMoveNotesToTheWrongFrame() throws {
        let log = try FrameLog(text: "Frame,Notes\n?$%,Test A\n,Test B\n")
        #expect(log.positions == [1])
        #expect(log.records.map(\.note) == ["Test B"])
        #expect(log.unreadable == 1)
        #expect(throws: FrameLog.Failure.malformed) { try FrameLog(text: "Frame,Notes\n1,\"Test A\n2,Test B") }
        #expect(throws: FrameLog.Failure.tooLarge) { try FrameLog(text: "Frame,Notes\n" + String(repeating: "1,Test\n", count: 50_001)) }
        #expect(throws: FrameLog.Failure.tooLarge) { try FrameLog(text: "Notes\n" + String(repeating: "Test\n", count: 50_000) + "Test") }
    }
}
