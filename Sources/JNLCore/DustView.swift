/// Absolute high-pass response in display luminance. Both light and dark
/// specks stand out. Keep the scan's transparent surround out of the filter.
public enum DustView {
    public static func overlay(rgba: UnsafeRawBufferPointer, width: Int, height: Int,
                               rowBytes: Int, sensitivity: Double) -> [UInt8] {
        guard width > 0, height > 0, width <= Int.max / 4, rowBytes > 0, width <= rowBytes / 4,
              height <= Int.max / (width * 4), height <= rgba.count / rowBytes else { return [] }
        let gain = 2 + 12 * min(1, max(0, sensitivity))
        var output = [UInt8](repeating: 0, count: width * height * 4)
        func luma(_ i: Int) -> Int {
            54 * Int(rgba[i]) + 183 * Int(rgba[i + 1]) + 19 * Int(rgba[i + 2])
        }
        for y in 0..<height {
            if Task.isCancelled { return [] }
            for x in 0..<width {
                let i = y * rowBytes + 4 * x
                guard rgba[i + 3] == 255 else { continue }
                let centre = luma(i)
                func sample(_ j: Int) -> Int { rgba[j + 3] == 255 ? luma(j) : centre }
                let horizontal = sample(i - min(2, x) * 4) + sample(i + min(2, width - 1 - x) * 4)
                let vertical = sample(i - min(2, y) * rowBytes) + sample(i + min(2, height - 1 - y) * rowBytes)
                let value = UInt8(min(255, Double(abs(4 * centre - horizontal - vertical)) * gain / 1024))
                let j = (y * width + x) * 4
                output[j] = value
                output[j + 1] = value
                output[j + 2] = value
                output[j + 3] = 255
            }
        }
        return output
    }
}
