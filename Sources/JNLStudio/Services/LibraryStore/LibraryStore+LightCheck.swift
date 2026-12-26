import Foundation
import JNLCore

package struct LightReading: Codable, Sendable {
    package let title: String
    package let result: String
    package let value: String
    package let advice: String
}

package struct LightCheck: Codable, Sendable {
    package let name: String
    package let columns: Int
    package let pixels: [Int]
    package let rows: [LightReading]
    package var difference: String?
    package var comparing = false
    package var saved: String?

    init(name: String, health h: FlatFieldHealth) {
        self.name = name
        columns = h.columns
        pixels = h.pixels
        func grade(_ value: Double, _ good: Double, _ fair: Double) -> String {
            value <= good ? "light.good" : value <= fair ? "light.fair" : "light.poor"
        }
        let falloff = max(h.cornersEV, h.edgesEV)
        let tint = max(h.redGreenPercent, h.blueGreenPercent)
        let bands = h.bandingPercent
        let rgb = [h.center.red, h.center.green, h.center.blue]
        let weak = rgb.min()!, strong = rgb.max()!
        let channel = ["R", "G", "B"][rgb.firstIndex(of: weak)!]
        let hot = strong >= 0.98 || h.clippedPercent > 0.1
        let exposure = hot || weak < 0.05 ? "light.poor" : weak < 0.15 || strong > 0.9 ? "light.fair" : "light.good"
        rows = [
            LightReading(title: "light.even", result: grade(falloff, 0.3, 1),
                         value: String(format: "%.2f / %.2f EV", h.cornersEV, h.edgesEV),
                         advice: falloff > 1 ? "light.distance" : "light.correct"),
            LightReading(title: "light.tint", result: grade(tint, 2, 5),
                         value: String(format: "R/G %.1f%% · B/G %.1f%%", h.redGreenPercent, h.blueGreenPercent),
                         advice: tint > 2 ? "light.shield" : "light.steady"),
            LightReading(title: "light.bands", result: bands.map { grade($0, 0.5, 1) } ?? "light.unknown",
                         value: bands.map { String(format: "%.2f%%", $0) } ?? "—",
                         advice: bands == nil ? "light.retake" : (bands ?? 0) > 0.5 ? "light.slower" : "light.shutter"),
            LightReading(title: "light.exposure", result: exposure,
                         value: String(format: "R %.1f%% · G %.1f%% · B %.1f%% · ↓ ", rgb[0] * 100, rgb[1] * 100, rgb[2] * 100) + channel,
                         advice: hot || strong > 0.9 ? "light.lower" : weak < 0.15 ? "light.raise" : "light.lock")
        ]
    }

    package var hasFault: Bool { rows.contains { $0.result == "light.poor" } }

    package func report(_ text: (String) -> String) -> String {
        var lines = [text("light.title"), name]
        for row in rows { lines += [text(row.title) + " · " + text(row.result) + " · " + row.value, text(row.advice)] }
        if let difference { lines += [text("light.difference"), difference] }
        return lines.joined(separator: "\n")
    }
}

package extension LibraryStore {
    /// A new flat field only opens its report by itself when it shows a fault.
    func showLightCheck(_ profile: FlatFieldProfile, onlyFaults: Bool = false) {
        guard let health = FlatFieldHealth(profile) else { return }
        let check = LightCheck(name: profile.sourceFilename, health: health)
        guard !onlyFaults || check.hasFault else { return }
        lightProfile = profile
        lightCheck = check
    }

    func closeLightCheck() {
        lightTask?.cancel()
        lightTask = nil
        lightProfile = nil
        lightCheck = nil
    }

    @discardableResult
    func compareLight() -> Task<Void, Never>? {
        guard lightTask == nil, let profile = lightProfile, let first = FlatFieldHealth(profile),
              let url = platform.choose(.flatField).first else { return nil }
        lightCheck?.comparing = true
        lightCheck?.difference = nil
        lightCheck?.saved = nil
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    lightTask = nil
                    lightCheck?.comparing = false
                }
            }
            do {
                let second = try await pipeline.makeFlatFieldProfile(from: url)
                guard !Task.isCancelled else { return }
                guard let now = FlatFieldHealth(second), profile.isCompatible(
                    pixelWidth: second.sourcePixelWidth, pixelHeight: second.sourcePixelHeight,
                    decodeClass: second.decodeClass, rawSourceOrientation: second.rawSourceOrientation,
                    captureSignature: second.captureSignature
                ) else {
                    throw ImagePipelineError.incompatibleFlatFieldReference
                }
                let delta = now.changes(from: first)
                lightCheck?.difference = second.sourceFilename + " · " + String(format: "R %+.2f · G %+.2f · B %+.2f EV", delta[0], delta[1], delta[2])
            } catch {
                if !Task.isCancelled { alert = .failure(error) }
            }
        }
        lightTask = task
        return task
    }

    // On Windows the message catalogue belongs to the web view. It
    // supplies labels only. The readings and output path stay native.
    func exportLightCheck(labels: [String: String] = [:]) {
        guard let check = lightCheck, let url = platform.choose(.lightReport("JNL-Light.txt")).first else { return }
        do {
            let text = check.report { labels[$0] ?? L10n.catalogueTitle($0, fallback: $0) }
            try text.write(to: url, atomically: true, encoding: .utf8)
            lightCheck?.saved = url.lastPathComponent
        } catch { alert = .failure(error) }
    }
}
