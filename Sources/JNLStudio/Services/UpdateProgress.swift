import Foundation
import Synchronization

/// Where a check stands, for the notice that keeps the user informed.
package enum UpdatePhase: String, Codable, Sendable {
    case checking, downloading, interrupted, verifying
}

package struct UpdateProgress: Codable, Sendable, Equatable {
    package var phase: UpdatePhase = .checking
    /// Empty until the server has answered.
    package var version = ""
    package var received = 0
    package var total = 0
    /// Rounded up, so 1 means less than a minute. Absent until the speed is known.
    package var minutesLeft: Int?

    package init(phase: UpdatePhase = .checking, version: String = "", received: Int = 0, total: Int = 0,
                 minutesLeft: Int? = nil) {
        self.phase = phase
        self.version = version
        self.received = received
        self.total = total
        self.minutesLeft = minutesLeft
    }

    package var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    /// "12.3" of a package measured in megabytes, the way both systems count.
    package static func megabytes(_ bytes: Int) -> String {
        String(format: "%.1f", Double(bytes) / 1_000_000)
    }
}

/// Speed over the last ten seconds, so that one slow moment does not throw
/// the estimate about.
struct TransferRate {
    private var samples: [(at: ContinuousClock.Instant, received: Int64)] = []

    mutating func add(_ received: Int64, at now: ContinuousClock.Instant = .now) {
        if let last = samples.last, received < last.received { samples = [] }
        samples.append((now, received))
        samples.removeAll { now - $0.at > .seconds(10) }
    }

    func minutesLeft(until total: Int64) -> Int? {
        guard let first = samples.first, let last = samples.last, last.received > first.received,
              last.at - first.at >= .seconds(2) else { return nil }
        let seconds = Double(total - last.received) * ((last.at - first.at) / .seconds(1))
            / Double(last.received - first.received)
        return max(1, Int((seconds / 60).rounded(.up)))
    }
}

/// Written by the transport on its own thread, read by the controller a few
/// times a second.
final class TransferCount: Sendable {
    private let count = Mutex<Int64?>(nil)
    /// Absent until the server has begun to answer this attempt.
    var received: Int64? { count.withLock { $0 } }
    func report(_ received: Int64) { count.withLock { $0 = received } }
}
