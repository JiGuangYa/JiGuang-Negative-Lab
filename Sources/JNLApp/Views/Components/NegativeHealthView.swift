import AppKit
import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ arguments: CVarArg...) -> String {
    String(format: L10n.catalogueTitle("windows." + key, fallback: fallback), arguments: arguments)
}

/// How the negative itself was exposed: one line under the histogram that
/// opens for the figures.
// jnl-feature: inspector.negative
struct NegativeHealthPanel: View {
    @Environment(LibraryStore.self) private var store
    @State private var copied = false
    let report: NegativeReport

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { store.perform(.negativeHealth) } label: {
                HStack(spacing: 6) {
                    Text(text("inspector.negative", "底片")).fontWeight(.semibold)
                    Text(report.summary.text)
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .lineLimit(store.showsNegativeHealth ? nil : 1)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(store.showsNegativeHealth ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(report.summary.text)
            .accessibilityValue(store.showsNegativeHealth ? text("inspector.expanded", "已展开") : text("inspector.folded", "已收起"))
            if store.showsNegativeHealth { details }
        }
        .font(.system(size: 11.5))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.subtleFill, in: .rect(cornerRadius: 10, style: .continuous))
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }

    @ViewBuilder
    private var details: some View {
        if let health = report.health {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                GridRow {
                    figure("negative.thinnest", "最薄处", NegativeHealth.label(health.thinnest) + " D")
                    figure("negative.densest", "最密处", NegativeHealth.label(health.densest) + " D")
                }
                GridRow {
                    figure("negative.range", "密度范围", NegativeHealth.label(health.range) + " D")
                    figure("negative.bare", "几乎是片基", NegativeHealth.label(share: health.bareShare))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if let roll = report.roll {
            note(roll.text + text("negative.stop", "。") + text("negative.scenes", "拍摄的场景也会影响这个结果。"))
        }
        actions
        CopyCheckButton().textControlSize(.small)
        if report.health != nil { note(text("negative.camera", "数值由这台相机翻拍测得，不是实验室密度。")) }
    }

    private func figure(_ key: String, _ fallback: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(text(key, fallback)).foregroundStyle(AppTheme.secondaryLabel)
            Spacer(minLength: 4)
            Text(value).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ value: String) -> some View {
        Text(value)
            .font(.system(size: 10.5))
            .foregroundStyle(AppTheme.tertiaryLabel)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var actions: some View {
        if let pending = report.pending {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(text("negative.pending", "正在测量，还有 %@ 张", String(pending))).foregroundStyle(AppTheme.secondaryLabel)
                Spacer(minLength: 4)
                // jnl-feature: inspector.negative.stop
                Button(text("inspector.negative.stop", "停止测量")) { store.stopMeasuringNegatives() }
            }
            .textControlSize(.small)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { buttons }
                VStack(alignment: .leading, spacing: 6) { buttons }
            }
            .textControlSize(.small)
        }
    }

    @ViewBuilder
    private var buttons: some View {
        if report.status == .needsMeasuring || report.status == .failed {
            // jnl-feature: inspector.negative.measure
            Button(text("inspector.negative.measure", "测量")) { store.measureNegative() }
        }
        if report.status == .needsBase {
            // jnl-feature: inspector.negative.sample
            Button(text("inspector.negative.sample", "取样片基"), systemImage: "eyedropper.halffull") { store.beginDensityFilmBaseSampling() }
                .disabled(store.inspectorEditingDisabled)
        }
        if report.unmeasured > 0 {
            // jnl-feature: inspector.negative.measure-roll
            Button(text("inspector.negative.measure-roll", "测量本卷其余画格")) { store.measureNegative(roll: true) }
        }
        if report.health != nil {
            // jnl-feature: inspector.negative.copy
            Button(copied ? text("negative.copied", "已拷贝") : text("inspector.negative.copy", "拷贝底片数据"),
                   systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(store.negativeReportLines.map(\.text).joined(separator: "\n"), forType: .string)
                copied = true
            }
        }
    }
}
