import Foundation
import JNLCore
import Testing

@Suite struct ProcessingRecordTests {
    private func reads(_ field: ProcessingField, _ text: String) -> String? {
        var record = ProcessingRecord()
        return record.set(field, text) ? record[field] : nil
    }

    @Test func timesAreMinutesAndSeconds() {
        for text in ["9:30", "9.5", "9,5", "９：３０", "9'30\"", "9′30″", "9'30", "9 分 30 秒", "9分30", "9 min 30 s", "570 s", "9:30 min"] {
            #expect(reads(.time, text) == "9:30", "\(text)")
        }
        #expect(reads(.time, "9") == "9:00" && reads(.time, "3 分 15 秒") == "3:15")
        #expect(reads(.time, "1h") == "60:00" && reads(.time, "1:00:00") == "60:00" && reads(.time, "1.5 h") == "90:00")
        #expect(reads(.time, "60:00") == "60:00")
        for text in ["9:75", "soon", "0", "-3", "9:", "::", "30h", "9 s 3 min", "1:2:3:4", "m"] { #expect(reads(.time, text) == nil, "\(text)") }
    }

    @Test func processesAreWrittenAsOnTheLabel() throws {
        for text in ["ecn2", "ECN-2", "ecn 2", "ECN II", "ＥＣＮ－２"] { #expect(reads(.process, text) == "ECN-2", "\(text)") }
        #expect(reads(.process, "c41") == "C-41" && reads(.process, "e6") == "E-6" && reads(.process, "黑白反转") == "黑白反转")
        let earlier = try JSONDecoder().decode(ProcessingRecord.self, from: Data(#"{"lab":"X"}"#.utf8))
        let written = String(decoding: try JSONEncoder().encode(earlier), as: UTF8.self)
        #expect(earlier.process == nil && !written.contains("process"))
    }

    @Test func temperaturesAreCelsius() {
        for text in ["20", "20C", "20 °C", "20℃", "68F", "68 °F", "68℉", "68", "20 度", "摄氏20度", "华氏 68 度"] {
            #expect(reads(.temperature, text) == "20 °C", "\(text)")
        }
        #expect(reads(.temperature, "100F") == "37.8 °C" && reads(.temperature, "37,8") == "37.8 °C")
        for text in ["warm", "0", "300F", "80C", "-5", "C"] { #expect(reads(.temperature, text) == nil, "\(text)") }
    }

    @Test func pushesAreThirdsOfAStop() {
        for text in ["+1 2/3", "1 2/3", "+1⅔", "1.7", "+1.67", "N+1 2/3", "push 1 2/3", "推 1 2/3 档", "5/3"] {
            #expect(reads(.push, text) == "+1 2/3", "\(text)")
        }
        #expect(reads(.push, "-1/3") == "-1/3" && reads(.push, "−1") == "-1" && reads(.push, "pull 1") == "-1" && reads(.push, "减感一档") == "-1")
        #expect(reads(.push, "推两档") == "+2" && reads(.push, "+2 stops") == "+2")
        #expect(reads(.push, "0") == "0" && reads(.push, "正常") == "0" && reads(.push, "normal") == "0")
        for text in ["+1/2", "1.5", "+6", "-4", "a lot", "1/0", "+", "1 2", "1 2 3"] { #expect(reads(.push, text) == nil, "\(text)") }
        #expect(ProcessingRecord.pushes.count == 25 && ProcessingRecord.pushes.first == "-3" && ProcessingRecord.pushes.last == "+5")
        for text in ProcessingRecord.pushes { #expect(reads(.push, text) == text) }
        var record = ProcessingRecord()
        let names = ["+1 2/3": "+1.7", "+1": "+1", "-1/3": "-0.3", "0": "", "-2 2/3": "-2.7"]
        for (text, name) in names {
            record.set(.push, text)
            #expect(record.pushForFilename == name)
        }
    }

    @Test func unreadableTextKeepsTheOldValueAndEmptyTextClearsIt() {
        var record = ProcessingRecord()
        #expect(record.set(.date, "3 Oct 2026") && record.date == "2026-10-03")
        #expect(!record.set(.date, "last week") && record.date == "2026-10-03")
        #expect(record.set(.lab, "  City\u{1} Lab ") && record.lab == "City Lab")
        #expect(record.set(.date, " ") && record.set(.lab, "") && record.isEmpty)
    }

    @Test func onlyEmptyEntriesAreFilledAndNeverTheSleeve() {
        var old = ProcessingRecord(), new = ProcessingRecord()
        for (field, text) in [(ProcessingField.sleeve, "13"), (.developer, "XTOL 1+1"), (.time, "9:30"), (.push, "0")] { old.set(field, text) }
        new.set(.time, "8")
        let filled = new.filled(from: old)
        #expect(filled.sleeve == nil && filled.developer == "XTOL 1+1" && filled.time == "8:00" && filled.push == "0")
    }
}
