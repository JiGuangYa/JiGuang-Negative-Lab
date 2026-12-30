import Foundation

/// ICC v2.4 matrix/TRC display profiles. The PCS uses Bradford-adapted
/// D50 colorants. Identical curves share one tag payload.
public enum ICCProfile {
    /// One channel, with exactly the transfer curve of the RGB export.
    public static let gray = profile(for: .sRGB, gray: true)

    public static func data(for space: ExportColorSpace) -> Data {
        profile(for: space, gray: false)
    }

    /// Linear light with the primaries of Rec. 2020, for originals JNL makes.
    public static let linearWide = profile(name: "JNL Linear Wide", columns: StitchColor.columns, curve: [0, 0, 0, 0], gray: false)

    private static let sRGBColumns = [
        [0.436075, 0.222505, 0.013932], [0.385065, 0.716879, 0.097104], [0.143080, 0.060617, 0.714173]
    ]

    /// Measured linear transmittance in the scan's sRGB channel basis.
    public static let linearSRGB = profile(name: "JNL Linear sRGB", columns: sRGBColumns, curve: [0, 0, 0, 0], gray: false)

    /// Density code values, in the scan's channel basis. No display OETF.
    public static let flatDensity = profile(name: "JNL Flat Density", columns: sRGBColumns, curve: [0, 0, 0, 0], gray: false)

    private static func profile(for space: ExportColorSpace, gray: Bool) -> Data {
        let name: String
        let columns: [[Double]]
        switch space {
        case .sRGB:
            name = gray ? "JNL Gray (sRGB)" : "JNL sRGB"
            columns = sRGBColumns
        case .displayP3:
            name = "JNL Display P3"
            columns = [[0.51512, 0.2412, -0.00105], [0.29198, 0.69225, 0.04188], [0.1571, 0.06655, 0.78407]]
        case .adobeRGB1998:
            name = "JNL Adobe RGB (1998)"
            columns = [[0.609756, 0.311124, 0.019481], [0.20524, 0.625656, 0.06089], [0.149224, 0.06322, 0.744839]]
        }
        func word(_ n: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)] }
        func long(_ n: Int) -> [UInt8] { word(n >> 16) + word(n) }
        var curve = long(1) + word(563)
        if space != .adobeRGB1998 {
            curve = long(4096)
            for i in 0..<4096 {
                let x = Float(i) / 4095
                let linear = x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
                curve += word(Int((linear * 65535).rounded()))
            }
        }
        return profile(name: name, columns: columns, curve: curve, gray: gray)
    }

    private static func profile(name: String, columns: [[Double]], curve: [UInt8], gray: Bool) -> Data {
        func word(_ n: Int) -> [UInt8] {
            [UInt8(truncatingIfNeeded: n >> 8), UInt8(truncatingIfNeeded: n)]
        }
        func long(_ n: Int) -> [UInt8] { word(n >> 16) + word(n) }
        func tag(_ text: String) -> [UInt8] { Array(text.utf8) }
        func xyz(_ triple: [Double]) -> [UInt8] {
            triple.flatMap { long(Int(($0 * 65536).rounded())) }
        }
        let d50 = xyz([0.9642, 1, 0.8249])
        var header = long(0) + tag("JNL ") + long(0x0240_0000) + tag(gray ? "mntrGRAYXYZ " : "mntrRGB XYZ ")
        header += [2026, 12, 20, 0, 0, 0].flatMap(word)
        header += tag("acsp") + [UInt8](repeating: 0, count: 24)
        header += long(1) + d50 + tag("JNL ") + [UInt8](repeating: 0, count: 44)
        let count = gray ? 4 : 9
        var tags = long(count)
        var payload = [UInt8]()
        func add(_ names: [String], type: String, content: [UInt8]) {
            for name in names {
                tags += tag(name) + long(128 + 4 + count * 12 + payload.count) + long(8 + content.count)
            }
            payload += tag(type) + long(0) + content
            while !payload.count.isMultiple(of: 4) { payload.append(0) }
        }
        add(
            ["desc"], type: "desc",
            content: long(name.utf8.count + 1) + tag(name) + [UInt8](repeating: 0, count: 79))
        add(["cprt"], type: "text", content: tag("JiGuang Negative Lab\0"))
        add(["wtpt"], type: "XYZ ", content: d50)
        for (i, key) in ["rXYZ", "gXYZ", "bXYZ"].enumerated() where !gray {
            add([key], type: "XYZ ", content: xyz(columns[i]))
        }
        add(gray ? ["kTRC"] : ["rTRC", "gTRC", "bTRC"], type: "curv", content: curve)
        var bytes = header + tags + payload
        bytes.replaceSubrange(0..<4, with: long(bytes.count))
        return Data(bytes)
    }
}
