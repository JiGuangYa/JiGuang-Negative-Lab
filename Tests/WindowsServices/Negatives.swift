import Foundation
import JNLCore

// Top-first RGB16, with the scanner's IR plane in the unassociated fourth
// sample. WIC treats untagged RGB as sRGB, so encode only the visible channels.
private func tiff(_ file: URL, width: Int, height: Int, infrared: Bool = false,
                  pixel: (Int, Int) -> (RGBValue, Double)) throws {
    let channels = infrared ? 4 : 3
    let bytes = width * height * channels * 2
    var data = Data(capacity: 160 + bytes)
    func short(_ n: Int) {
        data.append(UInt8(truncatingIfNeeded: n))
        data.append(UInt8(truncatingIfNeeded: n >> 8))
    }
    func long(_ n: Int) { short(n); short(n >> 16) }
    func tag(_ id: Int, _ value: Int, type: Int = 3, count: Int = 1) {
        short(id); short(type); long(count); long(value)
    }
    short(0x4949); short(42); long(8)
    short(infrared ? 11 : 10)
    tag(256, width, type: 4)
    tag(257, height, type: 4)
    tag(258, 152, count: channels)
    tag(259, 1)
    tag(262, 2)
    tag(273, 160, type: 4)
    tag(277, channels)
    tag(278, height, type: 4)
    tag(279, bytes, type: 4)
    tag(284, 1)
    if infrared { tag(338, 2) }
    long(0)
    data.count = 152
    for _ in 0..<4 { short(16) }
    func encode(_ n: Double) -> UInt16 {
        let s = n < 0.0031308 ? 12.92 * n : 1.055 * pow(n, 1 / 2.4) - 0.055
        return UInt16(clamping: Int((65535 * s).rounded())).littleEndian
    }
    var line = [UInt16](repeating: 0, count: width * channels)
    for y in 0..<height {
        for x in 0..<width {
            let (rgb, ir) = pixel(x, y)
            let i = channels * x
            line[i] = encode(rgb.red)
            line[i+1] = encode(rgb.green)
            line[i+2] = encode(rgb.blue)
            if infrared { line[i+3] = UInt16((65535 * ir).rounded()).littleEndian }
        }
        line.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    try data.write(to: file, options: .withoutOverwriting)
}

@main
enum Negatives {
    static func main() throws {
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let out = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let linear = (0...255).map { ColorScience.decodeSRGB(Double($0) / 255) }
        let photos = try (0..<10).map { i in
            let data = try Data(contentsOf: temp.appendingPathComponent("\(i).rgb"))
            precondition(data.count == 1080 * 720 * 3)
            return Array(data)
        }
        func scene(_ index: Int, _ x: Int, _ y: Int) -> RGBValue {
            let i = 3 * (y * 1080 + x)
            let bytes = photos[index]
            return RGBValue(red: linear[Int(bytes[i])], green: linear[Int(bytes[i+1])],
                            blue: linear[Int(bytes[i+2])])
        }
        let stocks = [
            SimulatedFilm(),
            SimulatedFilm(gamma: [0.65, 0.69, 0.77], base: [0.92, 0.49, 0.29]),
            SimulatedFilm(gamma: [0.49, 0.57, 0.62], toeWidth: 0.32, fog: [0.04, 0.08, 0.11])
        ]
        let exposures = [0.0, -0.5, 0.5, 1.0, -1.0, 1.5]
        for n in 0..<36 {
            var film = stocks[n / 12]
            film.exposureStops = exposures[n % exposures.count]
            let name = String(format: "%02d-C41-%d-%+.1fEV.tif", n + 1, n / 12 + 1, film.exposureStops)
            let base = film.unexposed
            try tiff(out.appendingPathComponent("roll/\(name)"), width: 1140, height: 780) { x, y in
                guard (30..<1110).contains(x), (30..<750).contains(y) else { return (base, 1) }
                return (film.scan(scene(n % 10, x - 30, y - 30)), 1)
            }
        }
        // 30 px/mm, 38 mm pitch, eight perforations per side and a 2 mm gap.
        let film = stocks[0], base = film.unexposed
        try tiff(out.appendingPathComponent("strip.tif"), width: 6840, height: 1050) { x, y in
            let u = x % 1140
            if (30..<1110).contains(u), (165..<885).contains(y) {
                return (film.scan(scene(x / 1140, u - 30, y - 165)), 1)
            }
            let dx = abs(Double(x).truncatingRemainder(dividingBy: 142.5) - 71.25)
            if dx < 30, abs(min(y, 1049 - y) - 80) < 42 {
                return (RGBValue(red: 0.99, green: 0.98, blue: 0.93), 1)
            }
            return (base, 1)
        }
        try tiff(out.appendingPathComponent("infrared.tif"), width: 1080, height: 720, infrared: true) { x, y in
            let rgb = film.scan(scene(2, x, y))
            let dx = (x + 37) % 251 - 125, dy = (y + 21) % 193 - 96
            if dx * dx + dy * dy <= 9 || (x == 546 && (340...388).contains(y)) {
                return (RGBValue(red: rgb.red * 0.3, green: rgb.green * 0.3, blue: rgb.blue * 0.3), 0.09)
            }
            // A real backlight has a small gradient. A perfectly constant
            // background is correctly rejected as an ordinary alpha matte.
            return (rgb, 0.89 + 0.018 * sin(Double(x) / 247) + 0.01 * Double(y) / 720)
        }
        let chart = film.chart
        try tiff(out.appendingPathComponent("chart.tif"), width: 1080, height: 720) { x, y in
            // Match the default corner patch centers in the on-canvas picker.
            let u = x - 140, v = y - 156
            guard (0..<780).contains(u), (0..<424).contains(v),
                  u % 130 >= 6, v % 106 >= 6 else { return (base, 1) }
            return (chart[v / 106 * 6 + u / 130], 1)
        }
        try tiff(out.appendingPathComponent("flat.tif"), width: 1140, height: 780) { x, y in
            let r = hypot(Double(x - 570), Double(y - 390))
            let v = 0.72 - 0.0000004 * r * r
            return (RGBValue(red: v, green: v, blue: v), 1)
        }
    }
}
