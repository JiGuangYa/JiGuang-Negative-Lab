import AppKit
import JNLCore
import JNLStudio
import SwiftUI

/// Where to dodge and burn under an enlarger: the page as it will be saved,
/// and the times for one base exposure.
// jnl-feature: printmap.show
struct PrintMapView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.printMap {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    // jnl-feature: printmap.preview
                    PrintMapPreview(revision: session.revision)
                        .padding(18)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black.opacity(0.18))
                    Divider()
                    settings(session)
                        .frame(width: CGFloat(348).withText)
                }
                Divider()
                footer(session)
            }
            .frame(width: 880, height: 680)
            .background(.ultraThinMaterial)
        }
    }

    private func change(_ change: (inout PrintMapSettings) -> Void) {
        var settings = store.printMapSettings
        change(&settings)
        store.setPrintMap(settings)
    }

    private func settings(_ session: PrintMapSession) -> some View {
        Form {
            Section {
                // jnl-feature: printmap.seconds
                TextField(L10n.catalogueTitle("windows.printmap.seconds", fallback: "基础曝光（秒）"), value: Binding(
                    get: { store.printMapSettings.seconds }, set: { value in change { $0.seconds = value } }
                ), format: .number.precision(.fractionLength(0...1)))
                // jnl-feature: printmap.format
                Picker(L10n.catalogueTitle("windows.printmap.format", fallback: "文件格式"), selection: Binding(
                    get: { store.printMapSettings.format }, set: { value in change { $0.format = value } }
                )) {
                    ForEach(PrintMapFormat.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            .disabled(session.isBusy)
            // jnl-feature: printmap.areas
            Section {
                ForEach(Array(session.lines.enumerated()), id: \.offset) { index, line in
                    LabeledContent {
                        Text(line.time.text).monospacedDigit()
                    } label: {
                        Text("\(index + 1)   \(line.action.text)")
                    }
                    .accessibilityElement(children: .combine)
                }
            } header: {
                Text(L10n.catalogueTitle("windows.printmap.areas", fallback: "加光与减光"))
            } footer: {
                Text(L10n.catalogueTitle("windows.printmap.start", fallback: "起点，请先做试条") + L10n.catalogueTitle("windows.printmap.stop", fallback: "。")
                    + L10n.catalogueTitle("windows.printmap.note", fallback: "加光为斜线区域，减光为空白区域。秒数按曝光计算，相纸的反应会有不同。"))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func footer(_ session: PrintMapSession) -> some View {
        HStack(spacing: 12) {
            Button(session.file == nil ? "取消" : "完成") { store.endPrintMap() }
                .keyboardShortcut(.cancelAction)
            Spacer()
            if session.isBusy { ProgressView().controlSize(.small) }
            if let file = session.file {
                Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green, .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                // jnl-feature: printmap.reveal
                Button("在访达中显示") { store.revealPrintMap() }
            }
            // jnl-feature: printmap.save
            Button(L10n.catalogueTitle("windows.printmap.save", fallback: "存储示意图…"), systemImage: "square.and.arrow.down") {
                store.savePrintMapWithPanel()
            }
            .buttonStyle(.glassProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(session.isBusy)
        }
        .padding(16)
    }
}

private struct PrintMapPreview: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.displayScale) private var displayScale
    let revision: Int
    @State private var image: StudioImage?
    @State private var failed = false

    private struct Input: Equatable {
        let revision: Int
        let height: Int
    }

    var body: some View {
        GeometryReader { proxy in
            let shape = PrintMap.pageWidth / PrintMap.pageHeight
            let height = min(proxy.size.height, proxy.size.width / shape)
            ZStack {
                Rectangle().fill(.white)
                if let image {
                    Image(nsImage: image.nsImage).resizable().interpolation(.high)
                } else if failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.gray)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: height * shape, height: height)
            .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Input(revision: revision, height: Int(height * displayScale))) {
                guard height > 1 else { return }
                if image != nil { try? await Task.sleep(for: .milliseconds(120)) }
                guard !Task.isCancelled else { return }
                do {
                    let result = try await store.printMapImage(maxDimension: Int(height * displayScale))
                    if !Task.isCancelled { (image, failed) = (result, false) }
                } catch {
                    if !Task.isCancelled { failed = !(error is CancellationError) }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(L10n.catalogueTitle("windows.printmap.preview", fallback: "示意图预览"))
    }
}
