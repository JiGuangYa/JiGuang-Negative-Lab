import Foundation
import JNLCore
import JNLRender
import JNLStudio

/// A single, headless bridge connection. One response per line, even when
/// the command also emits progress, notices or a new state.
@MainActor
package final class StudioScript {
    private final class Output {
        var id = ""
        var reply: Data?
        var pixels: RenderedPixels?
        var answer: String?
        var paths: [URL] = []

        func receive(_ data: Data) {
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  object["kind"] as? String == "response",
                  object["id"] as? String == id || object["id"] as? String == "" else { return }
            reply = data
        }
    }

    private let output: Output
    private let bridge: StudioBridge
    private let suite = "JNLScript." + UUID().uuidString

    static func allowed(_ url: URL, defaults: [URL]) -> Bool {
        let folder = url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
        return url.isFileURL && !defaults.contains {
            $0.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
                .caseInsensitiveCompare(folder.path) == .orderedSame
        }
    }

    package init(library: URL, makeEngine: () -> any StudioImageEngine) async throws {
        var protected = [LibraryStorageLocations(environment: [:]).library]
        #if os(Windows)
        for name in ["LOCALAPPDATA", "APPDATA"] {
            if let base = ProcessInfo.processInfo.environment[name] {
                protected.append(URL(fileURLWithPath: base).appendingPathComponent("JiGuang Negative Lab/library.json"))
            }
        }
        #endif
        guard Self.allowed(library, defaults: protected) else {
            throw StudioError(code: "default_library", message: "Use a copy outside the default library folder.")
        }
        let url = library.standardizedFileURL.resolvingSymlinksInPath()
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue ?? 1 == 1 else { throw CocoaError(.fileReadNoPermission) }
        let output = Output()
        self.output = output
        let platform = WebPlatform(environment: ["JNL_LIBRARY_PATH": url.path], root: url.deletingLastPathComponent(),
            defaults: UserDefaults(suiteName: suite)!, choose: { _ in output.paths },
            reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: {})
        platform.scriptReply = { request in
            // A script that does not know the question gets one roll, as before.
            output.answer ?? (request.kind == .importFolders ? StudioPrompt.alternativeAnswer : nil)
        }
        bridge = StudioBridge(platform: platform, version: "script", makeEngine: makeEngine,
            post: output.receive, pixels: { _, pixels in output.pixels = pixels })
        await bridge.store.startup?.value
        guard !bridge.store.isLibraryWriteProtected else {
            bridge.disconnect()
            throw StudioError(code: "read_only", message: "Library locked or unreadable.")
        }
        _ = try await request(["method": "studio.state"])
    }

    package func close() -> Bool {
        if bridge.store.tether != nil { bridge.store.stopTether() }
        bridge.disconnect()
        bridge.platform.defaults.removePersistentDomain(forName: suite)
        return bridge.store.flushPendingSave() && !bridge.store.isLibraryWriteProtected
    }

    package func run(_ line: String) async -> Data {
        do {
            guard let input = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw StudioError.invalid
            }
            output.answer = input["answer"] as? String
            output.paths = (input["choose"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
            defer { output.answer = nil; output.paths = [] }
            let store = bridge.store
            guard !store.isLibraryWriteProtected else { throw CocoaError(.fileWriteNoPermission) }
            if let name = input["command"] as? String {
                guard let command = store.commands.first(where: { $0.id == name }) else {
                    throw StudioError(code: "unknown_command", message: name)
                }
                var source = StudioCommand.Source.menu
                if let id = input["rollID"] as? String {
                    guard let uuid = UUID(uuidString: id) else { throw StudioError.invalid }
                    source = .roll(uuid)
                }
                if command == .importPhotos || command == .importRoll {
                    guard store.canPerform(command, source: source), !output.paths.isEmpty else { throw StudioError.invalid }
                    let target: UUID? = if case .roll(let id) = source { id } else { nil }
                    await store.importURLs(output.paths, into: target)
                } else if !store.perform(command, source: source) {
                    throw StudioError(code: "disabled", message: store.title(for: command, source: source))
                }
                return try JSONSerialization.data(withJSONObject: ["ok": true, "command": name])
            }
            if input["wait"] as? Bool == true {
                let deadline = ContinuousClock.now + .seconds(60)
                while store.isBatchRunning || store.sharePreparation?.threeLight != nil || store.sharePreparation?.exposureBracket != nil || store.pendingExportCount > 0 || store.webAlbum?.isWriting == true
                        || store.contactSheet?.isPrinting == true || store.photoPrint?.isPrinting == true {
                    guard ContinuousClock.now < deadline else { throw CocoaError(.userCancelled) }
                    try await Task.sleep(for: .milliseconds(20))
                }
                await store.awaitPreview()
                return try JSONSerialization.data(withJSONObject: ["ok": store.flushPendingSave()])
            }
            return try await request(input)
        } catch {
            return (try? JSONSerialization.data(withJSONObject: ["ok": false, "error": error.localizedDescription]))
                ?? Data(#"{"ok":false}"#.utf8)
        }
    }

    private func request(_ input: [String: Any]) async throws -> Data {
        var message = input
        if input["type"] != nil { message = ["method": "studio.command", "params": input] }
        guard message["method"] is String else { throw StudioError.invalid }
        let id = message["id"] as? String ?? UUID().uuidString
        guard UUID(uuidString: id) != nil else { throw StudioError.invalid }
        message["id"] = id
        message["v"] = message["v"] ?? bridgeVersion
        message["kind"] = message["kind"] ?? "request"
        message["params"] = message["params"] ?? [String: Any]()
        output.reply = nil
        output.pixels = nil
        output.id = id
        try await bridge.receive(JSONSerialization.data(withJSONObject: message))
        let deadline = ContinuousClock.now + .seconds(60)
        while output.reply == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let reply = output.reply else { throw StudioError.invalid }
        guard let pixels = output.pixels, var result = try JSONSerialization.jsonObject(with: reply) as? [String: Any]
        else { return reply }
        result["pixels"] = ["width": pixels.width, "height": pixels.height, "rowBytes": pixels.rowBytes,
                            "rgba8": pixels.data.base64EncodedString()] as [String: Any]
        return try JSONSerialization.data(withJSONObject: result)
    }
}
