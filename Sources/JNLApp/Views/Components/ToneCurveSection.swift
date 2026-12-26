import JNLCore
import JNLStudio
import SwiftUI

/// Tone curves for all channels together and for red, green and blue alone.
// jnl-feature: inspector.curve
struct ToneCurveSection: View {
    @Environment(LibraryStore.self) private var store
    @State private var picked = CurveChannel.master
    @State private var selected: Int?

    /// Black-and-white pictures only have the master curve.
    private var channel: CurveChannel { store.curveChannels.contains(picked) ? picked : .master }

    var body: some View {
        let curve = store.toneCurve
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                SectionEye(section: .curve, heading: Text(store.control(.toneCurve).title))
                Spacer()
                // jnl-feature: inspector.curve.target
                let title = text("windows.inspector.curve.target", "在照片上拖动调整曲线")
                Button {
                    if store.curveTool == nil {
                        store.finishSpatialEditing(silent: true)
                        store.isEditingFilmAperture = false
                        store.endDensitometer()
                        store.isShowingOriginal = false
                        store.curveTool = channel
                    } else { store.curveTool = nil }
                } label: {
                    Image(systemName: "scope")
                }
                .buttonStyle(.glass)
                .tint(store.curveTool == nil ? nil : Color.accentColor)
                .help(title)
                .accessibilityLabel(title)
                // jnl-feature: inspector.curve.style
                Menu(text("curve.style", "样式")) {
                    ForEach(StudioOptions.curveStyles) { style in
                        Button(text("curve.style." + style.rawValue, style.title)) {
                            picked = .master
                            selected = nil
                            store.applyCurveStyle(style)
                        }
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.glass)
                .fixedSize()
                // jnl-feature: inspector.curve.reset
                Button {
                    selected = nil
                    store.resetToneCurve()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.glass)
                .disabled(!store.canResetToneCurve)
                .help(text("windows.inspector.curve.reset", "重置全部曲线"))
                .accessibilityLabel(text("windows.inspector.curve.reset", "重置全部曲线"))
            }
            .textControlSize(.small)

            if !store.foldedSections.contains(.curve) { curveControls(curve) }
        }
        .onChange(of: channel) {
            selected = nil
            if store.curveTool != nil { store.curveTool = channel }
        }
        .onDisappear { store.curveTool = nil }
        .onChange(of: store.selectedAssetID) { selected = nil }
    }

    private func curveControls(_ curve: ToneCurve) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if store.curveChannels.count > 1 {
                // jnl-feature: inspector.curve.channel
                Picker(text("windows.inspector.curve.channel", "曲线通道"), selection: $picked) {
                    ForEach(store.curveChannels) { channel in
                        let name = text("curve." + channel.rawValue, channel.title)
                        // A dot marks the curves that are in use.
                        Text(ToneCurve.isLine(curve[channel]) ? name : name + " •").tag(channel)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .textControlSize(.small)
            }

            ToneCurvePlot(channel: channel, curve: curve, selected: $selected)
                .aspectRatio(1.35, contentMode: .fit)

            // jnl-feature: inspector.curve.value
            HStack {
                if let selected, curve[channel].indices.contains(selected) {
                    let point = curve[channel][selected]
                    Text(text("curve.value", "输入 %@ → 输出 %@", Self.level(point.x), Self.level(point.y)))
                        .foregroundStyle(AppTheme.secondaryLabel)
                        .monospacedDigit()
                } else {
                    Text(text("curve.hint", "点按曲线添加控制点，拖出图外删除"))
                        .foregroundStyle(AppTheme.tertiaryLabel)
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 10.5))

            // jnl-feature: inspector.curve.grey-pair
            if store.curveChannels.count > 1 {
                Button { store.perform(.greyPair) } label: {
                    Label(store.title(for: .greyPair), systemImage: "circle.lefthalf.filled")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(store.greyPair == nil ? nil : Color.accentColor)
                .textControlSize(.small)
                .disabled(!store.canPerform(.greyPair))
                .help(store.refusal(of: .greyPair)?.text ?? L10n.catalogueTitle("grey.help", fallback: "各点一处暗的和亮的灰色，分别去掉暗部和亮部的偏色"))
                // jnl-feature: inspector.curve.fade
                Button { store.perform(.restoreFade) } label: {
                    Label(store.title(for: .restoreFade), systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .tint(store.fade == nil ? nil : Color.accentColor)
                .controlSize(.small)
                .disabled(!store.canPerform(.restoreFade))
                .help(store.refusal(of: .restoreFade)?.text ?? L10n.catalogueTitle("fade.help", fallback: "旧反转片和旧底片的三层染料褪色不一，按画面里的灰色分别拉回来"))
            }
        }
    }

    /// 0 to 255, as on the histogram of other editors.
    static func level(_ value: Double) -> String { String(Int((value * 255).rounded())) }

    private func text(_ key: String, _ fallback: String, _ values: String...) -> String {
        let title = L10n.catalogueTitle(key, fallback: fallback)
        return values.isEmpty ? title : String(format: title, arguments: values)
    }
}

/// The diagram: a press takes or adds a point, dragging moves it, pulling it
/// out or a double click removes it. The arrow keys move the chosen point.
// jnl-feature: inspector.curve.point
private struct ToneCurvePlot: View {
    @Environment(LibraryStore.self) private var store
    @GestureState private var drag: JNLStudio.DragSession<Press?>?
    @FocusState private var focused: Bool
    let channel: CurveChannel
    let curve: ToneCurve
    @Binding var selected: Int?

    /// What was taken, and where. The first change can add a line further up in
    /// the inspector; the point follows the pointer, not the diagram.
    private struct Press {
        let taken: CurveDrag
        let place: CurvePoint
    }

    /// Room around the diagram, so points in the corners stay in reach.
    private let margin: CGFloat = 9

    var body: some View {
        GeometryReader { proxy in
            let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: margin, dy: margin)
            Canvas { context, _ in draw(in: context, area: area) }
                .background(Color.black.opacity(0.32), in: .rect(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(focused ? AnyShapeStyle(.tint) : AnyShapeStyle(AppTheme.divider), lineWidth: focused ? 1.5 : 0.7)
                }
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .editing($drag, in: store, startingAt: { value in
                            let origin = proxy.frame(in: .global).origin
                            let place = point(CGPoint(x: value.startLocation.x - origin.x, y: value.startLocation.y - origin.y), area)
                            return CurveDrag(at: place, in: curve[channel], reach: 13 / min(area.width, area.height))
                                .map { Press(taken: $0, place: place) }
                        }) { value, start in
                            focused = true
                            guard let start else { return }
                            let result = start.taken.points(at: CurvePoint(
                                start.place.x + value.translation.width / area.width,
                                start.place.y - value.translation.height / area.height
                            ))
                            selected = result.index
                            store.setCurvePoints(result.points, channel: channel)
                        }
                )
                .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { value in
                    guard let taken = CurveDrag(at: point(value.location, area), in: curve[channel], reach: 13 / min(area.width, area.height)),
                          curve[channel].indices.contains(taken.index) else { return }
                    remove(taken.index)
                })
        }
        .focusable(interactions: .edit)
        .focused($focused)
        .focusEffectDisabled()
        .onChange(of: focused) { store.isEditingCurve = focused }
        .onDisappear { store.isEditingCurve = false }
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat], action: nudge)
        // Both Delete keys, as the keyboard sends them and as SwiftUI names them.
        .onKeyPress(keys: [.delete, .deleteForward, "\u{7F}", "\u{F728}"]) { _ in
            guard let selected else { return .ignored }
            remove(selected)
            return .handled
        }
        .onKeyPress(.escape) {
            focused = false
            selected = nil
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel(store.control(.toneCurve).title)
        .accessibilityValue(curve[channel].map { ToneCurveSection.level($0.x) + " → " + ToneCurveSection.level($0.y) }.joined(separator: ", "))
        .accessibilityAdjustableAction { direction in
            let index = selected ?? curve[channel].count / 2
            selected = index
            move(index, dx: 0, dy: direction == .increment ? 4 : -4)
        }
    }

    // MARK: Editing

    private func point(_ location: CGPoint, _ area: CGRect) -> CurvePoint {
        CurvePoint((location.x - area.minX) / area.width, (area.maxY - location.y) / area.height)
    }

    private func remove(_ index: Int) {
        let points = ToneCurve.removing(index, from: curve[channel])
        selected = points.count == curve[channel].count ? index : nil
        store.setCurvePoints(points, channel: channel)
    }

    private func nudge(_ press: KeyPress) -> KeyPress.Result {
        guard let selected else { return .ignored }
        let count = press.modifiers.contains(.shift) ? 10.0 : 1
        switch press.key {
        case .upArrow: move(selected, dx: 0, dy: count)
        case .downArrow: move(selected, dx: 0, dy: -count)
        case .leftArrow: move(selected, dx: -count, dy: 0)
        default: move(selected, dx: count, dy: 0)
        }
        return .handled
    }

    /// Moves a point by levels of 255.
    private func move(_ index: Int, dx: Double, dy: Double) {
        guard curve[channel].indices.contains(index) else { return }
        let old = curve[channel][index]
        let points = ToneCurve.moving(index, to: CurvePoint(old.x + dx / 255, old.y + dy / 255), in: curve[channel])
        store.setCurvePoints(points, channel: channel, coalescing: "\(channel.rawValue)|\(index)|key")
    }

    // MARK: Drawing

    private func color(_ channel: CurveChannel) -> Color {
        switch channel {
        case .master: .white
        case .red: Color(red: 1, green: 0.42, blue: 0.46)
        case .green: Color(red: 0.42, green: 0.86, blue: 0.56)
        case .blue: Color(red: 0.46, green: 0.64, blue: 1)
        }
    }

    private func draw(in context: GraphicsContext, area: CGRect) {
        func place(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: area.minX + x * area.width, y: area.maxY - y * area.height)
        }
        // The histogram of the picture as it is now.
        let bins = store.shownHistogram
        let shown: [([Double], Color)] = switch channel {
        case .master: [(bins.red, color(.red)), (bins.green, color(.green)), (bins.blue, color(.blue))]
        case .red: [(bins.red, color(.red))]
        case .green: [(bins.green, color(.green))]
        case .blue: [(bins.blue, color(.blue))]
        }
        for (values, color) in shown where values.count > 1 {
            var path = Path()
            path.move(to: place(0, 0))
            for (index, value) in values.enumerated() {
                path.addLine(to: place(Double(index) / Double(values.count - 1), min(1, value) * 0.9))
            }
            path.addLine(to: place(1, 0))
            context.fill(path, with: .color(color.opacity(channel == .master ? 0.13 : 0.2)))
        }
        var grid = Path()
        for step in 0...4 {
            let part = Double(step) / 4
            grid.move(to: place(part, 0)); grid.addLine(to: place(part, 1))
            grid.move(to: place(0, part)); grid.addLine(to: place(1, part))
        }
        context.stroke(grid, with: .color(.white.opacity(0.1)), lineWidth: 0.7)
        var diagonal = Path()
        diagonal.move(to: place(0, 0))
        diagonal.addLine(to: place(1, 1))
        context.stroke(diagonal, with: .color(.white.opacity(0.22)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

        let inputs = (0...120).map { Double($0) / 120 }
        func line(_ channel: CurveChannel) -> Path {
            var path = Path()
            path.addLines(zip(inputs, ToneCurve.values(curve[channel], at: inputs)).map { place($0, $1) })
            return path
        }
        for other in store.curveChannels where other != channel && !ToneCurve.isLine(curve[other]) {
            context.stroke(line(other), with: .color(color(other).opacity(0.35)), lineWidth: 1)
        }
        context.stroke(line(channel), with: .color(color(channel)), style: StrokeStyle(lineWidth: 1.8, lineJoin: .round))
        for (index, point) in curve[channel].enumerated() {
            let isSelected = index == selected
            let radius: CGFloat = isSelected ? 5 : 3.6
            let center = place(point.x, point.y)
            let dot = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(dot, with: .color(isSelected ? .white : color(channel)))
            context.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1)
        }
    }
}
