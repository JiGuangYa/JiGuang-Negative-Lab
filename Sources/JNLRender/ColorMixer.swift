import Foundation
import JNLCore

/// The same signed OKLab transform and two complementary smooth weights as
/// jnlColorMixer. Keep out-of-gamut and super-white light throughout.
struct ColorMixer: Sendable {
    let controls: [RGB]
    static let hues = MixerHue.centers.map(Float.init) + [Float(MixerHue.centers[0] + 360)]

    init(_ bands: [MixerBand]) {
        controls = bands.map { RGB(Float($0.hue), Float($0.saturation), Float($0.luminance)) }
    }

    func adjustment(_ hue: Float) -> RGB {
        let angle = hue < Self.hues[0] ? hue + 360 : hue
        var i = 0
        while i < 7 && angle > Self.hues[i + 1] { i += 1 }
        let t = (angle - Self.hues[i]) / (Self.hues[i + 1] - Self.hues[i])
        let w = t * t * (3 - 2 * t)
        return controls[i] + (controls[(i + 1) % 8] - controls[i]) * w
    }

    func apply(_ c: RGB) -> RGB {
        if c.max() - c.min() < 1e-6 { return c }
        let l = cbrtf(0.41222147 * c.x + 0.53633254 * c.y + 0.05144599 * c.z)
        let m = cbrtf(0.21190350 * c.x + 0.68069955 * c.y + 0.10739696 * c.z)
        let s = cbrtf(0.08830246 * c.x + 0.28171884 * c.y + 0.62997870 * c.z)
        let light = 0.21045426 * l + 0.79361779 * m - 0.00407205 * s
        let a = 1.97799850 * l - 2.42859221 * m + 0.45059371 * s
        let b = 0.02590404 * l + 0.78277177 * m - 0.80867577 * s
        let angle = atan2f(b, a) * (180 / Float.pi)
        let fade = min(1, sqrt(a * a + b * b) * 25)
        let v = adjustment(angle < 0 ? angle + 360 : angle) * (fade * fade * (3 - 2 * fade))
        if v == .zero { return c }
        let theta = v.x * (.pi / 6)
        let x = (cosf(theta) * a - sinf(theta) * b) * (1 + v.y)
        let y = (sinf(theta) * a + cosf(theta) * b) * (1 + v.y)
        let z = light + v.z * 0.2
        let root = RGB(z + 0.39633778 * x + 0.21580376 * y,
                       z - 0.10556135 * x - 0.06385417 * y,
                       z - 0.08948418 * x - 1.29148555 * y)
        let u = root * root * root
        return RGB(4.07674166 * u.x - 3.30771159 * u.y + 0.23096993 * u.z,
                   -1.26843800 * u.x + 2.60975740 * u.y - 0.34131940 * u.z,
                   -0.00419609 * u.x - 0.70341861 * u.y + 1.70761470 * u.z)
    }
}
