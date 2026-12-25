import Foundation
import Testing
import JNLCore
import JNLStudio
@testable import JNLStudioBridge

@MainActor
struct StandBridgeTests {
    @Test func copyStandSelectionSurvivesClosingThePanel() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        try await session.send("command", ["type": "scanRigs", "action": "open"])
        try await session.send("command", ["type": "scanRigs", "action": "save", "name": "Table"])
        let rig = try #require(session.bridge.snapshot().scanRigs?.items.first)
        try await session.send("command", ["type": "scanRigs", "action": "choose", "id": rig.id.uuidString])
        try await session.send("command", ["type": "scanRigs", "action": "close"])
        #expect(session.bridge.snapshot().scanRigs == nil)
        #expect(session.bridge.snapshot().defaultRigName == "Table")
    }

    @Test func lightingReportUsesTheStoredGridAndSavesText() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        session.bridge.store.rolls[0].flatFieldProfile = try FlatFieldCalibrator.build(
            linearRGBA: [Float](repeating: 0.4, count: 64 * 96 * 4), width: 96, height: 64,
            sourceFilename: "blank.png", sourcePixelWidth: 96, sourcePixelHeight: 64)
        let report = session.root.appendingPathComponent("check.txt")
        session.platform.choosePanel = { _ in [report] }
        try await session.send("command", ["type": "lightCheck", "action": "open"])
        let check = try #require(session.bridge.snapshot().lightCheck)
        #expect(check.rows.count == 4 && check.rows[2].result == "light.good")
        try await session.send("command", ["type": "lightCheck", "action": "save",
                                           "labels": ["light.title": "Copy stand lighting"]])
        let exported = try String(contentsOf: report, encoding: .utf8)
        #expect(exported.hasPrefix("Copy stand lighting\nblank.png"))
        try await session.send("command", ["type": "lightCheck", "action": "close"])
        #expect(session.bridge.snapshot().lightCheck == nil)
    }

    @Test func retakeScanAndClose() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        let second = session.root.appendingPathComponent("second.png")
        try Data([2]).write(to: second)
        let store = session.bridge.store
        store.rolls[0].assets.append(FilmAsset(url: second))
        try await session.send("command", ["type": "retakes", "action": "open"])
        for _ in 0..<3000 where store.retakes?.progress != nil { try await Task.sleep(for: .milliseconds(10)) }
        let result = try #require(session.bridge.snapshot().retakes)
        #expect(result.groups.isEmpty && result.skipped == 2)
        try await session.send("command", ["type": "retakes", "action": "close"])
        #expect(session.bridge.snapshot().retakes == nil)
    }
}
