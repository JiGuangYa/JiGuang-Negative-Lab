import Foundation
import Testing
import JNLCore
@testable import JNLStudio
import JNLStudioBridge
#if os(macOS)
import ImageIO
@testable import JNLApp
#elseif os(Windows)
import JNLWindowsImage
import JNLWindowsCodecs
#endif

/// Real host adapters, real folder listings and bridge envelopes. No device,
/// printer, window, network or polling delay is needed.
@Suite(.serialized) @MainActor
struct ThreeLightStudioTests {
    private let width = 240, height = 168
    private let order = [2, 1, 0, 1, 0, 2]
    private let gains = [1.3, 0.8, 1.7]

    private func engine() -> any StudioImageEngine {
        #if os(macOS)
        CoreImageStudioEngine()
        #else
        PortableEngine(decoder: WindowsScanDecoder(), encoder: WindowsScanExporter(version: "test"))
        #endif
    }

    private func signal(_ x: Int, _ y: Int, _ c: Int, _ group: Int) -> Double {
        if abs(x - 89) < 12 && abs(y - 60) < 11 { return [0.674, 0.331, 0.081][c] }
        let a = Double(x + group * 191), b = Double(y)
        let detail = sin(a * 0.41 + 2 * cos(b / 9)) + cos(b * 0.37 + 3 * sin(a / 7))
        return (0.43 + 0.09 * detail + 0.08 * sin(0.002 * a * b)) * [0.98, 0.64, 0.48][c]
    }

    private func shoot(_ index: Int, _ folder: URL) throws -> URL {
        let file = folder.appendingPathComponent("F\(index + 7).tif"), c = order[index % 6]
        let turned = c == 1
        let w = turned ? height : width, h = turned ? width : height
        let writer = try LinearTIFF(width: w, height: h, file: file, linearSRGB: true)
        var pixels = [UInt16](repeating: 2300, count: w * h * 3)
        for y in 0..<h {
            for x in 0..<w {
                let level = signal(turned ? width - 1 - y : x, turned ? x : y, c, index / 3)
                pixels[(y * w + x) * 3 + c] = UInt16((65535 * level / gains[c]).rounded())
            }
        }
        try writer.append(pixels)
        try writer.finish()
        if turned {
            var bytes = try Data(contentsOf: file)
            let offset = bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) }
            let count = Int(bytes[offset])
            for n in 0..<count {
                let p = offset + 2 + 12 * n
                if bytes[p] == 18 && bytes[p + 1] == 1 { bytes[p + 8] = 6 }
            }
            try bytes.write(to: file)
        }
        return file
    }

    private func roundTrip(_ url: URL) throws {
        let w: Int, h: Int, sample: [Float]
        #if os(macOS)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.bitsPerComponent == 16)
        w = image.width
        h = image.height
        let space = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        try rgba.withUnsafeMutableBytes { raw in
            let info = CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            let ctx = try #require(CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 32,
                                          bytesPerRow: w * 16, space: space, bitmapInfo: info))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        let at = (w * 60 + 89) * 4
        sample = Array(rgba[at..<(at + 3)])
        #else
        let (image, metadata) = try WindowsImageDecoder.decode(url: url, maxDimension: nil)
        w = image.width
        h = image.height
        #expect(metadata.sourceOrientation == 1)
        let p = image.pixels[w * 60 + 89]
        sample = [p.x, p.y, p.z]
        #endif
        print("RGB decoded \(w)x\(h), linear patch \(sample)")
        #expect(w == width && h == height)
        for i in 0..<3 { #expect(abs(Double(sample[i]) - signal(89, 60, i, 0)) < 0.001) }
    }

    /// Crosses the preview and registration size limits and a partial
    /// decoder strip. Single-pixel alternation exposes any resampling.
    @Test func fullResolutionLinearReadbackBeforeEdits() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("codes.tif")
        let w = 2503, h = 859
        let writer = try LinearTIFF(width: w, height: h, file: file, linearSRGB: true)
        func code(_ x: Int, _ y: Int, _ channel: Int) -> UInt16 {
            let levels: [UInt16] = [83, 9411, 20785, 46339, 56486, 64733]
            return levels[(x + 3 * y + channel) % levels.count]
        }
        var row = [UInt16](repeating: 0, count: w * 3)
        for y in 0..<h {
            for x in 0..<w {
                for channel in 0..<3 { row[3 * x + channel] = code(x, y, channel) }
            }
            try writer.append(row)
        }
        try writer.finish()
        var asset = FilmAsset(url: file)
        asset.isConverted = true
        asset.adjustments.exposure = 2
        asset.adjustments.rotationQuarterTurns = 1
        let decoder = engine()
        var worst = 0.0
        for channel in 0..<3 {
            let path = root.appendingPathComponent("\(channel).plane")
            let plane = try await decoder.lightPlane(for: asset, channel: channel, flatFieldProfile: nil, in: path)
            try #require(plane.width == w && plane.height == h)
            let data = try Data(contentsOf: path)
            try #require(data.count == w * h * 4)
            data.withUnsafeBytes { bytes in
                for y in [0, 1, 126, 127, 128, 255, 256, h - 2, h - 1] {
                    for x in [0, 1, 2, 3, 4, 5, 1250, w - 2, w - 1] {
                        let measured = bytes.loadUnaligned(fromByteOffset: 4 * (y * w + x), as: Float.self)
                        worst = max(worst, abs(Double(measured) - Double(code(x, y, channel)) / 65535))
                    }
                }
            }
        }
        print("RGB native \(w)x\(h), 243 linear samples, max absolute error \(worst)")
        #expect(worst < 0.001)
    }

    @Test func headlessReviewPreservesLegacyRecordsWithoutFileInfo() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = root.appendingPathComponent("library.json")
        var originals = try (0..<3).map { FilmAsset(url: try shoot($0, root)) }
        originals[2].record = FrameRecord()
        originals[2].record?.number = "12"
        originals[2].caption = "Keep the handwritten frame number"
        let data = try JSONEncoder().encode([FilmRoll(name: "Legacy", sourceFolder: root, assets: originals)])
        #expect(data.range(of: Data("threeLightFrom".utf8)) == nil)
        #expect(data.range(of: Data("originalFileInfo".utf8)) == nil)
        try data.write(to: library)
        let session = try await StudioScript(library: library, makeEngine: engine)
        defer { _ = session.close() }
        @discardableResult
        func run(_ command: [String: Any]) async throws -> [String: Any] {
            let line = String(decoding: try JSONSerialization.data(withJSONObject: command), as: UTF8.self)
            let reply = await session.run(line)
            let object = try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
            try #require(object["ok"] as? Bool == true)
            return object["result"] as? [String: Any] ?? [:]
        }
        try await run(["type": "select", "mode": "all"])
        try await run(["command": "threeLight"])
        let state = try await run(["method": "studio.state"])
        let draft = try #require(state["threeLightDraft"] as? [String: Any])
        let id = try #require(draft["id"] as? String)
        try await run(["type": "threeLight", "action": "combine", "id": id, "gains": gains, "orders": ["BGR"]])
        try await run(["wait": true])
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: library))
        let photos = try #require(saved.first?.assets)
        try #require(photos.count == 4)
        #expect(photos[2].record == originals[2].record && photos[2].caption == originals[2].caption)
        #expect(photos[3].record?.number == "12" && photos[3].caption == originals[2].caption)
        #expect(photos[3].threeLightFrom == originals.reversed().map(\.id))
        try roundTrip(photos[3].url)
    }

    @Test func watchedTripletsWaitForAnExplicitReviewedMapping() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = root.appendingPathComponent("camera", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = root.lastPathComponent
        let platform = WebPlatform(environment: [:], root: root, defaults: UserDefaults(suiteName: suite)!,
            choose: { _ in [] }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        var messages = [[String: Any]]()
        let bridge = StudioBridge(platform: platform, version: "test", makeEngine: engine,
            post: { if let obj = try? JSONSerialization.jsonObject(with: $0) as? [String: Any] { messages.append(obj) } },
            pixels: { _, _ in })
        let store = bridge.store
        defer {
            store.stopTether()
            bridge.disconnect()
            _ = store.flushPendingSave()
            platform.defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        func send(_ params: [String: Any], ok: Bool = true) async throws {
            let id = UUID().uuidString
            let request: [String: Any] = ["id": id, "kind": "request", "v": 1, "method": "studio.command", "params": params]
            await bridge.receive(try JSONSerialization.data(withJSONObject: request))
            let response = try #require(messages.first { $0["id"] as? String == id })
            #expect(response["ok"] as? Bool == ok, "\(response)")
        }
        await store.startup?.value
        let hello: [String: Any] = ["id": UUID().uuidString, "kind": "request", "v": 1, "method": "studio.state", "params": [:]]
        await bridge.receive(try JSONSerialization.data(withJSONObject: hello))
        store.tetherInterval = .seconds(3600)
        store.tetherSettings.converts = false
        store.tetherSettings.playsSound = false
        let settings = store.tetherSettings
        store.beginTether()
        await store.setTetherFolder(folder)?.value
        store.tetherDraft?.includesExisting = true
        store.startTether()
        let session = try #require(store.tether?.id)
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        func poll() async throws {
            clock += 1
            let listing = try #require(FolderWatch.files(in: folder))
            await store.pollTether(listing, at: clock, for: session)
        }
        let partial = folder.appendingPathComponent("F8.tif")
        try Data().write(to: partial)
        for n in [2, 0, 3, 5, 4] { _ = try shoot(n, folder) }
        try await poll()
        try await poll()
        #expect(store.tether?.received == 5 && store.tether?.pending == 1)
        let five = store.rolls[0].assets
        store.selectedAssetIDs = Set(five.map(\.id))
        #expect(!store.canPerform(.threeLight) && store.refusal(of: .threeLight) != nil)
        _ = try shoot(1, folder)
        try await poll()
        try await poll()
        #expect(store.tether?.received == 6 && store.rolls[0].assets.last?.filename == "F8.tif")
        let marked = store.rolls[0].assets[0].id
        store.mutateAsset(marked) {
            $0.rating = 4
            $0.title = "Keeper"
            $0.adjustments.exposure = 1.5
            $0.isLocked = true
        }
        let inputs = store.rolls[0].assets
        let before = try inputs.map { try Data(contentsOf: $0.url) }
        store.selectedAssetIDs = Set(inputs.map(\.id))
        try await send(["type": "threeLight", "action": "open"])
        let draft = try #require(store.threeLightDraft)
        #expect(draft.names == (7...12).map { "F\($0).tif" })
        let duplicate = folder.appendingPathComponent("F13.tif")
        try before[0].write(to: duplicate)
        _ = try shoot(9, folder)
        try await poll()
        try await poll()
        #expect(store.tether?.received == 8 && store.threeLightDraft == draft)
        #expect(store.shareTask == nil && store.editHistory.isEmpty && store.exportJobs.isEmpty)
        func confirm(_ id: UUID, _ orders: [String], ok: Bool = true) async throws {
            try await send(["type": "threeLight", "action": "combine", "id": id.uuidString,
                            "orders": orders, "gains": gains], ok: ok)
        }
        let orders = ["BGR", "GRB"]
        try await confirm(UUID(), orders, ok: false)
        try await confirm(draft.id, ["RRB", "GRB"], ok: false)
        #expect(store.shareTask == nil && store.threeLightDraft == draft)
        // Another writer has claimed the final directory. Even a late
        // collision leaves that writer's file and the library intact.
        let rival = folder.appendingPathComponent("RGB-" + draft.id.uuidString.prefix(8), isDirectory: true)
        try FileManager.default.createDirectory(at: rival, withIntermediateDirectories: false)
        let marker = rival.appendingPathComponent("keep.bin")
        try Data([37]).write(to: marker)
        try await confirm(draft.id, orders)
        await store.shareTask?.value
        #expect(try Data(contentsOf: marker) == Data([37]))
        #expect(store.editHistory.isEmpty && store.rolls[0].assets.count == 8)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).allSatisfy { !$0.hasPrefix(".jnl-rgb-") })
        store.alert = nil
        try await send(["type": "threeLight", "action": "open"])
        let retry = try #require(store.threeLightDraft)
        #expect(retry.id != draft.id && retry.names == draft.names)
        try await confirm(retry.id, orders)
        let job = try #require(store.shareTask)
        await job.value
        try #require(store.alert == nil, "\(store.alert?.text ?? "")")
        let photos = store.rolls[0].assets.filter { $0.threeLightFrom != nil }
        try #require(photos.count == 2)
        #expect(Set(photos.map(\.id)) == store.selectedAssetIDs)
        #expect(store.editHistory.count == 1 && store.tetherSettings == settings)
        #expect(photos[0].threeLightFrom == [draft.ids[2], draft.ids[1], draft.ids[0]])
        #expect(photos[1].threeLightFrom == [draft.ids[4], draft.ids[3], draft.ids[5]])
        for photo in photos {
            #expect(!photo.isConverted && photo.isEvenAlready && !photo.isStitched)
            try roundTrip(photo.url)
        }
        try await poll()
        try await poll()
        #expect(store.tether?.received == 8 && store.tether?.pending == 0 && store.exportJobs.isEmpty)
        for (index, input) in inputs.enumerated() {
            #expect(store.asset(withID: input.id) == input)
            #expect(try Data(contentsOf: input.url) == before[index])
            #expect(!String(decoding: try JSONEncoder().encode(input), as: UTF8.self).contains("threeLight"))
        }
        #expect(store.flushPendingSave())
        let saved = try JSONDecoder().decode([FilmRoll].self, from: Data(contentsOf: store.storage.library))
        #expect(saved[0].assets.compactMap(\.threeLightFrom) == photos.compactMap(\.threeLightFrom))
        #expect(store.perform(.undo))
        #expect(store.rolls[0].assets.count == 8 && photos.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) })
        #expect(store.perform(.redo))
        #expect(store.rolls[0].assets.count == 10)
        await store.selectAsset(photos[0].id)
        #expect(store.perform(.convert))
        await store.awaitPreview()
        let developed = try #require(store.selectedAsset)
        #expect(developed.isConverted)
        store.beginPhotoPrint()
        let page = try await store.photoPrintPreview(.init(), page: 0, maxDimension: 320)
        #expect(max(page.width, page.height) == 320)
        store.endPhotoPrint()
        let output = root.appendingPathComponent("print.tif")
        _ = try await engine().export(asset: developed, colorLook: nil, flatFieldProfile: nil,
                                      rollDensityReference: nil, to: output, recipe: .archivalTIFF, metadata: nil)
        #expect((try Data(contentsOf: output)).count > 1000)
    }
}
