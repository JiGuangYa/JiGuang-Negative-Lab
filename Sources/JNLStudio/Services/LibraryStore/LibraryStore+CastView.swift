import Foundation
import JNLCore

/// The key of the magnified cast while it is down, and what it found.
struct CastHold {
    let key: String
    let since: ContinuousClock.Instant
    let before: Bool
}

package extension LibraryStore {
    /// Judged on the finished colours only: a negative is orange throughout
    /// and a black-and-white print has a tone, not a cast.
    var canShowCastView: Bool {
        guard let asset = selectedAsset, asset.isDeveloped, asset.adjustments.rendered.activeMonochrome == nil else { return false }
        return !isShowingOriginal && !isComparing && lightbox == nil && !isSourceMissing(asset)
    }

    /// Stays on from photo to photo, and rests on one that has no cast.
    var isCastViewOn: Bool { showsCastView && canShowCastView }

    func toggleCastView() { showsCastView = !isCastViewOn }

    /// Nobody should take the magnified picture for the real one: it ends as
    /// soon as the photo is exported, compared or shown in the lightbox.
    func endCastView() {
        castHold = nil
        showsCastView = false
    }

    /// The key is released in another window then.
    func dropCastHold() {
        guard let hold = castHold else { return }
        castHold = nil
        showsCastView = hold.before
    }

    internal func holdCastView(_ key: String) {
        guard canShowCastView else { return }
        castHold = CastHold(key: key, since: inputTime(), before: isCastViewOn)
    }

    internal func releaseCastView(_ key: String) -> Bool {
        guard let hold = castHold, hold.key == key else { return false }
        castHold = nil
        if hold.since.duration(to: inputTime()) >= Self.holdDuration { showsCastView = hold.before }
        return true
    }

    internal var castViewRefusal: StudioMessage? {
        guard let asset = selectedAsset else { return StudioMessage("studio.selectFirst", "先选择一张照片") }
        if isSourceMissing(asset) { return StudioMessage("studio.relinkFirst", "原片已离线，先重新定位原片") }
        if !asset.isDeveloped { return StudioMessage("studio.convertFirst", "先为这张底片去色罩") }
        if asset.adjustments.rendered.activeMonochrome != nil {
            return StudioMessage("studio.castMonochrome", L10n.catalogueTitle(
                "windows.studio.castMonochrome", fallback: "黑白照片没有偏色可看"))
        }
        if isShowingOriginal { return StudioMessage("studio.leaveOriginal", "正在查看原片，按 \\ 返回后再试") }
        if isComparing {
            return StudioMessage("studio.castComparing", L10n.catalogueTitle(
                "windows.studio.castComparing", fallback: "先结束对比，再放大偏色"))
        }
        return nil
    }
}

package extension CastHue {
    var title: String {
        let fallback = switch self {
        case .red: L10n.text("红")
        case .yellow: L10n.text("黄")
        case .green: L10n.text("绿")
        case .cyan: L10n.text("青")
        case .blue: L10n.text("蓝")
        case .magenta: L10n.text("洋红")
        }
        return L10n.catalogueTitle("windows.cast." + rawValue, fallback: fallback)
    }
}

package extension CastReading {
    /// "暗 绿 5 · 中 0 · 亮 洋红 3"
    var text: String {
        guard hasGray else { return L10n.catalogueTitle("windows.cast.noGray", fallback: "没有足够的灰色") }
        let parts = [("shadows", L10n.text("暗"), shadows), ("midtones", L10n.text("中"), midtones), ("highlights", L10n.text("亮"), highlights)]
        return parts.map { key, fallback, cast in
            let value = cast.map { cast in [cast.hue?.title, String(cast.amount)].compactMap(\.self).joined(separator: " ") } ?? "—"
            return L10n.catalogueTitle("windows.cast." + key, fallback: fallback) + " " + value
        }.joined(separator: " · ")
    }
}
