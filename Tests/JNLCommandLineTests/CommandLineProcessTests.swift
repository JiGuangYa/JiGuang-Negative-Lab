import Dispatch
import Foundation
import Synchronization
import Testing
@testable import JNLStudio
#if os(macOS)
import Darwin
#elseif os(Windows)
@testable import JNLCommandLine
import WinSDK
#endif

/// Exercise the command shipped with the app. Neither the fixture nor the
/// child process should consult an existing library, queue or preferences.
@Suite(.serialized)
struct CommandLineProcessTests {
    static var executable: URL {
        #if os(Windows)
        URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("jnl.exe")
        #else
        final class TestBundle {}
        return Bundle(for: TestBundle.self).bundleURL.deletingLastPathComponent().appendingPathComponent("jnl")
        #endif
    }

    static func environment(_ root: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        for key in ["LIBRARY", "PRESETS", "FILM_STRIP_TEMPLATES", "SCAN_RIGS", "COLOR_LOOKS",
                    "SMART_ALBUMS", "PHOTO_ALBUMS", "EXPORT_QUEUE", "EXPORT_DESTINATION"] {
            env["JNL_" + key + "_PATH"] = root.appendingPathComponent(key).path
        }
        env["JNL_DEFAULTS_SUITE"] = root.appendingPathComponent("defaults").path
        return env
    }

    private struct Run {
        let status: Int32
        let stdout: Data
        let stderr: Data

        var errors: String { String(decoding: stderr, as: UTF8.self) }

        func objects() throws -> [[String: Any]] {
            try stdout.split(separator: 10).map { line in
                try #require(JSONSerialization.jsonObject(with: Data(line)) as? [String: Any])
            }
        }
    }

    private enum Consumer: Sendable { case drain, close, interrupt }

    private func run(_ root: URL, _ args: [String], consumer: Consumer = .drain) throws -> Run {
        let child = Process()
        child.executableURL = Self.executable
        child.environment = Self.environment(root)
        child.currentDirectoryURL = root
        child.arguments = args
        let out = Pipe(), err = Pipe()
        child.standardOutput = out
        child.standardError = err
        let done = DispatchGroup()
        let stdout = Mutex(Data()), stderr = Mutex(Data())
        done.enter()
        child.terminationHandler = { _ in done.leave() }
        try child.run()
        #if os(macOS)
        // Do not take a Process lock on the thread that must drain stdout.
        let pid = child.processIdentifier
        #endif
        // Reading to EOF on one pipe first can deadlock once the other is full.
        DispatchQueue.global().async(group: done) {
            let data = err.fileHandleForReading.readDataToEndOfFile()
            stderr.withLock { $0 = data }
        }
        DispatchQueue.global().async(group: done) {
            let pipe = out.fileHandleForReading
            var data = Data()
            if consumer != .drain {
                data = pipe.readData(ofLength: 1)
                if consumer == .close { try? pipe.close() }
                #if os(macOS)
                if consumer == .interrupt, !data.isEmpty { _ = kill(pid, SIGINT) }
                #endif
            }
            if consumer != .close { data.append(pipe.readDataToEndOfFile()) }
            stdout.withLock { $0 = data }
        }
        guard done.wait(timeout: .now() + 90) == .success else {
            let running = child.isRunning
            if running { child.terminate() }
            throw FileDevelopment.Failure("Timed out waiting for jnl or one of its pipes (running: \(running))")
        }
        #expect(child.terminationReason == .exit)
        let result = Run(status: child.terminationStatus, stdout: stdout.withLock { $0 }, stderr: stderr.withLock { $0 })
        print("jnl \(consumer) exit=\(result.status), stdout: \(result.stdout.count) bytes, standard error: \(result.stderr.count) bytes")
        return result
    }

    @Test func literalPathsAndLongFolders() throws {
        let root = try CommandLineTests().fixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        // Set up and inspect the fixture even when the test host itself
        // is subject to MAX_PATH. Only unprefixed paths go to the CLI.
        func disk(_ url: URL) -> URL {
            #if os(Windows)
            return URL(fileURLWithPath: WindowsFile.accessPath(url), isDirectory: url.hasDirectoryPath)
            #else
            return url
            #endif
        }
        func contents(_ directory: URL) throws -> [String] {
            #if os(Windows)
            // FileManager's URL enumerator can return an empty list for an
            // extended path. Inspect every directory entry, including hidden
            // files and any staging files the command might have left.
            var info = WIN32_FIND_DATAW()
            let handle = try #require(WindowsFile.withPath(directory.path + "/*") { FindFirstFileW($0, &info) })
            try #require(handle != INVALID_HANDLE_VALUE)
            defer { FindClose(handle) }
            var files = [String]()
            repeat {
                let name = withUnsafeBytes(of: info.cFileName) {
                    String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
                }
                if name != "." && name != ".." { files.append(name) }
            } while FindNextFileW(handle, &info)
            let code = GetLastError()
            try #require(code == ERROR_NO_MORE_FILES)
            return files
            #else
            return try fm.contentsOfDirectory(atPath: directory.path)
            #endif
        }
        let frame = try Data(contentsOf: root.appendingPathComponent("scans/frame.bmp"))
        let name = "é 雪 e\u{301} # %20 🎞"
        let long = String(repeating: "subfolder-1234567890/", count: 14)
        for prefix in ["", long] {
            let scans = root.appendingPathComponent(prefix + "raw 片", isDirectory: true)
            #if os(Windows)
            try WindowsFile.createFolders(scans)
            #else
            try fm.createDirectory(at: scans, withIntermediateDirectories: true)
            #endif
            let source = scans.appendingPathComponent(name + ".bmp")
            try frame.write(to: disk(source))
            let prints = root.appendingPathComponent(prefix + "prints 雪", isDirectory: true)
            let target = prints.appendingPathComponent(name + "-JNL.jpg")
            if !prefix.isEmpty { #expect(min(source.path.utf16.count, target.path.utf16.count) > 260) }
            let result = try run(root, ["develop", source.path, "--out", prints.path, "--json"])
            print("jnl local UTF16 input=\(source.path.utf16.count) output=\(target.path.utf16.count), standard error: \(result.stderr.count) bytes")
            try #require(result.status == 0, "\(result.errors)")
            #expect(result.stderr.isEmpty)
            let objects = try result.objects()
            try #require(objects.count == 2)
            #expect(objects[0]["input"] as? String == source.path)
            #expect(objects[0]["output"] as? String == target.path)
            #expect(objects[0]["ok"] as? Bool == true)
            #expect(objects[1] as? [String: Int] == ["total": 1, "succeeded": 1, "failed": 0])
            #expect(try Data(contentsOf: disk(target)).starts(with: [0xff, 0xd8]))
            let listed = try run(root, ["develop", scans.path, "--out", prints.path, "--json", "--overwrite"])
            #expect(listed.status == 0, "\(listed.errors)")
            #expect(try listed.objects().first?["output"] as? String == target.path)
            #expect(try contents(prints) == [target.lastPathComponent])
            if !prefix.isEmpty {
                let tiff = try run(root, ["develop", source.path, "--out", prints.path, "--format", "tiff", "--json"])
                try #require(tiff.status == 0, "\(tiff.errors)")
                let output = prints.appendingPathComponent(name + "-JNL.tif")
                #expect(try tiff.objects().first?["output"] as? String == output.path)
                let data = try Data(contentsOf: disk(output))
                #expect(data.starts(with: [73, 73, 42, 0]) || data.starts(with: [77, 77, 0, 42]))
                #expect(try contents(prints).sorted() == [target.lastPathComponent, output.lastPathComponent].sorted())
            }
            #expect(try Data(contentsOf: disk(source)) == frame)
        }
    }

    #if os(Windows)
    @Test func uncOutputIsPreservedWithoutContactingAServer() throws {
        let root = try CommandLineTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let service = FileDevelopment(storage: .init(environment: Self.environment(root)))
        // --out has an explicit directory hint. Only parse and append with a
        // file hint. Never stat, resolve, enumerate or open the network path.
        for (argument, expected) in [
            (#"\\example.invalid\share\底片 # %20"#, "//example.invalid/share/底片 # %20"),
            ("//example.invalid/share/roll", "//example.invalid/share/roll"),
            (#"\\?\UNC\example.invalid\share\roll"#, "//?/UNC/example.invalid/share/roll")
        ] {
            let args = [root.appendingPathComponent("scans/frame.bmp").path, "--out", argument]
            let parsed = try DevelopArguments(args[...], using: service)
            #expect(parsed.output.path == expected)
            #expect(parsed.output.appendingPathComponent("out.jpg", isDirectory: false).path == expected + "/out.jpg")
        }
    }
    #endif

    @Test func equivalentAccentsCannotOverwriteAnEarlierExport() throws {
        let root = try CommandLineTests().fixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("scans/frame.bmp")
        let inputs = ["scans/caf\u{e9}.bmp", "cafe\u{301}.bmp"].map { root.appendingPathComponent($0) }
        for input in inputs { try fm.copyItem(at: source, to: input) }
        let result = try run(root, ["develop"] + inputs.map(\.path) + ["--out", "prints", "--json", "--overwrite"])
        #expect(result.status == 1)
        let rows = try result.objects()
        try #require(rows.count == 3)
        for (input, row) in zip(inputs, rows) {
            // Preserve both raw spellings in JSON. ExportTargets treats the
            // filenames as equivalent even on volumes that store both.
            #expect((row["input"] as? String)?.utf8.elementsEqual(input.path.utf8) == true)
        }
        #expect(rows[0]["ok"] as? Bool == true && rows[1]["ok"] as? Bool == false)
        #expect(rows.last as? [String: Int] == ["total": 2, "succeeded": 1, "failed": 1])
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("prints").path) == ["café-JNL.jpg"])
        let repeated = try run(root, ["develop", source.path, source.path, "--out", "new", "--json", "--overwrite"])
        #expect(repeated.status == 1)
        #expect(try repeated.objects().last as? [String: Int] == ["total": 2, "succeeded": 1, "failed": 1])
    }

    @Test func argumentsAndMissingInputs() throws {
        let root = try CommandLineTests().fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../VERSION")
        let expected = try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let version = try run(root, ["--version"])
        #expect(version.status == 0 && version.stderr.isEmpty)
        #expect(String(decoding: version.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == expected)
        let args = ["develop", "scans/frame.bmp", "--json", "--out", "prints"]
        let bad = try run(root, args + ["--json"])
        #expect(bad.status == 2 && bad.stdout.isEmpty)
        #expect(bad.errors.split(whereSeparator: \.isNewline).count == 1)
        let missing = "missing %20 片.tif"
        let result = try run(root, args + [missing, "scans/frame.bmp/impossible.jpg"])
        #expect(result.status == 1)
        let rows = try result.objects()
        try #require(rows.count == 4)
        #expect(rows.first?["ok"] as? Bool == true)
        // The working directory can include an extra /private prefix on macOS.
        let reported = try #require(rows[1]["input"] as? String)
        #expect(reported.hasSuffix("/" + root.lastPathComponent + "/" + missing))
        #expect(rows[1]["ok"] as? Bool == false && rows[1]["output"] == nil)
        #expect(rows[2]["ok"] as? Bool == false && rows[2]["error"] != nil)
        #expect(rows.last as? [String: Int] == ["total": 3, "succeeded": 1, "failed": 2])
        #expect(result.errors.contains(missing) && result.errors.split(whereSeparator: \.isNewline).count == 2)
        let source = root.appendingPathComponent("scans/frame.bmp")
        let original = try Data(contentsOf: source)
        let invalid = try run(root, ["develop", source.path, "--out", source.path, "--overwrite", "--json"])
        #expect(invalid.status == 1 && !invalid.stderr.isEmpty)
        #expect(try invalid.objects().last as? [String: Int] == ["total": 1, "succeeded": 0, "failed": 1])
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func folderCycleAndRepeatedInputs() throws {
        let root = try CommandLineTests().fixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let source = root.appendingPathComponent("scans/frame.bmp")
        let original = try Data(contentsOf: source)
        #if os(Windows)
        // Directory junctions need no Developer Mode or elevated permissions.
        func command(_ arguments: [String]) throws {
            let system = try #require(ProcessInfo.processInfo.environment["SystemRoot"])
            let cmd = Process()
            cmd.executableURL = URL(fileURLWithPath: system).appendingPathComponent("System32/cmd.exe")
            cmd.currentDirectoryURL = root
            cmd.arguments = ["/d", "/c"] + arguments
            cmd.standardOutput = FileHandle.nullDevice
            try cmd.run()
            cmd.waitUntilExit()
            try #require(cmd.terminationStatus == 0)
        }
        try command(["mklink", "/J", #"scans\again"#, "scans"])
        defer { try? command(["rmdir", #"scans\again"#]) }
        #else
        try fm.createSymbolicLink(at: root.appendingPathComponent("scans/again"), withDestinationURL: source.deletingLastPathComponent())
        #endif
        let args = ["develop", "scans", "--out", "prints", "--json", "--overwrite"]
        let folder = try run(root, args)
        #expect(folder.status == 0, "folder cycle produced \(folder.stdout.count) bytes")
        #expect(try folder.objects().last as? [String: Int] == ["total": 1, "succeeded": 1, "failed": 0])
        let explicit = try run(root, args + ["scans/frame.bmp", source.path])
        // An explicit repeat cannot overwrite an earlier export in this run.
        #expect(explicit.status == 1)
        #expect(try explicit.objects().last as? [String: Int] == ["total": 3, "succeeded": 1, "failed": 2])
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("prints").path) == ["frame-JNL.jpg"])
        #expect(try Data(contentsOf: source) == original)
    }

    /// Both streams exceed a pipe buffer. The valid inputs bracket the
    /// errors so a premature exit or continuing after a broken pipe is visible.
    static let invalidCount = 640
    static let streamArguments = ["develop", "scans/frame.bmp", "broken", "last.bmp", "--out", "prints", "--json"]

    static func streamFixture() throws -> URL {
        let root = try CommandLineTests().fixture()
        let broken = root.appendingPathComponent("broken", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: broken, withIntermediateDirectories: true)
        let name = String(repeating: "bad-scan-", count: 8)
        for index in 0..<invalidCount {
            try Data([0]).write(to: broken.appendingPathComponent("\(name)\(index).jpg"))
        }
        try fm.copyItem(at: root.appendingPathComponent("scans/frame.bmp"), to: root.appendingPathComponent("last.bmp"))
        return root
    }

    @Test func drainsBothStreamsAndHandlesClosedReader() throws {
        let root = try Self.streamFixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let args = Self.streamArguments
        let closed = try run(root, args, consumer: .close)
        #expect(closed.stdout.count == 1 && closed.status == 1 && !closed.stderr.isEmpty)
        #expect(!closed.errors.contains("Fatal error") && !closed.errors.contains("Backtrace"))
        #expect(try fm.contentsOfDirectory(atPath: root.appendingPathComponent("prints").path) == ["frame-JNL.jpg"])
        let result = try run(root, args + ["--overwrite"])
        #expect(result.status == 1)
        #expect(result.stdout.count > 65_536 && result.stderr.count > 65_536)
        let rows = try result.objects()
        let count = Self.invalidCount
        try #require(rows.count == count + 3)
        #expect(rows.first?["ok"] as? Bool == true && rows[count + 1]["ok"] as? Bool == true)
        #expect(rows.last as? [String: Int] == ["total": count + 2, "succeeded": 2, "failed": count])
        let diagnostics = result.errors.split(whereSeparator: \.isNewline)
        try #require(diagnostics.count == count)
        for (row, line) in zip(rows.dropFirst(), diagnostics) {
            let input = try #require(row["input"] as? String), error = try #require(row["error"] as? String)
            #expect(row["ok"] as? Bool == false && row["output"] == nil)
            #expect(line == input + " — " + error)
        }
    }

    #if os(macOS)
    @Test func interruptAfterPublication() throws {
        let root = try Self.streamFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let cancelled = try run(root, Self.streamArguments, consumer: .interrupt)
        #expect(cancelled.status == 130)
        let rows = try cancelled.objects()
        #expect(rows.first?["ok"] as? Bool == true && rows.last?["total"] == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("prints").path) == ["frame-JNL.jpg"])
    }
    #endif
}
