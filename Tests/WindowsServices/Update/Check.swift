import Foundation
import JNLStudio
import JNLWindowsUpdate

// Test-only executable. Never packaged. The parent process owns a loopback
// listener and one-use signing key. No feed URL defaults to a live server.
@main struct UpdateCheck {
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 7, let port = UInt16(args[1]), port > 0, let build = Int(args[4]) else {
            throw StudioUpdateError.invalidManifest
        }
        let feed = URL(string: "http://127.0.0.1:\(port)/update.json")!
        let verifier = WindowsUpdateVerifier(publicKey: args[2])
        let app = URL(fileURLWithPath: args[3])
        let root = URL(fileURLWithPath: args[5], isDirectory: true)
        let mode = args[6]
        var failure: Error?
        var quit = false
        let transport = WindowsUpdateTransport(cache: root.appendingPathComponent("partial"))
        let host = WindowsUpdateHost(app: app, transport: transport, verifier: verifier,
            notice: { if case .failure(let error) = $0 { failure = error } },
            confirm: { _ in false }, quit: { superseded in quit = !superseded })
        let controller = UpdateController(host: host, verifier: verifier, feedURL: feed,
            updatesDirectory: root.appendingPathComponent("stage"), currentVersion: "0", currentBuild: build)
        // Every run is cut off once by the loopback server.
        var phases: [UpdatePhase] = []
        controller.onProgress = { value in
            if let value, phases.last != value.phase {
                print("\(value.phase) \(value.received)/\(value.total)")
                phases.append(value.phase)
            }
        }
        await controller.check(userInitiated: true)
        guard phases.contains(.interrupted), phases.contains(.downloading) else { throw StudioUpdateError.invalidManifest }
        if mode == "bad-sha" || mode == "bad-signature" {
            guard controller.readyUpdate == nil, let error = failure as? StudioUpdateError else {
                throw StudioUpdateError.invalidManifest
            }
            switch (mode, error) {
            case ("bad-sha", .invalidArchive), ("bad-signature", .invalidSignature): print("Rejected", mode)
            default: throw error
            }
            return
        }
        if let failure { throw failure }
        guard let update = controller.readyUpdate else { throw StudioUpdateError.invalidManifest }
        if mode == "tamper" {
            let f = try FileHandle(forWritingTo: update.bundleURL)
            try f.seek(toOffset: 512)
            try f.write(contentsOf: Data("altered".utf8))
            try f.close()
            controller.restartToUpdate()
            guard failure != nil, !quit else { throw StudioUpdateError.invalidArchive }
            print("Rejected staged tamper")
        } else if mode == "install" {
            controller.restartToUpdate()
            if let failure { throw failure }
            guard quit else { throw StudioUpdateError.invalidArchive }
            // The test process hosts the update controller while an adjacent
            // --self-test process owns the WebView. Hold the PID Inno waits
            // on until that host finishes checkpointing and closes.
            try Data().write(to: root.appendingPathComponent("quit-requested"))
            for _ in 0..<300 {
                if FileManager.default.fileExists(atPath: root.appendingPathComponent("closed").path) { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            print("Installer started and quit requested")
        } else if mode == "quit" {
            host.installOnQuit(controller)
            print("Installing on quit")
        } else {
            print("Verified installer", update.manifest.version, update.manifest.build)
        }
    }
}
