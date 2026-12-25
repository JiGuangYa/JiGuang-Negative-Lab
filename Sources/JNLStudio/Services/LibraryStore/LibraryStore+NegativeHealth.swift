import Foundation
import JNLCore

/// Measured for the panel alone. Looking at a negative never changes how it
/// is developed, so this does not become part of the library.
struct NegativeMeasurement {
    let source: ConsistencyMeasurement.Source
    /// Nil when the scan could not be measured.
    let analysis: FilmAnalysis?
}

package enum NegativeStatus: String, Codable, Sendable {
    case ready, needsBase, needsMeasuring, analyzing, failed
}

/// The section “底片” under the histogram.
package struct NegativeReport: Equatable {
    package let status: NegativeStatus
    package let health: NegativeHealth?
    /// The verdict, or what is missing for one.
    package let summary: StudioMessage
    package let roll: StudioMessage?
    /// Other frames of a black-and-white roll the note still waits for.
    package let unmeasured: Int
    /// Frames still to be measured now; nil while nothing is measured.
    package let pending: Int?
}

package extension LibraryStore {
    var canShowNegativeHealth: Bool {
        guard let asset = selectedAsset, selectedSection != .trash else { return false }
        return asset.isConverted && asset.isSlide != true && !isSourceMissing(asset)
    }

    func toggleNegativeHealth() { showsNegativeHealth.toggle() }

    var negativeReport: NegativeReport? {
        guard canShowNegativeHealth, let asset = selectedAsset, let roll = roll(of: asset) else { return nil }
        let analysis = negativeAnalysis(of: asset, roll)
        let kind = negativeKind(asset, roll, analysis?.densityStatistics)
        let frames = kind == .blackAndWhite ? negativeFrames(of: roll) : []
        let measured = frames.compactMap { frame in
            negativeAnalysis(of: frame, roll).flatMap { health(of: frame, $0, kind) }
        }
        // Frames without a base stay out of it; measuring them again is no help.
        let unmeasured = frames.count < NegativeHealth.framesForRoll ? [] : frames.filter {
            $0.familyID != asset.familyID && negativeAnalysis(of: $0, roll) == nil && !isNegativeFailed($0, roll)
        }
        let note = NegativeHealth.rollNote(measured).map(\.message)
        func report(_ status: NegativeStatus, _ health: NegativeHealth?, _ summary: StudioMessage) -> NegativeReport {
            NegativeReport(status: status, health: health, summary: summary, roll: note, unmeasured: unmeasured.count,
                           pending: negativeTask == nil ? nil : negativePending)
        }
        guard let analysis else {
            // The preview is about to bring the readings.
            if isRendering, asset.filmAnalysis?.densityStatistics == nil {
                return report(.analyzing, nil, negativeText("analyzing", "正在分析这张底片…"))
            }
            return isNegativeFailed(asset, roll)
                ? report(.failed, nil, negativeText("failed", "没能测量这张底片"))
                : report(.needsMeasuring, nil, negativeText("needsMeasuring", "还没有测量，旧版本的分析里没有这项数据"))
        }
        guard let health = health(of: asset, analysis, kind) else {
            return report(.needsBase, nil, negativeText("needsBase", "需要片基：画面里没有找到片边，请取样一处未曝光的透明片基"))
        }
        return report(.ready, health, health.message)
    }

    /// Everything the section says, one line each, to paste elsewhere.
    var negativeReportLines: [StudioMessage] {
        guard let report = negativeReport, let health = report.health, let asset = selectedAsset, let roll = roll(of: asset) else { return [] }
        let title = [asset.filename, roll.filmStock].filter { !$0.isEmpty }.joined(separator: " · ")
        return [.literal(title), report.summary, health.figures] + (report.roll.map { [$0, negativeText("scenes", "拍摄的场景也会影响这个结果。")] } ?? [])
            + [negativeText("camera", "数值由这台相机翻拍测得，不是实验室密度。")]
    }

    /// Measures the photo in view, or with `roll` every other frame too.
    func measureNegative(roll wholeRoll: Bool = false) {
        guard canShowNegativeHealth, let asset = selectedAsset, let roll = roll(of: asset) else { return }
        stopMeasuringNegatives()
        let others = wholeRoll ? negativeFrames(of: roll).filter { $0.id != asset.id } : []
        let waiting = ([asset] + others).filter { negativeAnalysis(of: $0, roll) == nil && !isSourceMissing($0) }.map(\.id)
        guard !waiting.isEmpty else { return }
        negativePending = waiting.count
        negativeTask = Task { [weak self] in
            for (index, id) in waiting.enumerated() {
                guard let self, let asset = self.asset(withID: id), let roll = self.roll(of: asset) else { continue }
                let source = negativeSource(asset, roll)
                let analysis = try? await exportPipeline.densityAnalysis(
                    for: asset, flatFieldProfile: roll.flatFieldProfile, maxDimension: 240)
                guard !Task.isCancelled else { return }
                negativeMeasurements[id] = NegativeMeasurement(source: source, analysis: analysis)
                negativePending = waiting.count - index - 1
            }
            guard !Task.isCancelled else { return }
            self?.negativeTask = nil
        }
    }

    func stopMeasuringNegatives() {
        negativeTask?.cancel()
        negativeTask = nil
    }

    internal var negativeHealthRefusal: StudioMessage? {
        guard let asset = selectedAsset else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if isSourceMissing(asset) { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if asset.isSlide == true { return negativeText("slide", "反转片没有底片密度可看") }
        if !asset.isDeveloped { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        return nil
    }
}

private extension LibraryStore {
    func roll(of asset: FilmAsset) -> FilmRoll? {
        rolls.first { $0.assets.contains { $0.id == asset.id } }
    }

    /// Every developed negative once, versions of a photo being one.
    func negativeFrames(of roll: FilmRoll) -> [FilmAsset] {
        var seen = Set<UUID>()
        return roll.assets.filter {
            $0.trashedAt == nil && $0.isConverted && $0.isSlide != true && seen.insert($0.familyID).inserted
        }
    }

    func negativeSource(_ asset: FilmAsset, _ roll: FilmRoll) -> ConsistencyMeasurement.Source {
        .init(url: asset.url, orientation: asset.rawSourceOrientation, crop: asset.sourceCrop,
              aperture: asset.filmAnalysis?.manualAperture, level: asset.adjustments.scanLevel(aspect: 1.5),
              flatFieldRevision: roll.flatFieldProfile?.effectiveRenderRevision)
    }

    /// Of the library when it has the densities, else measured for this.
    func negativeAnalysis(of asset: FilmAsset, _ roll: FilmRoll) -> FilmAnalysis? {
        if let stored = asset.filmAnalysis, stored.densityStatistics?.greenDensities != nil,
           stored.sourceFlatFieldRevision == roll.flatFieldProfile?.effectiveRenderRevision { return stored }
        guard let measured = negativeMeasurements[asset.id], measured.source == negativeSource(asset, roll),
              measured.analysis?.densityStatistics?.greenDensities != nil else { return nil }
        return measured.analysis
    }

    func isNegativeFailed(_ asset: FilmAsset, _ roll: FilmRoll) -> Bool {
        guard let measured = negativeMeasurements[asset.id], measured.source == negativeSource(asset, roll) else { return false }
        return measured.analysis?.densityStatistics?.greenDensities == nil
    }

    func health(of asset: FilmAsset, _ analysis: FilmAnalysis, _ kind: NegativeKind) -> NegativeHealth? {
        guard let statistics = analysis.densityStatistics else { return nil }
        var probe = asset
        probe.filmAnalysis = analysis
        let profile = DensityDevelopmentProfile(
            analysis: analysis, calibration: asset.adjustments.densityCalibration,
            sourceFlatFieldRevision: analysis.sourceFlatFieldRevision, rollReference: rollDensityReference(for: probe))
        // The brightest part of the picture is no base to judge it by.
        guard profile.filmBaseOrigin != .frameHighlight else { return nil }
        return NegativeHealth(statistics, base: profile.baseLinear.green, kind: kind)
    }

    func negativeKind(_ asset: FilmAsset, _ roll: FilmRoll, _ statistics: DensityStatistics?) -> NegativeKind {
        if asset.isBlackAndWhite == true || isBlackAndWhiteFilm(asset, statistics: statistics) == true { return .blackAndWhite }
        let name = roll.filmStock.lowercased()
        if ["vision", "ecn", "eterna"].contains(where: name.contains) { return .cinema }
        return filmFamily(named: roll.filmStock) == nil ? .unknown : .color
    }
}

private func negativeText(_ key: String, _ fallback: String, _ values: String...) -> StudioMessage {
    // The initializer wants as many values as the text has places.
    let text = L10n.catalogueTitle("windows.negative." + key, fallback: fallback)
    return switch values.count {
    case 0: StudioMessage("negative." + key, text)
    case 1: StudioMessage("negative." + key, text, values[0])
    default: StudioMessage("negative." + key, text, values[0], values[1], values[2], values[3])
    }
}

package extension NegativeHealth {
    static func label(_ density: Double) -> String { String(format: "%.2f", density) }
    static func label(share: Double) -> String {
        share > 0 && share < 0.005 ? "<1%" : "\(Int((share * 100).rounded()))%"
    }

    var message: StudioMessage {
        switch verdict {
        case .thin:
            bareShare >= 0.1
                ? negativeText("thinBare", "偏薄：%@ 的画面几乎是片基，没有记录到影像", Self.label(share: bareShare))
                : negativeText("thin", "偏薄：最密处只有 %@ D，曝光偏少", Self.label(densest))
        case .darkScene: negativeText("darkScene", "大面积暗部：%@ 的画面几乎是片基，其余部分密度正常", Self.label(share: bareShare))
        case .normal: negativeText("normal", "正常")
        case .dense: negativeText("dense", "偏厚：最薄处也有 %@ D，曝光偏多，暗部细节完整", Self.label(thinnest))
        case .veryDense: negativeText("veryDense", "很厚：最密处 %@ D，翻拍时可能需要更长曝光", Self.label(densest))
        }
    }

    var figures: StudioMessage {
        negativeText("figures", "最薄 %@ D · 最密 %@ D · 范围 %@ D · 几乎是片基 %@",
                     Self.label(thinnest), Self.label(densest), Self.label(range), Self.label(share: bareShare))
    }
}

private extension NegativeRollNote {
    var message: StudioMessage {
        switch self {
        case .thin: negativeText("roll.thin", "整卷多数偏薄，下次可以多给一点曝光")
        case .dense: negativeText("roll.dense", "整卷多数偏厚，下次可以少给一点曝光")
        case .softContrast: negativeText("roll.softContrast", "整卷反差偏低，下次可以延长显影")
        case .hardContrast: negativeText("roll.hardContrast", "整卷反差偏高，下次可以缩短显影")
        case .even: negativeText("roll.even", "整卷曝光和反差都合适")
        }
    }
}
