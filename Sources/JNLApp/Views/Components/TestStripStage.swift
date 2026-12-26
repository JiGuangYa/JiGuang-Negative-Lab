import JNLCore
import JNLStudio
import SwiftUI

/// The photo nine times, each a step further, in place of the preview.
// jnl-feature: edit.test-strip
struct TestStripStage: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let strip = store.testStrip {
            GeometryReader { proxy in
                let photo = store.previewImage?.size ?? CGSize(width: 3, height: 2)
                let cell = fitted(photo, in: CGSize(
                    width: (proxy.size.width - 28 - 2 * Self.gap) / 3,
                    height: (proxy.size.height - 128 - 2 * Self.gap) / 3
                ))
                Grid(horizontalSpacing: Self.gap, verticalSpacing: Self.gap) {
                    ForEach(0..<3, id: \.self) { row in
                        GridRow {
                            ForEach(0..<3, id: \.self) { column in
                                TestStripPicture(index: row * 3 + column, strip: strip)
                                    .frame(width: cell.width, height: cell.height)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.catalogueTitle("windows.testStrip.title", fallback: "试条"))
        }
    }

    private static let gap: CGFloat = 8

    private func fitted(_ photo: CGSize, in bounds: CGSize) -> CGSize {
        let scale = min(max(1, bounds.width) / max(1, photo.width), max(1, bounds.height) / max(1, photo.height))
        return CGSize(width: photo.width * scale, height: photo.height * scale)
    }
}

private struct TestStripPicture: View {
    @Environment(LibraryStore.self) private var store
    let index: Int
    let strip: TestStripState
    @State private var shown: (values: TestStripValues, image: StudioImage)?
    @State private var failure: TestStripValues?

    private struct Request: Equatable {
        let values: TestStripValues
        let isAvailable: Bool
        /// Arrives late for a photo that was never opened before.
        let analysis: FilmAnalysis?
    }

    private var cell: TestStripCell { strip.cells[index] }
    private var isNow: Bool { index == 4 }

    var body: some View {
        Button { store.takeTestStripCell(index) } label: {
            ZStack {
                Color.black.opacity(0.3)
                if !cell.isAvailable {
                    Text(L10n.catalogueTitle("windows.testStrip.end", fallback: "到头了")).foregroundStyle(.secondary)
                } else if let shown, shown.values == cell.values {
                    Image(decorative: shown.image.cgImage, scale: 1).resizable().interpolation(.high)
                        .overlay { if store.isCastViewOn { CastOverlayImage(image: shown.image) } }
                } else if failure == cell.values {
                    Text(L10n.catalogueTitle("windows.testStrip.failed", fallback: "这一格没有渲染出来")).foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.system(size: 11))
            .overlay(alignment: .bottomLeading) {
                if cell.isAvailable {
                    Text(isNow ? L10n.catalogueTitle("windows.testStrip.now", fallback: "当前") + "  " + numbers : numbers)
                        .font(.system(size: 10.5, weight: isNow ? .semibold : .regular))
                        .monospacedDigit()
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .frame(height: 20)
                        .background(.regularMaterial, in: .capsule)
                        .padding(6)
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(strip.focus == index ? Color.accentColor : .white.opacity(isNow ? 0.5 : 0.12),
                                  lineWidth: strip.focus == index ? 3 : 1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!cell.isAvailable)
        .accessibilityLabel(description)
        .accessibilityValue(isNow ? L10n.catalogueTitle("windows.testStrip.now", fallback: "当前") : "")
        .accessibilityAddTraits(strip.focus == index ? .isSelected : [])
        .task(id: Request(values: cell.values, isAvailable: cell.isAvailable, analysis: store.selectedAsset?.filmAnalysis)) {
            guard cell.isAvailable else { return }
            let values = cell.values
            do {
                let image = try await store.testStripImage(values)
                guard !Task.isCancelled else { return }
                shown = (values, image)
                failure = nil
            } catch {
                if !Task.isCancelled, !(error is CancellationError) { failure = values }
            }
        }
    }

    private var controls: [(AdjustmentControlSpec, Double)] {
        switch strip.page {
        case .color: [(store.control(.temperature), cell.values.temperature), (store.control(.tint), cell.values.tint)]
        case .tone: [(store.control(.exposure), cell.values.exposure), (store.control(.contrast), cell.values.contrast)]
        }
    }

    private var numbers: String {
        controls.map { $0.0.format.display($0.0.shown($0.1)) }.joined(separator: "  ")
    }

    private var description: String {
        controls.map { $0.0.title + " " + $0.0.format.display($0.0.shown($0.1)) }.joined(separator: "，")
    }
}

/// What the strip varies, how far, and the way out.
struct TestStripBar: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let strip = store.testStrip {
            HStack(spacing: 12) {
                Picker(L10n.catalogueTitle("windows.testStrip.page", fallback: "试条内容"),
                       selection: Binding(get: { strip.page }, set: { store.setTestStrip(page: $0) })) {
                    ForEach(TestStripPage.allCases, id: \.self) { page in
                        Text(title(page)).tag(page).disabled(!strip.pages.contains(page))
                    }
                }
                .help(pausedReason(strip) ?? L10n.catalogueTitle("windows.testStrip.page", fallback: "试条内容"))
                Picker(L10n.catalogueTitle("windows.testStrip.step", fallback: "每格差别"),
                       selection: Binding(get: { strip.step }, set: { store.setTestStrip(step: $0) })) {
                    ForEach(TestStripStep.allCases, id: \.self) { Text(title($0)).tag($0) }
                }
                .help(L10n.catalogueTitle("windows.testStrip.step", fallback: "每格差别"))
                Button("取消") { store.cancelTestStrip() }
                    .buttonStyle(.glass)
                    .help(L10n.catalogueTitle("windows.testStrip.cancel", fallback: "取消试条") + "（Esc）")
                Button("完成") { store.finishTestStrip() }
                    .buttonStyle(.glassProminent)
                    .help(L10n.catalogueTitle("windows.testStrip.finish", fallback: "完成试条"))
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .textControlSize(.small)
            .padding(.horizontal, 12)
            .frame(height: 40)
            .glassEffect(.regular, in: .capsule)
            .help(L10n.catalogueTitle("windows.testStrip.hint",
                                      fallback: "点选更好的一格，它会移到中间。方向键移动，⏎ 选用，Esc 放弃。"))
        }
    }

    private func title(_ page: TestStripPage) -> String {
        switch page {
        case .color: L10n.catalogueTitle("windows.testStrip.color", fallback: "颜色")
        case .tone: L10n.catalogueTitle("windows.testStrip.tone", fallback: "明暗")
        }
    }

    private func title(_ step: TestStripStep) -> String {
        switch step {
        case .small: L10n.catalogueTitle("windows.testStrip.small", fallback: "小")
        case .medium: L10n.catalogueTitle("windows.testStrip.medium", fallback: "中")
        case .large: L10n.catalogueTitle("windows.testStrip.large", fallback: "大")
        }
    }

    private func pausedReason(_ strip: TestStripState) -> String? {
        if !strip.pages.contains(.tone) {
            return L10n.catalogueTitle("windows.testStrip.tonePaused", fallback: "基础调整已暂停，恢复后才能比较明暗")
        }
        guard !strip.pages.contains(.color) else { return nil }
        return store.selectedAsset?.adjustments.activeMonochrome != nil
            ? L10n.catalogueTitle("windows.testStrip.monoOnly", fallback: "黑白照片只比较明暗")
            : L10n.catalogueTitle("windows.testStrip.whitePaused", fallback: "白平衡已暂停，恢复后才能比较颜色")
    }
}
