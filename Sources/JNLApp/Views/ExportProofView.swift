import JNLCore
import JNLStudio
import SwiftUI

// jnl-feature: export.proof
struct ExportProofView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var scale
    @State private var open = false
    @State private var x = 0.5
    @State private var y = 0.5
    let asset: FilmAsset

    private struct Input: Equatable {
        let recipe: ExportRecipe
        let x, y: Double
        let block: ExportProofFailure?
    }

    private func text(_ key: String, _ values: String...) -> String {
        let message = L10n.catalogueTitle(key == "title" ? "windows.export.proof" : "windows.export.proof." + key, fallback: key)
        return values.isEmpty ? message : String(format: message, arguments: values)
    }

    var body: some View {
        let block = store.exportProofBlock
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(text(open ? "stop" : "title")) {
                    open.toggle()
                    refresh()
                }
                .buttonStyle(.glass)
                .disabled(!open && block != nil)
                .help(text(block?.rawValue ?? "hint"))
                Text(verbatim: asset.filename)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            if let issue = block ?? store.exportProof?.failure {
                Text(text(issue.rawValue))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if open {
                if let info = store.exportProof?.info, let image = store.exportProofImage {
                    tile(info, image)
                } else {
                    ProgressView(text("working"))
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 192 / scale + 46)
                }
                slider("x", $x)
                slider("y", $y)
                if store.exportProof?.info != nil {
                    if let value = store.exportProofEstimate { estimate(value) }
                    else { Text(text("unknown")).foregroundStyle(.secondary) }
                }
            }
        }
        .monospacedDigit()
        .onChange(of: Input(recipe: store.exportRecipe, x: x, y: y, block: block)) { refresh() }
        // SwiftUI can coalesce A → B → A into no recipe change at all.
        // The store has still cancelled the first A at the time of the edit.
        .onChange(of: store.exportProof == nil) {
            if open && store.exportProof == nil && store.exportProofBlock == nil { refresh() }
        }
        .onChange(of: store.selectedAssetIDs) { close() }
        .onChange(of: store.selectedAssetID) { close() }
        .onDisappear { store.cancelExportProof() }
    }

    private func close() {
        open = false
        store.cancelExportProof()
    }

    private func refresh() {
        if open && store.exportProofBlock == nil {
            store.requestExportProof(token: UUID(), recipe: store.exportRecipe, x: x, y: y)
        } else {
            store.cancelExportProof()
        }
    }

    private func slider(_ key: String, _ value: Binding<Double>) -> some View {
        LabeledContent(text(key)) {
            Slider(value: value, in: 0...1, step: 0.001)
                .onKeyPress(.return) { .handled }
                .accessibilityLabel(text(key))
                .accessibilityValue(value.wrappedValue.formatted(.percent.precision(.fractionLength(1))))
            Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(1))))
                .frame(minWidth: 62, alignment: .trailing)
        }
    }

    @ViewBuilder private func tile(_ info: ExportProofInfo, _ image: StudioImage) -> some View {
        let crop = info.crop
        let position = text("area", "\(crop.left)", "\(crop.top)", "\(crop.width)", "\(crop.height)")
        let profile = info.grayscale ? L10n.catalogueTitle("export.gray", fallback: "灰度") : info.colorSpace.title
        Image(decorative: image.cgImage, scale: scale)
            .interpolation(.none)
            .frame(maxWidth: .infinity, minHeight: 192 / scale)
            .background(.black, in: RoundedRectangle(cornerRadius: 8))
            .accessibilityElement()
            .accessibilityLabel([text("title"), asset.filename, position].joined(separator: " · "))
            .accessibilityAddTraits(.isImage)
        Text(text("sample", "\(crop.fullWidth)", "\(crop.fullHeight)", profile, info.bytes.formatted()))
        Text(position).font(.caption).foregroundStyle(.secondary)
    }

    private func estimate(_ value: ExportProofEstimate) -> some View {
        let known = value.files - value.missing
        return VStack(alignment: .leading, spacing: 3) {
            Text(known == 0 && value.files > 0 ? text("unknown") : text(
                known == 1 ? "one" : "estimate", value.kilobytes.formatted(), known.formatted()
            )).fontWeight(.medium)
            if value.missing > 0 { Text(text("partial", value.missing.formatted())) }
            if value.rough > 0 { Text(text("rough", value.rough.formatted())) }
            if value.skipped > 0 { Text(text("skips", value.skipped.formatted())) }
            if value.sampleSkipped { Text(text("skipSample")) }
            if known > 1 { Text(text("basis")).foregroundStyle(.secondary) }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
    }
}
