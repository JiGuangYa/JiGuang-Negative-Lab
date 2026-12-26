import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The small catalogue subset shared by Lightroom, Capture One and darktable.
/// Unknown XML is deliberately ignored, so reading a hostile or unrelated
/// packet cannot affect the library.
package struct SidecarMetadata: Sendable, Equatable {
    package var rating: Int?
    package var label: String?
    package var keywords: [String] = []
    package var title: String?
    package var caption: String?
    package var place: String?

    package var isEmpty: Bool {
        rating == nil && label == nil && keywords.isEmpty && title?.isEmpty != false && caption?.isEmpty != false && place?.isEmpty != false
    }
}

package enum XMPMetadata {
    package static func sidecar(for original: URL) -> URL? {
        let direct = original.appendingPathExtension("xmp")
        let base = original.deletingPathExtension().appendingPathExtension("xmp")
        let rawExtensions = Set(["raf", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2", "pef", "srw"])
        let candidates = rawExtensions.contains(original.pathExtension.lowercased()) ? [direct, base] : [base, direct]
        for candidate in candidates where FileManager.default.isReadableFile(atPath: candidate.path) {
            return candidate
        }
        return nil
    }

    package static func read(for original: URL) -> SidecarMetadata? {
        guard let url = sidecar(for: original), let data = try? Data(contentsOf: url), data.count <= 4 * 1024 * 1024 else { return nil }
        let parser = Parser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.shouldResolveExternalEntities = false
        xml.delegate = parser
        guard xml.parse(), parser.sawDescription, parser.closedDescription else { return nil }
        var value = parser.value
        value.keywords = Self.mergeKeywords(value.keywords)
        return value
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var value = SidecarMetadata()
        var sawDescription = false
        var closedDescription = false
        private var stack: [String] = []
        private var text = ""
        private var active: String?
        private var list: String?
        private var scalar: String?
        private var language: String?
        private var titleCandidates: [(String, String)] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            stack.append(name)
            if name == "Description" { sawDescription = true }
            if name == "Rating", let number = Int(attribute(named: "value", in: attributeDict) ?? "") { value.rating = Self.rating(number) }
            if name == "Description" {
                value.rating = attribute(named: "rating", in: attributeDict).flatMap { Int($0) }.flatMap(Self.rating) ?? value.rating
                value.label = attribute(named: "label", in: attributeDict) ?? value.label
                value.place = attribute(named: "location", in: attributeDict) ?? value.place
            }
            if ["title", "description"].contains(name) { active = name; text = "" }
            if name == "title" { list = "title"; titleCandidates.removeAll() }
            if ["Rating", "Label", "Location"].contains(name) { scalar = name; text = "" }
            if name == "subject" { list = "subject" }
            if name == "hierarchicalSubject" { list = "hierarchical" }
            if name == "li", list != nil {
                text = ""
                language = attribute(named: "lang", in: attributeDict) ?? ""
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard active != nil || scalar != nil || (stack.last == "li" && list != nil) else { return }
            text.append(string)
            if text.count > 4_000 { text = String(text.prefix(4_000)) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "li", let list, !cleaned.isEmpty {
                if list == "subject" || list == "hierarchical" { value.keywords.append(cleaned.replacingOccurrences(of: "|", with: "/")) }
                if list == "title" { titleCandidates.append((language ?? "", cleaned)) }
                text = ""
            } else if name == active {
                if name == "title", !titleCandidates.isEmpty {
                    value.title = titleCandidates.first(where: { $0.0.lowercased() == "x-default" })?.1 ?? titleCandidates.first!.1
                } else if name == "description", !cleaned.isEmpty { value.caption = cleaned }
                active = nil
                text = ""
            } else if name == scalar, !cleaned.isEmpty {
                if name == "Rating", let number = Int(cleaned) { value.rating = Self.rating(number) }
                if name == "Label" { value.label = cleaned }
                if name == "Location" { value.place = cleaned }
                scalar = nil
                text = ""
            }
            if name == "Description" { closedDescription = true }
            if name == "subject" || name == "hierarchicalSubject" || name == "title" { list = nil }
            _ = stack.popLast()
        }

        private func attribute(named name: String, in attributes: [String: String]) -> String? {
            attributes.first { key, _ in key.split(separator: ":").last.map(String.init)?.lowercased() == name.lowercased() }?.value
        }

        private static func rating(_ value: Int) -> Int? {
            guard value >= 0 else { return nil }
            return min(5, value)
        }
    }

    private static func mergeKeywords(_ values: [String]) -> [String] {
        let normalized = values.map { $0.replacingOccurrences(of: "|", with: "/") }
        let hierarchical = Set(normalized.filter { $0.contains("/") })
        return normalized.reduce(into: [String]()) { result, value in
            let leaf = value.split(separator: "/").last.map(String.init) ?? value
            if hierarchical.contains(where: { $0.split(separator: "/").last.map(String.init) == leaf }), !value.contains("/") { return }
            if !result.contains(where: { $0.compare(value, options: [.caseInsensitive, .widthInsensitive]) == .orderedSame }) { result.append(value) }
        }
    }
}
