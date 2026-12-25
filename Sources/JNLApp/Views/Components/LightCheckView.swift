import SwiftUI
import JNLStudio

// jnl-feature: rig.light
struct LightCheckView: View {
    @Environment(LibraryStore.self) private var store

    private func text(_ key: String) -> String { L10n.catalogueTitle(key, fallback: key) }

    var body: some View {
        if let check = store.lightCheck {
            VStack(alignment: .leading, spacing: 14) {
                Text(text("light.title")).font(.headline)
                HStack(spacing: 16) {
                    Canvas { context, size in
                        let w = size.width / CGFloat(check.columns)
                        let h = size.height / CGFloat(check.pixels.count / check.columns)
                        for (i, value) in check.pixels.enumerated() {
                            let rect = CGRect(x: CGFloat(i % check.columns) * w, y: CGFloat(i / check.columns) * h,
                                              width: w + 0.5, height: h + 0.5)
                            context.fill(Path(rect), with: .color(Color(white: Double(value) / 255)))
                        }
                    }
                    .aspectRatio(CGFloat(check.columns * check.columns) / CGFloat(check.pixels.count), contentMode: .fit)
                    .frame(width: 126, height: 84)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(check.name).lineLimit(1).truncationMode(.middle)
                        Text(text("light.map")).foregroundStyle(.secondary)
                        Text(text("light.hint")).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                ForEach(check.rows, id: \.title) { row in
                    Divider()
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(text(row.title)).fontWeight(.medium)
                            Text(text(row.result))
                                .foregroundStyle(row.result == "light.poor" ? Color.orange :
                                                 row.result == "light.good" ? AppTheme.success : Color.secondary)
                            Spacer()
                            Text(row.value).monospacedDigit()
                        }
                        Text(text(row.advice)).foregroundStyle(.secondary).font(.callout)
                    }.accessibilityElement(children: .combine)
                }
                if check.comparing {
                    ProgressView(text("light.progress")).controlSize(.small)
                }
                if let difference = check.difference {
                    Text(text("light.difference") + " · " + difference).monospacedDigit().textSelection(.enabled)
                }
                if let saved = check.saved {
                    Text(text("light.saved").replacingOccurrences(of: "%@", with: saved)).lineLimit(1)
                }
                HStack {
                    Button(text("light.compare")) { store.compareLight() }.disabled(check.comparing)
                    Button(text("light.save")) { store.exportLightCheck() }.disabled(check.comparing)
                    Spacer()
                    Button(text(check.comparing ? "windows.cancel" : "windows.done")) { store.closeLightCheck() }
                        .keyboardShortcut(.cancelAction)
                }.buttonStyle(.glass)
            }
            .padding(20)
            .frame(width: 610)
            .background(.ultraThinMaterial)
        }
    }
}
