import Foundation
import Network
import JNLCore
import JNLRender
import JNLStudio
import JNLStudioBridge

/// Takes every page and keeps none.
@MainActor
final class PaperBin: PagePrinter {
    let paper = PrinterPaper.a4
    func print(_ picture: PrintRaster, in rect: PrintRect) async throws {}
    func finish() async throws {}
    func cancel() {}
}

@MainActor
final class DevHost {
    let listener: NWListener
    let root: URL
    let environment: [String: String]
    let defaults: UserDefaults
    let offlineUpdates: OfflineUpdates?
    let infraredPlane: URL?
    var pickers: [String: [[String]]]
    var pendingFiles: [String]
    var peer: NWConnection?
    var clipboard = ""

    /// Prepares photos for the clipboard but leaves this Mac's alone.
    var sharingPlatform: WebPlatform {
        platform.writePhotos = { _ in }
        platform.startProgram = { _, _ in }
        platform.startPrinting = { _ in PaperBin() }
        return platform
    }
    lazy var platform: WebPlatform = {
        let value = WebPlatform(environment: environment, root: root, defaults: defaults,
            choose: { [weak self] panel in
                self?.pick(panel.webPicker.kind).map { URL(fileURLWithPath: $0) } ?? []
            }, reveal: { _ in }, open: { _ in }, badge: { _ in }, attention: { })
        value.videoEncoder = AVFoundationVideoEncoder()
        return value
    }()
    lazy var bridge = StudioBridge(platform: sharingPlatform, version: environment["JNL_VERSION"] ?? "dev",
        updater: offlineUpdates?.controller(),
        installOnQuit: { [offlineUpdates] in offlineUpdates?.installOnQuit($0) },
        makeEngine: { [infraredPlane] in
            PortableEngine(decoder: ImageIODecoder(infraredPlane: infraredPlane),
                           encoder: CompositeEncoder(jpeg: compressJPEG), text: CoreTextRasterizer())
        },
        post: { [weak self] in self?.send($0) }, pixels: { [weak self] request, pixels in
            let header: [String: Any] = [
                "v": bridgeVersion, "kind": "pixels", "bufferId": UUID().uuidString,
                "width": pixels.width, "height": pixels.height, "rowBytes": pixels.rowBytes,
                "format": "rgba8", "colorSpace": request.previewColorSpace, "purpose": request.purpose, "revision": request.revision
            ]
            let json = try JSONSerialization.data(withJSONObject: header)
            var bytes = withUnsafeBytes(of: UInt32(json.count).littleEndian) { Data($0) }
            bytes.append(json)
            bytes.append(pixels.data)
            self?.send(bytes, opcode: .binary)
        })

    init(port: UInt16, files: [String]) throws {
        let env = ProcessInfo.processInfo.environment
        pendingFiles = files.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        environment = env
        root = FileManager.default.temporaryDirectory.appendingPathComponent("jnl-dev-" + UUID().uuidString)
        defaults = UserDefaults(suiteName: env["JNL_DEFAULTS_SUITE"] ?? root.lastPathComponent)!
        if env["JNL_E2E"] == "1", env["JNL_DEFAULTS_SUITE"]?.isEmpty == false,
           let library = env["JNL_LIBRARY_PATH"], !library.isEmpty {
            let directory = URL(fileURLWithPath: library).deletingLastPathComponent()
            offlineUpdates = env["JNL_E2E_PROVIDER"] == "updates" ? OfflineUpdates(directory: directory) : nil
            infraredPlane = env["JNL_E2E_PROVIDER"] == "infrared" ? directory.appendingPathComponent("test.ir") : nil
        } else {
            offlineUpdates = nil
            infraredPlane = nil
        }
        if env["JNL_E2E"] == "1", let answers = env["JNL_E2E_PICKERS"] {
            pickers = try JSONDecoder().decode([String: [[String]]].self, from: Data(answers.utf8))
        } else { pickers = [:] }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 8 * 1024 * 1024
        ws.setClientRequestHandler(.main) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }.flatMap { URL(string: $0.value) }
            let local = origin?.scheme == "http" && ["127.0.0.1", "localhost"].contains(origin?.host)
            return .init(status: local ? .accept : .reject, subprotocol: nil)
        }
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        listener = try NWListener(using: params)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.connect(connection) }
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: FileHandle.standardOutput.write(Data("ws://127.0.0.1:\(port)/bridge\n".utf8))
            case .failed(let error):
                FileHandle.standardError.write(Data("\(error)\n".utf8))
                exit(1)
            default: break
            }
        }
        listener.start(queue: .main)
    }

    func connect(_ connection: NWConnection) {
        if let peer { peer.cancel(); bridge.disconnect() }
        peer = connection
        connection.start(queue: .main)
        receive(connection)
    }

    func receive(_ connection: NWConnection) {
        connection.receiveMessage { [weak self] bytes, context, _, error in
            Task { @MainActor in
                guard let self, self.peer === connection else { return }
                let meta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                guard error == nil, meta?.opcode != .close else {
                    self.bridge.disconnect()
                    _ = self.bridge.store.flushPendingSave()
                    self.peer = nil
                    connection.cancel()
                    return
                }
                self.receive(connection)
                guard let bytes, meta?.opcode == .text else { return }
                if let message = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
                    if message["kind"] as? String == "event" {
                        if message["event"] as? String == "ui.ready", !self.pendingFiles.isEmpty {
                            self.sendJSON(["v": bridgeVersion, "kind": "event", "event": "host.openRequested",
                                           "payload": ["paths": self.pendingFiles]])
                            self.pendingFiles.removeAll()
                        }
                        return
                    }
                    if let name = message["method"] as? String, name.hasPrefix("host.") {
                        self.handle(name, message)
                        return
                    }
                }
                await self.bridge.receive(bytes)
            }
        }
    }

    func pick(_ kind: String) -> [String] {
        guard pickers[kind]?.isEmpty == false else { return [] }
        return pickers[kind]!.removeFirst()
    }

    func handle(_ method: String, _ msg: [String: Any]) {
        let params = msg["params"] as? [String: Any] ?? [:]
        var result: Any = NSNull()
        var response: [String: Any] = ["v": bridgeVersion, "kind": "response", "id": msg["id"] ?? "", "ok": true]
        switch method {
        case "host.pick": result = pick(params["kind"] as? String ?? "")
        case "host.openFiles": result = pick("import")
        case "host.pickFolder", "host.saveFile": result = pick(method == "host.pickFolder" ? "folder" : "savePreset").first as Any? ?? NSNull()
        case "host.setLanguage": result = [String: Any]()
        case "host.theme", "host.setTheme": result = ["dark": true, "accent": "#ff4580"]
        case "host.readClipboard": result = clipboard
        case "host.writeClipboard": clipboard = params["text"] as? String ?? ""
        case "host.paths": result = ["appData": root.path, "pictures": root.path, "temp": root.path]
        case "host.close", "host.restart": _ = bridge.store.flushPendingSave()
        case "host.badge", "host.taskbar", "host.window", "host.openURL", "host.reveal": break
        default:
            response["ok"] = false
            response["error"] = ["code": "not_available", "message": method]
        }
        response["result"] = result
        sendJSON(response)
    }

    func sendJSON(_ object: [String: Any]) {
        do { send(try JSONSerialization.data(withJSONObject: object)) }
        catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            peer?.cancel()
        }
    }

    func send(_ bytes: Data, opcode: NWProtocolWebSocket.Opcode = .text) {
        let context = NWConnection.ContentContext(identifier: "bridge", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        peer?.send(content: bytes, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            if let error { FileHandle.standardError.write(Data("\(error)\n".utf8)) }
        })
    }
}

let args = CommandLine.arguments.dropFirst()
guard let port = UInt16(args.first ?? "54087"), port != 0 else {
    FileHandle.standardError.write(Data("Usage: jnl-devhost [port [scan ...]]\n".utf8))
    exit(2)
}
let host = try DevHost(port: port, files: Array(args.dropFirst()))
dispatchMain()
