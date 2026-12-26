import JNLStudio
import SwiftUI

struct RollHistoryView: View {
    @Environment(LibraryStore.self) private var store

    var body: some View {
        if let draft = store.rollHistory {
            VStack(alignment: .leading, spacing: 16) {
                Text(draft.name).font(.title2.bold()).lineLimit(2)
                Text(safetyText("history.help", "恢复照片调整、评分、收藏、色标和胶卷备注。保留新照片、文件位置和导出记录。已删除的照片会放回回收站。"))
                    .foregroundStyle(.secondary)
                if !draft.dates.isEmpty {
                    Picker(safetyText("history.date", "备份日期"), selection: Binding(get: { draft.selected }, set: {
                        if let date = $0 { store.inspectHistory(date) }
                    })) {
                        Text(safetyText("history.choose", "请选择日期")).tag(Date?.none)
                        ForEach(draft.dates, id: \.self) { date in
                            Text(date.formatted(date: .abbreviated, time: .shortened)).tag(Optional(date))
                        }
                    }
                }
                if draft.busy {
                    ProgressView(safetyText("history.reading", "正在读取备份…")).controlSize(.small)
                } else if draft.dates.isEmpty {
                    Text(safetyText("history.empty", "尚无可用的备份。"))
                } else if draft.unreadable {
                    Text(safetyText("history.damaged", "无法读取这份备份，请选择其他日期。"))
                } else if let count = draft.changed {
                    Text(String(format: safetyText("history.count", "有 %@ 张照片不同"), String(count)))
                    if draft.locked > 0 {
                        Text(String(format: safetyText("history.locked", "%@ 张锁定的照片保持不变"), String(draft.locked)))
                            .foregroundStyle(.secondary)
                    }
                    if !draft.missingLooks.isEmpty {
                        Text(String(format: safetyText("history.missing", "缺少 LUT：%@"), draft.missingLooks.joined(separator: ", ")))
                            .foregroundStyle(.orange).lineLimit(3)
                    }
                } else if draft.selected != nil {
                    Text(safetyText("history.absent", "这份备份中没有这卷胶片。"))
                }
                HStack {
                    Spacer()
                    Button(safetyText("studio.cancel", "取消")) { store.closeRollHistory() }.keyboardShortcut(.cancelAction)
                    Button(safetyText("history.restore", "恢复这一卷")) { store.restoreRollHistory() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!draft.canRestore)
                }
            }
            .padding(24).frame(width: CGFloat(470).withText)
        }
    }
}
