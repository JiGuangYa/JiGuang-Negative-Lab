import Dispatch
import Foundation
import JNLWindowsBridge
import Testing

/// The STA cannot drain messages while it waits for the main actor to flush.
/// Exercise both a queued call and shutdown reentering an open native panel.
struct QuitMailboxTests {
    private enum Stop: CaseIterable, Sendable { case beforeDrain, duringDrain, insidePanel }

    @Test(.timeLimit(.minutes(1)))
    func shutdownUnblocksTheMainActorAndAVetoAllowsNewCalls() async throws {
        try await withCheckedThrowingContinuation { (finished: CheckedContinuation<Void, Error>) in
            // A dedicated window thread, independent of the cooperative pool.
            Thread.detachNewThread {
                let wake = DispatchSemaphore(value: 0)
                let mailbox = WindowMailbox<Int> { wake.signal() }
                defer { mailbox.stop() }
                do {
                    for turn in 1...32 {
                        for stop in Stop.allCases { try Self.round(turn, stop, mailbox, wake) }
                    }
                    finished.resume()
                } catch { finished.resume(throwing: error) }
            }
        }
    }

    private static func round(_ turn: Int, _ stop: Stop, _ mailbox: WindowMailbox<Int>,
                              _ wake: DispatchSemaphore) throws {
        let flushed = DispatchSemaphore(value: 0)
        @Sendable func wait(_ signal: DispatchSemaphore, _ stage: String) throws {
            try #require(signal.wait(timeout: .now() + 10) == .success, "Quit \(turn), \(stop): \(stage)")
        }
        @Sendable func query() throws {
            mailbox.stop()
            Task { @MainActor in
                defer { flushed.signal() }
                #expect(throws: CancellationError.self) { try mailbox.onWindow { $0 } }
            }
            try wait(flushed, "window waiting for the main actor to flush")
            mailbox.resume() // WM_QUERYENDSESSION was vetoed
        }
        if stop == .duringDrain {
            mailbox.submit { _ in try query() }
            try wait(wake, "panel queued before the synchronous call")
        }
        let returned = DispatchSemaphore(value: 0)
        Task { @MainActor in
            defer { returned.signal() }
            #expect(throws: CancellationError.self) {
                try mailbox.onWindow { host in
                    // In the other cases this waiter has already been removed,
                    // including from a batch the window took before stop().
                    try #require(stop == .insidePanel)
                    try query()
                    return host
                }
            }
        }
        try wait(wake, "synchronous call queued")
        if stop == .beforeDrain { try query() }
        mailbox.drain(turn) { Issue.record($0) }
        try wait(returned, "cancelled caller returned")

        Task { @MainActor in
            defer { returned.signal() }
            do {
                let value = try mailbox.onWindow { host in host }
                #expect(value == turn)
            } catch { Issue.record(error) }
        }
        try wait(wake, "new call after veto")
        mailbox.drain(turn) { Issue.record($0) }
        try wait(returned, "new caller returned")
    }
}
