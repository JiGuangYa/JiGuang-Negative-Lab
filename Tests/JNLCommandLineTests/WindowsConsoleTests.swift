#if os(Windows)
import Foundation
import Testing
import WinSDK
import JNLStudio

extension CommandLineProcessTests {
    @Test func privateConsoleInterrupts() async throws {
        // Only an isolated Swift Testing child may detach from its console.
        let result = try await #require(processExitsWith: .success, observing: [\.standardOutputContent]) {
            for useBreak in [false, true] {
                do { try CommandLineProcessTests.interruptPrivateChild(useBreak: useBreak) }
                catch { print(error.localizedDescription) }
            }
        }
        let proof = String(decoding: result.standardOutputContent, as: UTF8.self)
        print(proof)
        #expect(proof.contains("CTRL_C_EVENT exit=130"))
        #expect(proof.contains("CTRL_BREAK_EVENT exit=130"))
    }

    private static func interruptPrivateChild(useBreak: Bool) throws {
        guard ExitTest.current != nil else { throw FileDevelopment.Failure("Missing private test host") }
        let root = try streamFixture()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: root) }
        let frame = root.appendingPathComponent("scans/frame.bmp")
        let original = try Data(contentsOf: frame)
        let prints = root.appendingPathComponent("prints")
        func check(_ ok: Bool, _ operation: String) throws {
            if !ok { throw FileDevelopment.Failure("\(operation) failed, Win32 \(GetLastError())") }
        }
        // A private backpressured pipe lets the first photo commit but
        // prevents the command from finishing before we send Ctrl-C.
        var security = SECURITY_ATTRIBUTES()
        security.nLength = DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size)
        security.bInheritHandle = true
        var reader: HANDLE?, writer: HANDLE?
        try check(CreatePipe(&reader, &writer, &security, 4096), "CreatePipe")
        defer { CloseHandle(reader); CloseHandle(writer) }
        try check(SetHandleInformation(reader, DWORD(HANDLE_FLAG_INHERIT), 0), "SetHandleInformation")
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        startup.dwFlags = DWORD(STARTF_USESTDHANDLES) | DWORD(STARTF_USESHOWWINDOW)
        startup.wShowWindow = WORD(SW_HIDE)
        startup.hStdOutput = writer
        startup.hStdError = writer
        var child = PROCESS_INFORMATION()
        var command = Array(("\"jnl.exe\" " + streamArguments.joined(separator: " ")).utf16) + [0]
        let env = environment(root).map { $0.key + "=" + $0.value }.sorted { $0.lowercased() < $1.lowercased() }
        var block = Array((env.joined(separator: "\0") + "\0\0").utf16)
        let flags = DWORD(CREATE_NEW_CONSOLE) | DWORD(CREATE_UNICODE_ENVIRONMENT)
        let started = executable.path.withCString(encodedAs: UTF16.self) { file in
            root.path.withCString(encodedAs: UTF16.self) { directory in
                CreateProcessW(file, &command, nil, nil, true, flags, &block, directory, &startup, &child)
            }
        }
        try check(started, "CreateProcessW")
        defer {
            if WaitForSingleObject(child.hProcess, 0) == WAIT_TIMEOUT {
                TerminateProcess(child.hProcess, 1)
                WaitForSingleObject(child.hProcess, 5000)
            }
            CloseHandle(child.hProcess)
            CloseHandle(child.hThread)
        }
        let deadline = ContinuousClock.now + .seconds(90)
        var pending: DWORD = 0
        while pending == 0 {
            try check(WaitForSingleObject(child.hProcess, 10) == WAIT_TIMEOUT && ContinuousClock.now < deadline,
                      "Wait for first record")
            try check(PeekNamedPipe(reader, nil, 0, nil, &pending, nil), "PeekNamedPipe")
        }
        try check(fm.fileExists(atPath: prints.appendingPathComponent("frame-JNL.jpg").path), "First export")
        _ = FreeConsole()
        try check(AttachConsole(child.dwProcessId), "AttachConsole")
        defer { FreeConsole() }
        // Ignore the interrupts in this host only, after starting the child. A group
        // ID cannot target CTRL_C_EVENT. Refuse to broadcast on a shared console.
        try check(SetConsoleCtrlHandler({ _ in true }, true), "Ignore Ctrl-C and Ctrl-Break")
        var clients = [DWORD](repeating: 0, count: 2)
        try check(GetConsoleProcessList(&clients, 2) == 2 && Set(clients) == [GetCurrentProcessId(), child.dwProcessId],
                  "Private console membership")
        try check(GenerateConsoleCtrlEvent(useBreak ? DWORD(CTRL_BREAK_EVENT) : DWORD(CTRL_C_EVENT), 0), "GenerateConsoleCtrlEvent")
        let gated = pending
        var buffer = [UInt8](repeating: 0, count: 4096)
        while WaitForSingleObject(child.hProcess, 10) == WAIT_TIMEOUT {
            try check(ContinuousClock.now < deadline, "Wait for cancellation")
            try check(PeekNamedPipe(reader, nil, 0, nil, &pending, nil), "PeekNamedPipe")
            if pending > 0 {
                var count: DWORD = 0
                try check(ReadFile(reader, &buffer, min(pending, 4096), &count, nil), "Drain output")
            }
        }
        var status: DWORD = 0
        try check(GetExitCodeProcess(child.hProcess, &status), "GetExitCodeProcess")
        let event = useBreak ? "CTRL_BREAK_EVENT" : "CTRL_C_EVENT"
        let files = try fm.contentsOfDirectory(atPath: prints.path)
        guard status == 130, files == ["frame-JNL.jpg"],
              try Data(contentsOf: frame) == original else {
            throw FileDevelopment.Failure("\(event) status \(status), exports \(files)")
        }
        print("\(event) exit=\(status) clients=2 exports=1, gated stdout and standard error: \(gated) bytes")
    }
}
#endif
