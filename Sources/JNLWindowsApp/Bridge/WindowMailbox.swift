import Dispatch
import Foundation
import Synchronization

/// Only the window thread drains work. A modal panel can reenter the window
/// procedure, so synchronous waiters remain cancellable even during a drain.
public final class WindowMailbox<Host>: Sendable {
    public typealias Work = @Sendable (Host) throws -> Void
    private struct State: Sendable {
        var work: [Work] = []
        var waiters: [UUID: @Sendable () -> Void] = [:]
        var stopped = false
    }
    private let state = Mutex(State())
    private let wake: @Sendable () -> Void

    public init(wake: @escaping @Sendable () -> Void) { self.wake = wake }

    public func submit(_ action: @escaping Work) {
        let queued = state.withLock { state in
            guard !state.stopped else { return false }
            state.work.append(action)
            return true
        }
        if queued { wake() }
    }

    public func drain(_ host: Host, report: (Error) -> Void) {
        let work = state.withLock { state in
            let pending = state.work
            state.work.removeAll()
            return pending
        }
        for action in work {
            do { try action(host) }
            catch { report(error) }
        }
    }

    public func onWindow<T: Sendable>(_ operation: @escaping @Sendable (Host) throws -> T) throws -> T {
        let id = UUID()
        let done = DispatchSemaphore(value: 0)
        let result = Mutex<Result<T, Error>?>(nil)
        let queued = state.withLock { state in
            guard !state.stopped else { return false }
            state.waiters[id] = { done.signal() }
            state.work.append { [weak self] host in
                guard self?.state.withLock({ $0.waiters[id] != nil }) == true else { return }
                let output = Result { try operation(host) }
                if let signal = self?.state.withLock({ $0.waiters.removeValue(forKey: id) }) {
                    result.withLock { $0 = output }
                    signal()
                }
            }
            return true
        }
        guard queued else { throw CancellationError() }
        wake()
        done.wait()
        return try result.withLock {
            guard let value = $0 else { throw CancellationError() }
            return try value.get()
        }
    }

    /// Stop before asking the main actor to flush. Otherwise it may be
    /// waiting on the very STA that is waiting on the flush.
    public func stop() {
        let waiters = state.withLock { state in
            state.stopped = true
            state.work.removeAll()
            let pending = state.waiters
            state.waiters.removeAll()
            return pending
        }
        for signal in waiters.values { signal() }
    }

    public func resume() { state.withLock { $0.stopped = false } }
}
