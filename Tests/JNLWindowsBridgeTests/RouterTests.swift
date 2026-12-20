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
