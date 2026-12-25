import Foundation
import JNLCore
import Testing
@testable import JNLStudio

@MainActor
struct ScanRigTests {
    private func setup(_ library: DarkroomLibrary, preset: UUID? = nil) async throws -> UUID {
        let store = library.store
        store.rolls[0].flatFieldProfile = try await library.engine.makeFlatFieldProfile(from: library.root.appendingPathComponent("flat.png"))
        store.rolls[0].rawOrientationPolicy = .ignore
        store.mutateSelectedAsset { $0.adjustments.applyOrientation(.init(turns: 1, flipped: true)) }
        store.perform(.scanRigs)
        store.saveScanRig(name: " Stand ", presetID: preset)
        #expect(store.scanRigs.current == nil)
        let id = try #require(store.scanRigs.items.first?.id)
        store.chooseScanRig(id)
        store.closeScanRigs()
        return id
    }

    @Test func importChecksEverySourceAndCopiesTheSetup() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let s = library.store
        let id = try await setup(library, preset: s.allDevelopmentPresets.first?.id)
        s.scanRigs = .init()
        s.loadScanRigs()
        #expect(s.scanRigs.current?.name == "Stand")
        let b = library.root.appendingPathComponent("B.png")
        try Data([1]).write(to: b)
        await s.importURLs([b])
        let roll = try #require(s.selectedRoll)
        #expect(roll.flatFieldProfile != nil && roll.resolvedRAWOrientationPolicy == .ignore)
        #expect(FrameOrientation(library.asset.adjustments) == .init(turns: 1, flipped: true))
        #expect(library.asset.isConverted)
        let c = library.root.appendingPathComponent("C.png")
        try Data([2]).write(to: c)
        await library.engine.record(.init(pixelWidth: 64, pixelHeight: 64), for: c)
        await s.importURLs([c])
        #expect(s.selectedRoll?.flatFieldProfile == nil)
        #expect(s.selectedRoll?.resolvedRAWOrientationPolicy == .ignore)
        #expect(s.statusNotice.parts.contains { $0.key == "rig.skipped" })
        s.perform(.scanRigs)
        s.deleteScanRig(id)
        #expect(s.scanRigs.current == nil && s.activeRoll(roll.id)?.flatFieldProfile == roll.flatFieldProfile)
        s.closeScanRigs()
        let d = library.root.appendingPathComponent("D.png")
        try Data([3]).write(to: d)
        await s.importURLs([d])
        #expect(s.selectedRoll?.flatFieldProfile == nil && !library.asset.isConverted)
        #expect(FrameOrientation(library.asset.adjustments) == .init())
    }

    @Test func applyingToARollIsOneUndoAndSkipsMixedRolls() async throws {
        let library = try await DarkroomLibrary(["A.png", "B.png"])
        defer { library.close() }
        let s = library.store
        let id = try await setup(library)
        s.rolls[0].flatFieldProfile = nil
        s.rolls[0].rawOrientationPolicy = .camera
        s.perform(.scanRigs)
        let before = s.rolls[0]
        await s.applyScanRig(id)?.value
        #expect(s.rolls[0].flatFieldProfile != nil && s.rolls[0].resolvedRAWOrientationPolicy == .ignore)
        #expect(s.rolls[0].assets.allSatisfy { FrameOrientation($0.adjustments) == .init(turns: 1, flipped: true) })
        library.undo()
        #expect(s.rolls[0].flatFieldProfile == nil && s.rolls[0].resolvedRAWOrientationPolicy == .camera)
        #expect(s.rolls[0].assets.map(\.adjustments) == before.assets.map(\.adjustments))
        s.rolls[0].assets[1].isSlide = true
        s.perform(.scanRigs)
        #expect(!s.canApplyRig && !s.canSaveRig)
    }

    @Test func tetherKeepsItsSetupWithConversionOff() async throws {
        let library = try await DarkroomLibrary()
        defer { library.close() }
        let s = library.store
        _ = try await setup(library)
        let folder = library.root.appendingPathComponent("stand", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        s.tetherInterval = .milliseconds(10)
        s.tetherSettings.converts = false
        s.perform(.tether)
        await s.setTetherFolder(folder)?.value
        s.startTether()
        defer { s.stopTether() }
        for i in 1...2 {
            try Data([UInt8(i)]).write(to: folder.appendingPathComponent("F\(i).png"))
            for _ in 0..<400 where s.tether?.received != i { try await Task.sleep(for: .milliseconds(10)) }
            #expect(s.tether?.received == i)
        }
        let target = try #require(s.activeRoll(s.tether?.rollID))
        #expect(target.flatFieldProfile != nil && target.assets.count == 2)
        #expect(target.assets.allSatisfy { !$0.isConverted && FrameOrientation($0.adjustments) == .init(turns: 1, flipped: true) })
    }
}
