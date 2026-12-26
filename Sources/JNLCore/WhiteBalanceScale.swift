/// The global colour temperature and tint are stored the way the renderers read
/// them: a higher temperature is bluer, a higher tint greener. People read the
/// sliders the other way round, warmer and more magenta to the right. Whatever
/// shows, names or steps these two values goes through here; stored values and
/// pixels never change. The colour of a local mask needs none of this.
public enum WhiteBalanceScale {
    /// From the stored value to the shown one, and back.
    public static func flipped(_ value: Double) -> Double { value == 0 ? 0 : -value }
}
