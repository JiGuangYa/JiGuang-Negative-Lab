import Foundation
import JNLCore

/// What an export does when its file name is already taken.
package enum SameNamePolicy: String, CaseIterable, Codable, Identifiable, Sendable {
    case rename, skip, replace

    package var id: String { rawValue }

    package var title: String {
        let fallback = switch self {
        case .rename: L10n.text("另取名")
        case .skip: L10n.text("跳过")
        case .replace: L10n.text("替换")
        }
        return L10n.catalogueTitle("windows.sameName." + rawValue, fallback: fallback)
    }
}

/// What the export panel would do right now.
package struct ExportPreflight: Codable, Equatable, Sendable {
    /// Files that will be written.
    package var files = 0
    /// Of these, the ones that get a number behind their name.
    package var renamed = 0
    package var skipped = 0
    package var replaced = 0
    /// Of the renamed ones, those whose name belongs to a file that is never replaced.
    package var protected = 0
    /// nil when the size of a photo is not known yet.
    package var estimatedBytes: Int?
    package var freeBytes: Int?
    /// What the paper size in the panel comes to.
    package var print: ExportPrintCheck?
    package var folderExample: String?
    package var grayFiles: Int?
    /// Developed positives that can get a finished file but no master.
    package var skippedMasters: Int?

    package var isShortOfSpace: Bool {
        guard let estimatedBytes, let freeBytes else { return false }
        return estimatedBytes > freeBytes
    }

    package var writesNothing: Bool { files == 0 && skipped > 0 }

    /// "替换 3 个已有文件，1 个文件会加编号"
    package var effect: String {
        func text(_ key: String, _ fallback: String, _ count: Int) -> String? {
            count == 0 ? nil : String(format: L10n.catalogueTitle("windows.sameName." + key, fallback: fallback), "\(count)")
        }
        if writesNothing { return L10n.catalogueTitle("windows.sameName.nothing", fallback: "文件都已存在，没有需要导出的") }
        let parts = [
            text("replaced", "替换 %@ 个已有文件", replaced), text("skipped", "跳过 %@ 个已有文件", skipped),
            text("renamed", "%@ 个文件会加编号", renamed), text("protected", "%@ 个是原片或来源不明的文件，不会被替换", protected),
        ].compactMap { $0 }
        return parts.isEmpty ? L10n.catalogueTitle("windows.sameName.none", fallback: "没有同名文件") : parts.joined(separator: " · ")
    }

    package var space: String? {
        guard let estimatedBytes, let freeBytes else { return nil }
        let text = isShortOfSpace
            ? L10n.catalogueTitle("windows.export.space.short", fallback: "磁盘空间可能不够：预计约 %@，可用 %@")
            : L10n.catalogueTitle("windows.export.space.estimate", fallback: "预计约 %@，可用 %@")
        return String(format: text, estimatedBytes.formatted(.byteCount(style: .file)), freeBytes.formatted(.byteCount(style: .file)))
    }
}

package extension ExportRecipe {
    /// Rough size of a file with this picture, on the generous side for film grain.
    func estimatedBytes(width: Double, height: Double) -> Double {
        var w = max(1, width), h = max(1, height)
        if let edge = printSize == nil ? maxLongEdge : longEdgeLimit(width: w, height: h) { (w, h) = { ($0 * w, $0 * h) }(min(1, Double(edge) / max(w, h))) }
        guard format == .jpeg else {
            if let frame, maxLongEdge == nil, printSize == nil, w < 60_000, h < 60_000 {
                let sheet = ExportFrameLayout(picture: Int(w), Int(h), frame: frame, lines: frame.caption.isEmpty ? 0 : 2)
                (w, h) = (Double(sheet.width), Double(sheet.height))
            }
            return w * h * (grayscale == true ? 1 : 3) * Double(bitDepth.rawValue) / 8
        }
        let table = [(0.1, 0.06), (0.5, 0.18), (0.8, 0.35), (0.9, 0.6), (0.95, 0.9), (1, 2.2)]
        let quality = min(1, max(0.1, jpegQuality))
        let upper = table.firstIndex { $0.0 >= quality } ?? table.count - 1
        // JPEG already subsamples chroma. Removing it saves less than TIFF.
        let pixels = w * h * (grayscale == true ? 0.8 : 1)
        guard upper > 0 else { return pixels * table[0].1 }
        let (a, b) = (table[upper - 1], table[upper])
        return pixels * (a.1 + (b.1 - a.1) * (quality - a.0) / (b.0 - a.0))
    }
}
