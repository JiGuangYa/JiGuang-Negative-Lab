import JNLCore
import JNLStudio
import SwiftUI

private func text(_ key: String, _ fallback: String, _ values: Int...) -> String {
    values.reduce(L10n.catalogueTitle(key, fallback: fallback)) { text, value in
        guard let range = text.range(of: "%@") else { return text }
        return text.replacingCharacters(in: range, with: "\(value)")
    }
}

/// Dust that lies at the same place of every scan, on an empty frame.
// jnl-feature: dust.fixed
struct FixedDustView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let session = store.fixedDust {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(text("fixedDust.title", "固定位置的灰尘")).font(.headline)
                    Text(session.title.isEmpty ? " " : session.title)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) { GuideButton("fixed-dust") }
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 14, trailing: 20))
                Divider()
                VStack(spacing: 12) {
                    map(session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    Text(text("fixedDust.hint", "相机、镜头或光源上的灰尘，在每张翻拍中都落在同一处。点按圆圈，可以留下不修复的位置。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(20)
                Divider()
                footer(session)
            }
            .frame(width: 720, height: 620)
            .background(.ultraThinMaterial)
        }
    }

    @ViewBuilder
    private func map(_ session: FixedDustSession) -> some View {
        GeometryReader { proxy in
            let size = proxy.size
            let short = min(size.width, size.height)
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(AppTheme.mat)
                switch session.phase {
                case .looking:
                    // jnl-feature: dust.fixed.progress
                    ProgressView(value: Double(session.seen), total: Double(max(1, session.total)))
                        .frame(width: 220)
                        .accessibilityLabel(text("fixedDust.progress", "正在比较照片"))
                case .found:
                    ForEach(session.finds) { find in
                        dot(find, in: size, short: short)
                    }
                case .clean, .repaired:
                    Image(systemName: "checkmark.circle").font(.largeTitle).foregroundStyle(.white.opacity(0.7)).accessibilityHidden(true)
                case .few:
                    Image(systemName: "photo.stack").font(.largeTitle).foregroundStyle(.white.opacity(0.7)).accessibilityHidden(true)
                }
            }
        }
        .aspectRatio(session.aspect, contentMode: .fit)
    }

    // jnl-feature: dust.fixed.place
    private func dot(_ find: FixedDustSession.Find, in size: CGSize, short: CGFloat) -> some View {
        let points = find.path.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let xs = points.map(\.x), ys = points.map(\.y)
        let reach = max(8, find.radius * short + 3)
        let left = (xs.min() ?? 0) - reach, top = (ys.min() ?? 0) - reach
        let width = (xs.max() ?? 0) - left + reach, height = (ys.max() ?? 0) - top + reach
        let label = text("fixedDust.place", "第 %@ 处，%@ 张照片", find.id + 1, find.photos)
        return Button {
            store.includeFixedDust(find.id, !find.isIncluded)
        } label: {
            RoundedRectangle(cornerRadius: reach)
                .fill(find.isIncluded ? AnyShapeStyle(.tint.opacity(0.25)) : AnyShapeStyle(.clear))
                .strokeBorder(find.isIncluded ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary),
                              style: StrokeStyle(lineWidth: 1.5, dash: find.isIncluded ? [] : [3, 2]))
                .overlay { Circle().fill(.primary).frame(width: 3, height: 3) }
                .contentShape(.rect(cornerRadius: reach))
        }
        .buttonStyle(.plain)
        .frame(width: width, height: height)
        .position(x: left + width / 2, y: top + height / 2)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityAddTraits(find.isIncluded ? .isSelected : [])
    }

    private func footer(_ session: FixedDustSession) -> some View {
        let isWhole = session.finds.allSatisfy(\.isIncluded)
        return HStack(spacing: 12) {
            Text(store.fixedDustSummary)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(2)
            Spacer()
            if session.phase == .found {
                // jnl-feature: dust.fixed.all
                Button(isWhole ? text("fixedDust.none", "全不选") : text("fixedDust.all", "全选")) {
                    store.includeAllFixedDust(!isWhole)
                }
            }
            if session.phase == .looking || session.phase == .found {
                Button("取消") { store.endFixedDust() }
                    .keyboardShortcut(.cancelAction)
                // jnl-feature: dust.fixed.apply
                Button(session.changes == 0 ? text("fixedDust.apply", "修复") : text("fixedDust.applyCount", "修复 %@ 张", session.changes)) {
                    store.applyFixedDust()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(session.changes == 0)
            } else {
                Button("完成") { store.endFixedDust() }
                    .buttonStyle(.glassProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
    }
}
