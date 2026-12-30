import Foundation
import JNLCore

// MARK: - Black and white

package extension LibraryStore {
    /// What the controls show. Photos that never were black and white start
    /// from the default settings, switched off.
    var monochromeSettings: MonochromeSettings {
        selectedAsset?.adjustments.monochrome ?? MonochromeSettings(isEnabled: false)
    }

    func setMonochrome(_ enabled: Bool) {
        updateMonochrome(.init(.monochrome)) { $0.isEnabled = enabled }
    }

    func setMonochromeFilter(_ filter: MonochromeFilter) {
        updateMonochrome("黑白滤镜") { $0.filter = filter }
    }

    func setMonochromeFilterStrength(_ value: Double) {
        updateMonochrome("滤镜强度", coalescing: "filter") { $0.filterStrength = min(1, max(0, value)) }
    }

    func setMonochromeToning(_ toning: MonochromeToning) {
        updateMonochrome("暗房调色") { $0.toning = toning }
    }

    func setMonochromeToningStrength(_ value: Double) {
        updateMonochrome("调色强度", coalescing: "toning") { $0.toningStrength = min(1, max(0, value)) }
    }

    func setPaperWarmth(_ value: Double) {
        updateMonochrome("纸基色温", coalescing: "paper") { $0.paperWarmth = min(1, max(-1, value)) }
    }

    func setPaperGrade(_ grade: Double) {
        updateMonochrome("相纸号数", coalescing: "grade") { $0.setPaperGrade(grade) }
    }

    func setHighlightGrade(_ grade: Double) {
        updateMonochrome("亮部号数", coalescing: "highlightGrade") { $0.highlightGrade = PaperGrade.nearest(to: grade) }
    }

    /// Both begin where the single grade was, so nothing moves yet.
    func setSplitGrade(_ split: Bool) {
        guard split != monochromeSettings.isSplitGrade else { return }
        updateMonochrome("亮部与暗部分开") { $0.highlightGrade = split ? $0.shadowPaperGrade : nil }
    }

    /// Settings that say nothing are not stored, so switching black and white
    /// on and off again leaves the photo exactly as it was.
    private func updateMonochrome(
        _ actionName: EditAction, coalescing key: String? = nil, _ change: (inout MonochromeSettings) -> Void
    ) {
        guard let selectedAssetID else { return }
        var settings = monochromeSettings
        change(&settings)
        guard settings != monochromeSettings else { return }
        guard registerUndo(actionName, coalescing: key.map { "mono|\($0)|\(selectedAssetID)" }, changing: photoInView) else { return }
        isShowingOriginal = false
        mutateSelectedAsset { asset in
            asset.adjustments.monochrome = settings == MonochromeSettings(isEnabled: false) ? nil : settings
            asset.isEdited = true
        }
        syncActiveDevelopmentPreset()
        schedulePreviewRender()
    }
}
