import Dispatch
import Synchronization
import Foundation
import JNLWindowsBridge
import Testing

private let id = "5714867D-9192-4711-832A-DCE5F383632B"
private func request(_ method: String, version: String = "1") -> Object? {
    Router.route("""
    {"v":\(version),"kind":"request","method":"\(method)","params":{"text":"底片"},"id":"\(id)"}
    """, studio: BootstrapEndpoint(version: "0.24.0.123", runtime: "runtime", sharedBuffers: true),
    host: { _, params in params["text"] ?? NSNull() }, event: { _, _ in Issue.record("Unexpected event") })
}

@Test func routesRequests() {
    let response = request("studio.hello")
    #expect(response?["id"] as? String == id)
    #expect((response?["result"] as? Object)?["build"] as? Int == 123)
    #expect(request("host.echo")?["result"] as? String == "底片")
    #expect((request("studio.unknown")?["error"] as? Object)?["code"] as? String == "not_available")
    #expect(request("unknown")?["ok"] as? Bool == false)
    #expect(request("host.echo", version: "true")?["ok"] as? Bool == false)
    #expect(request("host.echo", version: "2")?["ok"] as? Bool == false)
}

@Test func convertsRevealURLsToWindowsPathsWithoutLosingCharacters() {
    #expect(WindowsPath.revealPath(from: "file:///C:/Roll%201/%E5%BA%95%23%25%26.tif") == "C:\\Roll 1\\底#%&.tif")
    #expect(WindowsPath.revealPath(from: "file://lab/Raw%20Files/%E5%BA%95.tif") == "\\\\lab\\Raw Files\\底.tif")
    #expect(WindowsPath.revealPath(from: "C:/Roll%20/01.tif") == "C:/Roll%20/01.tif")
    #expect(WindowsPath.revealPath(from: "file:///C:/A%2520B.tif") == "C:\\A%20B.tif")
    #expect(WindowsPath.revealPath(from: "file:///C:/" + String(repeating: "long/", count: 100) + "底.tif")?.hasPrefix("C:\\long\\") == true)
    #expect(WindowsPath.revealPath(from: "file://") == nil)
}

@Test func checksEnvelopeBeforeDispatch() {
    var events: [String] = []
    let endpoint = BootstrapEndpoint(version: "0.24.0.123", runtime: "", sharedBuffers: false)
    for json in ["[]", "not json", #"{"v":1,"kind":"request","id":"x","method":"host.close","params":{}}"#,
                 #"{"v":1,"kind":"event","event":"ui.ready","payload":{}}"#] {
        let response = Router.route(json, studio: endpoint, host: { _, _ in Issue.record("Invalid dispatch") },
                                    event: { name, _ in events.append(name) })
        if events.isEmpty { #expect(response?["ok"] as? Bool == false) }
        else { #expect(response == nil) }
    }
    #expect(events == ["ui.ready"])
}

@Test func validatesPaddedPixels() throws {
    let frame = try PixelFrame(data: Data(count: 32), width: 1, height: 2, rowBytes: 16,
                               format: "rgba16f", colorSpace: "display-p3", purpose: "preview", revision: 8)
    #expect(frame.metadata["bufferId"] as? String == frame.id)
    #expect(JSONSerialization.isValidJSONObject(frame.metadata))
    #expect(throws: BridgeError.self) {
        try PixelFrame(data: Data(count: 16), width: .max, height: 2, rowBytes: 8,
                       format: "rgba8", colorSpace: "srgb", purpose: "test", revision: 1)
    }
}

@Test func retiresSupersededPixelURLsAndConsumesEachOnce() throws {
    func make(_ revision: Int, _ purpose: String = "preview") throws -> PixelFrame {
        try PixelFrame(data: Data(repeating: UInt8(revision), count: 4), width: 1, height: 1,
                       rowBytes: 4, format: "rgba8", colorSpace: "srgb", purpose: purpose, revision: revision)
    }
    var transfers = PixelTransfers()
    let other = try make(1, "histogram")
    try transfers.register(other)
    var frame = try make(0)
    try transfers.register(frame)
    for revision in 1...20 {
        let previous = frame
        frame = try make(revision)
        try transfers.register(frame)
        #expect(transfers.take(previous.id) == nil)
    }
    #expect(transfers.take(frame.id) == frame.data)
    #expect(transfers.take(frame.id) == nil)
    #expect(transfers.take(other.id) == other.data)
    #expect(transfers.isEmpty)
    for i in 1...8 { try transfers.register(make(i, "panel-\(i)")) }
    #expect(throws: BridgeError.self) { try transfers.register(make(1)) }
}

@Test func failingBadgeDoesNotDiscardLaterActionsOrWaiters() async throws {
    let (events, wake) = AsyncStream<Void>.makeStream()
    var iterator = events.makeAsyncIterator()
    let mailbox = WindowMailbox<MutexBox> { wake.yield(()) }
    let host = MutexBox()
    mailbox.submit { _ in throw BridgeError("native_error", "host.badge") }
    mailbox.submit { host in host.count.withLock { $0 += 1 } }
    let response = Task.detached { try mailbox.onWindow { $0.count.withLock { $0 } } }
    for _ in 0..<3 { _ = await iterator.next() }
    var errors = [String]()
    mailbox.drain(host) { errors.append(($0 as? BridgeError)?.message ?? "") }
    #expect(errors == ["host.badge"])
    #expect(try await response.value == 1)

    let pending = Task.detached { try mailbox.onWindow { _ in 42 } }
    _ = await iterator.next()
    mailbox.stop()
    await #expect(throws: CancellationError.self) { try await pending.value }
    #expect(throws: CancellationError.self) { try mailbox.onWindow { _ in 42 } }
}

private final class MutexBox: Sendable {
    let count = Mutex(0)
}

@Test func abandonedURLsExpireAndCancelledTilesFreeCapacity() throws {
    var transfers = PixelTransfers()
    let now = ContinuousClock.now
    for i in 0..<100 {
        let frame = try PixelFrame(data: Data(count: 4), width: 1, height: 1, rowBytes: 4, format: "rgba8",
                                   colorSpace: "srgb", purpose: "thumb-\(i)", revision: i)
        try transfers.register(frame, now: now)
        if i < 92 { transfers.release(frame.id) }
    }
    transfers.expire(now: now + .seconds(16))
    #expect(transfers.isEmpty)
}
