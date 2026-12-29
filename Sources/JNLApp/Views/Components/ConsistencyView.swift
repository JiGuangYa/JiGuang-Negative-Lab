import JNLStudio
import JNLCore
import SwiftUI

/// What the panel plots, in the order of its rows.
private enum ConsistencyMeasure: CaseIterable {
    case baseDensity, exposure, warmth, tint

    var title: String {
        switch self {
        case .baseDensity: L10n.catalogueTitle("windows.consistency.base", fallback: "片基密度")
        case .exposure: L10n.catalogueTitle("windows.consistency.exposure", fallback: "相对曝光")
        case .warmth: L10n.catalogueTitle("windows.consistency.warmth", fallback: "光线色温")
        case .tint: L10n.catalogueTitle("windows.consistency.tint", fallback: "绿 / 品红")
        }
    }

    func value(_ frame: RollConsistencyFrame) -> Double? {
        switch self {
        case .baseDensity: frame.baseDensity
        case .exposure: frame.exposure
        case .warmth: frame.warmth
        case .tint: frame.tint
        }
    }

    func limit(_ limits: RollConsistencyLimits) -> Double {
        switch self {
        case .baseDensity: limits.baseDensity
        case .exposure: limits.exposure
        case .warmth: limits.warmth
        case .tint: limits.tint
        }
    }

    func text(_ value: Double) -> String {
        switch self {
        case .baseDensity: RollConsistencyFrame.text(baseDensity: value)
        case .exposure: RollConsistencyFrame.text(exposure: value)
        case .warmth: RollConsistencyFrame.text(warmth: value)
        case .tint: RollConsistencyFrame.text(tint: value)
        }
    }

    func issue(_ frame: RollConsistencyFrame) -> RollConsistencyIssue? {
        let own: Set<RollConsistencyIssue> = switch self {
        case .baseDensity: [.dimBase, .brightBase]
        case .exposure: [.underexposed, .overexposed]
        case .warmth: [.warm, .cool]
        case .tint: [.green, .magenta]
        }
        return frame.issues.first(where: own.contains)
    }
}

private extension RollConsistencyFrame {
    var title: String {
        L10n.catalogueTitle("windows.consistency.frame", fallback: "画格 %@").replacingOccurrences(of: "%@", with: String(number))
    }

    var spoken: String {
        guard exposure != nil else {
            return title + "，" + L10n.catalogueTitle("windows.consistency.unmeasured", fallback: "未测量")
        }
        let values = ConsistencyMeasure.allCases.compactMap { measure in
            measure.value(self).map { measure.title + " " + measure.text($0) }
        }
        return ([title] + values + issues.map(\.title)).joined(separator: "，")
    }
}

/// Compares the frames of a roll with each other, below the photo.
// jnl-feature: consistency.show
struct ConsistencyView: View {
    @Environment(LibraryStore.self) private var store
    @State private var showsTable = false

    var body: some View {
        if let session = store.consistency {
            VStack(alignment: .leading, spacing: 6) {
                header(session)
                summary(session)
                if session.lights == nil {
                    ForEach(Array(store.consistencyNotes.dropFirst().enumerated()), id: \.offset) { _, note in
                        // jnl-feature: consistency.exposure-hint
                        // jnl-feature: consistency.base-exposure
                        Text(note.text)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    whites(session)
                    range(session)
                }
                if let lights = session.lights {
                    LightGroupsView(frames: session.report.frames, lights: lights)
                } else if showsTable {
                    ConsistencyTable(frames: session.report.frames, current: store.consistencyFrame)
                } else {
                    ConsistencyChart(report: session.report, current: store.consistencyFrame)
                }
            }
            .padding(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 12))
            .jnlGlass(cornerRadius: 18)
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(store.title(for: .consistency))
        }
    }

    private func header(_ session: ConsistencySession) -> some View {
        HStack(spacing: 8) {
            Text(store.title(for: .consistency))
                .font(.headline)
            Text(store.rolls.first { $0.id == session.rollID }?.name ?? "")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            // jnl-feature: consistency.groups
            Toggle(isOn: Binding(get: { session.lights != nil }, set: { _ in store.toggleLightGroups() })) {
                Label(store.title(for: .lightGroups), systemImage: "sun.max")
            }
            .toggleStyle(.button)
            .help(store.title(for: .lightGroups))
            Button {
                store.perform(.retakes, source: .roll(session.rollID))
            } label: {
                Label(store.title(for: .retakes), systemImage: "rectangle.on.rectangle")
            }
            .disabled(!store.canFindRetakes(session.rollID))
            .help(store.canFindRetakes(session.rollID) ? store.title(for: .retakes) :
                  L10n.catalogueTitle("retake.need", fallback: "本卷至少需要两张底片原片，不计虚拟副本和已分帧的底片。"))
            // jnl-feature: consistency.table
            Toggle(isOn: Binding(
                get: { showsTable && session.lights == nil },
                set: { shows in
                    showsTable = shows
                    if session.lights != nil { store.toggleLightGroups() }
                }
            )) {
                Label(L10n.catalogueTitle("windows.consistency.table", fallback: "以表格显示"),
                      systemImage: showsTable && session.lights == nil ? "chart.bar.xaxis" : "tablecells")
            }
            .toggleStyle(.button)
            .help(L10n.catalogueTitle("windows.consistency.table", fallback: "以表格显示"))
            // jnl-feature: consistency.close
            Button {
                store.endConsistency()
            } label: {
                Label(L10n.catalogueTitle("windows.consistency.close", fallback: "关闭整卷一致性"), systemImage: "xmark")
            }
            .help(L10n.catalogueTitle("windows.consistency.close", fallback: "关闭整卷一致性"))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    private func summary(_ session: ConsistencySession) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                status(session)
                if session.lights == nil { differences(session.report) }
            }
            VStack(alignment: .leading, spacing: 6) {
                status(session)
                if session.lights == nil { differences(session.report) }
            }
            VStack(alignment: .leading, spacing: 6) {
                status(session)
                if session.lights == nil {
                    ScrollView(.horizontal) { differences(session.report) }
                        .scrollIndicators(.never)
                }
            }
        }
        .textControlSize(.small)
        .lineLimit(1)
        .frame(minHeight: 22)
    }

    @ViewBuilder
    private func status(_ session: ConsistencySession) -> some View {
        if session.pending > 0 {
            // jnl-feature: consistency.measuring
            HStack(spacing: 8) {
                ProgressView(value: Double(session.report.frames.count - session.pending),
                             total: Double(max(1, session.report.frames.count)))
                    .frame(width: 90)
                Text(L10n.catalogueTitle("windows.consistency.measuring", fallback: "正在测量 %@ 张…")
                    .replacingOccurrences(of: "%@", with: String(session.pending)))
            }
        } else if let note = store.lightNote {
            Label(note.text, systemImage: "sun.max")
        } else {
            // jnl-feature: consistency.summary
            let isEven = session.report.outliers.isEmpty
            Label {
                Text(store.consistencyNotes.first?.text ?? "")
            } icon: {
                Image(systemName: isEven ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(isEven ? .green : .orange)
            }
        }
    }

    private func differences(_ report: RollConsistencyReport) -> some View {
        HStack(spacing: 8) {
            ForEach(RollConsistencyIssue.allCases, id: \.self) { issue in
                let count = report.frames(with: issue).count
                if count > 0 {
                    // jnl-feature: consistency.issue
                    Button {
                        store.selectConsistencyOutliers(issue)
                    } label: {
                        HStack(spacing: 5) {
                            Text(issue.title)
                            Text("\(count)").foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .help(L10n.catalogueTitle("windows.consistency.issue", fallback: "选择画格：%@")
                        .replacingOccurrences(of: "%@", with: issue.title))
                }
            }
            if !report.outliers.isEmpty {
                // jnl-feature: consistency.outliers
                Button(L10n.catalogueTitle("windows.consistency.outliers", fallback: "全部选择")) {
                    store.selectConsistencyOutliers()
                }
                .buttonStyle(.borderless)
                .tint(.accentColor)
                let refusal = store.consistencyMatchRefusal
                // jnl-feature: consistency.match
                Button(L10n.catalogueTitle("consistency.match", fallback: "统一…")) {
                    store.matchConsistencyOutliers()
                }
                .buttonStyle(.borderless)
                .tint(.accentColor)
                .disabled(refusal != nil)
                .help(refusal?.text ?? L10n.catalogueTitle(
                    "consistency.match.hint", fallback: "让这些画格的亮度和冷暖接近正在预览的照片"))
            }
        }
        .fixedSize()
    }

    /// One film base and density range for all, so a dim frame stays dim.
    // jnl-feature: consistency.range
    private func range(_ session: ConsistencySession) -> some View {
        let refusal = store.sharedRangeRefusal(ofRoll: session.rollID)
        let summary = session.range
        return HStack(spacing: 8) {
            Toggle(L10n.catalogueTitle("windows.consistency.range", fallback: "整卷共用片基与密度范围"), isOn: Binding(
                get: { summary.isOn }, set: { _ in store.toggleSharedRange(ofRoll: session.rollID) }
            ))
            .toggleStyle(.switch)
            .disabled(refusal != nil)
            .help(refusal?.text ?? L10n.catalogueTitle("windows.consistency.range.hint", fallback: "暗的画格保持暗，亮的保持亮，不再各自拉满反差"))
            if summary.isOn {
                Text(StudioMessage("consistency.range.count", "共用 %@ 张 · 单独计算 %@ 张", summary.shared, summary.alone).text)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Spacer(minLength: 8)
            if let source = session.whiteSource {
                Text(StudioMessage("consistency.white", "白点取自「%@」", source).text)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            // jnl-feature: consistency.white-source
            Button(store.title(for: .whiteSource)) { store.beginWhiteSource(ofRoll: session.rollID) }
                .disabled(store.whiteSourceRefusal(ofRoll: session.rollID) != nil)
                .help(store.whiteSourceRefusal(ofRoll: session.rollID)?.text
                    ?? L10n.catalogueTitle("whiteSource.help", fallback: "整卷都没有白色时，改用同型号另一卷的白点颜色"))
        }
        .font(.caption)
        .controlSize(.mini)
    }

    /// Frames without anything white have the opposite cast of what is there.
    @ViewBuilder
    private func whites(_ session: ConsistencySession) -> some View {
        if session.withoutWhite > 0 {
            HStack(spacing: 8) {
                Text(L10n.catalogueTitle("windows.consistency.withoutWhite", fallback: "%@ 张画面里没有白色，颜色可能偏")
                    .replacingOccurrences(of: "%@", with: String(session.withoutWhite)))
                    .foregroundStyle(.secondary)
                // jnl-feature: consistency.whites
                Button(store.title(for: .rollWhites)) { store.takeRollWhites(ofRoll: session.rollID) }
                    .disabled(!store.canTakeRollWhites(ofRoll: session.rollID))
                    .help(L10n.catalogueTitle("windows.consistency.whites.hint", fallback: "这些画格的白点改用同卷其他画格的，已手动取样的不变"))
            }
            .font(.caption)
            .textControlSize(.small)
        }
    }
}

/// Frames sorted by their light: where they lie on the roll, and a list to
/// select them. Everything else is done with the selection.
private struct LightGroupsView: View {
    @Environment(LibraryStore.self) private var store
    let frames: [RollConsistencyFrame]
    let lights: LightGroups

    private struct Run: Identifiable {
        let group: Int?
        let first: Int
        var count = 1
        var id: Int { first }
    }

    private var runs: [Run] {
        var groups: [UUID: Int] = [:]
        for (index, group) in lights.groups.enumerated() { for id in group.ids { groups[id] = index } }
        var runs: [Run] = []
        for frame in frames {
            let group = groups[frame.id]
            if let last = runs.last, last.group == group { runs[runs.count - 1].count += 1 }
            else { runs.append(Run(group: group, first: frame.number)) }
        }
        return runs
    }

    var body: some View {
        if !lights.groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                bands
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(lights.groups.enumerated()), id: \.offset) { index, group in row(index, group) }
                    }
                }
                .frame(maxHeight: min(168, CGFloat(lights.groups.count) * 32))
                actions
                Text(L10n.catalogueTitle("windows.consistency.groups.hint", fallback: "只比较画面颜色：大片红墙也会像暖光"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var bands: some View {
        GeometryReader { proxy in
            let runs = runs
            let unit = max(1, proxy.size.width - CGFloat(runs.count - 1) * 2) / CGFloat(max(1, frames.count))
            HStack(alignment: .top, spacing: 2) {
                ForEach(runs) { run in
                    VStack(spacing: 2) {
                        swatch(run.group)
                            .frame(height: 22)
                            .overlay {
                                if let group = run.group, group == store.selectedLightGroup {
                                    RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor, lineWidth: 2)
                                }
                            }
                        Text("\(run.first)")
                            .font(.caption2)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    .frame(width: unit * CGFloat(run.count))
                    .contentShape(Rectangle())
                    .onTapGesture { if let group = run.group { store.selectLightGroup(group) } }
                }
            }
        }
        .frame(height: 38)
        // The list says the same.
        .accessibilityHidden(true)
    }

    private func swatch(_ index: Int?) -> some View {
        let cast = index.map { lights.groups[$0].cast }
        return RoundedRectangle(cornerRadius: 4)
            .fill(cast.map { Color(red: $0.red, green: $0.green, blue: $0.blue) } ?? AppTheme.subtleFill)
            .overlay {
                if let index {
                    Text(LightGroup.letter(index))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black.opacity(0.85))
                }
            }
    }

    private func row(_ index: Int, _ group: LightGroup) -> some View {
        let isSelected = store.selectedLightGroup == index
        // jnl-feature: consistency.groups.select
        return Button {
            store.selectLightGroup(index)
        } label: {
            HStack(spacing: 10) {
                swatch(index)
                    .frame(width: 24, height: 18)
                    .accessibilityHidden(true)
                Text(group.frames)
                    .lineLimit(1)
                    .help(group.frames)
                Spacer(minLength: 8)
                Text(group.tendencies.map(\.title).joined(separator: " · "))
                    .foregroundStyle(.secondary)
                Text(group.count)
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .frame(height: CGFloat(30).withText)
            .background(isSelected ? AppTheme.selectedFill : .clear, in: .rect(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            let refusal = store.lightMatchRefusal
            // jnl-feature: consistency.groups.match
            Button(L10n.catalogueTitle("windows.consistency.groups.match", fallback: "同步到整组…")) { store.matchLightGroup() }
                .disabled(refusal != nil)
                .help(refusal?.text ?? L10n.catalogueTitle(
                    "windows.consistency.groups.match.hint", fallback: "让这组照片的冷暖接近正在预览的照片"))
            Button(store.title(for: .autoBalance)) { store.perform(.autoBalance) }
                .disabled(!store.canPerform(.autoBalance))
            Button(store.title(for: .survey)) { store.perform(.survey) }
                .disabled(!store.canPerform(.survey))
            if lights.ungrouped > 0 {
                Text(L10n.catalogueTitle("windows.consistency.groups.ungrouped", fallback: "未分组 %@ 张")
                    .replacingOccurrences(of: "%@", with: String(lights.ungrouped)))
                    .foregroundStyle(.secondary)
            }
        }
        .textControlSize(.small)
        .lineLimit(1)
    }
}

private struct ConsistencyChart: View {
    @Environment(LibraryStore.self) private var store
    let report: RollConsistencyReport
    let current: UUID?
    @State private var pointed: UUID?
    @FocusState private var focused: UUID?

    private struct Plot {
        let measure: ConsistencyMeasure
        let top: CGFloat
        let height: CGFloat
    }

    private static let plots = [
        Plot(measure: .baseDensity, top: 20, height: 46), Plot(measure: .exposure, top: 74, height: 52),
        Plot(measure: .warmth, top: 134, height: 46)
    ]
    private static let castTop: CGFloat = 184
    private static let axis: CGFloat = 204
    private static let height: CGFloat = 214

    private var active: RollConsistencyFrame? {
        let id = pointed ?? focused ?? current
        return report.frames.first { $0.id == id }
    }

    var body: some View {
        // jnl-feature: consistency.chart
        HStack(spacing: 8) {
            legend
                .frame(width: 152, height: Self.height, alignment: .topLeading)
            GeometryReader { proxy in
                let count = CGFloat(max(1, report.frames.count))
                let band = min(40, max(16, proxy.size.width / count))
                ScrollViewReader { scroller in
                    ScrollView(.horizontal) {
                        ZStack(alignment: .topLeading) {
                            frames(band)
                            Canvas { context, _ in draw(context, band: band) }
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                        .frame(width: band * count, height: Self.height)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: current, initial: true) { _, id in
                        if let id { scroller.scrollTo(id) }
                    }
                }
            }
            .frame(height: Self.height)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.catalogueTitle("windows.consistency.chart", fallback: "各画格与整卷的差异"))
    }

    private var legend: some View {
        ZStack(alignment: .topLeading) {
            Text(active?.title ?? "")
                .font(.caption.weight(.semibold))
            ForEach(Self.plots, id: \.top) { plot in
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(plot.measure.title).foregroundStyle(.secondary)
                        Text("±" + plot.measure.text(plot.measure.limit(report.limits)).dropFirst()).foregroundStyle(.tertiary)
                    }
                    .font(.caption)
                    if let active {
                        value(plot.measure, active)
                        if plot.measure == .warmth { value(.tint, active) }
                    }
                }
                .frame(height: plot.height)
                .offset(y: plot.top)
            }
        }
        .lineLimit(1)
        .help(L10n.catalogueTitle("windows.consistency.limit", fallback: "超出虚线即为异常"))
    }

    private func value(_ measure: ConsistencyMeasure, _ frame: RollConsistencyFrame) -> some View {
        HStack(spacing: 5) {
            Text(measure.value(frame).map(measure.text) ?? "—")
                .monospacedDigit()
            if let issue = measure.issue(frame) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text(issue.title)
            }
        }
        .font(.callout)
        .imageScale(.small)
    }

    private func frames(_ band: CGFloat) -> some View {
        HStack(spacing: 0) {
            ForEach(report.frames, id: \.id) { frame in
                // jnl-feature: consistency.frame
                Button {
                    store.selectConsistencyFrame(frame.id)
                } label: {
                    VStack {
                        if !frame.issues.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.orange)
                                .padding(.top, 4)
                        }
                        Spacer(minLength: 0)
                    }
                    .frame(width: band, height: Self.height)
                    .background(frame.id == current ? AppTheme.selectedFill : frame.id == active?.id ? AppTheme.subtleFill : .clear,
                                in: .rect(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focused($focused, equals: frame.id)
                .onHover { inside in
                    if inside { pointed = frame.id } else if pointed == frame.id { pointed = nil }
                }
                .help(store.asset(withID: frame.id)?.filename ?? frame.title)
                .accessibilityLabel(frame.spoken)
                .accessibilityAddTraits(frame.id == current ? .isSelected : [])
                .id(frame.id)
            }
        }
    }

    // MARK: Drawing

    private func draw(_ context: GraphicsContext, band: CGFloat) {
        for plot in Self.plots { draw(plot, context, band: band) }
        for (index, frame) in report.frames.enumerated() {
            guard let cast = frame.cast else { continue }
            let cell = CGRect(x: CGFloat(index) * band + 1, y: Self.castTop, width: band - 2, height: 8)
            context.fill(Path(roundedRect: cell, cornerRadius: 2),
                         with: .color(Color(red: cast.red, green: cast.green, blue: cast.blue)))
        }
        let step = [1, 2, 5, 10].first { CGFloat($0) * band >= 24 } ?? 10
        let activeIndex = report.frames.firstIndex { $0.id == active?.id }
        for (index, frame) in report.frames.enumerated() {
            let isActive = index == activeIndex
            let isTick = frame.number.isMultiple(of: step) || step >= 5 && index == 0
            let collides = activeIndex.map { CGFloat(abs($0 - index)) * band < 20 } ?? false
            guard isActive || isTick && !collides else { continue }
            let text = Text("\(frame.number)").font(.caption2.weight(isActive ? .semibold : .regular)).monospacedDigit()
                .foregroundStyle(isActive ? .primary : .secondary)
            context.draw(text, at: CGPoint(x: (CGFloat(index) + 0.5) * band, y: Self.axis))
        }
    }

    private func draw(_ plot: Plot, _ context: GraphicsContext, band: CGFloat) {
        let values = report.frames.map(plot.measure.value)
        let middle = plot.top + plot.height / 2
        let width = band * CGFloat(values.count)
        guard values.contains(where: { $0 != nil }) else {
            let text = plot.measure == .baseDensity
                ? L10n.catalogueTitle("windows.consistency.noBase", fallback: "没有拍到片边，量不出片基")
                : L10n.catalogueTitle("windows.consistency.unmeasured", fallback: "未测量")
            context.draw(Text(text).font(.caption).foregroundStyle(.secondary), at: CGPoint(x: 8, y: middle), anchor: .leading)
            return
        }
        let limit = plot.measure.limit(report.limits)
        let range = max(limit * 1.4, values.compactMap { $0.map(abs) }.max() ?? 0)
        func y(_ value: Double) -> CGFloat { middle - value / range * (plot.height / 2 - 4) }
        func rule(_ y: CGFloat) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: y)); $0.addLine(to: CGPoint(x: width, y: y)) }
        }
        let mark = Color.primary.opacity(0.42)
        context.stroke(rule(middle), with: .color(.primary.opacity(0.22)), lineWidth: 0.5)
        for edge in [limit, -limit] {
            context.stroke(rule(y(edge)), with: .color(.primary.opacity(0.28)), style: StrokeStyle(lineWidth: 1, dash: [6, 4]))
        }
        // A line for what should be constant, columns for what a photographer sets.
        if plot.measure == .baseDensity {
            var line = Path()
            var points: [(CGPoint, Bool)] = []
            for (index, value) in values.enumerated() {
                guard let value else { continue }
                let point = CGPoint(x: (CGFloat(index) + 0.5) * band, y: y(value))
                if index > 0, values[index - 1] != nil { line.addLine(to: point) } else { line.move(to: point) }
                points.append((point, plot.measure.issue(report.frames[index]) != nil))
            }
            // The line stops short of the dots, which leaves a ring around
            // them on glass, where no surface colour could draw one.
            var gaps = Path(CGRect(x: 0, y: 0, width: width, height: Self.height))
            for (point, _) in points { gaps.addEllipse(in: CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)) }
            var clipped = context
            clipped.clip(to: gaps, style: FillStyle(eoFill: true))
            clipped.stroke(line, with: .color(mark), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            for (point, isOut) in points {
                context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)),
                             with: .color(isOut ? .orange : mark))
            }
            return
        }
        let bar = min(24, (band * 0.6).rounded())
        for (index, value) in values.enumerated() {
            guard let value else { continue }
            let length = max(1, abs(y(value) - middle))
            let x = (CGFloat(index) + 0.5) * band - bar / 2
            let radius = min(4, length)
            let column = UnevenRoundedRectangle(cornerRadii: value < 0
                ? .init(bottomLeading: radius, bottomTrailing: radius) : .init(topLeading: radius, topTrailing: radius))
                .path(in: CGRect(x: x, y: value < 0 ? middle : middle - length, width: bar, height: length))
            context.fill(column, with: .color(plot.measure.issue(report.frames[index]) == nil ? mark : .orange))
        }
    }
}

private struct ConsistencyTable: View {
    @Environment(LibraryStore.self) private var store
    let frames: [RollConsistencyFrame]
    let current: UUID?

    var body: some View {
        Table(frames, selection: Binding(
            get: { current },
            set: { if let id = $0 { store.selectConsistencyFrame(id) } }
        )) {
            TableColumn(L10n.catalogueTitle("windows.consistency.number", fallback: "画格")) { Text("\($0.number)") }
                .width(44)
            column(.baseDensity)
            column(.exposure)
            column(.warmth)
            column(.tint)
            TableColumn(L10n.catalogueTitle("windows.consistency.issues", fallback: "异常")) { frame in
                if frame.exposure == nil {
                    Text(L10n.catalogueTitle("windows.consistency.unmeasured", fallback: "未测量")).foregroundStyle(.secondary)
                } else if !frame.issues.isEmpty {
                    Label(frame.issues.map(\.title).joined(separator: " · "), systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .monospacedDigit()
        .frame(height: 214)
    }

    private func column(_ measure: ConsistencyMeasure) -> some TableColumnContent<RollConsistencyFrame, Never> {
        TableColumn(measure.title) { (frame: RollConsistencyFrame) in
            Text(measure.value(frame).map(measure.text) ?? "—")
                .fontWeight(measure.issue(frame) == nil ? .regular : .semibold)
        }
        .width(82)
    }
}
