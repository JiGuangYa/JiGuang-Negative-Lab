import CJNLWindowsShell
import Foundation
import JNLCore
import JNLWindowsBridge

func check(_ code: Int32, _ operation: String) throws {
    if code < 0 {
        throw BridgeError("native_error", "\(operation) failed (HRESULT 0x\(String(UInt32(bitPattern: code), radix: 16))).")
    }
}

func nativeText(_ action: (UnsafeMutablePointer<UnsafeMutablePointer<UInt16>?>) -> Int32) throws -> String {
    var value: UnsafeMutablePointer<UInt16>?
    defer { jnl_free(value) }
    try check(action(&value), "Read native string")
    guard let value else { throw BridgeError("native_error", "No value returned.") }
    return String(decodingCString: value, as: UTF16.self)
}

extension String {
    var wide: [UInt16] { Array(utf16) + [0] }
}

private let modes = ["dark", "light", "system"]

func themeInfo() -> Object {
    let theme = jnl_theme()
    return [
        "mode": modes.indices.contains(Int(theme.mode)) ? modes[Int(theme.mode)] : modes[0],
        "dark": theme.dark != 0, "accent": String(format: "#%06X", theme.accent),
        "highContrast": theme.highContrast != 0, "mica": theme.mica != 0, "fullscreen": theme.fullscreen != 0,
        "reducedTransparency": theme.transparency == 0, "reducedMotion": theme.animations == 0,
        "textScale": Double(theme.textScale) / 100
    ]
}

func pick(kind: String, name: String) throws -> [String] {
    let dialog: Int32
    var filter = ""
    switch kind {
    case "import", "flat": dialog = 0
    case "preset", "template": dialog = 0; filter = "*.json"
    case "cube": dialog = 0; filter = "*.cube"
    case "softProof": dialog = 0; filter = "*.icc;*.icm"
    case "editor": dialog = 0; filter = "*.exe"
    case "recipe": dialog = 0; filter = "*.jpg;*.jpeg;*.png;*.heic;*.bmp;*.tif;*.txt"
    case "log": dialog = 0; filter = FrameLog.importExtensions.map { "*." + $0 }.joined(separator: ";")
    case "folder", "watch": dialog = 1
    case "save", "savePreset", "saveTemplate", "saveSheet", "saveCard", "saveLog", "saveAlbum": dialog = 2
    default: throw BridgeError("invalid_params", "Unknown picker type.")
    }
    var list: UnsafeMutablePointer<UInt16>?
    defer { jnl_free(list) }
    try check(jnl_dialog(dialog, name.wide, filter.wide, &list), "File dialog")
    guard var cursor = list else { return [] }
    var paths: [String] = []
    while cursor.pointee != 0 {
        let path = String(decodingCString: cursor, as: UTF16.self)
        paths.append(path)
        cursor += path.utf16.count + 1
    }
    return paths
}

func hostCall(_ method: String, _ params: Object) throws -> Any {
    let invalid = BridgeError("invalid_params", "Invalid parameters for \(method).")
    func string(_ key: String) throws -> String {
        guard let text = params[key] as? String, !text.utf16.contains(0) else { throw invalid }
        return text
    }
    switch method {
    case "host.pick", "host.openFiles", "host.pickFolder", "host.saveFile":
        let kinds = ["host.openFiles": "import", "host.pickFolder": "folder", "host.saveFile": "save"]
        let kind = try kinds[method] ?? string("kind")
        let defaults = ["savePreset": "Preset.json", "saveTemplate": "JNL-Template.jnltemplate.json",
                        "saveSheet": "Contact-Sheet.pdf", "saveCard": "JNL-Recipe.jpg", "saveLog": "Frame-Log.csv",
                        "saveAlbum": "Album.html"]
        let name = try params["name"] != nil ? string("name") : (defaults[kind] ?? "")
        let paths = try pick(kind: kind, name: name)
        if method == "host.pickFolder" || method == "host.saveFile" { return paths.first as Any? ?? NSNull() }
        return paths
    case "host.reveal":
        let input = try string(params["path"] == nil ? "url" : "path")
        guard let path = WindowsPath.revealPath(from: input), !path.isEmpty else { throw invalid }
        try check(jnl_reveal(path.wide), method)
    case "host.openURL":
        let text = try string("url")
        guard let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty else { throw invalid }
        try check(jnl_external(url.absoluteString.wide), method)
    case "host.window", "host.close":
        let action = try method == "host.close" ? "close" : string("action")
        let actions = ["minimize", "maximize", "restore", "close", "toggleFullscreen"]
        guard let index = actions.firstIndex(of: action) else { throw invalid }
        try check(jnl_window(Int32(index)), method)
    case "host.restart":
        try check(jnl_restart(), method)
        try check(jnl_window(3), method)
    case "host.theme": return themeInfo()
    case "host.setTheme":
        guard let index = modes.firstIndex(of: try string("mode")) else { throw invalid }
        try check(jnl_set_theme(Int32(index)), method)
        return themeInfo()
    case "host.setLanguage":
        guard let language = InterfaceLanguage(rawValue: try string("language")),
              let index = InterfaceLanguage.allCases.firstIndex(of: language) else { throw invalid }
        try check(jnl_set_language(Int32(index)), method)
    case "host.readClipboard": return try nativeText { jnl_clipboard_read($0) }
    case "host.writeClipboard":
        try check(jnl_clipboard_write(try string("text").wide), method)
    case "host.taskbar", "host.badge":
        let states: [String: Int32] = ["none": 0, "indeterminate": 1, "normal": 2, "error": 4, "paused": 8]
        let failed = params["failed"] as? Int ?? 0
        let count = params["count"] as? Int ?? 0
        let percent = params["percent"] as? Int ?? 0
        guard (0...Int(Int32.max)).contains(count), (0...Int(Int32.max)).contains(failed),
              (0...100).contains(percent),
              let state = states[params["state"] as? String ?? (failed > 0 ? "error" : "none")] else { throw invalid }
        try check(jnl_taskbar(state, Int32(percent), Int32(failed > 0 ? failed : count)), method)
    case "host.paths":
        return try ["appData": nativeText { jnl_path(0, $0) }, "pictures": nativeText { jnl_path(1, $0) },
                    "temp": nativeText { jnl_path(2, $0) }]
    default: throw BridgeError("method_not_found", "Unknown host method.")
    }
    return NSNull()
}
