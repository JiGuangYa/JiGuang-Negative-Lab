import Foundation

public typealias Object = [String: Any]

public struct BridgeError: Error {
    public let code: String
    public let message: String

    public init(_ code: String, _ message: String) {
        self.code = code
        self.message = message
    }
}

public protocol StudioBridgeEndpoint {
    func call(_ method: String, params: Object) throws -> Any
}

public struct BootstrapEndpoint: StudioBridgeEndpoint {
    private let info: Object

    public init(version: String, runtime: String, sharedBuffers: Bool) {
        let parts = version.split(separator: ".")
        info = [
            "version": parts.prefix(3).joined(separator: "."),
            "build": Int(parts.last ?? "") ?? 0,
            "bridgeVersion": 1,
            "webView2": runtime,
            "capabilities": ["studio": false, "sharedBuffers": sharedBuffers, "pixelURL": true]
        ]
    }

    public func call(_ method: String, params: Object) throws -> Any {
        guard method == "studio.hello" else {
            throw BridgeError("not_available", "This build does not include the studio engine.")
        }
        return info
    }
}

public enum Router {
    public static func event(_ name: String, payload: Object) -> Object {
        ["v": 1, "kind": "event", "event": name, "payload": payload]
    }

    public static func route(
        _ json: String, studio: any StudioBridgeEndpoint,
        host: (String, Object) throws -> Any,
        event: (String, Object) -> Void
    ) -> Object? {
        var id = ""
        do {
            guard let body = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object else {
                throw BridgeError("invalid_request", "Expected a JSON object.")
            }
            id = body["id"] as? String ?? ""
            guard let version = body["v"] as? NSNumber,
                  String(cString: version.objCType) != "c", version == 1 else {
                throw BridgeError("unsupported_version", "Expected bridge version 1.")
            }
            if body["kind"] as? String == "event", let name = body["event"] as? String,
               let payload = body["payload"] as? Object {
                event(name, payload)
                return nil
            }
            guard body["kind"] as? String == "request", UUID(uuidString: id) != nil,
                  let method = body["method"] as? String, let params = body["params"] as? Object else {
                throw BridgeError("invalid_request", "Expected a UUID, method and parameters.")
            }
            let result: Any
            if method.hasPrefix("host.") {
                result = try host(method, params)
            } else if method.hasPrefix("studio.") {
                result = try studio.call(method, params: params)
            } else {
                throw BridgeError("method_not_found", "Unknown method namespace.")
            }
            return ["v": 1, "kind": "response", "id": id, "ok": true, "result": result]
        } catch {
            let failure = error as? BridgeError ?? BridgeError("host_error", error.localizedDescription)
            return ["v": 1, "kind": "response", "id": id, "ok": false,
                    "error": ["code": failure.code, "message": failure.message]]
        }
    }
}

public struct PixelFrame {
    public let id = UUID().uuidString
    public let purpose: String
    public let revision: Int
    public let data: Data
    public let metadata: Object

    public init(data: Data, width: Int, height: Int, rowBytes: Int, format: String,
                colorSpace: String, purpose: String, revision: Int) throws {
        guard width > 0, height > 0, rowBytes > 0, ["rgba8", "rgba16f"].contains(format),
              ["srgb", "display-p3"].contains(colorSpace), width <= rowBytes / (format == "rgba8" ? 4 : 8),
              data.count.isMultiple(of: rowBytes), data.count / rowBytes == height else {
            throw BridgeError("invalid_pixels", "Invalid pixel format or dimensions.")
        }
        self.data = data
        self.purpose = purpose
        self.revision = revision
        metadata = ["v": 1, "kind": "pixels", "bufferId": id, "width": width,
                    "height": height, "rowBytes": rowBytes, "format": format,
                    "colorSpace": colorSpace, "purpose": purpose, "revision": revision]
    }
}

/// Single-use URL ownership lives on the STA. Cancellation normally retires
/// a transfer immediately. The deadline also covers a lost browser message.
public struct PixelTransfers {
    private var pending: [String: (frame: PixelFrame, expires: ContinuousClock.Instant)] = [:]
    public init() {}
    public var isEmpty: Bool { pending.isEmpty }

    public mutating func expire(now: ContinuousClock.Instant = .now) {
        pending = pending.filter { $0.value.expires > now }
    }

    public mutating func register(_ frame: PixelFrame, now: ContinuousClock.Instant = .now) throws {
        expire(now: now)
        pending = pending.filter {
            $0.value.frame.purpose != frame.purpose || $0.value.frame.revision >= frame.revision
        }
        guard pending.count < 8 else {
            throw BridgeError("busy", "Too many pending pixel transfers.")
        }
        pending[frame.id] = (frame, now + .seconds(15))
    }

    public mutating func release(_ id: String) {
        pending[id] = nil
    }

    public mutating func take(_ id: String) -> Data? {
        expire()
        return pending.removeValue(forKey: id)?.frame.data
    }
}
