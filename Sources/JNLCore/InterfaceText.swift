import Foundation

/// The interface is written in Simplified Chinese. The Mac app bundle carries
/// every translation under its Chinese text as well, so a title can be turned
/// into the chosen language where it is defined. Hosts without such a table
/// (Windows, tests, command line tools) get the Chinese text back and
/// translate by key instead.
public enum InterfaceText {
    /// `%@` in the text stands for the values, in order; a translation that
    /// needs another order writes `%1$@`, `%2$@`.
    public static func localized(_ source: String, _ values: Any..., in bundle: Bundle = .main) -> String {
        guard !source.isEmpty else { return source }
        let text = bundle.localizedString(forKey: source, value: source, table: nil)
        return values.isEmpty ? text : fill(text, with: values.map { String(describing: $0) })
    }

    /// Values are inserted as they are and never read as a format.
    public static func fill(_ format: String, with values: [String]) -> String {
        var result = "", rest = Substring(format), next = 0
        while let percent = rest.firstIndex(of: "%") {
            result += rest[..<percent]
            let after = rest[rest.index(after: percent)...]
            let digits = after.prefix(while: \.isASCIIDigit)
            if after.hasPrefix("@") {
                result += values.indices.contains(next) ? values[next] : "%@"
                next += 1
                rest = after.dropFirst()
            } else if let number = Int(digits), values.indices.contains(number - 1), after.dropFirst(digits.count).hasPrefix("$@") {
                result += values[number - 1]
                rest = after.dropFirst(digits.count + 2)
            } else {
                result += "%"
                rest = after
            }
        }
        return result + rest
    }
}

private extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
