import JNLStudio
import SwiftUI

/// What was shot in a year, on which film and with which camera.
struct YearbookView: View {
    @Environment(LibraryStore.self) private var store
    @State private var showsTable = false

    var body: some View {
        if let book = store.yearbook {
            VStack(spacing: 0) {
                header(book)
                Divider()
                ScrollView {
                    VStack(spacing: 12) {
                        summary(book)
                        if showsTable {
                            YearbookTable(book: book)
                        } else {
                            YearbookTimeline(book: book)
                            cards(book)
                        }
                    }
                    .padding(20)
                }
                Divider()
                footer(book)
            }
            .frame(width: 900, height: 700)
            .background(.ultraThinMaterial)
        }
    }

    private func header(_ book: Yearbook) -> some View {
        HStack(spacing: 12) {
            Text(text("windows.yearbook.show", "胶片年鉴")).font(.headline)
            Spacer()
            // jnl-feature: yearbook.year
            Picker(text("windows.yearbook.year", "年份"), selection: Binding(
                get: { store.yearbook?.year },
                set: { store.showYearbook(year: $0) }
            )) {
                Text(text("yearbook.all", "全部年份")).tag(Int?.none)
                Divider()
                ForEach(book.years, id: \.self) { Text(verbatim: String($0)).tag(Int?.some($0)) }
            }
            .labelsHidden()
            .fixedSize()
            // jnl-feature: yearbook.table
            Toggle(isOn: $showsTable) {
                Label(text("windows.yearbook.table", "切换表格"), systemImage: showsTable ? "chart.bar.xaxis" : "tablecells")
            }
            .toggleStyle(.button)
            .labelStyle(.iconOnly)
            .help(text("windows.yearbook.table", "切换表格"))
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
    }

    private func footer(_ book: Yearbook) -> some View {
        HStack {
            if book.undated > 0 {
                Text(text("yearbook.undated", "%@ 张没有写下拍摄日期，按导入日期计。", book.undated.formatted()))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // jnl-feature: yearbook.close
            Button("完成") { store.yearbook = nil }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.glassProminent)
        }
        .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
    }

    // MARK: Summary

    // jnl-feature: yearbook.summary
    private func summary(_ book: Yearbook) -> some View {
        let share = Int((Double(book.keepers) / Double(max(1, book.photos)) * 100).rounded())
        let busiest = book.timeline.max { $0.photos < $1.photos }
        return HStack(spacing: 12) {
            tile(text("yearbook.rolls", "胶卷"), book.rolls.formatted())
            tile(text("yearbook.photos", "照片"), book.photos.formatted())
            tile(text("yearbook.keepers", "留用"), book.keepers.formatted(),
                 note: text("yearbook.share", "%@% · 四星以上或收藏", String(share)))
            if let busiest {
                tile(book.isMonthly ? text("yearbook.month", "拍得最多的月份") : text("yearbook.busiest", "拍得最多的一年"),
                     book.period(busiest), note: YearbookBar.photoText(busiest.photos))
            }
        }
    }

    private func tile(_ title: String, _ value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.title.weight(.semibold))
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yearbookCard()
        .accessibilityElement(children: .combine)
    }

    // MARK: Cards

    // jnl-feature: yearbook.sections
    /// Two columns that fill up evenly, whatever the length of the cards.
    private func cards(_ book: Yearbook) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(0..<2, id: \.self) { column in
                VStack(spacing: 12) {
                    ForEach(Array(book.sections.enumerated()).filter { $0.offset % 2 == column }, id: \.element.id) { _, section in
                        card(section)
                    }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func card(_ section: YearbookSection) -> some View {
        let highest = section.bars.map(\.photos).max() ?? 1
        return VStack(alignment: .leading, spacing: 0) {
            Text(section.kind.title).font(.headline).padding(.bottom, 6)
            ForEach(section.bars) { bar in
                YearbookRow(kind: section.kind, bar: bar, share: Double(bar.photos) / Double(max(1, highest)))
            }
            if section.unknown > 0 {
                Text(section.kind == .rating ? text("yearbook.unrated", "另有 %@ 张未评分", section.unknown.formatted())
                    : text("yearbook.unknown", "另有 %@ 张未填写", section.unknown.formatted()))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .yearbookCard()
    }
}

private func text(_ key: String, _ fallback: String, _ values: String...) -> String {
    var result = L10n.catalogueTitle(key, fallback: fallback)
    for value in values {
        guard let range = result.range(of: "%@") else { break }
        result.replaceSubrange(range, with: value)
    }
    return result
}

private extension View {
    func yearbookCard() -> some View {
        padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
            .background(.quinary, in: .rect(cornerRadius: 12))
    }
}

private extension Yearbook {
    func period(_ bar: YearbookBar, isShort: Bool = false) -> String {
        guard isMonthly, let month = Int(bar.label), (1...12).contains(month) else { return bar.label }
        var calendar = Calendar(identifier: .gregorian)
        // The names speak the language of the app, not of the region.
        calendar.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "zh-Hans")
        return isShort ? calendar.shortStandaloneMonthSymbols[month - 1] : calendar.standaloneMonthSymbols[month - 1]
    }
}

private extension YearbookBar {
    static func photoText(_ count: Int) -> String {
        count == 1 ? text("windows.frame", "%@ 张", "1") : text("windows.frames", "%@ 张", count.formatted())
    }

    var detail: String {
        [Self.photoText(photos),
         rolls == 1 ? text("yearbook.oneRoll", "1 卷") : text("yearbook.rollCount", "%@ 卷", rolls.formatted()),
         text("yearbook.kept", "留用 %@ 张", keepers.formatted())].joined(separator: " · ")
    }

    func name(in kind: YearbookKind) -> String {
        if isRest { return text("yearbook.rest", "其他") }
        return kind == .rating ? String(repeating: "★", count: Int(label) ?? 0) : label
    }
}

// MARK: - Charts

/// The photos of every year, or of the months of one.
// jnl-feature: yearbook.timeline
private struct YearbookTimeline: View {
    @Environment(LibraryStore.self) private var store
    let book: Yearbook
    @State private var pointed: String?

    var body: some View {
        let highest = max(1, book.timeline.map(\.photos).max() ?? 1)
        let step = max(1, Int((Double(book.timeline.count) / 16).rounded(.up)))
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(book.isMonthly ? text("yearbook.monthly", "每月张数") : text("yearbook.yearly", "每年张数")).font(.headline)
                Spacer()
                if let bar = book.timeline.first(where: { $0.label == pointed }) {
                    Text(book.period(bar) + " · " + bar.detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            HStack(alignment: .bottom, spacing: 0) {
                ForEach(Array(book.timeline.enumerated()), id: \.element.id) { index, bar in
                    column(bar, height: Double(bar.photos) / Double(highest), isHighest: bar.photos == highest,
                           title: index % step == 0 ? book.period(bar, isShort: true) : "")
                }
            }
        }
        .yearbookCard()
    }

    @ViewBuilder
    private func column(_ bar: YearbookBar, height: Double, isHighest: Bool, title: String) -> some View {
        let content = VStack(spacing: 0) {
            Text(isHighest ? bar.photos.formatted() : " ").font(.caption).monospacedDigit()
            UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4)
                .fill(.tint)
                .frame(height: bar.photos == 0 ? 0 : max(2, 96 * height))
                .frame(maxWidth: 24)
                .padding(.horizontal, 2)
                .frame(height: 96, alignment: .bottom)
            Rectangle().fill(.separator).frame(height: 1)
            Text(title.isEmpty ? " " : title).font(.caption).foregroundStyle(.secondary).fixedSize().frame(width: 0).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .background(.quinary.opacity(pointed == bar.label ? 1 : 0), in: .rect(cornerRadius: 6))
        .contentShape(.rect)
        .onHover { pointed = $0 ? bar.label : pointed == bar.label ? nil : pointed }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(book.period(bar) + "，" + bar.detail)
        // A year leads to its months.
        if !book.isMonthly, bar.photos > 0, let year = Int(bar.label) {
            Button { store.showYearbook(year: year) } label: { content }
                .buttonStyle(.plain)
        } else {
            content
        }
    }
}

private struct YearbookRow: View {
    @Environment(LibraryStore.self) private var store
    let kind: YearbookKind
    let bar: YearbookBar
    let share: Double
    @State private var isPointed = false

    var body: some View {
        let name = bar.name(in: kind)
        let content = HStack(spacing: 10) {
            Text(name).lineLimit(1).truncationMode(.middle).frame(width: 128, alignment: .leading)
            GeometryReader { proxy in
                UnevenRoundedRectangle(bottomTrailingRadius: 4, topTrailingRadius: 4)
                    .fill(bar.isRest ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                    .frame(width: max(2, proxy.size.width * share), height: CGFloat(12).withText)
                    .frame(maxHeight: .infinity)
            }
            Text(bar.photos.formatted()).monospacedDigit().frame(width: 44, alignment: .trailing)
        }
        .font(.callout)
        .frame(height: CGFloat(26).withText)
        .padding(.horizontal, 6)
        .background(.quinary.opacity(isPointed ? 1 : 0), in: .rect(cornerRadius: 6))
        .padding(.horizontal, -6)
        .contentShape(.rect)
        .onHover { isPointed = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name + "，" + bar.detail)
        if bar.isRest || kind.albumField == nil {
            content.help(name + " · " + bar.detail)
        } else {
            // jnl-feature: yearbook.album
            Button { store.newAlbum(from: kind, label: bar.label) } label: { content }
                .buttonStyle(.plain)
                .help(name + " · " + bar.detail + "\n" + text("windows.yearbook.album", "点按创建智能相簿"))
        }
    }
}

/// The same numbers to read and compare.
private struct YearbookTable: View {
    let book: Yearbook

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 24, verticalSpacing: 7) {
            GridRow {
                Color.clear.frame(height: 0).gridColumnAlignment(.leading)
                Text(text("yearbook.photos", "照片"))
                Text(text("yearbook.rolls", "胶卷"))
                Text(text("yearbook.keepers", "留用"))
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            group(book.isMonthly ? text("yearbook.monthly", "每月张数") : text("yearbook.yearly", "每年张数"),
                  book.timeline.map { (book.period($0), $0) })
            ForEach(book.sections) { section in
                group(section.kind.title, section.bars.map { ($0.name(in: section.kind), $0) })
            }
        }
        .monospacedDigit()
        .yearbookCard()
    }

    @ViewBuilder
    private func group(_ title: String, _ rows: [(String, YearbookBar)]) -> some View {
        Divider()
        Text(title).font(.headline).gridCellColumns(4).gridCellAnchor(.leading)
        ForEach(rows, id: \.1.id) { name, bar in
            GridRow {
                Text(name).frame(maxWidth: .infinity, alignment: .leading)
                Text(bar.photos.formatted())
                Text(bar.rolls.formatted())
                Text(bar.keepers.formatted())
            }
        }
    }
}
