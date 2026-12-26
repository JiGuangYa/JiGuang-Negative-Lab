import SwiftUI
import JNLStudio

/// Where the photos go, and what changes with the roll.
// jnl-feature: photo.move
// jnl-feature: photo.split-roll
struct MoveRollView: View {
    @Environment(LibraryStore.self) private var store
    @FocusState private var isNaming: Bool

    var body: some View {
        if let draft = store.moveDraft {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(draft.isSplit ? text("photo.split-roll", "拆成新胶卷") : text("photo.move", "移到胶卷")).font(.headline)
                    Text(photos(draft)).foregroundStyle(.secondary).lineLimit(2)
                    if draft.companions > 0 {
                        Text(text("move.along", "一起移动相关照片 %@ 张（虚拟副本、同一条底片的画格或回收站里的照片）", draft.companions))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !draft.isSplit, !draft.targets.isEmpty {
                    List(selection: Binding<UUID?>(
                        get: { draft.rollID ?? Self.newRoll },
                        set: { id in if let id { store.updateMove(to: id == Self.newRoll ? nil : id) } }
                    )) {
                        Label(text("move.new", "新胶卷"), systemImage: "plus").tag(Self.newRoll)
                        ForEach(store.rolls.filter { draft.targets.contains($0.id) }) { roll in
                            HStack {
                                Label(roll.name, systemImage: "film").lineLimit(1).truncationMode(.middle)
                                Spacer()
                                Text([roll.filmStock, String(roll.assets.count { $0.trashedAt == nil })]
                                    .filter { !$0.isEmpty }.joined(separator: " · "))
                                    .foregroundStyle(.secondary).lineLimit(1)
                            }
                            .tag(roll.id)
                        }
                    }
                    .frame(height: 220)
                    .disabled(draft.isMoving)
                }
                if draft.rollID == nil {
                    TextField(text("move.name", "胶卷名称"), text: Binding(
                        get: { draft.name }, set: { store.updateMove(to: nil, name: $0) }
                    ))
                    .focused($isNaming)
                    .disabled(draft.isMoving)
                }
                ForEach(draft.warnings) { warning in
                    Label(Self.title(of: warning), systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Text(text("move.files", "磁盘上的原片不会移动。")).foregroundStyle(.secondary)
                    Spacer()
                    if draft.isMoving { ProgressView().controlSize(.small) }
                    Button("取消") { store.closeMove() }.keyboardShortcut(.cancelAction).disabled(draft.isMoving)
                    Button(text("move.apply", "移动")) { Task { await store.applyMove() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.isMoving)
                }
            }
            .padding(20)
            .frame(width: CGFloat(480).withText)
            .onAppear { isNaming = draft.isSplit }
        }
    }

    private static let newRoll = UUID()

    private func photos(_ draft: MoveDraft) -> String {
        draft.count == 1 ? draft.first : text("move.photos", "%@ 张：%@ – %@", draft.count, draft.first, draft.last)
    }

    private func text(_ key: String, _ fallback: String, _ values: Any...) -> String { Self.text(key, fallback, values) }

    private static func text(_ key: String, _ fallback: String, _ values: [Any]) -> String {
        values.reduce(L10n.catalogueTitle("windows." + key, fallback: fallback)) { text, value in
            guard let place = text.range(of: "%@") else { return text }
            return text.replacingCharacters(in: place, with: String(describing: value))
        }
    }

    private static func title(of warning: MoveWarning) -> String {
        switch warning.kind {
        case .flatField: text("move.flatField", "平场校正不同，%@ 张的亮度和颜色可能改变", [warning.count])
        case .filmBase: text("move.filmBase", "整卷片基参考会改变，两卷中 %@ 张的颜色可能改变", [warning.count])
        case .orientation: text("move.orientation", "RAW 方向设置不同，%@ 张会转向", [warning.count])
        }
    }
}
