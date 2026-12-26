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
        #if canImport(FoundationXML)
        let parser = Parser()
        let xml = XMLParser(data: data)
        xml.shouldProcessNamespaces = true
        xml.shouldResolveExternalEntities = false
        xml.delegate = parser
        guard xml.parse(), parser.sawDescription, parser.closedDescription else { return nil }
        return parser.value
        #else
        return nil
        #endif
    }

    #if canImport(FoundationXML)
    private final class Parser: NSObject, XMLParserDelegate {
        var value = SidecarMetadata()
        var sawDescription = false
        var closedDescription = false
        private var stack: [String] = []
        private var text = ""
        private var active: String?
        private var list: String?

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            stack.append(name)
            if name == "Description" { sawDescription = true }
            if name == "Rating", let number = Int(attributeDict["rdf:value"] ?? attributeDict["value"] ?? "") { value.rating = min(5, max(0, number)) }
            if name == "Description" {
                if let raw = attributeDict["xmp:Rating"] ?? attributeDict["Rating"] { value.rating = Int(raw).map { min(5, max(0, $0)) } }
                value.label = attributeDict["xmp:Label"] ?? attributeDict["Label"] ?? value.label
                value.place = attributeDict["Iptc4xmpCore:Location"] ?? attributeDict["Location"] ?? value.place
            }
            if ["title", "description"].contains(name) { active = name; text = "" }
            if name == "subject" { list = "subject" }
            if name == "hierarchicalSubject" { list = "hierarchical" }
            if name == "li", list != nil { text = "" }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard active != nil || (stack.last == "li" && list != nil) else { return }
            text.append(string)
            if text.count > 4_000 { text = String(text.prefix(4_000)) }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            let name = (qName ?? elementName).split(separator: ":").last.map(String.init) ?? elementName
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if name == "li", let list, !cleaned.isEmpty {
                if list == "subject" || list == "hierarchical" { value.keywords.append(cleaned.replacingOccurrences(of: "|", with: "/")) }
                text = ""
            } else if name == active {
                if !cleaned.isEmpty {
                    if name == "title" { value.title = cleaned }
                    if name == "description" { value.caption = cleaned }
                }
                active = nil
                text = ""
            }
            if name == "Description" { closedDescription = true }
            if name == "subject" || name == "hierarchicalSubject" { list = nil }
            _ = stack.popLast()
        }
    }
    #endif
}
