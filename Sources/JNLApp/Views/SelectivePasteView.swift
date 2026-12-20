import JNLStudio
import JNLCore
import SwiftUI

extension AdjustmentSyncGroups {
    var title: String {
        switch self {
        case .negativeConversion: "负片转换"
        case .tone: "影调"
        case .whiteBalance: "白平衡"
        case .colorGrading: "三向调色"
        case .colorLook: "3D LUT"
        case .skinProtection: "肤色保护"
        case .sprocketBorder: "齿孔与边框"
        case .localAdjustments: "径向蒙版"
        case .orientation: "方向、拉直与梯形"
        case .crop: "裁剪"
        case .healSpots: "除尘点"
        default: "显影设置"
        }
    }

    var detail: String {
        switch self {
        case .negativeConversion: "显影方法、伽马、饱和度与 Dmin/Dmax 参考值（不含取样点位置）"
        case .tone: "曝光、对比度、高光、阴影、白色与黑色色阶"
        case .whiteBalance: "色温与色调滑杆"
        case .colorGrading: "阴影、中间调与高光色轮"
        case .colorLook: "所引用的 Cube LUT，或无 LUT"
        case .skinProtection: "自动肤色保护强度"
        case .sprocketBorder: "是否保留齿孔及边框底色"
        case .localAdjustments: "按相对位置复制；仅适合构图一致的画格"
        case .orientation: "90° 旋转、水平翻转、拉直角度与梯形校正"
        case .crop: "裁剪比例与裁剪框；按相同画面内容对应方向"
        case .healSpots: "同一位置的除尘点；只适合传感器或灯箱上固定不动的灰尘"
        default: ""
        }
    }

    var symbol: String {
        switch self {
        case .negativeConversion: "wand.and.stars"
        case .tone: "sun.max"
        case .whiteBalance: "thermometer.medium"
        case .colorGrading: "paintpalette"
        case .colorLook: "cube.transparent"
        case .skinProtection: "person.crop.circle"
        case .sprocketBorder: "film"
        case .localAdjustments: "circle.dotted"
        case .orientation: "rotate.right"
        case .crop: "crop"
        case .healSpots: "bandage"
        default: "slider.horizontal.3"
        }
    }
}

/// Lets the user choose which parts of the copied development to paste.
struct SelectivePasteView: View {
    @Environment(LibraryStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var groups: AdjustmentSyncGroups = .standard

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("选择性粘贴显影设置")
                    .font(.title3.weight(.semibold))
                if let clipboard = store.adjustmentClipboard {
                    Text("来源：\(clipboard.sourceFilename) → 目标：所选 \(store.selectedAssetCount) 张")
                        .font(.callout)
                        .foregroundStyle(AppTheme.secondaryLabel)
                }
            }

            VStack(spacing: 0) {
                ForEach(AdjustmentSyncGroups.orderedGroups, id: \.rawValue) { group in
                    if group != AdjustmentSyncGroups.orderedGroups.first { Divider().padding(.leading, 40) }
                    Toggle(isOn: binding(for: group)) {
                        HStack(spacing: 10) {
                            Image(systemName: group.symbol)
                                .frame(width: 20)
                                .foregroundStyle(AppTheme.accent)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(group.title)
                                Text(group.detail)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.secondaryLabel)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 7)
                    .padding(.horizontal, 10)
                }
            }
            .jnlPanel(cornerRadius: 12)

            HStack {
                Button("全选") { groups = .all }
                Button("仅全局外观") { groups = .standard }
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("粘贴") {
                    store.pasteGroups = groups
                    store.pasteAdjustments(groups: groups)
                    dismiss()
                }
                .buttonStyle(.glassProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(groups.isEmpty || !store.canPasteAdjustments)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { groups = store.pasteGroups }
    }

    private func binding(for group: AdjustmentSyncGroups) -> Binding<Bool> {
        Binding(
            get: { groups.contains(group) },
            set: { isOn in
                if isOn { groups.insert(group) } else { groups.remove(group) }
            }
        )
    }
}
