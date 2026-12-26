import Foundation
@testable import JNLStudio
import Testing
@testable import JNLStudioBridge

@MainActor
struct TextSizeTests {
    @Test func theTextSizeIsKeptAndAbsentAtTheStandard() async throws {
        let session = try Session()
        defer { session.cleanup() }
        _ = try await session.load()
        #expect(session.bridge.snapshot().preferences.textSize == nil)
        for (value, stored) in [("larger", InterfaceTextSize.larger), ("large", .large), ("standard", nil)] {
            try await session.send("command", ["type": "preferences", "values": ["textSize": value]])
            #expect(session.bridge.snapshot().preferences.textSize == stored)
        }
        #expect(InterfaceTextSize.allCases.map(\.scale) == InterfaceTextSize.allCases.map(\.scale).sorted())
        #expect(InterfaceTextSize.standard.scale == 1)
    }
}
